# InterviewMate Global + Local Interview Memory System Design

This document specifies the complete Swift 6 data model, local-first storage layout, structured-output Gemini orchestration, token-budgeted prompt injection, stealth-safe CV import, and inline UI workflow for InterviewMate's **Two-Scope Memory System**:

1. **Global Memory (Permanent Candidate Knowledge Base)** — CV text, core stack, target level, reusable Project cards, STAR Story cards, Technical Note cards, and permanent facts shared across all interviews.
2. **Local Interview Session Memory (Per-Round Ephemeral + Prep State)** — Company, role, job description, round mode, pre-interview `PrepBrief`, async live-updated `LiveLocalMemory` (commitments, constraints, Q&A takeaways, unsaved facts), and post-interview `MemoryPromotionCandidate` proposals.

**Core Safety Invariant:** Nothing during or after an interview ever mutates `GlobalMemory` automatically. All Local → Global promotions require explicit human confirmation in the Post-Interview Review screen.

---

## 1. Local-First Storage Layout & Atomic Persistence

All memory artifacts are stored locally under Application Support with owner-only directory permissions (`0700`) and atomic writes (`Data.write(to:options: .atomic)`).

```text
~/Library/Application Support/InterviewMate/Memory/
├── global_memory.json            # Single GlobalMemory document (schemaVersion = 1)
└── sessions/
    ├── <UUID-1>.json             # InterviewSessionMemory (e.g., "Stripe — System Design")
    ├── <UUID-2>.json             # InterviewSessionMemory (e.g., "Anthropic — Coding")
    └── ...
```

### Storage Design Rules
- **No secondary index file to drift**: Listing sessions scans `sessions/*.json`, decodes each `InterviewSessionMemory`, and sorts by `updatedAt` descending. Typical session counts (5–200 small JSON files, ~5–25 KB each) load in <10 ms.
- **Injectable `baseDirectory: URL`**: `FileMemoryStore` defaults to `~/Library/Application Support/InterviewMate/Memory/` and accepts any temporary directory URL in unit tests (`FileManager.default.temporaryDirectory`).
- **Resilient `Decodable`**: Both `GlobalMemory` and `InterviewSessionMemory` carry `schemaVersion: Int` (default `1`) and use `decodeIfPresent` with safe defaults for every optional/collection field so future schema additions never break existing files.
- **Corrupt-file quarantine**: If a JSON file fails to decode, preserve a `.corrupt.<timestamp>` backup copy rather than silently overwriting user data.
- **Automatic First-Run Migration & `InterviewContext` Bridge**:
  - On first launch when `global_memory.json` does not exist:
    - If `AppSettings.context.resumeSummary` is non-empty, seed `GlobalMemory.cvText = resumeSummary`.
    - If `AppSettings.context.companyName`, `roleTitle`, or `jobDescription` is non-empty, seed an initial `.prep` `InterviewSessionMemory` and store its ID in `AppSettings.activeSessionID`.
  - Whenever the user activates or edits an `InterviewSessionMemory`, sync `companyName`, `roleTitle`, `jobDescription`, and `roundMode` back into `AppSettings.context` so existing HUD badges and legacy prompt callers remain consistent.

---

## 2. Exact Swift 6 Data Models (`Sources/InterviewMateCore/MemoryContracts.swift`)

All types below live in `InterviewMateCore` (`Foundation` only), conform to `Sendable`, `Codable`, and `Equatable`, and add zero third-party dependencies.

### 2.1 Global Memory Models

```swift
import Foundation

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
    ) { ... }
}

public struct StoryMemoryCard: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public var title: String
    public var themes: [String] // e.g., ["Leadership", "Conflict", "Ambiguity", "Failure"]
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
    ) { ... }
}

public struct TechnicalNoteCard: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public var topic: String
    public var category: String // e.g., "System Design", "Algorithms", "Concurrency", "ML"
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
    ) { ... }
}

public struct GlobalMemory: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var cvText: String
    public var cvSourceFilename: String?
    public var coreTechStack: [String]
    public var targetLevel: String // e.g., "Senior / L5", "Staff / L6"
    public var projects: [ProjectMemoryCard]
    public var stories: [StoryMemoryCard]
    public var technicalNotes: [TechnicalNoteCard]
    public var permanentFacts: [String]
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
        updatedAt: Date = Date()
    ) { ... }

    public static let empty = GlobalMemory()
}
```

### 2.2 Local Session, Prep Brief, Live Memory & Promotion Models

```swift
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

public struct PrepTopicCheatsheet: Identifiable, Codable, Sendable, Equatable, Hashable {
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
    ) { ... }
}

public struct PrepBrief: Codable, Sendable, Equatable {
    public var topicCheatsheets: [PrepTopicCheatsheet]
    public var matchedProjectIDs: [UUID]
    public var matchedStoryIDs: [UUID]
    public var likelyQuestions: [String]
    public var questionsToAsk: [String]
    public var customPrepNotes: String
    public var generatedAt: Date
    public var modelID: String?

    public init(
        topicCheatsheets: [PrepTopicCheatsheet] = [],
        matchedProjectIDs: [UUID] = [],
        matchedStoryIDs: [UUID] = [],
        likelyQuestions: [String] = [],
        questionsToAsk: [String] = [],
        customPrepNotes: String = "",
        generatedAt: Date = Date(),
        modelID: String? = nil
    ) { ... }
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
    ) { ... }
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
    ) { ... }

    public static let empty = LiveLocalMemory()

    /// Pure deterministic merge enforcing case-insensitive deduplication and FIFO bounds.
    public mutating func apply(_ delta: LiveMemoryDelta, now: Date = Date()) { ... }
}

public struct LiveMemoryDelta: Codable, Sendable, Equatable {
    public let newCandidateCommitments: [String]
    public let newInterviewerConstraints: [String]
    public let newQATakeaways: [QATakeaway]
    public let newUnsavedFactsMentioned: [String]

    public init(
        newCandidateCommitments: [String] = [],
        newInterviewerConstraints: [String] = [],
        newQATakeaways: [QATakeaway] = [],
        newUnsavedFactsMentioned: [String] = []
    ) { ... }

    public var isEmpty: Bool {
        newCandidateCommitments.isEmpty
            && newInterviewerConstraints.isEmpty
            && newQATakeaways.isEmpty
            && newUnsavedFactsMentioned.isEmpty
    }
}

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
}

public struct MemoryPromotionCandidate: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public var category: MemoryPromotionCategory
    public var targetCardID: UUID? // nil = create new card, non-nil = enrich existing Global card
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
    ) { ... }
}

public struct PromotionCommitResult: Sendable, Equatable {
    public let updatedGlobalMemory: GlobalMemory
    public let updatedSession: InterviewSessionMemory
    public let committedCount: Int
    public let skippedStudyGapCount: Int
    public let createdCardTitles: [String]
    public let enrichedCardTitles: [String]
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
    ) { ... }
}
```

### 2.3 Additive `AppSettings` & `GeminiRequest` Extensions

- **`AppSettings`** (resilient `Decodable` with defaults):
  - `public var activeSessionID: UUID? = nil`
  - `public var enableAsyncLiveMemoryUpdates: Bool = true`
- **`GeminiRequest`** (backwards-compatible defaulted fields for Gemini `v1beta` structured JSON output):
  - `public let responseMimeType: String? = nil` (e.g., `"application/json"`)
  - `public let responseJsonSchema: Data? = nil` (UTF-8 JSON Schema object encoded inside `generationConfig.responseJsonSchema`; mutually exclusive with `responseSchema`)

---

## 3. Protocol Contracts

### 3.1 Persistence (`InterviewMateCore`)

```swift
public protocol MemoryStoreProtocol: Sendable {
    func loadGlobalMemory() throws -> GlobalMemory
    func saveGlobalMemory(_ memory: GlobalMemory) throws
    func listSessions() throws -> [InterviewSessionMemory]
    func loadSession(id: UUID) throws -> InterviewSessionMemory?
    func saveSession(_ session: InterviewSessionMemory) throws
    func deleteSession(id: UUID) throws
}
```

Concrete implementation: `FileMemoryStore` (thread-safe via `NSLock` / actor-friendly sync I/O, atomic `.atomic` writes, owner-only `0700` directory creation, plus `InMemoryMemoryStore` for fast unit tests).

### 3.2 Memory Orchestration (`InterviewMateCore`)

```swift
public protocol MemoryOrchestratorProtocol: Sendable {
    /// Pre-Interview Prep Session: synthesizes a structured editable PrepBrief via Gemini JSON output.
    func generatePrepBrief(
        session: InterviewSessionMemory,
        globalMemory: GlobalMemory,
        modelID: String,
        backend: APIBackend,
        apiKey: String
    ) async throws -> PrepBrief

    /// Optional CV-to-Cards extractor: turns imported CV text into PENDING promotion candidates
    /// (projects, STAR stories, permanent facts) for explicit user review before saving to GlobalMemory.
    func extractProfileCandidatesFromCV(
        cvText: String,
        existingGlobalMemory: GlobalMemory,
        modelID: String,
        backend: APIBackend,
        apiKey: String
    ) async throws -> [MemoryPromotionCandidate]

    /// Off-critical-path Live Local Memory extractor (uses `gemini-4-hydrogen`, thinkingLevel `.low`).
    /// Never blocks live answers; extracts bounded commitments, constraints, takeaways, and unsaved facts.
    func extractLiveMemoryDelta(
        newTranscriptSegments: [TranscriptSegment],
        latestAnswer: SuggestedAnswer?,
        existingLiveMemory: LiveLocalMemory,
        globalMemoryDigest: String,
        backend: APIBackend,
        apiKey: String
    ) async throws -> LiveMemoryDelta

    /// Post-Interview Review: compares session LiveLocalMemory + prep notes against GlobalMemory
    /// and returns `.pending` MemoryPromotionCandidate items.
    func generatePromotionCandidates(
        session: InterviewSessionMemory,
        globalMemory: GlobalMemory,
        modelID: String,
        backend: APIBackend,
        apiKey: String
    ) async throws -> [MemoryPromotionCandidate]

    /// Pure deterministic commit: merges ONLY `.approved` candidates (excluding `.studyGap`)
    /// into GlobalMemory without mutating unapproved or dismissed items.
    func commitApprovedPromotions(
        session: InterviewSessionMemory,
        globalMemory: GlobalMemory
    ) -> PromotionCommitResult
}
```

### 3.3 Stealth-Safe Document Import (`InterviewMatePlatform`)

```swift
public enum ImportedDocumentFormat: String, Codable, Sendable, Equatable {
    case pdf
    case markdown
    case plainText
}

public struct ImportedDocument: Sendable, Equatable {
    public let filename: String
    public let format: ImportedDocumentFormat
    public let extractedText: String
    public let pageCount: Int?
    public let characterCount: Int
    public let warnings: [String]
}

public enum DocumentImportError: Error, LocalizedError, Sendable, Equatable {
    case unsupportedExtension(String)
    case fileTooLarge(bytes: Int, maxBytes: Int)
    case unreadableFile(String)
    case emptyOrScannedPDF(String)
    case cancelled
}

public protocol DocumentImportServiceProtocol: Sendable {
    /// Stealth-safe headless extraction from any local `.pdf`, `.md`, `.markdown`, or `.txt` URL.
    /// Zero UI / zero child windows — safe for inline drag-and-drop or typed file path import anytime.
    func importDocument(from url: URL) throws -> ImportedDocument

    /// Headless extraction from raw file Data (for unit testing and drag-and-drop data providers).
    func extractText(from data: Data, filename: String) throws -> ImportedDocument

    /// Optional native NSOpenPanel picker strictly for pre-call Prep / Global Memory setup.
    /// UI MUST label "Use before screen-sharing" and disable while a live session is active.
    @MainActor
    func pickAndImportDocumentPreCall() async throws -> ImportedDocument
}
```

Concrete implementation (`DocumentImportService` in `InterviewMatePlatform`):
- Uses native Apple **`PDFKit.PDFDocument`** (`PDFDocument(url:)` / `PDFDocument(data:)` -> iterates `0..<pageCount`, extracts `page(at:)?.string`, normalizes ligatures/blank lines; if `pageCount > 0` and extracted text is empty, throws `.emptyOrScannedPDF` with guidance to paste text).
- Supports `.md`, `.markdown`, `.txt` (UTF-8 with UTF-16 / ISO-Latin-1 fallback), capped at `10 MB` (`maxBytes = 10_485_760`).
- Zero third-party dependencies.

---

## 4. Structured Gemini Prompts & Lifecycle Workflows

### 4.1 Pre-Interview Prep Session (`generatePrepBrief`)
- **Recommended Model**: User's Deep/Balanced Reasoner (`settings.screenAnalysisModelID`, default `gemini-4-neon`, or `gemini-4-hydrogen`), `temperature: 0.3`, `maxOutputTokens: 4096`.
- **Structured Output**: `responseMimeType = "application/json"` + `responseJsonSchema` encoding:
  ```json
  {
    "type": "object",
    "properties": {
      "topicCheatsheets": {
        "type": "array",
        "items": {
          "type": "object",
          "properties": {
            "topic": { "type": "string" },
            "keyAngles": { "type": "array", "items": { "type": "string" } },
            "pitfallsToAvoid": { "type": "array", "items": { "type": "string" } },
            "suggestedMetricsOrNumbers": { "type": "array", "items": { "type": "string" } }
          },
          "required": ["topic", "keyAngles", "pitfallsToAvoid", "suggestedMetricsOrNumbers"]
        }
      },
      "matchedProjectIDs": { "type": "array", "items": { "type": "string" } },
      "matchedStoryIDs": { "type": "array", "items": { "type": "string" } },
      "likelyQuestions": { "type": "array", "items": { "type": "string" } },
      "questionsToAsk": { "type": "array", "items": { "type": "string" } }
    },
    "required": ["topicCheatsheets", "matchedProjectIDs", "matchedStoryIDs", "likelyQuestions", "questionsToAsk"]
  }
  ```
- **Validation**: Filter `matchedProjectIDs` and `matchedStoryIDs` to UUIDs actually present in `globalMemory.projects` / `globalMemory.stories` (discarding any hallucinated IDs), preserve existing `session.prepBrief?.customPrepNotes`, and save atomically.

### 4.2 Async Live Local Memory Updater (`extractLiveMemoryDelta`)
- **0 ms Critical-Path Guarantee**:
  - Never awaited before or during `streamGenerateContent`.
  - Scheduled inside a serialized background `Task(priority: .utility)` triggered by:
    1. Completion of any Reasoner `SuggestedAnswer`, OR
    2. Debounced batch of `>= 4` new finalized `TranscriptSegment`s (minimum 20s cooldown between background extractions).
- **Fast Model & Schema**:
  - Hard-pinned to **`gemini-4-hydrogen`** with `thinkingLevel: .low`, `temperature: 0.1`, `maxOutputTokens: 1024`, `responseMimeType: "application/json"`, `responseJsonSchema` for `LiveMemoryDelta`.
  - Prompt instructs strict high-signal extraction:
    - `newCandidateCommitments`: ONLY concrete claims, numbers, design choices, or deadlines the **candidate** explicitly stated live (`<= 16 words` each).
    - `newInterviewerConstraints`: ONLY concrete scale targets, latency SLOs, language/complexity limits, or pushback from the **interviewer** (`<= 16 words` each).
    - `newQATakeaways`: At most 1–2 one-line digests per batch (`question` + `keyAnswerPoint`).
    - `newUnsavedFactsMentioned`: New personal project metrics, technologies, or war stories the candidate mentioned live that do NOT appear in `globalMemoryDigest`.
- **Deterministic Bounded Merge (`LiveLocalMemory.apply`)**:
  - Trims whitespace, skips empty strings, deduplicates case-insensitively against existing items, and enforces FIFO caps (`12 / 12 / 15 / 10`), then saves `sessions/<uuid>.json` atomically.
  - Errors are strictly swallowed to debug status and never disturb the live HUD.

### 4.3 Post-Interview Review & Confirmed Promotion (`generatePromotionCandidates` + `commitApprovedPromotions`)
- **Trigger**: User clicks **"End & Review"** (transitions `session.status` from `.live` → `.review`).
- **Generation**: Sends `session.liveMemory` + `session.prepBrief?.customPrepNotes` + existing Global Memory card summaries (with UUIDs) to `gemini-4-hydrogen` / `gemini-4-neon` with `responseJsonSchema` returning proposed candidates (max 10, all created with `status = .pending`).
- **Candidate Categories**:
  - `.project` (`targetCardID != nil` enriches existing project card's `metrics`/`architectureDecisions`/`summary`; `nil` creates a new `ProjectMemoryCard`).
  - `.story` (`targetCardID != nil` enriches existing STAR story; `nil` creates a new `StoryMemoryCard`).
  - `.technicalNote` (creates/enriches a `TechnicalNoteCard`).
  - `.permanentFact` (appends deduplicated fact to `GlobalMemory.permanentFacts`).
  - `.studyGap` (highlighted in Review UI as a follow-up study action; **excluded** from `GlobalMemory` on commit unless the user explicitly reassigns its category to `.technicalNote`).
- **Commit Guarantees**:
  - `commitApprovedPromotions` processes ONLY `status == .approved && category != .studyGap`.
  - Non-destructive merge: enriching an existing card appends deduplicated `metrics`, `tags`, and a concise note to `summary`/`keyPoints` without deleting prior user edits.
  - Immediately persists `global_memory.json` and `sessions/<uuid>.json` atomically.

---

## 5. Token-Budgeted Prompt Integration (`MemoryBudgeter`)

A pure, deterministic `MemoryBudgeter` in `InterviewMateCore` builds two tightly budgeted prompt views (`~4 chars ≈ 1 token`) so context stays crisp, fast, and free of bloat:

```swift
public struct MemoryPromptContext: Sendable, Equatable {
    public let observerDigest: String   // <= 450 tokens (~1,800 chars)
    public let reasonerBlock: String    // <= 2,200 tokens (~8,800 chars)
    public let estimatedObserverTokens: Int
    public let estimatedReasonerTokens: Int
}
```

### 5.1 Tier-1 Silent Live Observer Budget (`<= 450 tokens` / `1,800 chars`)
Injected into `buildLiveObserverSystemInstruction(...)`:
1. Active round header: `Company`, `Role`, `RoundMode` (~120 chars)
2. Prep topic titles only (e.g., `Prep topics: distributed rate limiter, payments idempotency`) (~250 chars)
3. Known project names list (for pronoun resolution like *"that billing rewrite"*) (~250 chars)
4. Top 5 `candidateCommitments` + Top 5 `interviewerConstraints` (newest first, ~1,100 chars)

### 5.2 Tier-2 Selectable Reasoner Budget (`<= 2,200 tokens` / `8,800 chars`)
Injected into `buildRequest`, `buildDelegatedReasonerRequest`, `buildFollowUpRequest`, and `buildDebugRefinementRequest` via an additive optional `memoryContext: MemoryPromptContext? = nil` parameter (100% backwards-compatible with v1 callers!).

Allocated strictly in **3 Priority Layers** (higher layers never get starved by lower layers):

| Priority Layer | Token Budget | Char Cap | Contents & Selection Logic |
|---|---|---|---|
| **Layer 1: Live Local Session** *(Never starved)* | `<= 600` | `2,400` | All `candidateCommitments` (up to 12) with *"NEVER contradict these live statements"* guardrail; all `interviewerConstraints` (up to 12) with *"Respect every stated constraint"*; last 5 `qaTakeaways`. |
| **Layer 2: Active Prep Brief** | `<= 700` | `2,800` | `topicCheatsheets` ranked by keyword overlap with current question/transcript (top 3), plus `customPrepNotes`. |
| **Layer 3: Matched Global Memory** | `<= 900` | `3,600` | Relevance-ranked `ProjectMemoryCard`s (prioritizing `prepBrief.matchedProjectIDs` + keyword overlap, max 3), `StoryMemoryCard`s (prioritizing `matchedStoryIDs` + behavioral themes, max 2 in `.behavioral`/`.general`), `TechnicalNoteCard`s (max 2), `permanentFacts` (max 8), `coreTechStack` + `targetLevel`. If structured cards are empty or budget remains, fill up to `1,400 chars` with a trimmed `cvText` slice. |

---

## 6. Inline Stealth HUD Workflow (Zero Child Windows)

All Memory & Prep screens live inside a single inline **`Memory` drawer** rendered via `ZStack` inside `StealthPanel` (reusing the existing drawer architecture — ZERO `.sheet`, `.popover`, `.alert`, or `Picker`):

1. **Header Pill**: Compact active session pill (`Stripe · SysDesign · Prep/Live`) next to Mode/Models pills; clicking opens the inline Memory Drawer directly to the relevant tab.
2. **Inline Memory Drawer (4 Segmented Tabs)**:
   - **`Prep`**: Session switcher + `+ New Session`, Company / Role / Round Mode / JD inputs, Prep Topics tag input, **"Generate Prep Brief"** button, editable Topic Cheatsheets / Matched Cards / Likely Questions / Questions to Ask, and **"Go Live"** button.
   - **`Live`**: Real-time view of `Candidate Commitments`, `Interviewer Constraints`, `Q&A Takeaways`, and `Unsaved Facts` with manual `+ Add` / `× Remove` controls, async update status badge, and **"End & Review"** button.
   - **`Review`**: Runs `generatePromotionCandidates`, renders selectable proposal cards (`Project` / `STAR Story` / `Tech Note` / `Fact` / `Study Gap`, `New` vs `Enrich <Name>`), inline text editing, category override chips, **Approve / Dismiss** buttons, and **"Commit N Approved to Global Memory"** CTA.
   - **`Global`**: CV panel with **Paste / Inline Edit**, **Drag-and-Drop (`.pdf`/`.md`/`.txt`)**, **File Path Load** (all 100% zero-child-window stealth-safe!), and an optional **"Browse File (Use before screen-sharing)"** `NSOpenPanel` button (disabled while live listening is active). Includes **"Extract Cards from CV"** button plus CRUD editors for `Projects`, `STAR Stories`, `Technical Notes`, `Core Stack`, `Target Level`, and `Permanent Facts`.
