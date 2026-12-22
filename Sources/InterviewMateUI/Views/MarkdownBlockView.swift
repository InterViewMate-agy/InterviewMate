import InterviewMateCore
import SwiftUI

/// Calm, typography-first Markdown & Code Diff renderer.
/// Uses comfortable 13.5pt prose with generous line spacing and flat `#080A0F` code blocks.
struct MarkdownBlockView: View {
    let blocks: [MarkdownBlock]
    var isStreaming: Bool = false
    var isPreviewMode: Bool = false
    var copiedFeedbackID: String? = nil
    let onCopyCode: (String, String) -> Void

    init(
        blocks: [MarkdownBlock],
        isStreaming: Bool = false,
        isPreviewMode: Bool = false,
        copiedFeedbackID: String? = nil,
        onCopyCode: @escaping (String, String) -> Void
    ) {
        self.blocks = blocks
        self.isStreaming = isStreaming
        self.isPreviewMode = isPreviewMode
        self.copiedFeedbackID = copiedFeedbackID
        self.onCopyCode = onCopyCode
    }

    init(
        markdown: String,
        isStreaming: Bool = false,
        isPreviewMode: Bool = false,
        copiedFeedbackID: String? = nil,
        onCopyCode: @escaping (String, String) -> Void
    ) {
        self.blocks = MarkdownBlockParser.parse(markdown)
        self.isStreaming = isStreaming
        self.isPreviewMode = isPreviewMode
        self.copiedFeedbackID = copiedFeedbackID
        self.onCopyCode = onCopyCode
    }

    static func blockCount(for markdown: String) -> Int {
        MarkdownBlockParser.parse(markdown).count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                Group {
                    switch block {
                    case .heading(let level, let text):
                        headingView(level: level, text: text, isFirstBlock: index == 0)
                    case .bullet(let text):
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Circle()
                                .fill(Color.white.opacity(0.32))
                                .frame(width: 4, height: 4)
                                .offset(y: -1.5)
                            inlineRichText(text)
                                .font(.system(size: 13.5, weight: .regular))
                                .foregroundStyle(HUDTheme.textPrimary)
                                .lineSpacing(4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    case .numbered(let number, let text):
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: "\(number).")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HUDTheme.textMuted)
                                .frame(minWidth: 18, alignment: .trailing)
                            inlineRichText(text)
                                .font(.system(size: 13.5, weight: .regular))
                                .foregroundStyle(HUDTheme.textPrimary)
                                .lineSpacing(4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    case .quote(let text):
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                .fill(Color.white.opacity(0.22))
                                .frame(width: 2.5)
                            inlineRichText(text)
                                .font(.system(size: 13, weight: .regular))
                                .foregroundStyle(HUDTheme.textSecondary)
                                .lineSpacing(3.5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 3)
                    case .code(let language, let code):
                        CodeBlockCardView(
                            language: language,
                            code: code,
                            copyID: "code-\(index)",
                            isCopied: copiedFeedbackID == "code-\(index)",
                            isPreviewMode: isPreviewMode,
                            onCopy: { onCopyCode(code, "code-\(index)") }
                        )
                        .equatable()
                    case .divider:
                        Rectangle()
                            .fill(HUDTheme.hairline)
                            .frame(height: 0.75)
                            .padding(.vertical, 4)
                    case .paragraph(let text):
                        if index == 0, isLeadOpeningParagraph(text) {
                            HStack(alignment: .top, spacing: 9) {
                                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                    .fill(HUDTheme.accent.opacity(0.75))
                                    .frame(width: 2.5)
                                inlineRichText(text)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(HUDTheme.textPrimary)
                                    .lineSpacing(4.5)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.vertical, 3)
                        } else {
                            inlineRichText(text)
                                .font(.system(size: 13.5, weight: .regular))
                                .foregroundStyle(HUDTheme.textPrimary)
                                .lineSpacing(4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .id("md-block-\(index)")
            }

            if isStreaming {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(HUDTheme.accent)
                        .frame(width: 5.5, height: 13)
                    Text("Streaming")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(HUDTheme.textMuted)
                }
                .padding(.top, 2)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func headingView(level: Int, text: String, isFirstBlock: Bool) -> some View {
        if let stage = HumanReadingPacer.parseStageHeading(text) {
            VStack(alignment: .leading, spacing: 6) {
                if !isFirstBlock {
                    Rectangle()
                        .fill(HUDTheme.hairline)
                        .frame(height: 0.75)
                        .padding(.top, 4)
                }
                HStack(spacing: 7) {
                    Text(stage.step)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(HUDTheme.accent)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(HUDTheme.accentSoft)
                        )
                    inlineRichText(stage.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(HUDTheme.textPrimary)
                }
            }
            .padding(.top, isFirstBlock ? 2 : 6)
        } else {
            let size: CGFloat = level <= 1 ? 15 : (level == 2 ? 14 : 13)
            inlineRichText(text)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(level <= 2 ? HUDTheme.textPrimary : Color.white.opacity(0.82))
                .padding(.top, isFirstBlock ? 2 : 6)
        }
    }

    private func isLeadOpeningParagraph(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("**Lead:**")
            || trimmed.hasPrefix("Lead:")
            || trimmed.hasPrefix("__Lead:__")
    }

    private func inlineRichText(_ raw: String) -> Text {
        Text(InlineMarkdownFormatter.format(raw))
    }
}

private struct CodeBlockCardView: View, Equatable {
    let language: String
    let code: String
    let copyID: String
    let isCopied: Bool
    var isPreviewMode: Bool = false
    let onCopy: () -> Void

    nonisolated static func == (lhs: CodeBlockCardView, rhs: CodeBlockCardView) -> Bool {
        lhs.language == rhs.language
            && lhs.code == rhs.code
            && lhs.copyID == rhs.copyID
            && lhs.isCopied == rhs.isCopied
            && lhs.isPreviewMode == rhs.isPreviewMode
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(language.isEmpty ? "code" : language.lowercased())
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(HUDTheme.textMuted)
                Spacer()
                Button(action: onCopy) {
                    HStack(spacing: 4) {
                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9.5, weight: .medium))
                        Text(isCopied ? "Copied" : "Copy")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(isCopied ? HUDTheme.statusGreen : HUDTheme.textSecondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)

            Rectangle()
                .fill(HUDTheme.hairline)
                .frame(height: 0.75)

            PreviewSafeScrollView(.horizontal, showsIndicators: false, isPreviewMode: isPreviewMode) {
                Text(SyntaxHighlighter.highlight(code))
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .lineSpacing(3.5)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(HUDTheme.surfaceCode)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(HUDTheme.hairline, lineWidth: 0.8)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

// MARK: - Markdown Block Parser

enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case bullet(text: String)
    case numbered(number: String, text: String)
    case quote(text: String)
    case code(language: String, code: String)
    case divider
    case paragraph(text: String)
}

enum MarkdownBlockParser {
    private final class ParsedBlocksBox: NSObject, @unchecked Sendable {
        let blocks: [MarkdownBlock]
        init(_ blocks: [MarkdownBlock]) { self.blocks = blocks }
    }

    private final class ParseCache: @unchecked Sendable {
        let storage = NSCache<NSString, ParsedBlocksBox>()
        init() {
            storage.countLimit = 32
            storage.totalCostLimit = 1_000_000
        }
    }

    private static let cache = ParseCache()

    static func parse(_ source: String) -> [MarkdownBlock] {
        let key = source as NSString
        if let cached = cache.storage.object(forKey: key) {
            return cached.blocks
        }

        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var blocks: [MarkdownBlock] = []
        blocks.reserveCapacity(max(8, lines.count / 2))
        var paragraphBuffer: [String] = []
        var inCodeFence = false
        var codeLanguage = ""
        var codeLines: [Substring] = []

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            let joined = paragraphBuffer.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if !joined.isEmpty {
                blocks.append(.paragraph(text: joined))
            }
            paragraphBuffer.removeAll(keepingCapacity: true)
        }

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if inCodeFence {
                    blocks.append(.code(language: codeLanguage, code: codeLines.joined(separator: "\n")))
                    codeLines.removeAll(keepingCapacity: true)
                    codeLanguage = ""
                    inCodeFence = false
                } else {
                    flushParagraph()
                    inCodeFence = true
                    codeLanguage = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                }
                continue
            }

            if inCodeFence {
                codeLines.append(rawLine)
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph()
                blocks.append(.divider)
                continue
            }

            if let (level, headingText) = parseHeading(trimmed) {
                flushParagraph()
                blocks.append(.heading(level: level, text: headingText))
                continue
            }

            if let bulletText = parseBullet(trimmed) {
                flushParagraph()
                blocks.append(.bullet(text: bulletText))
                continue
            }

            if let (number, itemText) = parseNumbered(trimmed) {
                flushParagraph()
                blocks.append(.numbered(number: number, text: itemText))
                continue
            }

            if trimmed.hasPrefix("> ") {
                flushParagraph()
                blocks.append(.quote(text: String(trimmed.dropFirst(2))))
                continue
            }

            paragraphBuffer.append(trimmed)
        }

        if inCodeFence {
            blocks.append(.code(language: codeLanguage, code: codeLines.joined(separator: "\n")))
        } else {
            flushParagraph()
        }

        cache.storage.setObject(ParsedBlocksBox(blocks), forKey: key, cost: source.utf8.count)
        return blocks
    }

    private static func parseHeading(_ line: String) -> (Int, String)? {
        var hashes = 0
        for ch in line {
            if ch == "#" { hashes += 1 } else { break }
        }
        guard hashes >= 1 && hashes <= 4 else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.first == " " else { return nil }
        return (hashes, String(rest.dropFirst()).trimmingCharacters(in: .whitespaces))
    }

    private static func parseBullet(_ line: String) -> String? {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
            return String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private static func parseNumbered(_ line: String) -> (String, String)? {
        guard let dotIndex = line.firstIndex(of: ".") else { return nil }
        let prefix = line[..<dotIndex]
        guard !prefix.isEmpty, prefix.count <= 3, prefix.allSatisfy(\.isNumber) else { return nil }
        let afterDot = line.index(after: dotIndex)
        guard afterDot < line.endIndex, line[afterDot] == " " else { return nil }
        let text = String(line[line.index(after: afterDot)...]).trimmingCharacters(in: .whitespaces)
        return (String(prefix), text)
    }
}

// MARK: - Inline Markdown Formatter (Restrained Monochrome + Soft Inline Code)

enum InlineMarkdownFormatter {
    private final class AttributedBox: NSObject, @unchecked Sendable {
        let attributed: AttributedString
        init(_ attributed: AttributedString) { self.attributed = attributed }
    }

    private final class FormatCache: @unchecked Sendable {
        let storage = NSCache<NSString, AttributedBox>()
        init() {
            storage.countLimit = 256
            storage.totalCostLimit = 512_000
        }
    }

    private static let cache = FormatCache()

    static func format(_ text: String, isBold: Bool = false) -> AttributedString {
        if !isBold {
            let key = text as NSString
            if let cached = cache.storage.object(forKey: key) {
                return cached.attributed
            }
            let formatted = formatUncached(text, isBold: false)
            cache.storage.setObject(AttributedBox(formatted), forKey: key, cost: text.utf8.count)
            return formatted
        }
        return formatUncached(text, isBold: true)
    }

    private static func formatUncached(_ text: String, isBold: Bool) -> AttributedString {
        var result = AttributedString()
        var index = text.startIndex

        while index < text.endIndex {
            if text[index] == "`" {
                let next = text.index(after: index)
                if let closing = text[next...].firstIndex(of: "`") {
                    let snippet = String(text[next..<closing])
                    var attr = AttributedString(" \(snippet) ")
                    attr.font = .system(size: 12, weight: isBold ? .semibold : .medium, design: .monospaced)
                    attr.foregroundColor = Color.white.opacity(0.90)
                    attr.backgroundColor = Color.white.opacity(0.075)
                    result.append(attr)
                    index = text.index(after: closing)
                    continue
                }
            }

            if !isBold && text[index...].hasPrefix("**") {
                let startContent = text.index(index, offsetBy: 2)
                if let closingRange = text[startContent...].range(of: "**") {
                    let boldContent = String(text[startContent..<closingRange.lowerBound])
                    result.append(formatUncached(boldContent, isBold: true))
                    index = closingRange.upperBound
                    continue
                }
            }

            let nextSpecial = text[text.index(after: index)...].firstIndex { ch in
                ch == "`" || (!isBold && ch == "*")
            } ?? text.endIndex

            let segment = String(text[index..<nextSpecial])
            var attr = AttributedString(segment)
            if isBold {
                attr.font = .system(size: 13.5, weight: .semibold)
                attr.foregroundColor = Color.white
            }
            result.append(attr)
            index = nextSpecial
        }

        return result
    }
}

// MARK: - Restrained Syntax Highlighter (O(tokens) Slice Scanner + Bounded Cache)

enum SyntaxHighlighter {
    private final class HighlightBox: NSObject, @unchecked Sendable {
        let attributed: AttributedString
        init(_ attributed: AttributedString) { self.attributed = attributed }
    }

    private final class HighlightCache: @unchecked Sendable {
        let storage = NSCache<NSString, HighlightBox>()
        init() {
            storage.countLimit = 64
            storage.totalCostLimit = 2_000_000
        }
    }

    private static let cache = HighlightCache()

    private static let keywords: Set<String> = [
        "func", "def", "class", "struct", "enum", "protocol", "final", "private", "public", "internal",
        "let", "var", "const", "val", "mut", "fn", "impl", "trait", "type", "interface", "package",
        "return", "if", "else", "guard", "for", "while", "switch", "case", "break", "continue",
        "async", "await", "try", "catch", "throw", "throws", "nil", "null", "None", "true", "false",
        "import", "from", "in", "as", "is", "self", "init", "defer", "where", "SELECT", "FROM", "WHERE"
    ]

    static func highlight(_ code: String) -> AttributedString {
        let key = code as NSString
        if let cached = cache.storage.object(forKey: key) {
            return cached.attributed
        }

        var output = AttributedString()
        let lines = code.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)

        for (lineIdx, line) in lines.enumerated() {
            output.append(highlightLine(line))
            if lineIdx < lines.count - 1 {
                output.append(AttributedString("\n"))
            }
        }

        cache.storage.setObject(HighlightBox(output), forKey: key, cost: code.utf8.count)
        return output
    }

    private static func isCommentStart(at idx: Substring.Index, in line: Substring) -> Bool {
        let ch = line[idx]
        if ch == "/" {
            let next = line.index(after: idx)
            return next < line.endIndex && line[next] == "/"
        }
        if ch == "#" {
            return idx == line.startIndex || line[line.index(before: idx)] == " "
        }
        return false
    }

    private static func isTokenBoundary(at idx: Substring.Index, in line: Substring) -> Bool {
        let ch = line[idx]
        if ch == "\"" || ch == "'" || ch.isNumber || ch.isLetter || ch == "_" {
            return true
        }
        return isCommentStart(at: idx, in: line)
    }

    private static func highlightLine(_ line: Substring) -> AttributedString {
        var result = AttributedString()
        var idx = line.startIndex

        while idx < line.endIndex {
            if isCommentStart(at: idx, in: line) {
                var attr = AttributedString(String(line[idx...]))
                attr.foregroundColor = HUDTheme.syntaxComment
                result.append(attr)
                break
            }

            let ch = line[idx]

            if ch == "\"" || ch == "'" {
                let quote = ch
                var cursor = line.index(after: idx)
                while cursor < line.endIndex {
                    if line[cursor] == "\\" {
                        cursor = line.index(after: cursor)
                        if cursor < line.endIndex {
                            cursor = line.index(after: cursor)
                        }
                        continue
                    }
                    if line[cursor] == quote {
                        cursor = line.index(after: cursor)
                        break
                    }
                    cursor = line.index(after: cursor)
                }
                var attr = AttributedString(String(line[idx..<cursor]))
                attr.foregroundColor = HUDTheme.syntaxString
                result.append(attr)
                idx = cursor
                continue
            }

            if ch.isNumber {
                var cursor = idx
                while cursor < line.endIndex && (line[cursor].isNumber || line[cursor] == "." || line[cursor] == "_") {
                    cursor = line.index(after: cursor)
                }
                var attr = AttributedString(String(line[idx..<cursor]))
                attr.foregroundColor = HUDTheme.syntaxNumber
                result.append(attr)
                idx = cursor
                continue
            }

            if ch.isLetter || ch == "_" {
                var cursor = idx
                while cursor < line.endIndex && (line[cursor].isLetter || line[cursor].isNumber || line[cursor] == "_") {
                    cursor = line.index(after: cursor)
                }
                let word = String(line[idx..<cursor])
                var attr = AttributedString(word)
                if keywords.contains(word) {
                    attr.foregroundColor = HUDTheme.syntaxKeyword
                } else if let first = word.first, first.isUppercase {
                    attr.foregroundColor = HUDTheme.syntaxType
                } else {
                    attr.foregroundColor = HUDTheme.syntaxPlain
                }
                result.append(attr)
                idx = cursor
                continue
            }

            // Scan contiguous plain punctuation/whitespace into a single AttributedString slice
            var cursor = line.index(after: idx)
            while cursor < line.endIndex && !isTokenBoundary(at: cursor, in: line) {
                cursor = line.index(after: cursor)
            }
            var attr = AttributedString(String(line[idx..<cursor]))
            attr.foregroundColor = HUDTheme.syntaxPlain
            result.append(attr)
            idx = cursor
        }

        return result
    }
}

// MARK: - Line-Numbered Monospaced Code Diff View

struct CodeDiffBlockView: View {
    let lines: [CodeDiffLine]
    var isPreviewMode: Bool = false
    var isCopied: Bool = false
    let onCopyNewCode: () -> Void

    private var addedCount: Int {
        lines.filter { $0.kind == .added }.count
    }

    private var removedCount: Int {
        lines.filter { $0.kind == .removed }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("Code Diff")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HUDTheme.textPrimary)

                Text(verbatim: "+\(addedCount)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HUDTheme.statusGreen)

                Text(verbatim: "-\(removedCount)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HUDTheme.statusRed)

                Spacer()

                Button(action: onCopyNewCode) {
                    HStack(spacing: 4) {
                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9.5, weight: .medium))
                        Text(isCopied ? "Copied" : "Copy Fixed")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(isCopied ? HUDTheme.statusGreen : HUDTheme.textSecondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Rectangle()
                .fill(HUDTheme.hairline)
                .frame(height: 0.75)

            PreviewSafeScrollView(.horizontal, showsIndicators: false, isPreviewMode: isPreviewMode) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(lines) { line in
                        diffRow(line)
                            .id("diff-line-\(line.id)")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(HUDTheme.surfaceCode)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(HUDTheme.hairline, lineWidth: 0.8)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .textSelection(.enabled)
    }

    private func diffRow(_ line: CodeDiffLine) -> some View {
        let rowBg: Color = {
            switch line.kind {
            case .added: return HUDTheme.statusGreen.opacity(0.11)
            case .removed: return HUDTheme.statusRed.opacity(0.12)
            case .unchanged: return Color.clear
            }
        }()
        let marker: String = {
            switch line.kind {
            case .added: return "+"
            case .removed: return "-"
            case .unchanged: return " "
            }
        }()
        let markerColor: Color = {
            switch line.kind {
            case .added: return HUDTheme.statusGreen
            case .removed: return HUDTheme.statusRed
            case .unchanged: return HUDTheme.textMuted.opacity(0.45)
            }
        }()

        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(verbatim: line.oldLineNumber.map(String.init) ?? "")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(HUDTheme.textMuted.opacity(0.55))
                .frame(width: 28, alignment: .trailing)
                .padding(.trailing, 6)

            Text(verbatim: line.newLineNumber.map(String.init) ?? "")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(HUDTheme.textMuted.opacity(0.75))
                .frame(width: 28, alignment: .trailing)
                .padding(.trailing, 8)

            Text(marker)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(markerColor)
                .frame(width: 14, alignment: .center)

            Text(verbatim: line.text.isEmpty ? " " : line.text)
                .font(.system(size: 12, weight: .regular, design: .monospaced))
                .foregroundStyle(line.kind == .removed ? HUDTheme.textSecondary : HUDTheme.syntaxPlain)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 12)
        }
        .padding(.vertical, 2.5)
        .background(rowBg)
    }
}
