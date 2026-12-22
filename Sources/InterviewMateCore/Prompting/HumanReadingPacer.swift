import Foundation

/// Models live-interview human cognitive processing time and HUD readability
/// under divided attention (listening to the interviewer + speaking aloud + glancing at the HUD).
public enum HumanReadingPacer {
    /// Divided-attention live-interview glancing speed (~110 WPM ≈ 0.545s/word).
    /// Deliberately slower than silent desk reading (~250 WPM) because candidates
    /// process cues in 1–3 second glances while listening and speaking.
    public static let liveGlanceWordsPerMinute: Double = 110.0
    public static let secondsPerCodeLine: Double = 1.4
    public static let secondsPerStageTransition: Double = 3.0
    public static let attentionSwitchBufferSeconds: Double = 4.0

    public struct StageHeading: Sendable, Equatable {
        public let step: String
        public let title: String
        public let shortLabel: String

        public init(step: String, title: String, shortLabel: String) {
            self.step = step
            self.title = title
            self.shortLabel = shortLabel
        }
    }

    public struct ReadingProfile: Sendable, Equatable {
        public let proseWordCount: Int
        public let codeLineCount: Int
        public let stageCount: Int
        /// Words appearing above Stage 3 (or before the first fenced code block):
        /// measures how fast a candidate can absorb Lead + Clarify + High-Level Idea.
        public let topFoldWordCount: Int
        /// Longest single non-heading, non-code prose block in words (wall-of-text guard).
        public let maxConsecutiveProseWords: Int
        /// Estimated seconds a human needs to process and use this hint during a live interview.
        public let estimatedGlanceReadSeconds: Double

        public static let empty = ReadingProfile(
            proseWordCount: 0,
            codeLineCount: 0,
            stageCount: 0,
            topFoldWordCount: 0,
            maxConsecutiveProseWords: 0,
            estimatedGlanceReadSeconds: 0
        )

        public var topFoldGlanceSeconds: Double {
            guard topFoldWordCount > 0 else { return 0 }
            // Top fold is scanned before coding begins (~140 WPM quick scan)
            return Double(topFoldWordCount) * (60.0 / 140.0)
        }
    }

    /// Parses a numbered interview stage heading like `"1. Clarify First (Ask Out Loud)"`
    /// or `"**1. Clarify First**"` into its step index (`"1"`), full title, and concise
    /// jump-pill label (`"Clarify First"`) free of inline Markdown or trailing connectors.
    public static func parseStageHeading(_ rawHeading: String) -> StageHeading? {
        let trimmed = rawHeading.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Unwrap optional outer bold/underline markers around the whole heading (e.g. `**1. Clarify**`)
        var normalized = trimmed
        for marker in ["**", "__"] {
            if normalized.hasPrefix(marker) {
                normalized = String(normalized.dropFirst(marker.count))
                if normalized.hasSuffix(marker) {
                    normalized = String(normalized.dropLast(marker.count))
                }
                normalized = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        guard !normalized.isEmpty else { return nil }

        // Match leading 1-2 ASCII digits followed by `.` or `)` and whitespace
        var idx = normalized.startIndex
        var digitCount = 0
        while idx < normalized.endIndex,
              let ascii = normalized[idx].asciiValue,
              ascii >= 48 && ascii <= 57,
              digitCount < 2 {
            idx = normalized.index(after: idx)
            digitCount += 1
        }
        guard digitCount > 0, idx < normalized.endIndex else { return nil }
        let sep = normalized[idx]
        guard sep == "." || sep == ")" else { return nil }
        let step = String(normalized[..<idx])

        let afterSep = normalized.index(after: idx)
        guard afterSep < normalized.endIndex, normalized[afterSep].isWhitespace else { return nil }
        let title = String(normalized[afterSep...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        let compact = makeShortStageLabel(from: title)
        return StageHeading(step: step, title: title, shortLabel: compact)
    }

    private static func makeShortStageLabel(from rawTitle: String) -> String {
        // Strip inline Markdown emphasis/code markers so plain Text pills never show raw `**` or `` ` ``
        var compact = rawTitle
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Drop parenthetical stage hints or colon subtitles first
        for delimiter in ["(", ":"] {
            if let range = compact.range(of: delimiter) {
                let prefix = String(compact[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !prefix.isEmpty {
                    compact = prefix
                }
            }
        }

        // If still > 20 chars, prefer the primary clause before ` vs. `, ` & `, ` / `, `, `, or ` — `
        if compact.count > 20 {
            for clauseSep in [" vs. ", " vs ", " & ", " / ", " — ", ", "] {
                if let range = compact.range(of: clauseSep, options: .caseInsensitive) {
                    let prefix = String(compact[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !prefix.isEmpty {
                        compact = prefix
                        if compact.count <= 20 {
                            break
                        }
                    }
                }
            }
        }

        // If still > 20 chars, accumulate complete words within the 20-char ceiling
        if compact.count > 20 {
            let words = compact.split(whereSeparator: \.isWhitespace).map(String.init)
            var chosen: [String] = []
            for word in words {
                let candidate = (chosen + [word]).joined(separator: " ")
                if candidate.count <= 20 || chosen.isEmpty {
                    chosen.append(word)
                } else {
                    break
                }
                if chosen.count >= 3 {
                    break
                }
            }
            compact = chosen.joined(separator: " ")
        }

        // Strip trailing connector punctuation/words so pills never end with dangling "&" or "vs."
        let trailingConnectors: Set<String> = ["&", "/", "-", "—", ",", "and", "vs", "vs.", "of", "for", "with", "to"]
        var parts = compact.split(whereSeparator: \.isWhitespace).map(String.init)
        while parts.count > 1, let last = parts.last {
            let cleaned = last.trimmingCharacters(in: CharacterSet(charactersIn: ",;:"))
            if trailingConnectors.contains(cleaned.lowercased()) {
                parts.removeLast()
            } else {
                parts[parts.count - 1] = cleaned
                break
            }
        }
        compact = parts.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ",;:-—/& "))

        if compact.count > 20 {
            compact = String(compact.prefix(20)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return compact.isEmpty ? String(rawTitle.prefix(20)) : compact
    }

    /// Analyzes markdown HUD content for word load, code density, staged structure,
    /// top-fold cognitive load, and realistic live-interview human processing time.
    public static func analyze(_ markdown: String) -> ReadingProfile {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }

        let lines = trimmed.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var activeFenceMarker: String?
        var proseWordCount = 0
        var codeLineCount = 0
        var stageCount = 0
        var topFoldWordCount = 0
        var passedTopFold = false
        var maxConsecutiveProseWords = 0
        var currentParagraphWords = 0

        func flushParagraphWords() {
            if currentParagraphWords > maxConsecutiveProseWords {
                maxConsecutiveProseWords = currentParagraphWords
            }
            currentParagraphWords = 0
        }

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if let openMarker = activeFenceMarker {
                if line.hasPrefix(openMarker) {
                    activeFenceMarker = nil
                } else if !line.isEmpty {
                    codeLineCount += 1
                }
                continue
            }
            if line.hasPrefix("```") {
                flushParagraphWords()
                passedTopFold = true
                activeFenceMarker = "```"
                continue
            }
            if line.hasPrefix("~~~") {
                flushParagraphWords()
                passedTopFold = true
                activeFenceMarker = "~~~"
                continue
            }
            if line.isEmpty {
                flushParagraphWords()
                continue
            }

            // Markdown heading (1-6 `#` followed by whitespace, matching MarkdownBlockParser)
            if let headingBody = parseMarkdownHeadingBody(line) {
                flushParagraphWords()
                if let stage = parseStageHeading(headingBody) {
                    stageCount += 1
                    if let stepNum = Int(stage.step), stepNum >= 3 {
                        passedTopFold = true
                    }
                }
                let headingWords = countWords(in: headingBody)
                proseWordCount += headingWords
                if !passedTopFold {
                    topFoldWordCount += headingWords
                }
                continue
            }

            // Bullet or numbered list item resets paragraph run (each bullet is its own visual chunk)
            let isListItem = line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ")
                || parseStageHeading(line) != nil
            let words = countWords(in: line)
            proseWordCount += words
            if !passedTopFold {
                topFoldWordCount += words
            }

            if isListItem {
                flushParagraphWords()
                if words > maxConsecutiveProseWords {
                    maxConsecutiveProseWords = words
                }
            } else {
                currentParagraphWords += words
            }
        }
        flushParagraphWords()

        let proseSeconds = Double(proseWordCount) * (60.0 / liveGlanceWordsPerMinute)
        let codeSeconds = Double(codeLineCount) * secondsPerCodeLine
        let stageSeconds = Double(stageCount) * secondsPerStageTransition
        let totalSeconds = (proseWordCount > 0 || codeLineCount > 0)
            ? (attentionSwitchBufferSeconds + proseSeconds + codeSeconds + stageSeconds)
            : 0.0

        return ReadingProfile(
            proseWordCount: proseWordCount,
            codeLineCount: codeLineCount,
            stageCount: stageCount,
            topFoldWordCount: topFoldWordCount,
            maxConsecutiveProseWords: maxConsecutiveProseWords,
            estimatedGlanceReadSeconds: totalSeconds
        )
    }

    /// Computes a calm Ambient Whisper Ribbon dwell TTL so humans have real time to process
    /// 2-line whispers without rushing, while keeping tiny single-line cues crisp (`12.0s`).
    public static func recommendedWhisperTTL(headline: String, detail: String?) -> Double {
        let totalWords = countWords(in: headline) + countWords(in: detail ?? "")
        guard totalWords > 14 else {
            return 12.0
        }
        let estimated = 5.0 + Double(totalWords) * 0.50
        return min(22.0, max(12.0, estimated.rounded()))
    }

    /// Scales Expanded HUD auto-recede dwell time when a substantive multi-stage answer or code block
    /// is displayed, so the HUD never auto-collapses while the candidate is still processing Stage 1–4.
    /// Preserves `baseAutoRecedeSeconds` unchanged when empty or tiny (< 15 prose words and 0 code lines).
    public static func recommendedExpandedDwellSeconds(
        baseAutoRecedeSeconds: Double,
        answerText: String?
    ) -> Double {
        let safeBase = baseAutoRecedeSeconds.isFinite ? max(8.0, baseAutoRecedeSeconds) : 25.0
        guard let text = answerText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return safeBase
        }
        let profile = analyze(text)
        guard profile.proseWordCount >= 15 || profile.codeLineCount > 0 else {
            return safeBase
        }
        return max(safeBase, min(180.0, profile.estimatedGlanceReadSeconds))
    }

    /// Scales Expanded HUD ghost-dim delay gently when reading a real multi-stage answer so the HUD
    /// stays crisp while the candidate works through clarifying questions and the high-level pitch.
    public static func recommendedGhostDimSeconds(
        baseGhostDimSeconds: Double,
        answerText: String?,
        isExpanded: Bool
    ) -> Double {
        let safeBase = baseGhostDimSeconds.isFinite ? max(3.0, baseGhostDimSeconds) : 10.0
        guard isExpanded,
              let text = answerText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return safeBase
        }
        let profile = analyze(text)
        guard profile.proseWordCount >= 20 || profile.codeLineCount > 0 else {
            return safeBase
        }
        let scaled = min(45.0, profile.estimatedGlanceReadSeconds * 0.45)
        return max(safeBase, scaled)
    }

    private static func parseMarkdownHeadingBody(_ trimmedLine: String) -> String? {
        var idx = trimmedLine.startIndex
        var hashes = 0
        while idx < trimmedLine.endIndex, trimmedLine[idx] == "#" {
            hashes += 1
            idx = trimmedLine.index(after: idx)
        }
        guard (1...6).contains(hashes), idx < trimmedLine.endIndex, trimmedLine[idx] == " " else {
            return nil
        }
        let body = trimmedLine[idx...].trimmingCharacters(in: .whitespaces)
        return body.isEmpty ? nil : body
    }

    private static func countWords(in text: String) -> Int {
        var count = 0
        var inWord = false
        var hasAlnum = false
        for scalar in text.unicodeScalars {
            let isAlnum = CharacterSet.alphanumerics.contains(scalar)
            let isWordChar = isAlnum || scalar == "'" || scalar == "-"
            if isWordChar {
                if !inWord {
                    inWord = true
                    hasAlnum = isAlnum
                } else if isAlnum {
                    hasAlnum = true
                }
            } else {
                if inWord && hasAlnum {
                    count += 1
                }
                inWord = false
                hasAlnum = false
            }
        }
        if inWord && hasAlnum {
            count += 1
        }
        return count
    }
}
