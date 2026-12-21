import Foundation
import XCTest
@testable import InterviewMateCore

final class MemoryEngineTests: XCTestCase {

    // MARK: - 1. GeminiAPIClient Structured JSON Schema Encoding

    func testGeminiAPIClientEncodesResponseMimeTypeAndResponseJsonSchemaWithoutResponseSchema() throws {
        let client = GeminiAPIClient()
        let request = GeminiRequest(
            modelID: "gemini-4-hydrogen",
            messages: [GeminiMessage(role: .user, text: "Extract JSON")],
            temperature: 0.1,
            maxOutputTokens: 1024,
            thinkingLevel: .low,
            responseMimeType: "application/json",
            responseJsonSchema: MemoryOrchestrator.liveDeltaSchemaData
        )

        let body = try client.buildRequestBody(request)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let genConfig = try XCTUnwrap(json["generationConfig"] as? [String: Any])

        XCTAssertEqual(genConfig["responseMimeType"] as? String, "application/json")
        XCTAssertNil(genConfig["responseSchema"])
        let schemaObj = try XCTUnwrap(genConfig["responseJsonSchema"] as? [String: Any])
        XCTAssertEqual(schemaObj["type"] as? String, "object")
        let props = try XCTUnwrap(schemaObj["properties"] as? [String: Any])
        XCTAssertNotNil(props["newCandidateCommitments"])
        XCTAssertNotNil(props["newQATakeaways"])

        // Invalid non-object JSON schema must fail with decodingError
        let badRequest = GeminiRequest(
            modelID: "gemini-4-hydrogen",
            messages: [GeminiMessage(role: .user, text: "Extract")],
            responseMimeType: "application/json",
            responseJsonSchema: Data("[\"not-an-object\"]".utf8)
        )
        XCTAssertThrowsError(try client.buildRequestBody(badRequest)) { error in
            if case GeminiClientError.decodingError = error {
                // expected
            } else {
                XCTFail("Expected decodingError, got \(error)")
            }
        }
    }

    // MARK: - 2. FileMemoryStore CRUD, Active Session, Quarantine & Migration

    func testFileMemoryStoreCRUDActivePointerQuarantineAndMigration() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("InterviewMateMemoryTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = FileMemoryStore(baseDirectory: tempDir)

        // Initially empty
        XCTAssertEqual(try store.loadGlobalMemory().cvText, "")
        XCTAssertTrue(try store.listSessions().isEmpty)
        XCTAssertNil(try store.activeSessionID())

        // Migration populates Global CV + seeds initial .prep session once
        let legacyContext = InterviewContext(
            roleTitle: "Staff Backend Engineer",
            companyName: "Stripe",
            resumeSummary: "Built global idempotent ledger handling 80k TPS.",
            jobDescription: "Distributed payments and high-availability systems.",
            interviewMode: .systemDesign
        )
        let migrated = try XCTUnwrap(store.migrateFromInterviewContextIfNeeded(legacyContext))
        XCTAssertEqual(migrated.companyName, "Stripe")
        XCTAssertEqual(migrated.roleTitle, "Staff Backend Engineer")
        XCTAssertEqual(migrated.roundMode, .systemDesign)
        XCTAssertEqual(migrated.status, .prep)
        XCTAssertEqual(try store.activeSessionID(), migrated.id)
        XCTAssertEqual(try store.loadGlobalMemory().cvText, "Built global idempotent ledger handling 80k TPS.")

        // Second migration call is strictly idempotent (does not duplicate session)
        XCTAssertNil(try store.migrateFromInterviewContextIfNeeded(legacyContext))
        XCTAssertEqual(try store.listSessions().count, 1)

        // Verify owner-only 0700 directory permissions
        let attrs = try FileManager.default.attributesOfItem(atPath: tempDir.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o700)

        // Save newer session -> listSessions sorted descending by updatedAt
        let olderTime = Date(timeIntervalSince1970: 1_700_000_000)
        let newerTime = Date(timeIntervalSince1970: 1_700_005_000)
        var s1 = migrated
        s1.updatedAt = olderTime
        try store.saveSession(s1)

        let s2 = InterviewSessionMemory(
            companyName: "Anthropic",
            roleTitle: "Systems Engineer",
            roundMode: .coding,
            status: .live,
            createdAt: newerTime,
            updatedAt: newerTime
        )
        try store.saveSession(s2)
        try store.setActiveSessionID(s2.id)

        let summaries = try store.listSessions()
        XCTAssertEqual(summaries.map(\.id), [s2.id, s1.id])
        XCTAssertEqual(try store.activeSessionID(), s2.id)

        // Deleting active session clears active pointer
        try store.deleteSession(id: s2.id)
        XCTAssertNil(try store.loadSession(id: s2.id))
        XCTAssertNil(try store.activeSessionID())

        // Corrupt JSON quarantine (both global_memory.json and a session file)
        let globalURL = tempDir.appendingPathComponent("global_memory.json")
        try Data("{corrupt json!!!".utf8).write(to: globalURL)
        let recoveredGlobal = try store.loadGlobalMemory()
        XCTAssertEqual(recoveredGlobal.cvText, "")

        let rootFiles = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        XCTAssertTrue(rootFiles.contains(where: { $0.hasPrefix("global_memory.corrupt-") }))

        let corruptSessionID = UUID()
        let corruptSessionURL = tempDir
            .appendingPathComponent("sessions", isDirectory: true)
            .appendingPathComponent("\(corruptSessionID.uuidString).json")
        try Data("not-json".utf8).write(to: corruptSessionURL)

        let listedAfterCorrupt = try store.listSessions()
        XCTAssertEqual(listedAfterCorrupt.map(\.id), [s1.id])
        let sessionFiles = try FileManager.default.contentsOfDirectory(
            atPath: tempDir.appendingPathComponent("sessions", isDirectory: true).path
        )
        XCTAssertTrue(sessionFiles.contains(where: { $0.contains(".corrupt-") }))
    }

    // MARK: - 3. MemoryBudgeter Token Caps, Layer-1 Priority & Relevance Ranking

    func testMemoryBudgeterEnforcesStrictTokenCapsPreservesLayer1AndRanksCards() {
        let budgeter = MemoryBudgeter()

        // Empty inputs return .empty
        XCTAssertEqual(
            budgeter.buildPromptContext(global: .empty, session: nil, mode: .general, activeQuery: nil),
            .empty
        )

        let paymentsProject = ProjectMemoryCard(
            name: "Global Payments Ledger",
            role: "Tech Lead",
            timeframe: "2024–2026",
            techStack: ["Go", "Kafka", "PostgreSQL", "Redis"],
            summary: "Designed idempotent double-entry payment ledger with multi-region failover.",
            metrics: ["80k TPS peak", "99.995% availability", "p99 42ms"],
            architectureDecisions: ["Outbox pattern for exactly-once settlement"],
            tags: ["payments", "idempotency", "distributed"]
        )
        let mobileProject = ProjectMemoryCard(
            name: "iOS Offline Sync Engine",
            role: "Senior Engineer",
            techStack: ["Swift", "SQLite"],
            summary: "Built CRDT offline sync engine for mobile clients.",
            metrics: ["60% fewer sync conflicts"],
            tags: ["ios", "mobile", "crdt"]
        )
        let extraProjects = (0..<8).map { idx in
            ProjectMemoryCard(
                name: "Archive Project \(idx)",
                summary: String(repeating: "Detailed legacy architecture description. ", count: 12),
                metrics: ["Metric \(idx): 99.9%"]
            )
        }

        let conflictStory = StoryMemoryCard(
            title: "Resolving Multi-Team Schema Deadlock",
            themes: ["Conflict", "Leadership"],
            situation: "Two platform teams blocked a Q4 launch over API ownership.",
            action: "Facilitated RFC review, benchmarked latency impact, and aligned on versioned contracts.",
            result: "Unblocked launch 2 weeks early with zero incidents.",
            metrics: ["2 weeks ahead of schedule"]
        )

        let hugeCV = String(repeating: "Extensive career experience spanning distributed storage, consensus, and reliability engineering. ", count: 220)
        let global = GlobalMemory(
            cvText: hugeCV,
            coreTechStack: ["Swift", "Go", "PostgreSQL", "Redis", "Kafka"],
            targetLevel: "Staff / L6",
            projects: [mobileProject, paymentsProject] + extraProjects,
            stories: [conflictStory],
            technicalNotes: [
                TechnicalNoteCard(
                    topic: "Idempotency Keys in Distributed Payments",
                    category: "System Design",
                    keyPoints: ["Persist key + request hash atomically with ledger write"],
                    tradeoffs: ["24h TTL bounds table growth vs replay protection"],
                    tags: ["payments", "idempotency"]
                ),
            ],
            permanentFacts: ["8 years production backend & systems engineering"]
        )

        let prepBrief = PrepBrief(
            topicCheatsheets: [
                TopicCheatsheet(
                    topic: "Distributed Rate Limiter",
                    keyAngles: ["Token bucket in Redis Lua for atomic check-and-decrement"],
                    pitfallsToAvoid: ["Clock skew across nodes"],
                    suggestedMetricsOrNumbers: ["100k QPS", "sub-2ms Redis p99"]
                ),
                TopicCheatsheet(
                    topic: "Payments Idempotency",
                    keyAngles: ["Atomic idempotency table in same DB transaction as ledger entry"],
                    pitfallsToAvoid: ["Returning 500 on duplicate retry instead of cached original result"],
                    suggestedMetricsOrNumbers: ["Zero double charges across 50M tx/day"]
                ),
            ],
            matchedProjectIDs: [paymentsProject.id],
            matchedStoryIDs: [conflictStory.id],
            likelyQuestions: ["How do you handle partial failures during payment retries?"],
            customPrepNotes: String(repeating: "Remember to emphasize strong consistency for ledger writes. ", count: 35)
        )

        let liveMemory = LiveLocalMemory(
            candidateCommitments: [
                "Proposed Redis token bucket with local fallback cache",
                "Committed to PostgreSQL serializable ledger transactions",
            ],
            interviewerConstraints: [
                "Must sustain 150k writes/sec across 3 regions",
                "Zero double-charges tolerated during network partition",
            ],
            qaTakeaways: [
                QATakeaway(question: "Why PostgreSQL over NoSQL?", keyAnswerPoint: "ACID serializable transactions prevent double-spend"),
            ]
        )

        let session = InterviewSessionMemory(
            companyName: "Stripe",
            roleTitle: "Staff Engineer",
            roundMode: .systemDesign,
            status: .live,
            prepTopics: ["Payments Idempotency", "Distributed Rate Limiter"],
            prepBrief: prepBrief,
            liveMemory: liveMemory
        )

        let context = budgeter.buildPromptContext(
            global: global,
            session: session,
            mode: .systemDesign,
            activeQuery: "How do you guarantee payments idempotency during retries?"
        )

        // Strict token & char caps enforced despite huge 20KB CV + 10 projects + verbose prep notes
        XCTAssertLessThanOrEqual(context.estimatedObserverTokens, MemoryBudgeter.maxObserverTokens)
        XCTAssertLessThanOrEqual(context.observerDigest.count, MemoryBudgeter.maxObserverChars)
        XCTAssertLessThanOrEqual(context.estimatedReasonerTokens, MemoryBudgeter.maxReasonerTokens)
        XCTAssertLessThanOrEqual(context.reasonerBlock.count, MemoryBudgeter.maxReasonerChars)

        // Layer 1 Live Local Memory MUST NEVER be starved!
        XCTAssertTrue(context.reasonerBlock.contains("Proposed Redis token bucket with local fallback cache"))
        XCTAssertTrue(context.reasonerBlock.contains("Must sustain 150k writes/sec across 3 regions"))
        XCTAssertTrue(context.observerDigest.contains("Proposed Redis token bucket"))

        // Matched/keyword-relevant project ranked #1
        XCTAssertEqual(context.matchedProjectTitles.first, "Global Payments Ledger")
        XCTAssertTrue(context.reasonerBlock.contains("Global Payments Ledger"))
        XCTAssertTrue(context.reasonerBlock.contains("Payments Idempotency"))
    }

    // MARK: - 4. MemoryOrchestrator Structured Outputs, Delta Bounds & Confirmed Promotion Safety

    func testMemoryOrchestratorPrepBriefLiveDeltaAndStrictConfirmedPromotionInvariant() async throws {
        let existingProjectID = UUID()
        let existingStoryID = UUID()
        let existingNoteID = UUID()

        let global = GlobalMemory(
            cvText: "Staff Engineer with distributed systems background.",
            projects: [
                ProjectMemoryCard(
                    id: existingProjectID,
                    name: "Checkout Gateway",
                    summary: "Handled global card authorization.",
                    metrics: ["p99 180ms"],
                    tags: ["payments"]
                ),
            ],
            stories: [
                StoryMemoryCard(
                    id: existingStoryID,
                    title: "Database Migration Under Load",
                    themes: ["Reliability"],
                    action: "Executed dual-write shadow verification."
                ),
            ],
            technicalNotes: [
                TechnicalNoteCard(
                    id: existingNoteID,
                    topic: "Consistent Hashing",
                    keyPoints: ["Virtual nodes reduce hotspot variance"]
                ),
            ],
            permanentFacts: ["8 years backend engineering"]
        )

        let session = InterviewSessionMemory(
            companyName: "Stripe",
            roleTitle: "Staff Engineer",
            roundMode: .systemDesign,
            prepTopics: ["Idempotent Checkout"],
            prepBrief: PrepBrief(customPrepNotes: "Keep answers crisp and quantitative.")
        )

        // 4A. generatePrepBrief: verifies JSON schema + markdown-fence fallback + filters hallucinated UUIDs
        let mockClient = MockMemoryGeminiClient()
        let fakeUUID = UUID().uuidString
        mockClient.setResponse("""
        ```json
        {
          "topicCheatsheets": [
            {
              "topic": "Idempotent Checkout",
              "keyAngles": ["Transactional outbox + idempotency table"],
              "pitfallsToAvoid": ["Non-atomic cache check before DB write"],
              "suggestedMetricsOrNumbers": ["p99 < 150ms"]
            }
          ],
          "matchedProjectIDs": ["\(existingProjectID.uuidString)", "\(fakeUUID)", "not-a-uuid"],
          "matchedStoryIDs": ["\(existingStoryID.uuidString)", "\(fakeUUID)"],
          "likelyQuestions": ["How do you handle duplicate webhooks?"],
          "questionsToAsk": ["How does Stripe evolve ledger schemas with zero downtime?"]
        }
        ```
        """)

        let orchestrator = MemoryOrchestrator(geminiClient: mockClient)
        let brief = try await orchestrator.generatePrepBrief(
            global: global,
            session: session,
            model: GeminiModel.find(id: "gemini-4-hydrogen"),
            apiKey: "AQ.test_key"
        )

        let prepReq = try XCTUnwrap(mockClient.lastRequest())
        XCTAssertEqual(prepReq.responseMimeType, "application/json")
        XCTAssertNotNil(prepReq.responseJsonSchema)
        XCTAssertEqual(brief.topicCheatsheets.count, 1)
        XCTAssertEqual(brief.matchedProjectIDs, [existingProjectID])
        XCTAssertEqual(brief.matchedStoryIDs, [existingStoryID])
        XCTAssertEqual(brief.customPrepNotes, "Keep answers crisp and quantitative.")

        // 4B. extractLiveMemoryDelta: MUST route to gemini-4-hydrogen + .low + JSON schema
        mockClient.setResponse("""
        {
          "newCandidateCommitments": ["Proposed consistent hashing with 128 virtual nodes"],
          "newInterviewerConstraints": ["Budget limited to 3 availability zones"],
          "newQATakeaways": [
            {
              "question": "How to rebalance shards?",
              "keyAnswerPoint": "Stream snapshot + WAL tailing before atomic cutover",
              "mode": "systemDesign"
            }
          ],
          "newUnsavedFactsMentioned": ["Cut checkout p99 from 180ms to 75ms via connection pooling"]
        }
        """)

        let delta = try await orchestrator.extractLiveMemoryDelta(
            session: session,
            recentTranscript: [
                TranscriptSegment(speaker: .candidate, text: "I'd use consistent hashing with 128 virtual nodes.", isFinal: true),
            ],
            latestAnswer: nil,
            apiKey: "AQ.test_key"
        )
        let liveReq = try XCTUnwrap(mockClient.lastRequest())
        XCTAssertEqual(liveReq.modelID, "gemini-4-hydrogen")
        XCTAssertEqual(liveReq.thinkingLevel, .low)
        XCTAssertEqual(liveReq.responseMimeType, "application/json")
        XCTAssertNotNil(liveReq.responseJsonSchema)
        XCTAssertEqual(delta.newCandidateCommitments, ["Proposed consistent hashing with 128 virtual nodes"])

        // 4C. applyLiveDelta: case-insensitive dedup + FIFO bounds (12 / 12 / 15 / 10)
        let overflowDelta = LocalMemoryDelta(
            newCandidateCommitments: (1...16).map { "Commitment \($0)" } + ["commitment 16"],
            newInterviewerConstraints: (1...15).map { "Constraint \($0)" },
            newQATakeaways: (1...18).map { QATakeaway(question: "Q\($0)", keyAnswerPoint: "A\($0)") },
            newUnsavedFactsMentioned: (1...13).map { "Fact \($0)" }
        )
        let mergedLive = orchestrator.applyLiveDelta(overflowDelta, to: .empty)
        XCTAssertEqual(mergedLive.candidateCommitments.count, LiveLocalMemory.maxCandidateCommitments)
        XCTAssertEqual(mergedLive.candidateCommitments.first, "Commitment 5")
        XCTAssertEqual(mergedLive.candidateCommitments.last, "Commitment 16")
        XCTAssertEqual(mergedLive.interviewerConstraints.count, LiveLocalMemory.maxInterviewerConstraints)
        XCTAssertEqual(mergedLive.qaTakeaways.count, LiveLocalMemory.maxQATakeaways)
        XCTAssertEqual(mergedLive.unsavedFactsMentioned.count, LiveLocalMemory.maxUnsavedFactsMentioned)

        // 4D. generatePromotionCandidates: ALL returned as .pending; invalid targetCardID stripped
        mockClient.setResponse("""
        {
          "candidates": [
            {
              "category": "project",
              "targetCardID": "\(existingProjectID.uuidString)",
              "title": "Checkout Gateway",
              "proposedContent": "Reduced p99 via PgBouncer connection pooling.",
              "proposedMetrics": ["p99 75ms"],
              "proposedTags": ["postgres"],
              "rationale": "New quantitative metric articulated during live session."
            },
            {
              "category": "studyGap",
              "targetCardID": "\(fakeUUID)",
              "title": "Review Raft Pre-Vote",
              "proposedContent": "Brush up on Raft pre-vote disruption prevention.",
              "proposedMetrics": [],
              "proposedTags": ["consensus"],
              "rationale": "Candidate paused on Raft leader election edge case."
            }
          ]
        }
        """)
        let generated = try await orchestrator.generatePromotionCandidates(
            global: global,
            session: session,
            model: GeminiModel.find(id: "gemini-4-hydrogen"),
            apiKey: "AQ.test_key"
        )
        XCTAssertEqual(generated.count, 2)
        XCTAssertTrue(generated.allSatisfy { $0.status == .pending })
        XCTAssertEqual(generated[0].targetCardID, existingProjectID)
        XCTAssertEqual(generated[1].category, .studyGap)
        XCTAssertNil(generated[1].targetCardID)

        // 4E. commitApprovedPromotions STRICT INVARIANT:
        // - .pending, .dismissed, and .studyGap (even if .approved!) MUST NOT mutate GlobalMemory!
        let untouched = orchestrator.commitApprovedPromotions(
            candidates: [
                generated[0], // still .pending
                MemoryPromotionCandidate(
                    category: .studyGap,
                    title: "Study Gap",
                    proposedContent: "Should never enter GlobalMemory",
                    rationale: "Gap",
                    status: .approved
                ),
                MemoryPromotionCandidate(
                    category: .permanentFact,
                    title: "Dismissed Fact",
                    proposedContent: "Should be ignored",
                    rationale: "Dismissed",
                    status: .dismissed
                ),
            ],
            into: global
        )
        XCTAssertEqual(untouched, global)

        // - Approving enrich-existing + new-fact + enrich-tech-note merges non-destructively!
        var approvedProjectEnrich = generated[0]
        approvedProjectEnrich.status = .approved
        let approvedNewFact = MemoryPromotionCandidate(
            category: .permanentFact,
            title: "Concurrency Experience",
            proposedContent: "Shipped Swift 6 strict concurrency across 400k LOC",
            rationale: "Mentioned live",
            status: .approved
        )
        let approvedNoteEnrich = MemoryPromotionCandidate(
            category: .technicalNote,
            targetCardID: existingNoteID,
            title: "Consistent Hashing",
            proposedContent: "Bounded loads prevent cascading hotspot failures",
            proposedTags: ["sharding"],
            rationale: "Useful follow-up point",
            status: .approved
        )
        let approvedStudyGap = MemoryPromotionCandidate(
            category: .studyGap,
            title: "Raft Pre-Vote",
            proposedContent: "Must NOT enter Global Memory",
            rationale: "Study gap",
            status: .approved
        )

        let committed = orchestrator.commitApprovedPromotions(
            candidates: [approvedProjectEnrich, approvedNewFact, approvedNoteEnrich, approvedStudyGap],
            into: global
        )

        // Existing project enriched non-destructively (old summary & metrics preserved + new appended)
        XCTAssertEqual(committed.projects.count, 1)
        let enrichedProject = try XCTUnwrap(committed.projects.first)
        XCTAssertTrue(enrichedProject.summary.contains("Handled global card authorization."))
        XCTAssertTrue(enrichedProject.summary.contains("Reduced p99 via PgBouncer connection pooling."))
        XCTAssertEqual(enrichedProject.metrics, ["p99 180ms", "p99 75ms"])
        XCTAssertEqual(enrichedProject.tags, ["payments", "postgres"])

        // Existing technical note enriched non-destructively
        let enrichedNote = try XCTUnwrap(committed.technicalNotes.first)
        XCTAssertEqual(enrichedNote.keyPoints.count, 2)
        XCTAssertEqual(enrichedNote.tags, ["sharding"])

        // Permanent fact added; studyGap ignored
        XCTAssertEqual(committed.permanentFacts.count, 2)
        XCTAssertTrue(committed.permanentFacts.contains("Shipped Swift 6 strict concurrency across 400k LOC"))
        XCTAssertFalse(committed.permanentFacts.contains(where: { $0.contains("Must NOT") }))
        XCTAssertEqual(committed.technicalNotes.count, 1)

        // 4F. extractProfileCandidatesFromCV: always returns .pending and ignores studyGap
        mockClient.setResponse("""
        {
          "candidates": [
            {
              "category": "project",
              "targetCardID": null,
              "title": "Distributed Search Index",
              "proposedContent": "Built inverted index serving 40k QPS.",
              "proposedMetrics": ["40k QPS"],
              "proposedTags": ["search", "rust"],
              "rationale": "Explicitly listed on CV."
            },
            {
              "category": "studyGap",
              "title": "Ignored",
              "proposedContent": "Not valid for CV extraction",
              "rationale": "Should be filtered out"
            }
          ]
        }
        """)
        let cvCandidates = try await orchestrator.extractProfileCandidatesFromCV(
            cvText: "Built Distributed Search Index serving 40k QPS in Rust.",
            existingGlobal: global,
            model: GeminiModel.find(id: "gemini-4-hydrogen"),
            apiKey: "AQ.test_key"
        )
        XCTAssertEqual(cvCandidates.count, 1)
        XCTAssertEqual(cvCandidates[0].category, .project)
        XCTAssertEqual(cvCandidates[0].status, .pending)
        XCTAssertEqual(cvCandidates[0].title, "Distributed Search Index")
        let emptyCVCandidates = try await orchestrator.extractProfileCandidatesFromCV(
            cvText: "   ",
            existingGlobal: global,
            model: GeminiModel.find(id: "gemini-4-hydrogen"),
            apiKey: "AQ.test_key"
        )
        XCTAssertEqual(emptyCVCandidates, [])
    }

    // MARK: - 5. PromptBuilder Memory Context Injection & Deduplication

    func testPromptBuilderInjectsMemoryContextAndAvoidsDuplicateRawResumeDump() {
        let builder = PromptBuilder()
        let context = InterviewContext(
            roleTitle: "Staff Engineer",
            companyName: "Stripe",
            resumeSummary: "UNIQUE_LEGACY_RESUME_TEXT_SHOULD_NOT_DUPLICATE",
            jobDescription: "High-throughput payment infrastructure",
            interviewMode: .systemDesign
        )
        let memoryContext = MemoryPromptContext(
            observerDigest: "Round: Stripe — Staff Engineer\nLive Commitments:\n- Proposed Redis token bucket",
            reasonerBlock: "#### Live Local Session Memory\n- Proposed Redis token bucket\n#### Matched Global Candidate Memory\n- Project **Payments Ledger**",
            matchedProjectTitles: ["Payments Ledger"],
            estimatedObserverTokens: 24,
            estimatedReasonerTokens: 40
        )

        let observerPrompt = builder.buildLiveObserverSystemInstruction(
            context: context,
            visionTriggerMode: .dynamicOnDemand,
            memoryContext: memoryContext
        )
        XCTAssertTrue(observerPrompt.contains("Compact Interview Memory Digest"))
        XCTAssertTrue(observerPrompt.contains("Proposed Redis token bucket"))
        XCTAssertFalse(observerPrompt.contains("UNIQUE_LEGACY_RESUME_TEXT_SHOULD_NOT_DUPLICATE"))

        let req = builder.buildRequest(
            backend: .geminiDeveloper,
            question: "How does your rate limiter fail over?",
            transcript: [],
            context: context,
            model: GeminiModel.find(id: "gemini-4-neon"),
            thinkingLevel: .medium,
            includeThoughts: false,
            temperature: 0.3,
            screenJPEGs: [],
            audioWAV: nil,
            clipboard: nil,
            activeWindow: nil,
            memoryContext: memoryContext
        )
        let systemText = req.systemInstruction ?? ""
        XCTAssertTrue(systemText.contains("Interview Memory Context (Global + Local)"))
        XCTAssertTrue(systemText.contains("Payments Ledger"))
        XCTAssertTrue(systemText.contains("Stripe"))
        XCTAssertTrue(systemText.contains("High-throughput payment infrastructure"))
        XCTAssertFalse(systemText.contains("UNIQUE_LEGACY_RESUME_TEXT_SHOULD_NOT_DUPLICATE"))

        // Delegated, Follow-Up, and Debug requests also inject memoryContext cleanly without duplicating resumeSummary
        let delegatedReq = builder.buildDelegatedReasonerRequest(
            backend: .geminiDeveloper,
            delegated: DelegatedQuestion(id: "d1", question: "Explain failover", summaryContext: "Live"),
            transcript: [],
            context: context,
            model: GeminiModel.find(id: "gemini-4-hydrogen"),
            thinkingLevel: .low,
            includeThoughts: false,
            temperature: 0.3,
            screenJPEG: nil,
            clipboard: nil,
            activeWindow: nil,
            memoryContext: memoryContext
        )
        XCTAssertTrue(delegatedReq.systemInstruction?.contains("Payments Ledger") == true)
        XCTAssertFalse(delegatedReq.systemInstruction?.contains("UNIQUE_LEGACY_RESUME_TEXT_SHOULD_NOT_DUPLICATE") == true)

        let prevAnswer = SuggestedAnswer(question: "Design rate limiter", answerText: "**Lead:** Token bucket.", modelID: "gemini-4-neon", mode: .systemDesign)
        let followUpReq = builder.buildFollowUpRequest(
            backend: .geminiDeveloper,
            previousAnswer: prevAnswer,
            followUpPrompt: "Make it multi-region",
            transcript: [],
            context: context,
            model: GeminiModel.find(id: "gemini-4-neon"),
            thinkingLevel: .medium,
            includeThoughts: false,
            temperature: 0.3,
            screenJPEGs: [],
            clipboard: nil,
            activeWindow: nil,
            memoryContext: memoryContext
        )
        XCTAssertTrue(followUpReq.systemInstruction?.contains("Payments Ledger") == true)
        XCTAssertFalse(followUpReq.systemInstruction?.contains("UNIQUE_LEGACY_RESUME_TEXT_SHOULD_NOT_DUPLICATE") == true)

        let debugReq = builder.buildDebugRefinementRequest(
            backend: .geminiDeveloper,
            previousAnswer: prevAnswer,
            followUpNote: nil,
            currentScreenJPEGs: [],
            transcript: [],
            context: context,
            model: GeminiModel.find(id: "gemini-4-neon"),
            thinkingLevel: .medium,
            includeThoughts: false,
            temperature: 0.2,
            clipboard: nil,
            activeWindow: nil,
            memoryContext: memoryContext
        )
        XCTAssertTrue(debugReq.systemInstruction?.contains("Payments Ledger") == true)
        XCTAssertFalse(debugReq.systemInstruction?.contains("UNIQUE_LEGACY_RESUME_TEXT_SHOULD_NOT_DUPLICATE") == true)
    }

    // MARK: - 6. CoreServiceFactory Concrete Memory Wiring

    func testCoreServiceFactoryWiresConcreteMemoryServices() {
        let bundle = CoreServiceFactory.makeDefault()
        XCTAssertTrue(bundle.memoryStore is FileMemoryStore)
        XCTAssertTrue(bundle.memoryBudgeter is MemoryBudgeter)
        XCTAssertTrue(bundle.memoryOrchestrator is MemoryOrchestrator)
    }
}

// MARK: - Mock GeminiClientProtocol for MemoryOrchestrator Tests

private final class MockMemoryGeminiClient: GeminiClientProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var nextResponseText: String = "{}"
    private var capturedRequests: [GeminiRequest] = []

    func setResponse(_ text: String) {
        lock.withLock { nextResponseText = text }
    }

    func lastRequest() -> GeminiRequest? {
        lock.withLock { capturedRequests.last }
    }

    func listModels(apiKey: String, backend: APIBackend) async throws -> [GeminiModel] {
        GeminiModel.curatedPresets
    }

    func generateContent(_ request: GeminiRequest, apiKey: String) async throws -> GeminiResponse {
        let text: String = lock.withLock {
            capturedRequests.append(request)
            return nextResponseText
        }
        return GeminiResponse(text: text, finishReason: "STOP")
    }

    func streamGenerateContent(_ request: GeminiRequest, apiKey: String) -> AsyncThrowingStream<GeminiStreamChunk, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish()
        }
    }
}
