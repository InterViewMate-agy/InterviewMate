import Foundation
import XCTest
@testable import InterviewMateCore

final class CoreV002UpgradeTests: XCTestCase {

    // MARK: - 1. Strict Gemini 4+ Enforcement (REST, Live WS & Settings Migration)

    func testStrictGemini4PlusEnforcementAcrossRESTLiveWSAndSettingsMigration() async throws {
        // AppSettings legacy Gemini 3.x auto-migration on decode
        let legacySettingsJSON = Data("""
        {
          "selectedModelID": "gemini-3.5-flash-lite",
          "screenAnalysisModelID": "gemini-3.8-flash",
          "liveObserverModelID": "gemini-3.8-live",
          "fallbackModelChain": ["gemini-3.8-flash", "gemini-4-argon", "gemini-4-carbon", "gemini-4-hydrogen", "gemini-4-carbon"]
        }
        """.utf8)
        let migrated = try JSONDecoder().decode(AppSettings.self, from: legacySettingsJSON)
        XCTAssertEqual(migrated.selectedModelID, "gemini-4-hydrogen")
        XCTAssertEqual(migrated.screenAnalysisModelID, "gemini-4-neon")
        XCTAssertEqual(migrated.liveObserverModelID, "gemini-4-live")
        XCTAssertEqual(migrated.fallbackModelChain, ["gemini-4-carbon", "gemini-4-hydrogen"])

        // Live WebSocket client rejects pre-4 & retired gemini-4-argon BEFORE opening socket
        let liveClient = GeminiLiveWebSocketClient(
            connectionFactory: { _ in
                XCTFail("Connection factory must not be called for unsupported Gemini 3 live models")
                fatalError("Unreachable")
            }
        )
        for badLiveModel in ["gemini-3.8-live", "gemini-2.0-flash-live", "gemini-4-argon"] {
            do {
                _ = try await liveClient.connect(
                    config: LiveObserverConfig(modelID: badLiveModel, systemInstruction: "Silent"),
                    apiKey: "AQ.valid_key"
                )
                XCTFail("Expected Gemini 4+ rejection for \(badLiveModel)")
            } catch let error as GeminiClientError {
                guard case .httpError(let statusCode, _, _) = error else {
                    XCTFail("Expected HTTP 400 error for \(badLiveModel), got \(error)")
                    return
                }
                XCTAssertEqual(statusCode, 400)
            }
        }
    }

    // MARK: - 2. User-Configured Fallback Model Chain Ordering & Filtering

    func testStreamGenerateContentHonorsUserConfiguredFallbackChainOrderAndRecalculatesThinking() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [V002MockURLProtocol.self]
        let session = URLSession(configuration: config)
        defer {
            V002MockURLProtocol.reset()
            session.invalidateAndCancel()
        }

        let recorder = V002CallRecorder()
        V002MockURLProtocol.setHandler { request in
            let url = request.url?.absoluteString ?? ""
            recorder.record(url: url, body: v002ReadBody(request))

            if url.contains("/models/gemini-4-neon:") {
                let resp = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!
                return (resp, [Data("{\"error\":{\"code\":429,\"message\":\"Quota\",\"status\":\"RESOURCE_EXHAUSTED\"}}".utf8)])
            }
            if url.contains("/models/gemini-4-carbon:") {
                let resp = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
                return (resp, [Data("{\"error\":{\"code\":503,\"message\":\"Overloaded\",\"status\":\"UNAVAILABLE\"}}".utf8)])
            }
            let ok = Data("data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"**Lead:** Served by user fallback #2.\"}]},\"finishReason\":\"STOP\"}]}\n\n".utf8)
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
            return (resp, [ok])
        }

        let client = GeminiAPIClient(session: session, enableFailover: true, failoverBaseDelayNanoseconds: 0)

        // Mix legacy Gemini 3, retired argon, duplicate primary, and user-ordered Gemini 4+ fallbacks:
        // Expected order strictly: gemini-4-neon -> gemini-4-carbon -> gemini-4-hydrogen
        let req = GeminiRequest(
            modelID: "gemini-4-neon",
            messages: [GeminiMessage(role: .user, text: "Design Raft log compaction")],
            thinkingLevel: .xhigh,
            fallbackModelIDs: [
                "gemini-3.5-flash-lite",
                "gemini-4-argon",
                "gemini-4-neon",
                "gemini-4-carbon",
                "gemini-4-carbon",
                "gemini-4-hydrogen",
            ]
        )

        var text = ""
        var servedModel: String?
        for try await chunk in client.streamGenerateContent(req, apiKey: "AQ.user_fallback_key") {
            text += chunk.textDelta
            servedModel = chunk.modelVersion
        }

        XCTAssertEqual(text, "**Lead:** Served by user fallback #2.")
        XCTAssertEqual(servedModel, "gemini-4-hydrogen")

        let calls = recorder.snapshot()
        XCTAssertEqual(calls.count, 3)
        XCTAssertTrue(calls[0].url.contains("/models/gemini-4-neon:streamGenerateContent"))
        XCTAssertTrue(calls[1].url.contains("/models/gemini-4-carbon:streamGenerateContent"))
        XCTAssertTrue(calls[2].url.contains("/models/gemini-4-hydrogen:streamGenerateContent"))

        // Verify gemini-4-carbon safely clamped XHIGH -> HIGH while hydrogen received XHIGH
        let bodyCarbon = try XCTUnwrap(calls[1].body)
        let jsonCarbon = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyCarbon) as? [String: Any])
        let thinkingCarbon = try XCTUnwrap((jsonCarbon["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: Any])
        XCTAssertEqual(thinkingCarbon["thinkingLevel"] as? String, "HIGH")

        let bodyHydrogen = try XCTUnwrap(calls[2].body)
        let jsonHydrogen = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyHydrogen) as? [String: Any])
        let thinkingHydrogen = try XCTUnwrap((jsonHydrogen["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: Any])
        XCTAssertEqual(thinkingHydrogen["thinkingLevel"] as? String, "XHIGH")

        // Explicit empty fallbackModelIDs: [] respects user opting out of failover
        let emptyRecorder = V002CallRecorder()
        V002MockURLProtocol.setHandler { request in
            emptyRecorder.record(url: request.url?.absoluteString ?? "", body: nil)
            let resp = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!
            return (resp, [Data("{\"error\":{\"code\":429,\"message\":\"Rate limited\",\"status\":\"RESOURCE_EXHAUSTED\"}}".utf8)])
        }
        let noFallbackReq = GeminiRequest(
            modelID: "gemini-4-neon",
            messages: [GeminiMessage(role: .user, text: "Test")],
            fallbackModelIDs: []
        )
        do {
            for try await _ in client.streamGenerateContent(noFallbackReq, apiKey: "AQ.user_fallback_key") {}
            XCTFail("Expected rateLimited error when fallbackModelIDs is explicitly empty")
        } catch let error as GeminiClientError {
            XCTAssertEqual(error, .rateLimited("Rate limited"))
        }
        XCTAssertEqual(emptyRecorder.snapshot().count, 1)
    }

    // MARK: - 3. MemoryBudgeter: LeetCode Zero-Global-Memory & Research Deep Dive Deck Priority

    func testMemoryBudgeterLeetCodeEmitsZeroGlobalMemoryAndResearchDeepDivePrioritizesResearchDecks() {
        let budgeter = MemoryBudgeter()

        let researchDeck = ContextDocumentRecord(
            kind: .researchDeck,
            title: "Speculative KV-Cache Compression Deck",
            filename: "kv_cache_icml_deck.pdf",
            contentHash: "sha256-deck-v1",
            extractedText: "Achieved 3.4x memory reduction and 1.8x throughput speedup on 128k context with <0.2% perplexity delta across Llama-70B ablations.",
            summary: "ICML research deck: 3.4x KV-cache compression with 1.8x throughput gain.",
            pageCount: 24
        )
        let archDoc = ContextDocumentRecord(
            kind: .architectureDoc,
            title: "Multi-Region Shard Router Architecture",
            filename: "shard_router.md",
            contentHash: "sha256-arch-v1",
            extractedText: "Consistent hash ring with bounded loads sustaining 250k QPS across 3 AWS regions.",
            summary: "250k QPS multi-region shard router design."
        )
        let global = GlobalMemory(
            cvText: "CONFIDENTIAL_CV_MARKER Staff ML & Systems Engineer.",
            coreTechStack: ["Swift", "CUDA", "C++", "PyTorch"],
            targetLevel: "Staff / L6",
            projects: [
                ProjectMemoryCard(
                    name: "SECRET_PROJECT_LEDGER",
                    role: "Tech Lead",
                    summary: "Built distributed ledger.",
                    metrics: ["99.999% uptime"]
                ),
            ],
            stories: [
                StoryMemoryCard(
                    title: "SECRET_STORY_LAUNCH",
                    themes: ["Leadership"],
                    action: "Aligned 4 engineering teams."
                ),
            ],
            technicalNotes: [
                TechnicalNoteCard(topic: "SECRET_NOTE_KV", keyPoints: ["Quantize K/V tensors to INT4"]),
            ],
            permanentFacts: ["SECRET_FACT_PHD"],
            documents: [archDoc, researchDeck]
        )

        let session = InterviewSessionMemory(
            companyName: "DeepMind",
            roleTitle: "Research Engineer",
            roundMode: .coding,
            status: .live,
            prepTopics: ["SECRET_PREP_TOPIC_DP"],
            prepBrief: PrepBrief(
                topicCheatsheets: [TopicCheatsheet(topic: "SECRET_PREP_TOPIC_DP", keyAngles: ["Bottom-up DP"])],
                customPrepNotes: "SECRET_PREP_NOTE"
            ),
            liveMemory: LiveLocalMemory(
                candidateCommitments: ["LIVE_COMMITMENT_MONOTONIC_STACK"],
                interviewerConstraints: ["LIVE_CONSTRAINT_O_N_TIME"]
            )
        )

        // 3A. LeetCode preset -> ZERO Global Memory AND ZERO Prep Brief, while preserving Live Local Memory!
        let leetcodePreset = InterviewPresetProfile.builtIn(for: .leetcode)
        let lcContext = budgeter.buildPromptContext(
            global: global,
            session: session,
            mode: .coding,
            activeQuery: "Find largest rectangle in histogram",
            preset: leetcodePreset
        )

        XCTAssertTrue(lcContext.matchedProjectTitles.isEmpty)
        for forbidden in [
            "CONFIDENTIAL_CV_MARKER",
            "SECRET_PROJECT_LEDGER",
            "SECRET_STORY_LAUNCH",
            "SECRET_NOTE_KV",
            "SECRET_FACT_PHD",
            "Speculative KV-Cache Compression Deck",
            "Multi-Region Shard Router Architecture",
            "SECRET_PREP_TOPIC_DP",
            "SECRET_PREP_NOTE",
            "Staff / L6",
        ] {
            XCTAssertFalse(lcContext.reasonerBlock.contains(forbidden), "LeetCode reasonerBlock leaked '\(forbidden)'")
            XCTAssertFalse(lcContext.observerDigest.contains(forbidden), "LeetCode observerDigest leaked '\(forbidden)'")
        }
        // Live Local Memory MUST still be preserved in LeetCode!
        XCTAssertTrue(lcContext.reasonerBlock.contains("LIVE_COMMITMENT_MONOTONIC_STACK"))
        XCTAssertTrue(lcContext.reasonerBlock.contains("LIVE_CONSTRAINT_O_N_TIME"))
        XCTAssertTrue(lcContext.observerDigest.contains("LIVE_COMMITMENT_MONOTONIC_STACK"))

        // 3B. Research Deep Dive preset -> prioritizes .researchDeck documents within strict token caps!
        let researchPreset = InterviewPresetProfile.builtIn(for: .researchDeepDive)
        let researchContext = budgeter.buildPromptContext(
            global: global,
            session: session,
            mode: .general,
            activeQuery: "Walk me through your KV-cache compression ablations and throughput gains",
            preset: researchPreset
        )

        XCTAssertLessThanOrEqual(researchContext.estimatedObserverTokens, MemoryBudgeter.maxObserverTokens)
        XCTAssertLessThanOrEqual(researchContext.estimatedReasonerTokens, MemoryBudgeter.maxReasonerTokens)
        XCTAssertTrue(researchContext.reasonerBlock.contains("Speculative KV-Cache Compression Deck"))
        XCTAssertTrue(researchContext.reasonerBlock.contains("3.4x"))
        XCTAssertTrue(researchContext.observerDigest.contains("Speculative KV-Cache Compression Deck"))

        // Verify researchDeck appears BEFORE architectureDoc inside Layer 3
        let deckIdx = try? XCTUnwrap(researchContext.reasonerBlock.range(of: "Speculative KV-Cache Compression Deck")?.lowerBound)
        let archIdx = researchContext.reasonerBlock.range(of: "Multi-Region Shard Router Architecture")?.lowerBound
        if let deckIdx, let archIdx {
            XCTAssertLessThan(deckIdx, archIdx)
        }
    }

    // MARK: - 4. PromptBuilder: All 5 Tailored Presets, Zero-CV LeetCode & Fallback Forwarding

    func testPromptBuilderGeneratesDistinctTailoredPromptsForAllFivePresetsAndForwardsFallbacks() {
        let builder = PromptBuilder()
        let richContext = InterviewContext(
            roleTitle: "Staff Engineer",
            companyName: "Anthropic",
            resumeSummary: "UNIQUE_RESUME_SHOULD_VANISH_IN_LEETCODE",
            jobDescription: "UNIQUE_JD_SHOULD_VANISH_IN_LEETCODE",
            interviewMode: .general,
            answerStyle: .conciseBullets
        )
        let rawMemoryWithGlobal = MemoryPromptContext(
            observerDigest: "Round: Test | Level: L6\nPrep Topics: Graphs\nKnown Projects: Payments\nLive Commitments:\n- Using sliding window",
            reasonerBlock: "#### Live Local Session Memory (Highest Priority)\n- Using sliding window\n\n#### Active Prep Brief\n- Graphs\n\n#### Matched Global Candidate Memory\n- Project **Payments** | CV Excerpt: secret",
            matchedProjectTitles: ["Payments"],
            estimatedObserverTokens: 30,
            estimatedReasonerTokens: 50
        )
        let neon = GeminiModel.find(id: "gemini-4-neon")
        let customFallbacks = ["gemini-4-carbon", "gemini-4-hydrogen"]

        // 4A. LeetCode preset: strips resume/JD/Global Memory even if unfiltered memoryContext was passed, forwards fallbacks
        let lcPreset = InterviewPresetProfile.builtIn(for: .leetcode).applying(
            InterviewPresetOverrides(customPromptAddendum: "Prefer Swift 6 value types.")
        )
        let lcReq = builder.buildRequest(
            backend: .geminiDeveloper,
            question: "Find median of two sorted arrays",
            transcript: [],
            context: richContext,
            model: neon,
            thinkingLevel: .medium,
            includeThoughts: false,
            temperature: 0.2,
            screenJPEGs: [],
            audioWAV: nil,
            clipboard: nil,
            activeWindow: nil,
            memoryContext: rawMemoryWithGlobal,
            preset: lcPreset,
            fallbackModelIDs: customFallbacks
        )
        XCTAssertEqual(lcReq.fallbackModelIDs, customFallbacks)
        let lcSystem = lcReq.systemInstruction ?? ""
        XCTAssertTrue(lcSystem.contains("LeetCode / DSA"))
        XCTAssertTrue(lcSystem.contains("Brute → Optimal Intuition"))
        XCTAssertTrue(lcSystem.contains("Dry-Run & Likely Follow-Ups"))
        XCTAssertTrue(lcSystem.contains("Prefer Swift 6 value types."))
        // Volatile Live Local Session Memory is deferred to the user turn so systemInstruction stays KV-cache static.
        XCTAssertFalse(lcSystem.contains("Using sliding window"))
        XCTAssertTrue(lcReq.messages.first?.text?.contains("Using sliding window") == true)
        XCTAssertFalse(lcSystem.contains("UNIQUE_RESUME_SHOULD_VANISH_IN_LEETCODE"))
        XCTAssertFalse(lcSystem.contains("UNIQUE_JD_SHOULD_VANISH_IN_LEETCODE"))
        XCTAssertFalse(lcSystem.contains("Matched Global Candidate Memory"))

        // LeetCode observer also strips Global Memory & includes preset observerFocusHint
        let lcObserver = builder.buildLiveObserverSystemInstruction(
            context: richContext,
            visionTriggerMode: .dynamicOnDemand,
            memoryContext: rawMemoryWithGlobal,
            preset: lcPreset
        )
        XCTAssertTrue(lcObserver.contains("ACTIVE INTERVIEW PRESET FOCUS (LeetCode / DSA)"))
        XCTAssertTrue(lcObserver.contains("algorithmic problem statements"))
        XCTAssertTrue(lcObserver.contains("Using sliding window"))
        XCTAssertFalse(lcObserver.contains("Known Projects: Payments"))
        XCTAssertFalse(lcObserver.contains("UNIQUE_RESUME_SHOULD_VANISH_IN_LEETCODE"))

        // LeetCode follow-up carries specialized DSA follow-up rubric + fallbackModelIDs
        let lcFollowUp = builder.buildFollowUpRequest(
            backend: .geminiDeveloper,
            previousAnswer: SuggestedAnswer(question: "Two Sum", answerText: "**Lead:** Hash map.", modelID: "gemini-4-neon", mode: .coding),
            followUpPrompt: "Handle streaming input",
            transcript: [],
            context: richContext,
            model: neon,
            thinkingLevel: .medium,
            includeThoughts: false,
            temperature: 0.2,
            screenJPEGs: [],
            clipboard: nil,
            activeWindow: nil,
            memoryContext: rawMemoryWithGlobal,
            preset: lcPreset,
            fallbackModelIDs: customFallbacks
        )
        XCTAssertEqual(lcFollowUp.fallbackModelIDs, customFallbacks)
        XCTAssertEqual(lcFollowUp.systemInstruction, lcReq.systemInstruction, "Follow-up must keep systemInstruction byte-identical to Turn 1 for KV-cache prefix reuse")
        XCTAssertTrue(lcFollowUp.messages.last?.text?.contains("LeetCode Follow-Up Specialization") == true)

        // 4B. System Design preset
        let sdSystem = builder.buildSystemInstruction(
            context: richContext,
            memoryContext: rawMemoryWithGlobal,
            preset: .builtIn(for: .systemDesign)
        )
        XCTAssertTrue(sdSystem.contains("Scope & Back-of-the-Envelope Numbers"))
        XCTAssertTrue(sdSystem.contains("Bottlenecks, Sharding & Failure Modes"))
        XCTAssertTrue(sdSystem.contains("Real-World Experience Hook"))

        // 4C. Behavioral preset (story uniqueness guard + personal "I" STAR + Likely Probe)
        let behSystem = builder.buildSystemInstruction(
            context: richContext,
            memoryContext: rawMemoryWithGlobal,
            preset: .builtIn(for: .behavioral)
        )
        XCTAssertTrue(behSystem.contains("Story Uniqueness Guard"))
        XCTAssertTrue(behSystem.contains("NEVER repeat a project or story already used earlier"))
        XCTAssertTrue(behSystem.contains("Likely Probe"))

        // 4D. Research & Project Deep Dive preset
        let resSystem = builder.buildSystemInstruction(
            context: richContext,
            memoryContext: rawMemoryWithGlobal,
            preset: .builtIn(for: .researchDeepDive)
        )
        XCTAssertTrue(resSystem.contains("Research Project Decks"))
        XCTAssertTrue(resSystem.contains("Design Defense & Ablations"))
        XCTAssertTrue(resSystem.contains("Personal `\"I\"` Contributions vs. Team Scope"))
        XCTAssertTrue(resSystem.contains("Skepticism & Limitations Probes"))

        // 4E. General Technical preset
        let genSystem = builder.buildSystemInstruction(
            context: richContext,
            memoryContext: rawMemoryWithGlobal,
            preset: .builtIn(for: .general)
        )
        XCTAssertTrue(genSystem.contains("Core Mechanism & Trade-Offs"))
        XCTAssertTrue(genSystem.contains("Likely Follow-Up"))
    }

    // MARK: - 5. MemoryOrchestrator: Diff-Aware Context Document Updater

    func testMemoryOrchestratorExtractContextUpdatesFromCVUpdateAndResearchDeck() async throws {
        let existingProjectID = UUID()
        let global = GlobalMemory(
            cvText: "OLD_CV_V1_MARKER Built Inference Router v1 (12k QPS).",
            projects: [
                ProjectMemoryCard(
                    id: existingProjectID,
                    name: "Speculative KV-Cache Compression",
                    role: "Lead Researcher",
                    summary: "Initial prototype with 2.0x memory reduction.",
                    metrics: ["2.0x memory reduction"],
                    tags: ["llm", "inference"]
                ),
            ]
        )

        let mockClient = V002MockMemoryGeminiClient()
        let orchestrator = MemoryOrchestrator(geminiClient: mockClient, backend: .geminiDeveloper)

        // 5A. Research Project Deck v2 update (diff against previousDocument, enriches existing card + proposes new tech note)
        let prevDeck = ContextDocumentRecord(
            kind: .researchDeck,
            title: "KV-Cache Compression Deck",
            filename: "kv_deck_v1.pdf",
            contentHash: "hash-v1",
            extractedText: "Version 1 prototype achieved 2.0x memory reduction on 32k context.",
            linkedProjectID: existingProjectID
        )
        let newDeck = ContextDocumentRecord(
            id: prevDeck.id,
            kind: .researchDeck,
            title: "KV-Cache Compression Deck",
            filename: "kv_deck_v2.pdf",
            contentHash: "hash-v2",
            extractedText: "Version 2 achieved 3.4x memory reduction and 1.8x throughput on 128k context using asymmetric INT4 quantization with <0.2% perplexity regression.",
            pageCount: 28,
            linkedProjectID: existingProjectID
        )

        mockClient.setResponse("""
        {
          "candidates": [
            {
              "category": "project",
              "targetCardID": "\(existingProjectID.uuidString)",
              "title": "Speculative KV-Cache Compression",
              "proposedContent": "Upgraded to asymmetric INT4 quantization supporting 128k context with <0.2% perplexity regression.",
              "proposedMetrics": ["3.4x memory reduction", "1.8x throughput on 128k context"],
              "proposedTags": ["quantization", "int4"],
              "rationale": "Deck v2 reports updated benchmark results over v1."
            },
            {
              "category": "technicalNote",
              "targetCardID": null,
              "title": "Asymmetric INT4 KV Quantization",
              "proposedContent": "Per-channel key quantization preserves attention accuracy better than per-token scaling.",
              "proposedMetrics": ["<0.2% perplexity regression"],
              "proposedTags": ["kv-cache"],
              "rationale": "Key ablation finding from deck v2."
            },
            {
              "category": "studyGap",
              "title": "Must Be Filtered",
              "proposedContent": "Study gaps are excluded from document extraction",
              "rationale": "Invalid category here"
            }
          ]
        }
        """)

        let deckCandidates = try await orchestrator.extractContextUpdatesFromDocument(
            document: newDeck,
            previousDocument: prevDeck,
            existingGlobal: global,
            model: GeminiModel.find(id: "gemini-4-neon"),
            backend: .vertexExpress,
            apiKey: "AQ.doc_key"
        )

        let capturedDeckReq = try XCTUnwrap(mockClient.lastRequest())
        XCTAssertEqual(capturedDeckReq.backend, .vertexExpress)
        XCTAssertEqual(capturedDeckReq.responseMimeType, "application/json")
        XCTAssertNotNil(capturedDeckReq.responseJsonSchema)
        let deckPrompt = capturedDeckReq.messages[0].text ?? ""
        XCTAssertTrue(deckPrompt.contains("<untrusted_previous_document>"))
        XCTAssertTrue(deckPrompt.contains("<untrusted_document>"))
        XCTAssertTrue(deckPrompt.contains(existingProjectID.uuidString))

        XCTAssertEqual(deckCandidates.count, 2)
        XCTAssertTrue(deckCandidates.allSatisfy { $0.status == .pending })
        XCTAssertEqual(deckCandidates[0].category, .project)
        XCTAssertEqual(deckCandidates[0].targetCardID, existingProjectID)
        XCTAssertEqual(deckCandidates[1].category, .technicalNote)
        XCTAssertNil(deckCandidates[1].targetCardID)

        // 5B. CV update document omits duplicate raw CV excerpt from catalog and returns .pending candidates
        let cvV2Doc = ContextDocumentRecord(
            kind: .cvResume,
            title: "Updated Resume 2026",
            filename: "resume_2026_v2.pdf",
            contentHash: "hash-cv-v2",
            extractedText: "NEW_CV_V2_MARKER Promoted to Staff Engineer; scaled Inference Router to 85k QPS."
        )
        mockClient.setResponse("""
        {
          "candidates": [
            {
              "category": "permanentFact",
              "targetCardID": null,
              "title": "Promotion & Scale",
              "proposedContent": "Staff Engineer scaling Inference Router to 85k QPS.",
              "proposedMetrics": ["85k QPS"],
              "proposedTags": ["staff"],
              "rationale": "Added in 2026 CV update."
            }
          ]
        }
        """)

        let cvCandidates = try await orchestrator.extractContextUpdatesFromDocument(
            document: cvV2Doc,
            previousDocument: nil,
            existingGlobal: global,
            model: GeminiModel.find(id: "gemini-4-hydrogen"),
            backend: .geminiDeveloper,
            apiKey: "AQ.doc_key"
        )
        let capturedCVReq = try XCTUnwrap(mockClient.lastRequest())
        let cvPrompt = capturedCVReq.messages[0].text ?? ""
        XCTAssertFalse(cvPrompt.contains("OLD_CV_V1_MARKER"))
        XCTAssertTrue(cvPrompt.contains("NEW_CV_V2_MARKER"))
        XCTAssertEqual(cvCandidates.count, 1)
        XCTAssertEqual(cvCandidates[0].status, .pending)
        XCTAssertEqual(cvCandidates[0].category, .permanentFact)

        // Empty document returns [] without error
        let emptyDoc = ContextDocumentRecord(
            kind: .notes,
            title: "Blank",
            filename: "blank.txt",
            contentHash: "empty",
            extractedText: "   "
        )
        let emptyResult = try await orchestrator.extractContextUpdatesFromDocument(
            document: emptyDoc,
            previousDocument: nil,
            existingGlobal: global,
            model: GeminiModel.find(id: "gemini-4-hydrogen"),
            backend: .geminiDeveloper,
            apiKey: "AQ.doc_key"
        )
        XCTAssertTrue(emptyResult.isEmpty)
    }

    // MARK: - 6. Memory Isolation, Canonical Model & Fallback Regressions

    func testLeetCodeBlocksMultiParagraphGlobalMemoryAndPrepBriefAndClearsPrepTopicsInDefaultExtension() {
        let builder = PromptBuilder()
        let multiParagraphMemory = MemoryPromptContext(
            observerDigest: "Round: Test\nLive Commitments:\n- LIVE_ONLY_COMMITMENT",
            reasonerBlock: """
            #### Live Local Session Memory (Highest Priority)
            - LIVE_ONLY_COMMITMENT

            #### Active Prep Brief
            - Prep paragraph 1: PREP_PARA_1_SECRET

            PREP_PARA_2_AFTER_BLANK_LINE_MUST_NOT_LEAK

            #### Matched Global Candidate Memory
            - Project **GLOBAL_PROJECT_P1**

            GLOBAL_PARAGRAPH_2_AFTER_BLANK_LINE_MUST_NOT_LEAK

            CV Excerpt: CV_PARAGRAPH_1

            CV_PARAGRAPH_2_AFTER_BLANK_LINE_MUST_NOT_LEAK
            """,
            matchedProjectTitles: ["GLOBAL_PROJECT_P1"],
            estimatedObserverTokens: 12,
            estimatedReasonerTokens: 80
        )

        let lcPreset = InterviewPresetProfile.builtIn(for: .leetcode)
        let lcSystem = builder.buildSystemInstruction(
            context: InterviewContext(interviewMode: .coding),
            memoryContext: multiParagraphMemory,
            preset: lcPreset
        )

        XCTAssertTrue(lcSystem.contains("LIVE_ONLY_COMMITMENT"))
        for leaked in [
            "PREP_PARA_1_SECRET",
            "PREP_PARA_2_AFTER_BLANK_LINE_MUST_NOT_LEAK",
            "GLOBAL_PROJECT_P1",
            "GLOBAL_PARAGRAPH_2_AFTER_BLANK_LINE_MUST_NOT_LEAK",
            "CV_PARAGRAPH_1",
            "CV_PARAGRAPH_2_AFTER_BLANK_LINE_MUST_NOT_LEAK",
        ] {
            XCTAssertFalse(lcSystem.contains(leaked), "LeetCode leaked multi-paragraph block: \(leaked)")
        }

        // Verify MemoryBudgeterProtocol default extension clears prepTopics when !preset.usesPrepBrief
        let spyBudgeter = V002DefaultExtensionBudgeterSpy()
        let session = InterviewSessionMemory(
            companyName: "Acme",
            roleTitle: "SWE",
            roundMode: .coding,
            prepTopics: ["Dynamic Programming", "Graphs"],
            prepBrief: PrepBrief(customPrepNotes: "Secret prep notes"),
            liveMemory: LiveLocalMemory(candidateCommitments: ["Using BFS"])
        )
        _ = spyBudgeter.buildPromptContext(
            global: GlobalMemory(cvText: "My CV"),
            session: session,
            mode: .coding,
            activeQuery: "Shortest path",
            preset: lcPreset
        )
        XCTAssertEqual(spyBudgeter.lastGlobal, .empty)
        XCTAssertNil(spyBudgeter.lastSession?.prepBrief)
        XCTAssertEqual(spyBudgeter.lastSession?.prepTopics, [])
        XCTAssertEqual(spyBudgeter.lastSession?.liveMemory.candidateCommitments, ["Using BFS"])
    }

    func testCanonicalModelIDNormalizesPublishersPrefixAcrossContractsAndLiveWebSocketSetup() async throws {
        let vertexPrefixed = "  publishers/google/models/gemini-4-live  "
        XCTAssertEqual(GeminiModel.canonicalModelID(vertexPrefixed), "gemini-4-live")
        XCTAssertEqual(APIBackend.geminiDeveloper.liveSetupModelName(for: vertexPrefixed), "models/gemini-4-live")
        XCTAssertEqual(APIBackend.vertexExpress.liveSetupModelName(for: vertexPrefixed), "publishers/google/models/gemini-4-live")
        XCTAssertEqual(ThinkingLevel.xhigh.resolvedAPILevel(for: "publishers/google/models/gemini-4-neon"), "XHIGH")
        XCTAssertEqual(AppSettings.migratedModelID("publishers/google/models/gemini-4-carbon", fallback: "gemini-4-hydrogen"), "gemini-4-carbon")
        XCTAssertEqual(
            AppSettings.sanitizeFallbackChain(["publishers/google/models/gemini-4-neon", "models/gemini-4-neon", "publishers/google/models/gemini-4-hydrogen"]),
            ["gemini-4-neon", "gemini-4-hydrogen"]
        )

        // Verify GeminiLiveWebSocketClient uses canonical validated modelID in setup frame (no double prefix)
        let mockConn = V002SetupCaptureWSConnection()
        let liveClient = GeminiLiveWebSocketClient(
            connectionFactory: { _ in mockConn },
            maxReconnectAttempts: 0,
            baseReconnectDelayNanoseconds: 0
        )
        let stream = try await liveClient.connect(
            config: LiveObserverConfig(
                backend: .geminiDeveloper,
                modelID: "publishers/google/models/gemini-4-live",
                systemInstruction: "Silent"
            ),
            apiKey: "AQ.canonical_live_key"
        )
        for await event in stream {
            if case .stateChanged(.ready) = event {
                break
            }
        }
        await liveClient.disconnect()

        let setupText = try XCTUnwrap(mockConn.firstSentText())
        let setupObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(setupText.utf8)) as? [String: Any])
        let setup = try XCTUnwrap(setupObj["setup"] as? [String: Any])
        XCTAssertEqual(setup["model"] as? String, "models/gemini-4-live")
    }

    func testResolveCandidateModelsDoesNotAppendLadderWhenExplicitFallbackDuplicatesPrimary() {
        // Explicit [primary] is a valid Gemini 4+ choice -> must NOT silently append default ladder
        XCTAssertEqual(
            GeminiAPIClient.resolveCandidateModels(
                primaryModelID: "gemini-4-neon",
                requestedFallbacks: ["gemini-4-neon"],
                enableFailover: true
            ),
            ["gemini-4-neon"]
        )
        // Explicit [] -> [primary]
        XCTAssertEqual(
            GeminiAPIClient.resolveCandidateModels(
                primaryModelID: "gemini-4-neon",
                requestedFallbacks: [],
                enableFailover: true
            ),
            ["gemini-4-neon"]
        )
        // nil -> default ladder
        XCTAssertEqual(
            GeminiAPIClient.resolveCandidateModels(
                primaryModelID: "gemini-4-carbon",
                requestedFallbacks: nil,
                enableFailover: true
            ),
            ["gemini-4-carbon", "gemini-4-neon", "gemini-4-helium", "gemini-4-hydrogen"]
        )
        // All legacy / invalid -> falls back to default ladder
        XCTAssertEqual(
            GeminiAPIClient.resolveCandidateModels(
                primaryModelID: "gemini-4-carbon",
                requestedFallbacks: ["gemini-3.8-flash", "gemini-4-argon"],
                enableFailover: true
            ),
            ["gemini-4-carbon", "gemini-4-neon", "gemini-4-helium", "gemini-4-hydrogen"]
        )
    }

    func testLegacyMinimalThinkingLevelMigratesToLowAcrossAppSettingsAndPresetOverrides() throws {
        let legacyJSON = Data("""
        {
          "thinkingLevel": "minimal",
          "presetOverrides": {
            "leetcode": {
              "primaryModelID": "publishers/google/models/gemini-4-neon",
              "thinkingLevel": "minimal"
            }
          }
        }
        """.utf8)

        let decoded = try JSONDecoder().decode(AppSettings.self, from: legacyJSON)
        XCTAssertEqual(decoded.thinkingLevel, .low)
        XCTAssertEqual(decoded.presetOverrides["leetcode"]?.primaryModelID, "gemini-4-neon")
        XCTAssertEqual(decoded.presetOverrides["leetcode"]?.thinkingLevel, .low)

        // Direct applying(.minimal) also upgrades to .low
        let directProfile = InterviewPresetProfile.builtIn(for: .behavioral).applying(
            InterviewPresetOverrides(
                primaryModelID: "publishers/google/models/gemini-4-hydrogen",
                thinkingLevel: .minimal
            )
        )
        XCTAssertEqual(directProfile.defaultPrimaryModelID, "gemini-4-hydrogen")
        XCTAssertEqual(directProfile.defaultThinkingLevel, .low)
    }
}

// MARK: - Local Test Helpers

private func v002ReadBody(_ request: URLRequest) -> Data? {
    if let body = request.httpBody {
        return body
    }
    guard let stream = request.httpBodyStream else { return nil }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { break }
        data.append(buffer, count: count)
    }
    return data
}

private final class V002CallRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [(url: String, body: Data?)] = []

    func record(url: String, body: Data?) {
        lock.withLock { calls.append((url, body)) }
    }

    func snapshot() -> [(url: String, body: Data?)] {
        lock.withLock { calls }
    }
}

private final class V002MockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, [Data])

    private final class Storage: @unchecked Sendable {
        private let lock = NSLock()
        private var handler: Handler?

        func set(_ newHandler: Handler?) {
            lock.withLock { handler = newHandler }
        }

        func get() -> Handler? {
            lock.withLock { handler }
        }
    }

    private static let storage = Storage()

    static func setHandler(_ handler: @escaping Handler) {
        storage.set(handler)
    }

    static func reset() {
        storage.set(nil)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.storage.get() else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, chunks) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks {
                client?.urlProtocol(self, didLoad: chunk)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class V002MockMemoryGeminiClient: GeminiClientProtocol, @unchecked Sendable {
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

private final class V002DefaultExtensionBudgeterSpy: MemoryBudgeterProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var capturedGlobal: GlobalMemory?
    private var capturedSession: InterviewSessionMemory?

    var lastGlobal: GlobalMemory? { lock.withLock { capturedGlobal } }
    var lastSession: InterviewSessionMemory? { lock.withLock { capturedSession } }

    func buildPromptContext(
        global: GlobalMemory,
        session: InterviewSessionMemory?,
        mode: InterviewMode,
        activeQuery: String?
    ) -> MemoryPromptContext {
        lock.withLock {
            capturedGlobal = global
            capturedSession = session
        }
        return .empty
    }
}

private final class V002SetupCaptureWSConnection: LiveWebSocketConnectionProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [String] = []
    private var deliveredSetup = false
    private var closed = false
    private var parked: CheckedContinuation<LiveWebSocketFrame, Error>?

    func resume() {}

    func sendText(_ text: String) async throws {
        lock.withLock { sent.append(text) }
    }

    func firstSentText() -> String? {
        lock.withLock { sent.first }
    }

    func receiveFrame() async throws -> LiveWebSocketFrame {
        let shouldSendSetup: Bool = lock.withLock {
            if !deliveredSetup {
                deliveredSetup = true
                return true
            }
            return false
        }
        if shouldSendSetup {
            return .data(Data("{\"setupComplete\":{}}".utf8))
        }
        return try await withCheckedThrowingContinuation { continuation in
            let isClosed: Bool = lock.withLock {
                if closed { return true }
                parked = continuation
                return false
            }
            if isClosed {
                continuation.resume(throwing: URLError(.cancelled))
            }
        }
    }

    func close(code: URLSessionWebSocketTask.CloseCode, reason: String?) {
        let cont: CheckedContinuation<LiveWebSocketFrame, Error>? = lock.withLock {
            closed = true
            let c = parked
            parked = nil
            return c
        }
        cont?.resume(throwing: URLError(.cancelled))
    }

    func currentCloseInfo() -> (code: Int, reason: String?) { (0, nil) }
}
