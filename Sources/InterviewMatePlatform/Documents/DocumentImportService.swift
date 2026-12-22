import AppKit
import Darwin
import Foundation
import PDFKit
import UniformTypeIdentifiers

/// Native Apple `PDFKit` + UTF-8 Markdown/Text CV and notes importer.
/// - Opens the target path once via `open(..., O_RDONLY | O_NONBLOCK | O_NOFOLLOW)` + `fstat`
///   to eliminate TOCTOU races, FIFO hangs, and symlink size bypasses.
/// - Caps PDF processing to `maxPDFPages` (default 200) and `maxExtractedCharacters` (default 500,000)
///   with per-page cancellation checks and `autoreleasepool` memory reclamation.
/// - `pickAndImportDocument(allowedWhenLive:)` enforces a strict stealth guard throwing
///   `DocumentImportError.blockedWhileLive` whenever `allowedWhenLive == false`.
public final class DocumentImportService: DocumentImportServiceProtocol, Sendable {
    public static let maxFileSizeBytes: Int = 10 * 1024 * 1024
    public static let maxPDFPages: Int = 200
    public static let maxExtractedCharacters: Int = 500_000
    public static let supportedTextExtensions: Set<String> = ["md", "markdown", "txt", "text"]
    public static let supportedExtensions: Set<String> = ["pdf", "md", "markdown", "txt", "text"]

    public let maxBytes: Int
    public let pdfPageLimit: Int
    public let characterLimit: Int

    public init(
        maxBytes: Int = DocumentImportService.maxFileSizeBytes,
        pdfPageLimit: Int = DocumentImportService.maxPDFPages,
        characterLimit: Int = DocumentImportService.maxExtractedCharacters
    ) {
        // Reserve headroom for the `maxBytes + 1` over-read probe so `Int.max` cannot trap.
        self.maxBytes = min(max(1, maxBytes), Int.max - 1)
        self.pdfPageLimit = max(1, pdfPageLimit)
        self.characterLimit = max(1, characterLimit)
    }

    public func extractText(from url: URL) async throws -> ImportedDocument {
        let fileURL = url.standardizedFileURL
        let maxLimit = maxBytes
        let pageLimit = pdfPageLimit
        let charLimit = characterLimit

        return try await Task.detached(priority: .userInitiated) {
            try Self.extractTextSynchronously(
                from: fileURL,
                maxBytes: maxLimit,
                maxPDFPages: pageLimit,
                maxExtractedCharacters: charLimit
            )
        }.value
    }

    @MainActor
    public func pickAndImportDocument(allowedWhenLive: Bool) async throws -> ImportedDocument {
        // CRITICAL STEALTH GUARD: never spawn a native NSOpenPanel during live screen sharing.
        guard allowedWhenLive else {
            throw DocumentImportError.blockedWhileLive
        }

        let panel = NSOpenPanel()
        panel.title = "Import CV or Notes (Pre-Call Only)"
        panel.message = "Select a .pdf, .md, or .txt file to import into Global Memory."
        panel.prompt = "Import"
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.resolvesAliases = true
        panel.allowedContentTypes = Self.allowedContentTypes()

        let response = await panel.begin()
        guard response == .OK, let selectedURL = panel.url else {
            throw DocumentImportError.cancelled
        }

        return try await extractText(from: selectedURL)
    }

    // MARK: - TOCTOU-Free Single-Open Extraction Engine

    private static func extractTextSynchronously(
        from fileURL: URL,
        maxBytes: Int,
        maxPDFPages: Int,
        maxExtractedCharacters: Int
    ) throws -> ImportedDocument {
        try Task.checkCancellation()

        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }

        let data = try readRegularFileBounded(
            at: fileURL,
            maxBytes: maxBytes,
            validateExtension: true
        )

        let ext = fileURL.pathExtension.lowercased()
        if ext == "pdf" {
            return try extractPDF(
                from: data,
                filename: fileURL.lastPathComponent,
                fileExtension: ext,
                maxPDFPages: maxPDFPages,
                maxExtractedCharacters: maxExtractedCharacters
            )
        } else {
            return try extractPlainOrMarkdownText(
                from: data,
                filename: fileURL.lastPathComponent,
                fileExtension: ext,
                maxExtractedCharacters: maxExtractedCharacters
            )
        }
    }

    /// Opens the path ONCE with `O_RDONLY | O_NONBLOCK | O_NOFOLLOW`, validates via `fstat`
    /// that it is a regular file within `maxBytes`, and reads at most `maxBytes + 1` bytes
    /// directly from the open file descriptor.
    private static func readRegularFileBounded(
        at fileURL: URL,
        maxBytes: Int,
        validateExtension: Bool
    ) throws -> Data {
        let path = fileURL.path
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        if fd < 0 {
            let err = errno
            switch err {
            case ENOENT, ENOTDIR:
                throw DocumentImportError.fileNotFound
            case ELOOP:
                throw DocumentImportError.emptyOrUnreadableDocument(
                    "Symbolic links cannot be imported directly."
                )
            default:
                let reason = String(cString: strerror(err))
                throw DocumentImportError.emptyOrUnreadableDocument("Failed to open file (\(reason)).")
            }
        }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            let err = errno
            Darwin.close(fd)
            let reason = String(cString: strerror(err))
            throw DocumentImportError.emptyOrUnreadableDocument("Failed to inspect file metadata (\(reason)).")
        }

        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFDIR {
            Darwin.close(fd)
            throw DocumentImportError.fileNotFound
        }
        guard fileType == S_IFREG else {
            Darwin.close(fd)
            throw DocumentImportError.emptyOrUnreadableDocument(
                "Only regular files can be imported (special files such as FIFOs or devices are rejected)."
            )
        }

        if validateExtension {
            let ext = fileURL.pathExtension.lowercased()
            guard supportedExtensions.contains(ext) else {
                Darwin.close(fd)
                throw DocumentImportError.unsupportedFormat(ext)
            }
        }

        if st.st_size > Int64(maxBytes) {
            Darwin.close(fd)
            throw DocumentImportError.fileTooLarge(maxBytes: maxBytes)
        }

        // Transfer fd ownership to FileHandle (closes automatically on dealloc).
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let readData: Data
        do {
            readData = try handle.read(upToCount: maxBytes + 1) ?? Data()
        } catch {
            throw DocumentImportError.emptyOrUnreadableDocument(error.localizedDescription)
        }

        if readData.count > maxBytes {
            throw DocumentImportError.fileTooLarge(maxBytes: maxBytes)
        }
        return readData
    }

    private static func extractPDF(
        from data: Data,
        filename: String,
        fileExtension: String,
        maxPDFPages: Int,
        maxExtractedCharacters: Int
    ) throws -> ImportedDocument {
        guard !data.isEmpty else {
            throw DocumentImportError.emptyOrUnreadableDocument("PDF file is empty.")
        }

        guard let pdf = PDFDocument(data: data) else {
            throw DocumentImportError.emptyOrUnreadableDocument("PDF file is corrupt or unreadable.")
        }

        if pdf.isLocked {
            throw DocumentImportError.emptyOrUnreadableDocument("PDF is password-protected or locked.")
        }

        let totalPages = pdf.pageCount
        guard totalPages > 0 else {
            throw DocumentImportError.emptyOrUnreadableDocument("PDF contains zero pages.")
        }

        let pagesToInspect = min(totalPages, maxPDFPages)
        var pageTexts: [String] = []
        pageTexts.reserveCapacity(min(pagesToInspect, 32))
        var cumulativeChars = 0

        for index in 0..<pagesToInspect {
            try Task.checkCancellation()

            let normalizedPage: String? = autoreleasepool {
                guard let page = pdf.page(at: index), let rawPageText = page.string else {
                    return nil
                }
                let normalized = normalizeText(rawPageText)
                return normalized.isEmpty ? nil : normalized
            }

            guard let pageText = normalizedPage else { continue }

            let separatorCost = pageTexts.isEmpty ? 0 : 2
            let remainingBudget = maxExtractedCharacters - cumulativeChars - separatorCost
            guard remainingBudget > 0 else { break }

            if pageText.count <= remainingBudget {
                pageTexts.append(pageText)
                cumulativeChars += separatorCost + pageText.count
            } else {
                if let cutoff = pageText.index(
                    pageText.startIndex,
                    offsetBy: remainingBudget,
                    limitedBy: pageText.endIndex
                ) {
                    let sliced = String(pageText[..<cutoff]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !sliced.isEmpty {
                        pageTexts.append(sliced)
                        cumulativeChars += separatorCost + sliced.count
                    }
                }
                break
            }
        }

        let combined = pageTexts.joined(separator: "\n\n")
        guard !combined.isEmpty else {
            throw DocumentImportError.emptyOrUnreadableDocument(
                "No selectable text was found in this \(totalPages)-page PDF (it may be a scanned image-only PDF). Paste CV text inline instead."
            )
        }

        return ImportedDocument(
            filename: filename,
            fileExtension: fileExtension,
            text: combined,
            pageCount: pagesToInspect,
            characterCount: combined.count
        )
    }

    private static func extractPlainOrMarkdownText(
        from data: Data,
        filename: String,
        fileExtension: String,
        maxExtractedCharacters: Int
    ) throws -> ImportedDocument {
        guard let decoded = decodeTextData(data) else {
            throw DocumentImportError.emptyOrUnreadableDocument(
                "Could not decode text using UTF-8, UTF-16 (with BOM), or ISO-Latin-1."
            )
        }

        var normalized = normalizeText(decoded)
        guard !normalized.isEmpty else {
            throw DocumentImportError.emptyOrUnreadableDocument("Document contains no readable text.")
        }

        if let cutoff = normalized.index(
            normalized.startIndex,
            offsetBy: maxExtractedCharacters,
            limitedBy: normalized.endIndex
        ) {
            normalized = String(normalized[..<cutoff]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return ImportedDocument(
            filename: filename,
            fileExtension: fileExtension,
            text: normalized,
            pageCount: nil,
            characterCount: normalized.count
        )
    }

    private static func decodeTextData(_ data: Data) -> String? {
        // Only treat data as UTF-16 when an explicit UTF-16 BOM (LE or BE) is present;
        // otherwise arbitrary ISO-Latin-1 bytes can falsely decode as UTF-16 CJK code units.
        if data.count >= 2,
           (data[data.startIndex] == 0xFF && data[data.index(after: data.startIndex)] == 0xFE)
           || (data[data.startIndex] == 0xFE && data[data.index(after: data.startIndex)] == 0xFF),
           let utf16 = String(data: data, encoding: .utf16)
        {
            return utf16
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        return String(data: data, encoding: .isoLatin1)
    }

    /// Normalizes line endings (`CRLF`/`CR` -> `LF`), strips leading UTF-8 BOM, trims
    /// trailing whitespace per line (preserving Markdown indentation), and collapses
    /// runs of 3+ blank lines to at most 2 newlines.
    public static func normalizeText(_ raw: String) -> String {
        var text = raw
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }
        if text.utf8.contains(0x0D) {
            text = text.replacingOccurrences(of: "\r\n", with: "\n")
            text = text.replacingOccurrences(of: "\r", with: "\n")
        }

        let cleanedLines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var s = String(line)
            while let last = s.last, last == " " || last == "\t" {
                s.removeLast()
            }
            return s
        }

        var collapsed: [String] = []
        collapsed.reserveCapacity(cleanedLines.count)
        var consecutiveEmpty = 0
        for line in cleanedLines {
            if line.isEmpty {
                consecutiveEmpty += 1
                if consecutiveEmpty <= 1 {
                    collapsed.append("")
                }
            } else {
                consecutiveEmpty = 0
                collapsed.append(line)
            }
        }

        return collapsed.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func allowedContentTypes() -> [UTType] {
        var types: [UTType] = [.pdf, .plainText]
        if let mdType = UTType(filenameExtension: "md"), !types.contains(mdType) {
            types.append(mdType)
        }
        if let markdownType = UTType(filenameExtension: "markdown"), !types.contains(markdownType) {
            types.append(markdownType)
        }
        return types
    }
}
