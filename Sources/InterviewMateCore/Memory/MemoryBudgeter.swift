import Foundation

/// Deterministic token-budgeted builder (`~4 chars/token`) using Schwartzian-transform
/// ranking and incremental line length accounting to synthesize:
/// 1. `observerDigest` (`<= 450` tokens / `1,800` chars) for Tier-1 Silent Live Observer.
/// 2. `reasonerBlock` (`<= 2,200` tokens / `8,800` chars) across 3 strict priority layers
///    (Layer 1 Live Local `<= 600t` never starved, Layer 2 Active Prep `<= 700t`,
///    Layer 3 Matched Global Memory `<= 900t`) for Tier-2 Selectable Reasoner.
public struct MemoryBudgeter: MemoryBudgeterProtocol, Sendable {
    public static let maxObserverTokens = 450
    public static let maxObserverChars = maxObserverTokens * 4 // 1,800

    public static let maxReasonerTokens = 2_200
    public static let maxReasonerChars = maxReasonerTokens * 4 // 8,800

    public static let layer1LiveMaxChars = 2_380    // <= 600 tokens (leaves room for separators)
    public static let layer2PrepMaxChars = 2_780    // <= 700 tokens
    public static let layer3GlobalMaxChars = 3_580  // <= 900 tokens

    /// Richer static-prefix budgets used exclusively for `staticReasonerBlock`, which is
    /// prefilled ONCE into Gemini 4 KV cache (`0.05x` cached read cost) instead of being
    /// re-prefilled from scratch on every turn. Preserves full CV, uploaded Research Decks,
    /// project cards, STAR stories, and Prep Brief without aggressive truncation.
    public static let staticLayer2PrepMaxChars = 4_800    // <= 1,200 tokens
    public static let staticLayer3GlobalMaxChars = 14_400 // <= 3,600 tokens
    public static let maxStaticReasonerChars = staticLayer2PrepMaxChars + staticLayer3GlobalMaxChars // <= 4,800 tokens

    private static let stopWords: Set<String> = [
        "the", "and", "for", "with", "that", "this", "from", "have", "what", "how",
        "would", "could", "should", "about", "into", "your", "you", "our", "are",
        "was", "were", "can", "will", "not", "but", "all", "any", "one", "two",
        "when", "where", "why", "which", "who", "use", "using", "used", "make",
        "does", "did", "been", "being", "than", "then", "them", "they", "their",
    ]

    public init() {}

    public static func estimateTokens(for text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        return (text.count + 3) / 4
    }

    public func buildPromptContext(
        global: GlobalMemory,
        session: InterviewSessionMemory?,
        mode: InterviewMode,
        activeQuery: String?
    ) -> MemoryPromptContext {
        buildPromptContext(
            global: global,
            session: session,
            mode: mode,
            activeQuery: activeQuery,
            preset: nil
        )
    }

    public func buildPromptContext(
        global: GlobalMemory,
        session: InterviewSessionMemory?,
        mode: InterviewMode,
        activeQuery: String?,
        preset: InterviewPresetProfile?
    ) -> MemoryPromptContext {
        let allowGlobal = preset?.usesGlobalMemory ?? true
        let allowPrep = preset?.usesPrepBrief ?? true
        let allowLive = preset?.usesLiveLocalMemory ?? true
        let effectiveMode = preset?.interviewMode ?? mode
        let effectiveGlobal = allowGlobal ? global : .empty

        var effectiveSession = session
        if !allowPrep {
            effectiveSession?.prepBrief = nil
            effectiveSession?.prepTopics = []
        }
        if !allowLive {
            effectiveSession?.liveMemory = .empty
        }

        let keywords = extractKeywords(from: activeQuery, session: effectiveSession)
        // Session-level keywords (independent of per-question `activeQuery`) keep the static
        // Global + Prep prefix 100% byte-identical across every turn for KV-cache prefix reuse.
        let sessionKeywords = extractKeywords(from: nil, session: effectiveSession)

        let rankedProjects: [ProjectMemoryCard]
        let rankedDocuments: [ContextDocumentRecord]
        let staticRankedProjects: [ProjectMemoryCard]
        let staticRankedDocuments: [ContextDocumentRecord]
        if allowGlobal {
            let matchedIDs = Set(effectiveSession?.prepBrief?.matchedProjectIDs ?? [])
            rankedProjects = rankProjects(
                effectiveGlobal.projects,
                matchedIDs: matchedIDs,
                keywords: keywords,
                mode: effectiveMode
            )
            rankedDocuments = rankDocuments(
                effectiveGlobal.documents,
                hasCVText: !effectiveGlobal.cvText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                keywords: keywords,
                mode: effectiveMode,
                presetKind: preset?.kind
            )
            if sessionKeywords == keywords {
                staticRankedProjects = rankedProjects
                staticRankedDocuments = rankedDocuments
            } else {
                staticRankedProjects = rankProjects(
                    effectiveGlobal.projects,
                    matchedIDs: matchedIDs,
                    keywords: sessionKeywords,
                    mode: effectiveMode
                )
                staticRankedDocuments = rankDocuments(
                    effectiveGlobal.documents,
                    hasCVText: !effectiveGlobal.cvText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    keywords: sessionKeywords,
                    mode: effectiveMode,
                    presetKind: preset?.kind
                )
            }
        } else {
            rankedProjects = []
            rankedDocuments = []
            staticRankedProjects = []
            staticRankedDocuments = []
        }
        let matchedProjectTitles = Array(rankedProjects.prefix(3).map(\.name))

        let observerDigest = buildObserverDigest(
            global: effectiveGlobal,
            session: effectiveSession,
            rankedProjects: rankedProjects,
            rankedDocuments: rankedDocuments,
            allowGlobal: allowGlobal,
            allowPrep: allowPrep,
            allowLive: allowLive
        )

        let layer1 = allowLive ? buildLayer1LiveMemory(session: effectiveSession) : ""
        let layer2 = allowPrep ? buildLayer2PrepBrief(session: effectiveSession, keywords: keywords) : ""
        let layer3 = allowGlobal
            ? buildLayer3GlobalMemory(
                global: effectiveGlobal,
                session: effectiveSession,
                rankedProjects: rankedProjects,
                rankedDocuments: rankedDocuments,
                keywords: keywords,
                mode: effectiveMode,
                presetKind: preset?.kind
            )
            : ""

        let staticLayer2 = allowPrep
            ? buildLayer2PrepBrief(
                session: effectiveSession,
                keywords: sessionKeywords,
                expandedForKVCache: true
            )
            : ""
        let staticLayer3 = allowGlobal
            ? buildLayer3GlobalMemory(
                global: effectiveGlobal,
                session: effectiveSession,
                rankedProjects: staticRankedProjects,
                rankedDocuments: staticRankedDocuments,
                keywords: sessionKeywords,
                mode: effectiveMode,
                presetKind: preset?.kind,
                expandedForKVCache: true
            )
            : ""

        // KV-cache-optimal static prefix: Global Memory (least volatile) -> Active Prep Brief.
        let staticLayers = [staticLayer3, staticLayer2].filter { !$0.isEmpty }
        let staticReasonerBlock = clamp(
            staticLayers.joined(separator: "\n\n"),
            maxChars: Self.maxStaticReasonerChars
        )
        let liveReasonerBlock = layer1

        // Combined `reasonerBlock` retains Layer 1 -> Layer 2 -> Layer 3 priority for direct consumers.
        let nonEmptyLayers = [layer1, layer2, layer3].filter { !$0.isEmpty }
        let rawReasoner = nonEmptyLayers.joined(separator: "\n\n")
        let reasonerBlock = clamp(rawReasoner, maxChars: Self.maxReasonerChars)

        if observerDigest.isEmpty && reasonerBlock.isEmpty && staticReasonerBlock.isEmpty && liveReasonerBlock.isEmpty {
            return .empty
        }

        return MemoryPromptContext(
            observerDigest: observerDigest,
            reasonerBlock: reasonerBlock,
            staticReasonerBlock: staticReasonerBlock,
            liveReasonerBlock: liveReasonerBlock,
            matchedProjectTitles: matchedProjectTitles,
            estimatedObserverTokens: Self.estimateTokens(for: observerDigest),
            estimatedReasonerTokens: Self.estimateTokens(for: reasonerBlock)
        )
    }

    // MARK: - Observer Digest (<= 450 tokens / 1,800 chars)

    private func buildObserverDigest(
        global: GlobalMemory,
        session: InterviewSessionMemory?,
        rankedProjects: [ProjectMemoryCard],
        rankedDocuments: [ContextDocumentRecord],
        allowGlobal: Bool,
        allowPrep: Bool,
        allowLive: Bool
    ) -> String {
        var lines: [String] = []

        if let session {
            let hasSessionLive = allowLive && (
                !session.liveMemory.candidateCommitments.isEmpty
                    || !session.liveMemory.interviewerConstraints.isEmpty
                    || !session.liveMemory.qaTakeaways.isEmpty
            )
            let hasSessionPrep = allowPrep && (
                !session.prepTopics.isEmpty
                    || !(session.prepBrief?.topicCheatsheets.isEmpty ?? true)
            )
            if allowGlobal || hasSessionLive || hasSessionPrep {
                var headerParts: [String] = ["Round: \(session.displayTitle) (\(session.roundMode.displayName), \(session.status.displayName))"]
                if allowGlobal {
                    let level = global.targetLevel.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !level.isEmpty {
                        headerParts.append("Level: \(level)")
                    }
                }
                lines.append(headerParts.joined(separator: " | "))
            }

            if allowPrep {
                var topics: [String] = []
                for topic in session.prepTopics {
                    appendUnique(topic, to: &topics)
                }
                for sheet in session.prepBrief?.topicCheatsheets ?? [] {
                    appendUnique(sheet.topic, to: &topics)
                }
                if !topics.isEmpty {
                    lines.append(clamp("Prep Topics: " + topics.prefix(8).joined(separator: ", "), maxChars: 240))
                }
            }
        } else if allowGlobal {
            let level = global.targetLevel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !level.isEmpty {
                lines.append("Target Level: \(level)")
            }
        }

        if allowGlobal {
            let projectNames = rankedProjects.prefix(6).map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !projectNames.isEmpty {
                lines.append(clamp("Known Projects: " + projectNames.joined(separator: ", "), maxChars: 240))
            }

            let docTitles = rankedDocuments.prefix(4).map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !docTitles.isEmpty {
                lines.append(clamp("Known Docs: " + docTitles.joined(separator: ", "), maxChars: 240))
            }
        }

        if allowLive, let live = session?.liveMemory {
            let topCommitments = live.candidateCommitments
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .suffix(5)
            if !topCommitments.isEmpty {
                lines.append("Live Commitments:")
                for item in topCommitments {
                    lines.append("- " + clamp(item, maxChars: 110))
                }
            }

            let topConstraints = live.interviewerConstraints
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .suffix(5)
            if !topConstraints.isEmpty {
                lines.append("Interviewer Constraints:")
                for item in topConstraints {
                    lines.append("- " + clamp(item, maxChars: 110))
                }
            }
        }

        guard !lines.isEmpty else { return "" }
        return clampLines(lines, maxChars: Self.maxObserverChars)
    }

    // MARK: - Layer 1: Live Local Memory (<= 600 tokens, Never Starved)

    private func buildLayer1LiveMemory(session: InterviewSessionMemory?) -> String {
        guard let live = session?.liveMemory else { return "" }

        let commitments = live.candidateCommitments
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .suffix(LiveLocalMemory.maxCandidateCommitments)
        let constraints = live.interviewerConstraints
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .suffix(LiveLocalMemory.maxInterviewerConstraints)
        let takeaways = live.qaTakeaways.suffix(5)

        guard !commitments.isEmpty || !constraints.isEmpty || !takeaways.isEmpty else {
            return ""
        }

        var lines: [String] = ["#### Live Local Session Memory (Highest Priority)"]

        if !commitments.isEmpty {
            lines.append("Candidate Commitments (NEVER contradict what the candidate already stated live):")
            for item in commitments {
                lines.append("- " + clamp(item, maxChars: 140))
            }
        }

        if !constraints.isEmpty {
            lines.append("Interviewer Constraints (Respect every requirement & pushback):")
            for item in constraints {
                lines.append("- " + clamp(item, maxChars: 140))
            }
        }

        if !takeaways.isEmpty {
            lines.append("Recent Q&A Takeaways:")
            for item in takeaways {
                let q = clamp(item.question.trimmingCharacters(in: .whitespacesAndNewlines), maxChars: 80)
                let a = clamp(item.keyAnswerPoint.trimmingCharacters(in: .whitespacesAndNewlines), maxChars: 110)
                guard !q.isEmpty || !a.isEmpty else { continue }
                lines.append("- Q: \(q) -> \(a)")
            }
        }

        return clampLines(lines, maxChars: Self.layer1LiveMaxChars)
    }

    // MARK: - Layer 2: Active Prep Brief (<= 700 tokens)

    private func buildLayer2PrepBrief(
        session: InterviewSessionMemory?,
        keywords: Set<String>,
        expandedForKVCache: Bool = false
    ) -> String {
        guard let prep = session?.prepBrief else { return "" }
        let notes = prep.customPrepNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prep.topicCheatsheets.isEmpty || !notes.isEmpty || !prep.likelyQuestions.isEmpty else {
            return ""
        }

        let maxSheets = expandedForKVCache ? 6 : 3
        let maxAngles = expandedForKVCache ? 5 : 3
        let maxPitfalls = expandedForKVCache ? 4 : 2
        let maxNumbers = expandedForKVCache ? 4 : 2
        let perSheetMaxChars = expandedForKVCache ? 900 : 520
        let notesMaxChars = expandedForKVCache ? 2_000 : 700
        let maxLikely = expandedForKVCache ? 6 : 3
        let maxTotalChars = expandedForKVCache ? Self.staticLayer2PrepMaxChars : Self.layer2PrepMaxChars

        var lines: [String] = ["#### Active Prep Brief"]

        if !prep.topicCheatsheets.isEmpty {
            // Schwartzian transform: compute score once per cheatsheet before sorting.
            let scoredSheets = prep.topicCheatsheets.enumerated().map { (offset, sheet) in
                (offset: offset, sheet: sheet, score: scoreCheatsheet(sheet, keywords: keywords))
            }
            let topSheets = scoredSheets
                .sorted { lhs, rhs in
                    if lhs.score != rhs.score { return lhs.score > rhs.score }
                    return lhs.offset < rhs.offset
                }
                .prefix(maxSheets)
                .map(\.sheet)

            for sheet in topSheets {
                var details: [String] = []
                if !sheet.keyAngles.isEmpty {
                    details.append("Angles: " + sheet.keyAngles.prefix(maxAngles).joined(separator: "; "))
                }
                if !sheet.pitfallsToAvoid.isEmpty {
                    details.append("Avoid: " + sheet.pitfallsToAvoid.prefix(maxPitfalls).joined(separator: "; "))
                }
                if !sheet.suggestedMetricsOrNumbers.isEmpty {
                    details.append("Numbers: " + sheet.suggestedMetricsOrNumbers.prefix(maxNumbers).joined(separator: "; "))
                }
                let line = "- **\(sheet.topic)**: " + details.joined(separator: " | ")
                lines.append(clamp(line, maxChars: perSheetMaxChars))
            }
        }

        if !notes.isEmpty {
            lines.append("Custom Prep Notes: " + clamp(notes, maxChars: notesMaxChars))
        }

        let likely = prep.likelyQuestions
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(maxLikely)
        if !likely.isEmpty {
            lines.append("Anticipated Probes: " + likely.joined(separator: " | "))
        }

        return clampLines(lines, maxChars: maxTotalChars)
    }

    // MARK: - Layer 3: Matched Global Memory (<= 900t compact / <= 3,600t KV-cached static prefix)

    private func buildLayer3GlobalMemory(
        global: GlobalMemory,
        session: InterviewSessionMemory?,
        rankedProjects: [ProjectMemoryCard],
        rankedDocuments: [ContextDocumentRecord],
        keywords: Set<String>,
        mode: InterviewMode,
        presetKind: InterviewPresetKind?,
        expandedForKVCache: Bool = false
    ) -> String {
        let maxTotalChars = expandedForKVCache ? Self.staticLayer3GlobalMaxChars : Self.layer3GlobalMaxChars
        let level = global.targetLevel.trimmingCharacters(in: .whitespacesAndNewlines)
        let stack = global.coreTechStack
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let facts = global.permanentFacts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let trimmedCV = global.cvText.trimmingCharacters(in: .whitespacesAndNewlines)

        let hasAnyGlobal = !level.isEmpty
            || !stack.isEmpty
            || !global.projects.isEmpty
            || !global.stories.isEmpty
            || !global.technicalNotes.isEmpty
            || !facts.isEmpty
            || !trimmedCV.isEmpty
            || !rankedDocuments.isEmpty
        guard hasAnyGlobal else { return "" }

        var lines: [String] = []
        var currentLength = 0

        func addLine(_ line: String) {
            currentLength += (lines.isEmpty ? 0 : 1) + line.count
            lines.append(line)
        }

        func appendDocumentLines(limit: Int, perDocMaxChars: Int) {
            for doc in rankedDocuments.prefix(limit) {
                let pageSuffix = doc.pageCount.map { " (\($0)p)" } ?? ""
                let title = doc.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? doc.filename
                    : doc.title.trimmingCharacters(in: .whitespacesAndNewlines)
                var parts: [String] = []
                let trimmedSummary = doc.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedSummary.isEmpty {
                    parts.append(clamp(trimmedSummary, maxChars: expandedForKVCache ? 450 : 220))
                }
                let trimmedBody = doc.extractedText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedBody.isEmpty,
                   trimmedSummary.isEmpty || !trimmedBody.hasPrefix(trimmedSummary) {
                    let excerptBudget = max(120, perDocMaxChars - (trimmedSummary.count + title.count + 48))
                    parts.append("Excerpt: " + clamp(trimmedBody.replacingOccurrences(of: "\n", with: " "), maxChars: excerptBudget))
                }
                guard !parts.isEmpty else { continue }
                addLine(
                    clamp(
                        "- Doc [\(doc.kind.displayName)] **\(title)**\(pageSuffix): " + parts.joined(separator: " | "),
                        maxChars: perDocMaxChars
                    )
                )
            }
        }

        addLine("#### Matched Global Candidate Memory")

        var profileParts: [String] = []
        if !level.isEmpty { profileParts.append("Target Level: \(level)") }
        if !stack.isEmpty { profileParts.append("Core Stack: \(stack.prefix(expandedForKVCache ? 20 : 12).joined(separator: ", "))") }
        if !profileParts.isEmpty {
            addLine(profileParts.joined(separator: " | "))
        }

        // In Research & Project Deep Dive, surface uploaded Research Decks & Project Briefs FIRST so they are never starved.
        if presetKind == .researchDeepDive, !rankedDocuments.isEmpty {
            appendDocumentLines(
                limit: expandedForKVCache ? 4 : 3,
                perDocMaxChars: expandedForKVCache ? 2_800 : 640
            )
        }

        // Projects
        let projectLimit = expandedForKVCache ? 8 : 3
        let projectSummaryMax = expandedForKVCache ? 420 : 220
        let projectLineMax = expandedForKVCache ? 880 : 480
        for project in rankedProjects.prefix(projectLimit) {
            var parts: [String] = []
            let meta = [project.role, project.timeframe]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
            let title = meta.isEmpty ? project.name : "\(project.name) (\(meta))"
            if !project.techStack.isEmpty {
                parts.append("Stack: \(project.techStack.prefix(expandedForKVCache ? 10 : 6).joined(separator: ", "))")
            }
            if !project.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                parts.append(clamp(project.summary.trimmingCharacters(in: .whitespacesAndNewlines), maxChars: projectSummaryMax))
            }
            if !project.metrics.isEmpty {
                parts.append("Metrics: \(project.metrics.prefix(expandedForKVCache ? 6 : 3).joined(separator: "; "))")
            }
            if !project.architectureDecisions.isEmpty {
                parts.append("Arch: \(project.architectureDecisions.prefix(expandedForKVCache ? 4 : 2).joined(separator: "; "))")
            }
            addLine(clamp("- Project **\(title)**: " + parts.joined(separator: " | "), maxChars: projectLineMax))
        }

        // Uploaded Context Documents for System Design & General/Behavioral presets (when not already placed first).
        if presetKind != .researchDeepDive, !rankedDocuments.isEmpty {
            let docBudget: Int
            if expandedForKVCache {
                docBudget = (presetKind == .systemDesign || mode == .systemDesign) ? 2_600 : 2_000
            } else {
                docBudget = (presetKind == .systemDesign || mode == .systemDesign) ? 480 : 380
            }
            appendDocumentLines(limit: expandedForKVCache ? 4 : 2, perDocMaxChars: docBudget)
        }

        // STAR Stories (prioritized in behavioral/general; still surface top matched story elsewhere)
        let matchedStoryIDs = Set(session?.prepBrief?.matchedStoryIDs ?? [])
        let rankedStories = rankStories(
            global.stories,
            matchedIDs: matchedStoryIDs,
            keywords: keywords,
            mode: mode
        )
        let storyLimit: Int
        if expandedForKVCache {
            storyLimit = (mode == .behavioral) ? 6 : (mode == .coding ? 2 : 4)
        } else {
            storyLimit = (mode == .behavioral) ? 3 : (mode == .coding ? 1 : 2)
        }
        for story in rankedStories.prefix(storyLimit) {
            var parts: [String] = []
            if !story.themes.isEmpty {
                parts.append("[\(story.themes.prefix(4).joined(separator: ", "))]")
            }
            if !story.situation.isEmpty { parts.append("S: \(clamp(story.situation, maxChars: expandedForKVCache ? 180 : 90))") }
            if !story.action.isEmpty { parts.append("A: \(clamp(story.action, maxChars: expandedForKVCache ? 280 : 140))") }
            if !story.result.isEmpty { parts.append("R: \(clamp(story.result, maxChars: expandedForKVCache ? 200 : 100))") }
            if !story.metrics.isEmpty { parts.append("Metrics: \(story.metrics.prefix(expandedForKVCache ? 4 : 2).joined(separator: "; "))") }
            addLine(clamp("- Story **\(story.title)**: " + parts.joined(separator: " | "), maxChars: expandedForKVCache ? 800 : 440))
        }

        // Technical Notes
        let rankedNotes = rankTechnicalNotes(global.technicalNotes, keywords: keywords, mode: mode)
        for note in rankedNotes.prefix(expandedForKVCache ? 6 : 2) {
            var parts: [String] = []
            if !note.keyPoints.isEmpty {
                parts.append("Points: \(note.keyPoints.prefix(expandedForKVCache ? 5 : 3).joined(separator: "; "))")
            }
            if !note.tradeoffs.isEmpty {
                parts.append("Trade-offs: \(note.tradeoffs.prefix(expandedForKVCache ? 4 : 2).joined(separator: "; "))")
            }
            addLine(clamp("- Tech Note **\(note.topic)** (\(note.category)): " + parts.joined(separator: " | "), maxChars: expandedForKVCache ? 600 : 340))
        }

        // Permanent facts
        if !facts.isEmpty {
            addLine(clamp("Permanent Facts: " + facts.prefix(expandedForKVCache ? 14 : 8).joined(separator: " • "), maxChars: expandedForKVCache ? 900 : 480))
        }

        // CV Excerpt: in KV-cached static prefix mode, preserve full CV (up to 4,800 chars) whenever budget allows.
        let remaining = maxTotalChars - currentLength - 18
        if !trimmedCV.isEmpty && remaining >= 240 {
            let cvBudget = min(expandedForKVCache ? 4_800 : 1_400, remaining)
            addLine("CV Excerpt: " + clamp(trimmedCV, maxChars: cvBudget))
        }

        return clampLines(lines, maxChars: maxTotalChars)
    }

    // MARK: - Relevance Ranking Helpers (Schwartzian Transform)

    private func extractKeywords(from activeQuery: String?, session: InterviewSessionMemory?) -> Set<String> {
        var combined: [String] = []
        if let activeQuery, !activeQuery.isEmpty {
            combined.append(activeQuery)
        }
        if let session {
            combined.append(contentsOf: session.prepTopics)
            if !session.roleTitle.isEmpty { combined.append(session.roleTitle) }
            if !session.companyName.isEmpty { combined.append(session.companyName) }
        }
        let text = combined.joined(separator: " ").lowercased()
        let rawTokens = text.components(separatedBy: CharacterSet.alphanumerics.inverted)
        var result = Set<String>()
        for token in rawTokens where token.count >= 3 && !Self.stopWords.contains(token) {
            result.insert(token)
        }
        return result
    }

    private func keywordOverlapCount(in text: String, keywords: Set<String>) -> Int {
        guard !keywords.isEmpty, !text.isEmpty else { return 0 }
        let tokens = Set(text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted))
        var count = 0
        for kw in keywords where tokens.contains(kw) {
            count += 1
        }
        return count
    }

    private func rankProjects(
        _ projects: [ProjectMemoryCard],
        matchedIDs: Set<UUID>,
        keywords: Set<String>,
        mode: InterviewMode
    ) -> [ProjectMemoryCard] {
        let scored = projects.enumerated().map { (offset, card) in
            (offset: offset, card: card, score: scoreProject(card, matchedIDs: matchedIDs, keywords: keywords, mode: mode))
        }
        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.offset < rhs.offset
            }
            .map(\.card)
    }

    private func scoreProject(
        _ project: ProjectMemoryCard,
        matchedIDs: Set<UUID>,
        keywords: Set<String>,
        mode: InterviewMode
    ) -> Int {
        var score = 0
        if matchedIDs.contains(project.id) { score += 50 }
        if mode == .systemDesign || mode == .coding { score += 8 }
        let titleFields = ([project.name, project.role] + project.tags + project.techStack).joined(separator: " ")
        let bodyFields = ([project.summary] + project.metrics + project.architectureDecisions).joined(separator: " ")
        score += keywordOverlapCount(in: titleFields, keywords: keywords) * 15
        score += keywordOverlapCount(in: bodyFields, keywords: keywords) * 6
        return score
    }

    private func rankStories(
        _ stories: [StoryMemoryCard],
        matchedIDs: Set<UUID>,
        keywords: Set<String>,
        mode: InterviewMode
    ) -> [StoryMemoryCard] {
        let scored = stories.enumerated().map { (offset, card) in
            (offset: offset, card: card, score: scoreStory(card, matchedIDs: matchedIDs, keywords: keywords, mode: mode))
        }
        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.offset < rhs.offset
            }
            .map(\.card)
    }

    private func scoreStory(
        _ story: StoryMemoryCard,
        matchedIDs: Set<UUID>,
        keywords: Set<String>,
        mode: InterviewMode
    ) -> Int {
        var score = 0
        if matchedIDs.contains(story.id) { score += 50 }
        if mode == .behavioral { score += 20 } else if mode == .general { score += 5 }
        let headerFields = ([story.title] + story.themes).joined(separator: " ")
        let bodyFields = ([story.situation, story.task, story.action, story.result, story.takeaway] + story.metrics).joined(separator: " ")
        score += keywordOverlapCount(in: headerFields, keywords: keywords) * 14
        score += keywordOverlapCount(in: bodyFields, keywords: keywords) * 5
        return score
    }

    private func rankTechnicalNotes(
        _ notes: [TechnicalNoteCard],
        keywords: Set<String>,
        mode: InterviewMode
    ) -> [TechnicalNoteCard] {
        let scored = notes.enumerated().map { (offset, card) in
            (offset: offset, card: card, score: scoreTechnicalNote(card, keywords: keywords, mode: mode))
        }
        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.offset < rhs.offset
            }
            .map(\.card)
    }

    private func scoreTechnicalNote(
        _ note: TechnicalNoteCard,
        keywords: Set<String>,
        mode: InterviewMode
    ) -> Int {
        var score = 0
        if mode == .systemDesign || mode == .coding { score += 6 }
        let header = ([note.topic, note.category] + note.tags).joined(separator: " ")
        let body = (note.keyPoints + note.tradeoffs).joined(separator: " ")
        score += keywordOverlapCount(in: header, keywords: keywords) * 14
        score += keywordOverlapCount(in: body, keywords: keywords) * 5
        return score
    }

    private func rankDocuments(
        _ documents: [ContextDocumentRecord],
        hasCVText: Bool,
        keywords: Set<String>,
        mode: InterviewMode,
        presetKind: InterviewPresetKind?
    ) -> [ContextDocumentRecord] {
        let eligible = documents.filter { doc in
            if hasCVText && doc.kind == .cvResume {
                return false
            }
            return !doc.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !doc.extractedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let scored = eligible.enumerated().map { (offset, doc) in
            (
                offset: offset,
                doc: doc,
                score: scoreDocument(doc, keywords: keywords, mode: mode, presetKind: presetKind)
            )
        }
        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.offset < rhs.offset
            }
            .map(\.doc)
    }

    private func scoreDocument(
        _ doc: ContextDocumentRecord,
        keywords: Set<String>,
        mode: InterviewMode,
        presetKind: InterviewPresetKind?
    ) -> Int {
        var score = 0
        if presetKind == .researchDeepDive {
            switch doc.kind {
            case .researchDeck: score += 60
            case .projectBrief: score += 45
            case .architectureDoc: score += 35
            case .notes: score += 15
            case .cvResume: score += 5
            }
        } else if presetKind == .systemDesign || mode == .systemDesign {
            switch doc.kind {
            case .architectureDoc: score += 50
            case .projectBrief: score += 35
            case .researchDeck: score += 25
            case .notes: score += 15
            case .cvResume: score += 5
            }
        } else {
            switch doc.kind {
            case .projectBrief, .researchDeck, .architectureDoc: score += 20
            case .notes: score += 12
            case .cvResume: score += 5
            }
        }

        let headerFields = [doc.title, doc.filename, doc.kind.displayName].joined(separator: " ")
        let bodyFields = doc.summary + " " + String(doc.extractedText.prefix(2_500))
        score += keywordOverlapCount(in: headerFields, keywords: keywords) * 16
        score += keywordOverlapCount(in: bodyFields, keywords: keywords) * 6
        return score
    }

    private func scoreCheatsheet(_ sheet: TopicCheatsheet, keywords: Set<String>) -> Int {
        let header = sheet.topic
        let body = (sheet.keyAngles + sheet.pitfallsToAvoid + sheet.suggestedMetricsOrNumbers).joined(separator: " ")
        return keywordOverlapCount(in: header, keywords: keywords) * 15
            + keywordOverlapCount(in: body, keywords: keywords) * 5
    }

    // MARK: - String Budgeting Helpers

    private func appendUnique(_ raw: String, to list: inout [String]) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !list.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            list.append(trimmed)
        }
    }

    private func clamp(_ text: String, maxChars: Int) -> String {
        guard maxChars > 0 else { return "" }
        guard text.count > maxChars else { return text }
        guard maxChars > 3 else { return String(text.prefix(maxChars)) }
        return String(text.prefix(maxChars - 3)) + "..."
    }

    private func clampLines(_ lines: [String], maxChars: Int) -> String {
        var kept: [String] = []
        var total = 0
        for line in lines {
            let separatorCost = kept.isEmpty ? 0 : 1
            if total + separatorCost + line.count <= maxChars {
                kept.append(line)
                total += separatorCost + line.count
            } else {
                let remaining = maxChars - total - separatorCost
                if remaining >= 24 {
                    kept.append(clamp(line, maxChars: remaining))
                }
                break
            }
        }
        return kept.joined(separator: "\n")
    }
}
