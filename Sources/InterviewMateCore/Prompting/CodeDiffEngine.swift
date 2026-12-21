import Foundation

/// Zero-dependency Markdown code block extractor and line-level diff engine
/// powered by Swift stdlib `CollectionDifference<Substring>` with `O(N)` common prefix/suffix
/// stripping and a linear fallback guard (`> 1,500` trimmed lines) preventing Myers `O(D^2)` blowups.
public enum CodeDiffEngine: Sendable {
    public static let maxMyersTrimmedLineSum = 1_500

    private struct BestBlock {
        let code: String
        let characterCount: Int
        let nonEmptyLineCount: Int
        let hasLanguageTag: Bool
    }

    /// Extracts the primary solution code block from Markdown text.
    /// Tracks only the current best block with cached length (zero intermediate block array),
    /// supports backtick/tilde fences, nested longer fences, and unclosed streaming fences.
    public static func extractPrimaryCodeBlock(from markdown: String) -> String? {
        let normalized = normalizeLineEndings(markdown)
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)

        var best: BestBlock?
        var activeFenceChar: Character?
        var activeFenceLength = 0
        var activeHasLanguage = false
        var currentLines: [Substring] = []

        func finalizeCurrentBlock() {
            defer {
                currentLines.removeAll(keepingCapacity: true)
                activeFenceChar = nil
                activeFenceLength = 0
                activeHasLanguage = false
            }

            var nonEmptyCount = 0
            for line in currentLines {
                if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                    nonEmptyCount += 1
                }
            }
            guard nonEmptyCount > 0 else { return }

            let joined = currentLines.joined(separator: "\n")
            let candidate = BestBlock(
                code: joined,
                characterCount: joined.count,
                nonEmptyLineCount: nonEmptyCount,
                hasLanguageTag: activeHasLanguage
            )
            if let existing = best {
                if isBetterPrimaryBlock(candidate, than: existing) {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }

        for line in lines {
            if let fenceChar = activeFenceChar {
                if isClosingFence(line: line, char: fenceChar, minLength: activeFenceLength) {
                    finalizeCurrentBlock()
                } else {
                    currentLines.append(line)
                }
            } else if let opening = parseOpeningFence(line: line) {
                activeFenceChar = opening.char
                activeFenceLength = opening.length
                activeHasLanguage = opening.hasLanguageTag
                currentLines.removeAll(keepingCapacity: true)
            }
        }

        // Gracefully handle an unclosed fence (e.g., while response is still streaming).
        if activeFenceChar != nil {
            finalizeCurrentBlock()
        }

        return best?.code
    }

    /// Computes a deterministic line-level diff between `oldCode` and `newCode`.
    /// Diffs `[Substring]` slices directly after `O(N)` common prefix & suffix stripping,
    /// falling back to linear removed-then-added output when trimmed `old + new > 1,500` lines.
    public static func computeCodeDiff(oldCode: String, newCode: String) -> [CodeDiffLine] {
        let normalizedOld = normalizeLineEndings(oldCode)
        let normalizedNew = normalizeLineEndings(newCode)

        if normalizedOld.isEmpty && normalizedNew.isEmpty {
            return []
        }

        let oldLines: [Substring] = normalizedOld.isEmpty
            ? []
            : normalizedOld.split(separator: "\n", omittingEmptySubsequences: false)
        let newLines: [Substring] = normalizedNew.isEmpty
            ? []
            : normalizedNew.split(separator: "\n", omittingEmptySubsequences: false)

        // 1. O(N) common prefix stripping.
        var prefixLen = 0
        let minLen = min(oldLines.count, newLines.count)
        while prefixLen < minLen && oldLines[prefixLen] == newLines[prefixLen] {
            prefixLen += 1
        }

        // 2. O(N) common suffix stripping (strictly after prefixLen).
        var suffixLen = 0
        let remainingMin = min(oldLines.count - prefixLen, newLines.count - prefixLen)
        while suffixLen < remainingMin
            && oldLines[oldLines.count - 1 - suffixLen] == newLines[newLines.count - 1 - suffixLen] {
            suffixLen += 1
        }

        let oldMidRange = prefixLen..<(oldLines.count - suffixLen)
        let newMidRange = prefixLen..<(newLines.count - suffixLen)

        var result: [CodeDiffLine] = []
        result.reserveCapacity(max(oldLines.count, newLines.count) + (newMidRange.count / 2))
        var nextID = 0

        // Emit common prefix.
        if prefixLen > 0 {
            for i in 0..<prefixLen {
                result.append(
                    CodeDiffLine(
                        id: nextID,
                        kind: .unchanged,
                        text: String(oldLines[i]),
                        oldLineNumber: i + 1,
                        newLineNumber: i + 1
                    )
                )
                nextID += 1
            }
        }

        // Emit trimmed middle section.
        if !oldMidRange.isEmpty || !newMidRange.isEmpty {
            let oldMid = Array(oldLines[oldMidRange])
            let newMid = Array(newLines[newMidRange])

            if oldMid.count + newMid.count > maxMyersTrimmedLineSum {
                // O(D^2) Myers guard: linear removed-then-added emission for huge diffs.
                for (offset, line) in oldMid.enumerated() {
                    result.append(
                        CodeDiffLine(
                            id: nextID,
                            kind: .removed,
                            text: String(line),
                            oldLineNumber: prefixLen + offset + 1,
                            newLineNumber: nil
                        )
                    )
                    nextID += 1
                }
                for (offset, line) in newMid.enumerated() {
                    result.append(
                        CodeDiffLine(
                            id: nextID,
                            kind: .added,
                            text: String(line),
                            oldLineNumber: nil,
                            newLineNumber: prefixLen + offset + 1
                        )
                    )
                    nextID += 1
                }
            } else {
                let diff = newMid.difference(from: oldMid)
                var removedOffsets = Set<Int>()
                var insertedOffsets = Set<Int>()
                for change in diff {
                    switch change {
                    case .remove(let offset, _, _):
                        removedOffsets.insert(offset)
                    case .insert(let offset, _, _):
                        insertedOffsets.insert(offset)
                    }
                }

                var oldIdx = 0
                var newIdx = 0
                while oldIdx < oldMid.count || newIdx < newMid.count {
                    if oldIdx < oldMid.count && removedOffsets.contains(oldIdx) {
                        result.append(
                            CodeDiffLine(
                                id: nextID,
                                kind: .removed,
                                text: String(oldMid[oldIdx]),
                                oldLineNumber: prefixLen + oldIdx + 1,
                                newLineNumber: nil
                            )
                        )
                        nextID += 1
                        oldIdx += 1
                    } else if newIdx < newMid.count && insertedOffsets.contains(newIdx) {
                        result.append(
                            CodeDiffLine(
                                id: nextID,
                                kind: .added,
                                text: String(newMid[newIdx]),
                                oldLineNumber: nil,
                                newLineNumber: prefixLen + newIdx + 1
                            )
                        )
                        nextID += 1
                        newIdx += 1
                    } else if oldIdx < oldMid.count && newIdx < newMid.count {
                        result.append(
                            CodeDiffLine(
                                id: nextID,
                                kind: .unchanged,
                                text: String(newMid[newIdx]),
                                oldLineNumber: prefixLen + oldIdx + 1,
                                newLineNumber: prefixLen + newIdx + 1
                            )
                        )
                        nextID += 1
                        oldIdx += 1
                        newIdx += 1
                    } else {
                        break
                    }
                }
            }
        }

        // Emit common suffix.
        if suffixLen > 0 {
            let oldSuffixStart = oldLines.count - suffixLen
            let newSuffixStart = newLines.count - suffixLen
            for i in 0..<suffixLen {
                result.append(
                    CodeDiffLine(
                        id: nextID,
                        kind: .unchanged,
                        text: String(oldLines[oldSuffixStart + i]),
                        oldLineNumber: oldSuffixStart + i + 1,
                        newLineNumber: newSuffixStart + i + 1
                    )
                )
                nextID += 1
            }
        }

        return result
    }

    // MARK: - Private Helpers

    private static func normalizeLineEndings(_ text: String) -> String {
        guard text.utf8.contains(0x0D) else { return text }
        return text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func parseOpeningFence(
        line: Substring
    ) -> (char: Character, length: Int, hasLanguageTag: Bool)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first, first == "`" || first == "~" else {
            return nil
        }
        var count = 0
        var index = trimmed.startIndex
        while index < trimmed.endIndex, trimmed[index] == first {
            count += 1
            index = trimmed.index(after: index)
        }
        guard count >= 3 else { return nil }

        let infoString = trimmed[index...].trimmingCharacters(in: .whitespaces)
        if first == "`", infoString.contains("`") {
            return nil
        }
        return (first, count, !infoString.isEmpty)
    }

    private static func isClosingFence(line: Substring, char: Character, minLength: Int) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= minLength else { return false }
        for c in trimmed {
            if c != char {
                return false
            }
        }
        return true
    }

    private static func isBetterPrimaryBlock(_ candidate: BestBlock, than current: BestBlock) -> Bool {
        if candidate.characterCount != current.characterCount {
            return candidate.characterCount > current.characterCount
        }
        if candidate.nonEmptyLineCount != current.nonEmptyLineCount {
            return candidate.nonEmptyLineCount > current.nonEmptyLineCount
        }
        if candidate.hasLanguageTag != current.hasLanguageTag {
            return candidate.hasLanguageTag
        }
        return true
    }
}
