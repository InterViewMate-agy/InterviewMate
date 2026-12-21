import Foundation

// MARK: - Stealth-Safe CV & Document Import Contracts

public struct ImportedDocument: Sendable, Equatable {
    public let filename: String
    public let fileExtension: String
    public let text: String
    public let pageCount: Int?
    public let characterCount: Int

    public init(
        filename: String,
        fileExtension: String,
        text: String,
        pageCount: Int? = nil,
        characterCount: Int? = nil
    ) {
        self.filename = filename
        self.fileExtension = fileExtension
        self.text = text
        self.pageCount = pageCount
        self.characterCount = characterCount ?? text.count
    }
}

public enum DocumentImportError: Error, LocalizedError, Sendable, Equatable {
    case fileNotFound
    case unsupportedFormat(String)
    case fileTooLarge(maxBytes: Int)
    case emptyOrUnreadableDocument(String)
    case cancelled
    case blockedWhileLive

    public var errorDescription: String? {
        switch self {
        case .fileNotFound:
            return "The selected file could not be found."
        case .unsupportedFormat(let ext):
            return "Unsupported document format '.\(ext)'. Supported formats: .pdf, .md, .markdown, .txt."
        case .fileTooLarge(let maxBytes):
            let mb = max(1, maxBytes / (1024 * 1024))
            return "Document exceeds the \(mb) MB import limit."
        case .emptyOrUnreadableDocument(let detail):
            return "Could not extract text from document: \(detail)"
        case .cancelled:
            return "Document selection was cancelled."
        case .blockedWhileLive:
            return "File browser is disabled during a live session to keep screen sharing stealth-safe. Drag-and-drop or paste CV text inline instead."
        }
    }
}

public protocol DocumentImportServiceProtocol: Sendable {
    /// Headless, zero-window text extraction from `.pdf`, `.md`, `.markdown`, or `.txt`.
    /// Safe to invoke anytime (including via inline drag-and-drop or typed file path).
    func extractText(from url: URL) async throws -> ImportedDocument

    /// Optional pre-call native NSOpenPanel picker strictly for Global Memory / Prep setup.
    /// Must throw `DocumentImportError.blockedWhileLive` when `allowedWhenLive == false` and live capture is active.
    @MainActor
    func pickAndImportDocument(allowedWhenLive: Bool) async throws -> ImportedDocument
}
