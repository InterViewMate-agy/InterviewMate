import Foundation

/// Default factory wiring for `InterviewMateCore`.
/// Wires concrete `GeminiAPIClient`, `GeminiLiveWebSocketClient`, `KeychainSecretStore`,
/// `SettingsStore`, `PromptBuilder`, `FileMemoryStore`, `MemoryBudgeter`, and `MemoryOrchestrator`.
public enum CoreServiceFactory: Sendable {
    public static func makeDefault() -> CoreServiceBundle {
        let geminiClient = GeminiAPIClient()
        return CoreServiceBundle(
            geminiClient: geminiClient,
            liveClient: GeminiLiveWebSocketClient(),
            secretStore: KeychainSecretStore(),
            settingsStore: SettingsStore(),
            promptBuilder: PromptBuilder(),
            memoryStore: FileMemoryStore(),
            memoryBudgeter: MemoryBudgeter(),
            memoryOrchestrator: MemoryOrchestrator(geminiClient: geminiClient)
        )
    }
}

public final class BootstrapMemoryStore: MemoryStoreProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var globalMemory = GlobalMemory.empty
    private var sessions: [UUID: InterviewSessionMemory] = [:]
    private var currentActiveSessionID: UUID?

    public init() {}

    public func loadGlobalMemory() throws -> GlobalMemory {
        lock.lock()
        defer { lock.unlock() }
        return globalMemory
    }

    public func saveGlobalMemory(_ memory: GlobalMemory) throws {
        lock.lock()
        defer { lock.unlock() }
        globalMemory = memory
    }

    public func listSessions() throws -> [InterviewSessionSummary] {
        lock.lock()
        defer { lock.unlock() }
        return sessions.values
            .sorted { $0.updatedAt > $1.updatedAt }
            .map(\.summary)
    }

    public func loadSession(id: UUID) throws -> InterviewSessionMemory? {
        lock.lock()
        defer { lock.unlock() }
        return sessions[id]
    }

    public func saveSession(_ session: InterviewSessionMemory) throws {
        lock.lock()
        defer { lock.unlock() }
        sessions[session.id] = session
    }

    public func deleteSession(id: UUID) throws {
        lock.lock()
        defer { lock.unlock() }
        sessions.removeValue(forKey: id)
        if currentActiveSessionID == id {
            currentActiveSessionID = nil
        }
    }

    public func activeSessionID() throws -> UUID? {
        lock.lock()
        defer { lock.unlock() }
        return currentActiveSessionID
    }

    public func setActiveSessionID(_ id: UUID?) throws {
        lock.lock()
        defer { lock.unlock() }
        currentActiveSessionID = id
    }

    @discardableResult
    public func migrateFromInterviewContextIfNeeded(_ context: InterviewContext) throws -> InterviewSessionMemory? {
        lock.lock()
        defer { lock.unlock() }
        if globalMemory.cvText.isEmpty && !context.resumeSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            globalMemory.cvText = context.resumeSummary
            globalMemory.updatedAt = Date()
        }
        guard sessions.isEmpty else { return nil }
        let hasSessionInfo = !context.companyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !context.roleTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !context.jobDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasSessionInfo else { return nil }
        let migrated = InterviewSessionMemory(
            companyName: context.companyName,
            roleTitle: context.roleTitle,
            roundMode: context.interviewMode,
            jobDescription: context.jobDescription,
            status: .prep
        )
        sessions[migrated.id] = migrated
        currentActiveSessionID = migrated.id
        return migrated
    }
}

public struct BootstrapMemoryBudgeter: MemoryBudgeterProtocol {
    public init() {}

    public func buildPromptContext(
        global: GlobalMemory,
        session: InterviewSessionMemory?,
        mode: InterviewMode,
        activeQuery: String?
    ) -> MemoryPromptContext {
        var observerLines: [String] = []
        var reasonerLines: [String] = []
        if let session {
            observerLines.append("Session: \(session.displayTitle) (\(session.roundMode.displayName))")
            if !session.liveMemory.candidateCommitments.isEmpty {
                reasonerLines.append("Candidate commitments: " + session.liveMemory.candidateCommitments.joined(separator: "; "))
            }
            if !session.liveMemory.interviewerConstraints.isEmpty {
                reasonerLines.append("Interviewer constraints: " + session.liveMemory.interviewerConstraints.joined(separator: "; "))
            }
        }
        let projectTitles = global.projects.prefix(3).map(\.name)
        let observer = observerLines.joined(separator: "\n")
        let reasoner = reasonerLines.joined(separator: "\n")
        return MemoryPromptContext(
            observerDigest: observer,
            reasonerBlock: reasoner,
            matchedProjectTitles: projectTitles,
            estimatedObserverTokens: max(0, observer.count / 4),
            estimatedReasonerTokens: max(0, reasoner.count / 4)
        )
    }
}

public struct BootstrapMemoryOrchestrator: MemoryOrchestratorProtocol {
    public init() {}

    public func generatePrepBrief(
        global: GlobalMemory,
        session: InterviewSessionMemory,
        model: GeminiModel,
        apiKey: String
    ) async throws -> PrepBrief {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GeminiClientError.missingAPIKey
        }
        return PrepBrief(
            topicCheatsheets: session.prepTopics.map { TopicCheatsheet(topic: $0) },
            matchedProjectIDs: Array(global.projects.prefix(2).map(\.id)),
            matchedStoryIDs: Array(global.stories.prefix(2).map(\.id)),
            customPrepNotes: session.prepBrief?.customPrepNotes ?? "",
            modelID: model.id
        )
    }

    public func extractProfileCandidatesFromCV(
        cvText: String,
        existingGlobal: GlobalMemory,
        model: GeminiModel,
        apiKey: String
    ) async throws -> [MemoryPromotionCandidate] {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GeminiClientError.missingAPIKey
        }
        return []
    }

    public func extractLiveMemoryDelta(
        session: InterviewSessionMemory,
        recentTranscript: [TranscriptSegment],
        latestAnswer: SuggestedAnswer?,
        apiKey: String
    ) async throws -> LocalMemoryDelta {
        LocalMemoryDelta()
    }

    public func generatePromotionCandidates(
        global: GlobalMemory,
        session: InterviewSessionMemory,
        model: GeminiModel,
        apiKey: String
    ) async throws -> [MemoryPromotionCandidate] {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GeminiClientError.missingAPIKey
        }
        return []
    }

    public func commitApprovedPromotions(
        candidates: [MemoryPromotionCandidate],
        into global: GlobalMemory
    ) -> GlobalMemory {
        var updated = global
        for candidate in candidates where candidate.status == .approved && candidate.category != .studyGap {
            switch candidate.category {
            case .project:
                updated.projects.append(
                    ProjectMemoryCard(
                        name: candidate.title,
                        summary: candidate.proposedContent,
                        metrics: candidate.proposedMetrics,
                        tags: candidate.proposedTags
                    )
                )
            case .story:
                updated.stories.append(
                    StoryMemoryCard(
                        title: candidate.title,
                        themes: candidate.proposedTags,
                        action: candidate.proposedContent,
                        metrics: candidate.proposedMetrics
                    )
                )
            case .technicalNote:
                updated.technicalNotes.append(
                    TechnicalNoteCard(
                        topic: candidate.title,
                        keyPoints: [candidate.proposedContent],
                        tags: candidate.proposedTags
                    )
                )
            case .permanentFact:
                let fact = candidate.proposedContent.trimmingCharacters(in: .whitespacesAndNewlines)
                if !fact.isEmpty, !updated.permanentFacts.contains(where: { $0.caseInsensitiveCompare(fact) == .orderedSame }) {
                    updated.permanentFacts.append(fact)
                }
            case .studyGap:
                break
            }
        }
        updated.updatedAt = Date()
        return updated
    }

    public func applyLiveDelta(
        _ delta: LocalMemoryDelta,
        to memory: LiveLocalMemory
    ) -> LiveLocalMemory {
        var next = memory
        next.candidateCommitments = Self.appendBounded(
            next.candidateCommitments,
            adding: delta.newCandidateCommitments,
            limit: LiveLocalMemory.maxCandidateCommitments
        )
        next.interviewerConstraints = Self.appendBounded(
            next.interviewerConstraints,
            adding: delta.newInterviewerConstraints,
            limit: LiveLocalMemory.maxInterviewerConstraints
        )
        next.unsavedFactsMentioned = Self.appendBounded(
            next.unsavedFactsMentioned,
            adding: delta.newUnsavedFactsMentioned,
            limit: LiveLocalMemory.maxUnsavedFactsMentioned
        )
        if !delta.newQATakeaways.isEmpty {
            next.qaTakeaways.append(contentsOf: delta.newQATakeaways)
            if next.qaTakeaways.count > LiveLocalMemory.maxQATakeaways {
                next.qaTakeaways = Array(next.qaTakeaways.suffix(LiveLocalMemory.maxQATakeaways))
            }
        }
        if !delta.isEmpty {
            next.updatedAt = Date()
        }
        return next
    }

    private static func appendBounded(_ existing: [String], adding incoming: [String], limit: Int) -> [String] {
        var result = existing
        for raw in incoming {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if !result.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                result.append(trimmed)
            }
        }
        if result.count > limit {
            result = Array(result.suffix(limit))
        }
        return result
    }
}
