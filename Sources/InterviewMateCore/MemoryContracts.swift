import Foundation

// MARK: - Global Memory Models (Permanent Candidate Knowledge Base)

public struct ProjectMemoryCard: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public var name: String
    public var role: String
    public var timeframe: String
    public var techStack: [String]
    public var summary: String
    public var metrics: [String]
    public var architectureDecisions: [String]
    public var tags: [String]
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        role: String = "",
        timeframe: String = "",
        techStack: [String] = [],
        summary: String = "",
        metrics: [String] = [],
        architectureDecisions: [String] = [],
        tags: [String] = [],
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.role = role
        self.timeframe = timeframe
        self.techStack = techStack
        self.summary = summary
        self.metrics = metrics
        self.architectureDecisions = architectureDecisions
        self.tags = tags
        self.updatedAt = updatedAt
    }
}

public struct StoryMemoryCard: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public var title: String
    public var themes: [String]
    public var situation: String
    public var task: String
    public var action: String
    public var result: String
    public var metrics: [String]
    public var takeaway: String
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        themes: [String] = [],
        situation: String = "",
        task: String = "",
        action: String = "",
        result: String = "",
        metrics: [String] = [],
        takeaway: String = "",
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.themes = themes
        self.situation = situation
        self.task = task
        self.action = action
        self.result = result
        self.metrics = metrics
        self.takeaway = takeaway
        self.updatedAt = updatedAt
    }
}

public struct TechnicalNoteCard: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public var topic: String
    public var category: String
    public var keyPoints: [String]
    public var tradeoffs: [String]
    public var codeOrFormulaSnippet: String?
    public var tags: [String]
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        topic: String,
        category: String = "General",
        keyPoints: [String] = [],
        tradeoffs: [String] = [],
        codeOrFormulaSnippet: String? = nil,
        tags: [String] = [],
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.topic = topic
        self.category = category
        self.keyPoints = keyPoints
        self.tradeoffs = tradeoffs
        self.codeOrFormulaSnippet = codeOrFormulaSnippet
        self.tags = tags
        self.updatedAt = updatedAt
    }
}

public enum ContextDocumentKind: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case cvResume
    case researchDeck
    case projectBrief
    case architectureDoc
    case notes

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cvResume: return "CV / Resume"
        case .researchDeck: return "Research Deck"
        case .projectBrief: return "Project Brief"
        case .architectureDoc: return "Architecture Doc"
        case .notes: return "Notes"
        }
    }

    public var iconName: String {
        switch self {
        case .cvResume: return "doc.text.fill"
        case .researchDeck: return "rectangle.on.rectangle.angled"
        case .projectBrief: return "folder.fill"
        case .architectureDoc: return "cpu"
        case .notes: return "note.text"
        }
    }
}

public struct ContextDocumentRecord: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public var kind: ContextDocumentKind
    public var title: String
    public var filename: String
    public var contentHash: String
    public var extractedText: String
    public var summary: String
    public var pageCount: Int?
    public var linkedProjectID: UUID?
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        kind: ContextDocumentKind,
        title: String,
        filename: String,
        contentHash: String,
        extractedText: String,
        summary: String = "",
        pageCount: Int? = nil,
        linkedProjectID: UUID? = nil,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.filename = filename
        self.contentHash = contentHash
        self.extractedText = extractedText
        self.summary = summary
        self.pageCount = pageCount
        self.linkedProjectID = linkedProjectID
        self.updatedAt = updatedAt
    }
}

public struct GlobalMemory: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var cvText: String
    public var cvSourceFilename: String?
    public var coreTechStack: [String]
    public var targetLevel: String
    public var projects: [ProjectMemoryCard]
    public var stories: [StoryMemoryCard]
    public var technicalNotes: [TechnicalNoteCard]
    public var permanentFacts: [String]
    public var documents: [ContextDocumentRecord]
    public var updatedAt: Date

    public init(
        schemaVersion: Int = GlobalMemory.currentSchemaVersion,
        cvText: String = "",
        cvSourceFilename: String? = nil,
        coreTechStack: [String] = [],
        targetLevel: String = "",
        projects: [ProjectMemoryCard] = [],
        stories: [StoryMemoryCard] = [],
        technicalNotes: [TechnicalNoteCard] = [],
        permanentFacts: [String] = [],
        documents: [ContextDocumentRecord] = [],
        updatedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.cvText = cvText
        self.cvSourceFilename = cvSourceFilename
        self.coreTechStack = coreTechStack
        self.targetLevel = targetLevel
        self.projects = projects
        self.stories = stories
        self.technicalNotes = technicalNotes
        self.permanentFacts = permanentFacts
        self.documents = documents
        self.updatedAt = updatedAt
    }

    public static let empty = GlobalMemory()

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case cvText
        case cvSourceFilename
        case coreTechStack
        case targetLevel
        case projects
        case stories
        case technicalNotes
        case permanentFacts
        case documents
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? GlobalMemory.currentSchemaVersion
        self.cvText = try c.decodeIfPresent(String.self, forKey: .cvText) ?? ""
        self.cvSourceFilename = try c.decodeIfPresent(String.self, forKey: .cvSourceFilename)
        self.coreTechStack = try c.decodeIfPresent([String].self, forKey: .coreTechStack) ?? []
        self.targetLevel = try c.decodeIfPresent(String.self, forKey: .targetLevel) ?? ""
        self.projects = try c.decodeIfPresent([ProjectMemoryCard].self, forKey: .projects) ?? []
        self.stories = try c.decodeIfPresent([StoryMemoryCard].self, forKey: .stories) ?? []
        self.technicalNotes = try c.decodeIfPresent([TechnicalNoteCard].self, forKey: .technicalNotes) ?? []
        self.permanentFacts = try c.decodeIfPresent([String].self, forKey: .permanentFacts) ?? []
        self.documents = try c.decodeIfPresent([ContextDocumentRecord].self, forKey: .documents) ?? []
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

// MARK: - Local Interview Session, Prep Brief & Live Memory Models

public enum SessionLifecycleStatus: String, Codable, Sendable, CaseIterable, Hashable {
    case prep
    case live
    case review
    case archived

    public var displayName: String {
        switch self {
        case .prep: return "Prep"
        case .live: return "Live"
        case .review: return "Review"
        case .archived: return "Archived"
        }
    }
}

public struct TopicCheatsheet: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public var topic: String
    public var keyAngles: [String]
    public var pitfallsToAvoid: [String]
    public var suggestedMetricsOrNumbers: [String]

    public init(
        id: UUID = UUID(),
        topic: String,
        keyAngles: [String] = [],
        pitfallsToAvoid: [String] = [],
        suggestedMetricsOrNumbers: [String] = []
    ) {
        self.id = id
        self.topic = topic
        self.keyAngles = keyAngles
        self.pitfallsToAvoid = pitfallsToAvoid
        self.suggestedMetricsOrNumbers = suggestedMetricsOrNumbers
    }
}

public struct PrepBrief: Codable, Sendable, Equatable {
    public var topicCheatsheets: [TopicCheatsheet]
    public var matchedProjectIDs: [UUID]
    public var matchedStoryIDs: [UUID]
    public var likelyQuestions: [String]
    public var questionsToAsk: [String]
    public var customPrepNotes: String
    public var generatedAt: Date
    public var modelID: String?

    public init(
        topicCheatsheets: [TopicCheatsheet] = [],
        matchedProjectIDs: [UUID] = [],
        matchedStoryIDs: [UUID] = [],
        likelyQuestions: [String] = [],
        questionsToAsk: [String] = [],
        customPrepNotes: String = "",
        generatedAt: Date = Date(),
        modelID: String? = nil
    ) {
        self.topicCheatsheets = topicCheatsheets
        self.matchedProjectIDs = matchedProjectIDs
        self.matchedStoryIDs = matchedStoryIDs
        self.likelyQuestions = likelyQuestions
        self.questionsToAsk = questionsToAsk
        self.customPrepNotes = customPrepNotes
        self.generatedAt = generatedAt
        self.modelID = modelID
    }

    private enum CodingKeys: String, CodingKey {
        case topicCheatsheets
        case matchedProjectIDs
        case matchedStoryIDs
        case likelyQuestions
        case questionsToAsk
        case customPrepNotes
        case generatedAt
        case modelID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.topicCheatsheets = try c.decodeIfPresent([TopicCheatsheet].self, forKey: .topicCheatsheets) ?? []
        self.matchedProjectIDs = try c.decodeIfPresent([UUID].self, forKey: .matchedProjectIDs) ?? []
        self.matchedStoryIDs = try c.decodeIfPresent([UUID].self, forKey: .matchedStoryIDs) ?? []
        self.likelyQuestions = try c.decodeIfPresent([String].self, forKey: .likelyQuestions) ?? []
        self.questionsToAsk = try c.decodeIfPresent([String].self, forKey: .questionsToAsk) ?? []
        self.customPrepNotes = try c.decodeIfPresent(String.self, forKey: .customPrepNotes) ?? ""
        self.generatedAt = try c.decodeIfPresent(Date.self, forKey: .generatedAt) ?? Date()
        self.modelID = try c.decodeIfPresent(String.self, forKey: .modelID)
    }
}

public struct QATakeaway: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public var question: String
    public var keyAnswerPoint: String
    public var mode: InterviewMode
    public var timestamp: Date

    public init(
        id: UUID = UUID(),
        question: String,
        keyAnswerPoint: String,
        mode: InterviewMode = .general,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.question = question
        self.keyAnswerPoint = keyAnswerPoint
        self.mode = mode
        self.timestamp = timestamp
    }
}

public struct LiveLocalMemory: Codable, Sendable, Equatable {
    public static let maxCandidateCommitments = 12
    public static let maxInterviewerConstraints = 12
    public static let maxQATakeaways = 15
    public static let maxUnsavedFactsMentioned = 10

    public var candidateCommitments: [String]
    public var interviewerConstraints: [String]
    public var qaTakeaways: [QATakeaway]
    public var unsavedFactsMentioned: [String]
    public var lastProcessedTranscriptSegmentID: UUID?
    public var lastProcessedAnswerID: UUID?
    public var updatedAt: Date

    public init(
        candidateCommitments: [String] = [],
        interviewerConstraints: [String] = [],
        qaTakeaways: [QATakeaway] = [],
        unsavedFactsMentioned: [String] = [],
        lastProcessedTranscriptSegmentID: UUID? = nil,
        lastProcessedAnswerID: UUID? = nil,
        updatedAt: Date = Date()
    ) {
        self.candidateCommitments = candidateCommitments
        self.interviewerConstraints = interviewerConstraints
        self.qaTakeaways = qaTakeaways
        self.unsavedFactsMentioned = unsavedFactsMentioned
        self.lastProcessedTranscriptSegmentID = lastProcessedTranscriptSegmentID
        self.lastProcessedAnswerID = lastProcessedAnswerID
        self.updatedAt = updatedAt
    }

    public static let empty = LiveLocalMemory()

    private enum CodingKeys: String, CodingKey {
        case candidateCommitments
        case interviewerConstraints
        case qaTakeaways
        case unsavedFactsMentioned
        case lastProcessedTranscriptSegmentID
        case lastProcessedAnswerID
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.candidateCommitments = try c.decodeIfPresent([String].self, forKey: .candidateCommitments) ?? []
        self.interviewerConstraints = try c.decodeIfPresent([String].self, forKey: .interviewerConstraints) ?? []
        self.qaTakeaways = try c.decodeIfPresent([QATakeaway].self, forKey: .qaTakeaways) ?? []
        self.unsavedFactsMentioned = try c.decodeIfPresent([String].self, forKey: .unsavedFactsMentioned) ?? []
        self.lastProcessedTranscriptSegmentID = try c.decodeIfPresent(UUID.self, forKey: .lastProcessedTranscriptSegmentID)
        self.lastProcessedAnswerID = try c.decodeIfPresent(UUID.self, forKey: .lastProcessedAnswerID)
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

public struct LocalMemoryDelta: Codable, Sendable, Equatable {
    public let newCandidateCommitments: [String]
    public let newInterviewerConstraints: [String]
    public let newQATakeaways: [QATakeaway]
    public let newUnsavedFactsMentioned: [String]

    public init(
        newCandidateCommitments: [String] = [],
        newInterviewerConstraints: [String] = [],
        newQATakeaways: [QATakeaway] = [],
        newUnsavedFactsMentioned: [String] = []
    ) {
        self.newCandidateCommitments = newCandidateCommitments
        self.newInterviewerConstraints = newInterviewerConstraints
        self.newQATakeaways = newQATakeaways
        self.newUnsavedFactsMentioned = newUnsavedFactsMentioned
    }

    public var isEmpty: Bool {
        newCandidateCommitments.isEmpty
            && newInterviewerConstraints.isEmpty
            && newQATakeaways.isEmpty
            && newUnsavedFactsMentioned.isEmpty
    }
}

// MARK: - Post-Interview Local -> Global Promotion Models

public enum MemoryPromotionCategory: String, Codable, Sendable, CaseIterable, Hashable {
    case project
    case story
    case technicalNote
    case permanentFact
    case studyGap

    public var displayName: String {
        switch self {
        case .project: return "Project"
        case .story: return "STAR Story"
        case .technicalNote: return "Tech Note"
        case .permanentFact: return "Fact"
        case .studyGap: return "Study Gap"
        }
    }

    public var promotesToGlobalByDefault: Bool {
        self != .studyGap
    }
}

public enum MemoryPromotionStatus: String, Codable, Sendable, CaseIterable, Hashable {
    case pending
    case approved
    case dismissed

    public var displayName: String {
        switch self {
        case .pending: return "Pending"
        case .approved: return "Approved"
        case .dismissed: return "Dismissed"
        }
    }
}

public struct MemoryPromotionCandidate: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public var category: MemoryPromotionCategory
    public var targetCardID: UUID?
    public var title: String
    public var proposedContent: String
    public var proposedMetrics: [String]
    public var proposedTags: [String]
    public var rationale: String
    public var status: MemoryPromotionStatus
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        category: MemoryPromotionCategory,
        targetCardID: UUID? = nil,
        title: String,
        proposedContent: String,
        proposedMetrics: [String] = [],
        proposedTags: [String] = [],
        rationale: String,
        status: MemoryPromotionStatus = .pending,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.category = category
        self.targetCardID = targetCardID
        self.title = title
        self.proposedContent = proposedContent
        self.proposedMetrics = proposedMetrics
        self.proposedTags = proposedTags
        self.rationale = rationale
        self.status = status
        self.createdAt = createdAt
    }
}

// MARK: - Interview Session Container & Summary

public struct InterviewSessionSummary: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public let title: String
    public let companyName: String
    public let roleTitle: String
    public let roundMode: InterviewMode
    public let status: SessionLifecycleStatus
    public let hasPrepBrief: Bool
    public let takeawayCount: Int
    public let pendingPromotionCount: Int
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        id: UUID,
        title: String,
        companyName: String,
        roleTitle: String,
        roundMode: InterviewMode,
        status: SessionLifecycleStatus,
        hasPrepBrief: Bool,
        takeawayCount: Int,
        pendingPromotionCount: Int,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.title = title
        self.companyName = companyName
        self.roleTitle = roleTitle
        self.roundMode = roundMode
        self.status = status
        self.hasPrepBrief = hasPrepBrief
        self.takeawayCount = takeawayCount
        self.pendingPromotionCount = pendingPromotionCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct InterviewSessionMemory: Identifiable, Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public let id: UUID
    public var schemaVersion: Int
    public var title: String
    public var companyName: String
    public var roleTitle: String
    public var roundMode: InterviewMode
    public var jobDescription: String
    public var status: SessionLifecycleStatus
    public var prepTopics: [String]
    public var prepBrief: PrepBrief?
    public var liveMemory: LiveLocalMemory
    public var promotionCandidates: [MemoryPromotionCandidate]
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        schemaVersion: Int = InterviewSessionMemory.currentSchemaVersion,
        title: String = "",
        companyName: String = "",
        roleTitle: String = "",
        roundMode: InterviewMode = .general,
        jobDescription: String = "",
        status: SessionLifecycleStatus = .prep,
        prepTopics: [String] = [],
        prepBrief: PrepBrief? = nil,
        liveMemory: LiveLocalMemory = .empty,
        promotionCandidates: [MemoryPromotionCandidate] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.schemaVersion = schemaVersion
        self.title = title
        self.companyName = companyName
        self.roleTitle = roleTitle
        self.roundMode = roundMode
        self.jobDescription = jobDescription
        self.status = status
        self.prepTopics = prepTopics
        self.prepBrief = prepBrief
        self.liveMemory = liveMemory
        self.promotionCandidates = promotionCandidates
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var displayTitle: String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty { return trimmedTitle }
        let company = companyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let role = roleTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !company.isEmpty && !role.isEmpty {
            return "\(company) — \(role)"
        }
        if !company.isEmpty {
            return "\(company) (\(roundMode.displayName))"
        }
        if !role.isEmpty {
            return "\(role) (\(roundMode.displayName))"
        }
        return "\(roundMode.displayName) Session"
    }

    public var summary: InterviewSessionSummary {
        InterviewSessionSummary(
            id: id,
            title: displayTitle,
            companyName: companyName,
            roleTitle: roleTitle,
            roundMode: roundMode,
            status: status,
            hasPrepBrief: prepBrief != nil,
            takeawayCount: liveMemory.qaTakeaways.count,
            pendingPromotionCount: promotionCandidates.filter { $0.status == .pending }.count,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case schemaVersion
        case title
        case companyName
        case roleTitle
        case roundMode
        case jobDescription
        case status
        case prepTopics
        case prepBrief
        case liveMemory
        case promotionCandidates
        case createdAt
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? InterviewSessionMemory.currentSchemaVersion
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.companyName = try c.decodeIfPresent(String.self, forKey: .companyName) ?? ""
        self.roleTitle = try c.decodeIfPresent(String.self, forKey: .roleTitle) ?? ""
        self.roundMode = try c.decodeIfPresent(InterviewMode.self, forKey: .roundMode) ?? .general
        self.jobDescription = try c.decodeIfPresent(String.self, forKey: .jobDescription) ?? ""
        self.status = try c.decodeIfPresent(SessionLifecycleStatus.self, forKey: .status) ?? .prep
        self.prepTopics = try c.decodeIfPresent([String].self, forKey: .prepTopics) ?? []
        self.prepBrief = try c.decodeIfPresent(PrepBrief.self, forKey: .prepBrief)
        self.liveMemory = try c.decodeIfPresent(LiveLocalMemory.self, forKey: .liveMemory) ?? .empty
        self.promotionCandidates = try c.decodeIfPresent([MemoryPromotionCandidate].self, forKey: .promotionCandidates) ?? []
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

// MARK: - Token-Budgeted Prompt Context

public struct MemoryPromptContext: Sendable, Equatable {
    public let observerDigest: String
    public let reasonerBlock: String
    /// Session-invariant Global Memory + Active Prep Brief formatted in deterministic
    /// session order (independent of per-question `activeQuery`) so `systemInstruction`
    /// remains byte-identical across turns for Gemini 4 KV-cache prefix reuse.
    public let staticReasonerBlock: String
    /// Per-turn volatile Live Local Session Memory injected into the `user` turn
    /// so mutating live commitments/constraints never bust the cached system prefix.
    public let liveReasonerBlock: String
    public let matchedProjectTitles: [String]
    public let estimatedObserverTokens: Int
    public let estimatedReasonerTokens: Int

    public init(
        observerDigest: String,
        reasonerBlock: String,
        staticReasonerBlock: String = "",
        liveReasonerBlock: String = "",
        matchedProjectTitles: [String] = [],
        estimatedObserverTokens: Int = 0,
        estimatedReasonerTokens: Int = 0
    ) {
        self.observerDigest = observerDigest
        self.reasonerBlock = reasonerBlock
        self.staticReasonerBlock = staticReasonerBlock
        self.liveReasonerBlock = liveReasonerBlock
        self.matchedProjectTitles = matchedProjectTitles
        self.estimatedObserverTokens = estimatedObserverTokens
        self.estimatedReasonerTokens = estimatedReasonerTokens
    }

    public static let empty = MemoryPromptContext(
        observerDigest: "",
        reasonerBlock: "",
        staticReasonerBlock: "",
        liveReasonerBlock: "",
        matchedProjectTitles: [],
        estimatedObserverTokens: 0,
        estimatedReasonerTokens: 0
    )

    public var isEmpty: Bool {
        observerDigest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && reasonerBlock.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && staticReasonerBlock.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && liveReasonerBlock.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

// MARK: - Memory Store, Budgeter & Orchestrator Protocols

public protocol MemoryStoreProtocol: Sendable {
    func loadGlobalMemory() throws -> GlobalMemory
    func saveGlobalMemory(_ memory: GlobalMemory) throws
    func listSessions() throws -> [InterviewSessionSummary]
    func loadSession(id: UUID) throws -> InterviewSessionMemory?
    func saveSession(_ session: InterviewSessionMemory) throws
    func deleteSession(id: UUID) throws
    func activeSessionID() throws -> UUID?
    func setActiveSessionID(_ id: UUID?) throws
    @discardableResult
    func migrateFromInterviewContextIfNeeded(_ context: InterviewContext) throws -> InterviewSessionMemory?
}

public protocol MemoryBudgeterProtocol: Sendable {
    func buildPromptContext(
        global: GlobalMemory,
        session: InterviewSessionMemory?,
        mode: InterviewMode,
        activeQuery: String?
    ) -> MemoryPromptContext

    func buildPromptContext(
        global: GlobalMemory,
        session: InterviewSessionMemory?,
        mode: InterviewMode,
        activeQuery: String?,
        preset: InterviewPresetProfile?
    ) -> MemoryPromptContext
}

public extension MemoryBudgeterProtocol {
    func buildPromptContext(
        global: GlobalMemory,
        session: InterviewSessionMemory?,
        mode: InterviewMode,
        activeQuery: String?,
        preset: InterviewPresetProfile?
    ) -> MemoryPromptContext {
        guard let preset else {
            return buildPromptContext(global: global, session: session, mode: mode, activeQuery: activeQuery)
        }
        let effectiveGlobal = preset.usesGlobalMemory ? global : .empty
        var effectiveSession = session
        if !preset.usesPrepBrief {
            effectiveSession?.prepBrief = nil
            effectiveSession?.prepTopics = []
        }
        if !preset.usesLiveLocalMemory {
            effectiveSession?.liveMemory = .empty
        }
        return buildPromptContext(
            global: effectiveGlobal,
            session: effectiveSession,
            mode: mode,
            activeQuery: activeQuery
        )
    }
}

public protocol MemoryOrchestratorProtocol: Sendable {
    func generatePrepBrief(
        global: GlobalMemory,
        session: InterviewSessionMemory,
        model: GeminiModel,
        apiKey: String
    ) async throws -> PrepBrief

    func generatePrepBrief(
        global: GlobalMemory,
        session: InterviewSessionMemory,
        model: GeminiModel,
        backend: APIBackend,
        apiKey: String
    ) async throws -> PrepBrief

    func extractProfileCandidatesFromCV(
        cvText: String,
        existingGlobal: GlobalMemory,
        model: GeminiModel,
        apiKey: String
    ) async throws -> [MemoryPromotionCandidate]

    func extractProfileCandidatesFromCV(
        cvText: String,
        existingGlobal: GlobalMemory,
        model: GeminiModel,
        backend: APIBackend,
        apiKey: String
    ) async throws -> [MemoryPromotionCandidate]

    func extractLiveMemoryDelta(
        session: InterviewSessionMemory,
        recentTranscript: [TranscriptSegment],
        latestAnswer: SuggestedAnswer?,
        apiKey: String
    ) async throws -> LocalMemoryDelta

    func extractLiveMemoryDelta(
        session: InterviewSessionMemory,
        recentTranscript: [TranscriptSegment],
        latestAnswer: SuggestedAnswer?,
        backend: APIBackend,
        apiKey: String
    ) async throws -> LocalMemoryDelta

    func generatePromotionCandidates(
        global: GlobalMemory,
        session: InterviewSessionMemory,
        model: GeminiModel,
        apiKey: String
    ) async throws -> [MemoryPromotionCandidate]

    func generatePromotionCandidates(
        global: GlobalMemory,
        session: InterviewSessionMemory,
        model: GeminiModel,
        backend: APIBackend,
        apiKey: String
    ) async throws -> [MemoryPromotionCandidate]

    func extractContextUpdatesFromDocument(
        document: ContextDocumentRecord,
        previousDocument: ContextDocumentRecord?,
        existingGlobal: GlobalMemory,
        model: GeminiModel,
        backend: APIBackend,
        apiKey: String
    ) async throws -> [MemoryPromotionCandidate]

    func commitApprovedPromotions(
        candidates: [MemoryPromotionCandidate],
        into global: GlobalMemory
    ) -> GlobalMemory

    func applyLiveDelta(
        _ delta: LocalMemoryDelta,
        to memory: LiveLocalMemory
    ) -> LiveLocalMemory
}

public extension MemoryOrchestratorProtocol {
    func extractContextUpdatesFromDocument(
        document: ContextDocumentRecord,
        previousDocument: ContextDocumentRecord?,
        existingGlobal: GlobalMemory,
        model: GeminiModel,
        backend: APIBackend,
        apiKey: String
    ) async throws -> [MemoryPromotionCandidate] {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GeminiClientError.missingAPIKey
        }
        if document.kind == .cvResume {
            return try await extractProfileCandidatesFromCV(
                cvText: document.extractedText,
                existingGlobal: existingGlobal,
                model: model,
                backend: backend,
                apiKey: apiKey
            )
        }
        return []
    }
    func generatePrepBrief(
        global: GlobalMemory,
        session: InterviewSessionMemory,
        model: GeminiModel,
        backend: APIBackend,
        apiKey: String
    ) async throws -> PrepBrief {
        try await generatePrepBrief(global: global, session: session, model: model, apiKey: apiKey)
    }

    func extractProfileCandidatesFromCV(
        cvText: String,
        existingGlobal: GlobalMemory,
        model: GeminiModel,
        backend: APIBackend,
        apiKey: String
    ) async throws -> [MemoryPromotionCandidate] {
        try await extractProfileCandidatesFromCV(
            cvText: cvText,
            existingGlobal: existingGlobal,
            model: model,
            apiKey: apiKey
        )
    }

    func extractLiveMemoryDelta(
        session: InterviewSessionMemory,
        recentTranscript: [TranscriptSegment],
        latestAnswer: SuggestedAnswer?,
        backend: APIBackend,
        apiKey: String
    ) async throws -> LocalMemoryDelta {
        try await extractLiveMemoryDelta(
            session: session,
            recentTranscript: recentTranscript,
            latestAnswer: latestAnswer,
            apiKey: apiKey
        )
    }

    func generatePromotionCandidates(
        global: GlobalMemory,
        session: InterviewSessionMemory,
        model: GeminiModel,
        backend: APIBackend,
        apiKey: String
    ) async throws -> [MemoryPromotionCandidate] {
        try await generatePromotionCandidates(
            global: global,
            session: session,
            model: model,
            apiKey: apiKey
        )
    }
}
