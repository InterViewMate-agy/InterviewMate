import Foundation
import os
import XCTest
@testable import InterviewMateCore

final class PrefixCacheAndInteractionsTests: XCTestCase {
    private var session: URLSession!
    private var client: GeminiAPIClient!

    override func setUp() {
        super.setUp()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PrefixCacheMockURLProtocol.self]
        session = URLSession(configuration: config)
        client = GeminiAPIClient(
            session: session,
            enableFailover: true,
            failoverBaseDelayNanoseconds: 0
        )
    }

    override func tearDown() {
        PrefixCacheMockURLProtocol.reset()
        session.invalidateAndCancel()
        session = nil
        client = nil
        super.tearDown()
    }

    // MARK: - 1. MemoryBudgeter Static vs Live Split

    func testMemoryBudgeterStaticReasonerBlockIsByteIdenticalAcrossQueriesAndLiveMutations() {
        let budgeter = MemoryBudgeter()
        let global = GlobalMemory(
            cvText: "Staff ML Infrastructure Engineer. Built distributed KV-cache serving router at 120k QPS and PyTorch FSDP2 trainer.",
            targetLevel: "L6 Staff",
            projects: [
                ProjectMemoryCard(
                    name: "Distributed Ledger Core",
                    role: "Tech Lead",
                    summary: "Serializable multi-region ledger with Raft consensus.",
                    metrics: ["99.995% availability", "p99 18ms"],
                    tags: ["raft", "ledger", "postgres"]
                ),
                ProjectMemoryCard(
                    name: "Speculative Decode Engine",
                    role: "Architect",
                    summary: "FP8 KV-cache compression and prefix-aware routing across H100 pods.",
                    metrics: ["2.4x decode throughput"],
                    tags: ["llm", "inference", "kv-cache"]
                ),
            ]
        )

        var sessionMemory = InterviewSessionMemory(
            companyName: "FrontierAI",
            roleTitle: "Staff ML Infra",
            roundMode: .systemDesign,
            jobDescription: "Distributed LLM inference and consensus systems",
            prepTopics: ["KV-cache prefix routing", "Raft failover"],
            prepBrief: PrepBrief(
                topicCheatsheets: [
                    TopicCheatsheet(
                        topic: "KV-Cache Prefix Routing",
                        keyAngles: ["RadixAttention prefix sharing", "Leader leases"],
                        pitfallsToAvoid: ["Affinity vs load balance"]
                    )
                ],
                likelyQuestions: ["How do you route prefill vs decode pools?"],
                customPrepNotes: "Emphasize HBM3 decode bandwidth vs prefill compute."
            )
        )

        let ctxTurn1 = budgeter.buildPromptContext(
            global: global,
            session: sessionMemory,
            mode: .systemDesign,
            activeQuery: "How does Raft leader election prevent split brain?",
            preset: .builtIn(for: .systemDesign)
        )

        // Mutate volatile live session memory mid-interview AND ask a totally unrelated query
        sessionMemory.liveMemory.candidateCommitments.append("Proposed disaggregated prefill/decode pools with RDMA transfer")
        sessionMemory.liveMemory.interviewerConstraints.append("Budget capped at 64 H100 GPUs and p99 TTFT under 250ms")
        sessionMemory.liveMemory.qaTakeaways.append(
            QATakeaway(question: "Raft?", keyAnswerPoint: "Term-based quorum", mode: .systemDesign)
        )

        let ctxTurn2 = budgeter.buildPromptContext(
            global: global,
            session: sessionMemory,
            mode: .systemDesign,
            activeQuery: "Explain FP8 quantized KV-cache memory bandwidth bottlenecks on H100",
            preset: .builtIn(for: .systemDesign)
        )

        XCTAssertFalse(ctxTurn1.staticReasonerBlock.isEmpty)
        XCTAssertEqual(
            ctxTurn1.staticReasonerBlock,
            ctxTurn2.staticReasonerBlock,
            "staticReasonerBlock MUST remain byte-identical across different activeQuery strings and live memory mutations"
        )
        XCTAssertFalse(
            ctxTurn2.staticReasonerBlock.contains("Proposed disaggregated prefill/decode"),
            "Volatile live commitments must never enter staticReasonerBlock"
        )
        XCTAssertTrue(ctxTurn1.liveReasonerBlock.isEmpty)
        XCTAssertTrue(ctxTurn2.liveReasonerBlock.contains("Proposed disaggregated prefill/decode"))
        XCTAssertTrue(ctxTurn2.liveReasonerBlock.contains("Budget capped at 64 H100 GPUs"))
    }

    // MARK: - 2. PromptBuilder Byte-Stable System Prefix & User-Turn Live Memory

    func testPromptBuilderKeepsSystemInstructionByteIdenticalAcrossTurnsAndDefersLiveMemoryToUserTurn() {
        let budgeter = MemoryBudgeter()
        let builder = PromptBuilder()
        let preset = InterviewPresetProfile.builtIn(for: .systemDesign).applying(
            InterviewPresetOverrides(customPromptAddendum: "Always show concrete QPS math.")
        )
        let context = InterviewContext(
            roleTitle: "Staff ML Infra",
            companyName: "FrontierAI",
            resumeSummary: "Legacy resume summary",
            jobDescription: "LLM serving at scale",
            customInstructions: "Keep bullets ultra crisp.",
            interviewMode: .systemDesign,
            answerStyle: .conciseBullets
        )
        let global = GlobalMemory(
            cvText: "Built multi-region KV-cache router serving 100k QPS.",
            projects: [
                ProjectMemoryCard(name: "KV Router", role: "Lead", summary: "Prefix-aware consistent hashing.", metrics: ["2.2x TTFT speedup"], tags: ["kv-cache"])
            ]
        )
        var sessionMemory = InterviewSessionMemory(
            companyName: "FrontierAI",
            roleTitle: "Staff ML Infra",
            roundMode: .systemDesign,
            prepBrief: PrepBrief(
                customPrepNotes: "Prefill vs decode separation"
            )
        )
        let model = GeminiModel.find(id: "gemini-4-helium")

        let mem1 = budgeter.buildPromptContext(
            global: global,
            session: sessionMemory,
            mode: .systemDesign,
            activeQuery: "Design an LLM serving router",
            preset: preset
        )
        let req1 = builder.buildRequest(
            backend: .geminiDeveloper,
            question: "Design an LLM serving router",
            transcript: [],
            context: context,
            model: model,
            thinkingLevel: .low,
            includeThoughts: false,
            temperature: 0.3,
            screenJPEGs: [],
            audioWAV: nil,
            clipboard: nil,
            activeWindow: nil,
            memoryContext: mem1,
            preset: preset
        )

        // Mutate live memory for Turn 2
        sessionMemory.liveMemory.candidateCommitments.append("Committed to consistent hashing over prefix blocks")
        sessionMemory.liveMemory.interviewerConstraints.append("Strict 200ms TTFT SLA")

        let mem2 = budgeter.buildPromptContext(
            global: global,
            session: sessionMemory,
            mode: .systemDesign,
            activeQuery: "How do you handle cold node restarts?",
            preset: preset
        )
        let req2 = builder.buildRequest(
            backend: .geminiDeveloper,
            question: "How do you handle cold node restarts?",
            transcript: [TranscriptSegment(speaker: .interviewer, text: "How do you handle cold node restarts?", isFinal: true)],
            context: context,
            model: model,
            thinkingLevel: .low,
            includeThoughts: false,
            temperature: 0.3,
            screenJPEGs: [],
            audioWAV: nil,
            clipboard: nil,
            activeWindow: nil,
            memoryContext: mem2,
            preset: preset
        )
        let delegatedReq = builder.buildDelegatedReasonerRequest(
            backend: .geminiDeveloper,
            delegated: DelegatedQuestion(id: "d-1", question: "How do you handle cold node restarts?", summaryContext: "Live"),
            transcript: [],
            context: context,
            model: model,
            thinkingLevel: .low,
            includeThoughts: false,
            temperature: 0.3,
            screenJPEG: nil,
            clipboard: nil,
            activeWindow: nil,
            memoryContext: mem2,
            preset: preset
        )
        let prevAnswer = SuggestedAnswer(
            question: "Design an LLM serving router",
            answerText: "**Lead:** Route by prefix hash.",
            modelID: model.id,
            mode: .systemDesign
        )
        let followUpReq = builder.buildFollowUpRequest(
            backend: .geminiDeveloper,
            previousAnswer: prevAnswer,
            followUpPrompt: "What if a hot prefix overwhelms one replica?",
            transcript: [],
            context: context,
            model: model,
            thinkingLevel: .low,
            includeThoughts: false,
            temperature: 0.3,
            screenJPEGs: [],
            clipboard: nil,
            activeWindow: nil,
            memoryContext: mem2,
            preset: preset
        )

        let sys1 = req1.systemInstruction ?? ""
        let sys2 = req2.systemInstruction ?? ""
        let sysDelegated = delegatedReq.systemInstruction ?? ""
        let sysFollowUp = followUpReq.systemInstruction ?? ""

        XCTAssertEqual(sys1, sys2, "systemInstruction must be 100% byte-identical across turns despite live memory mutations")
        XCTAssertEqual(sys1, sysDelegated, "Delegated reasoner systemInstruction must match standard request prefix")
        XCTAssertEqual(sys1, sysFollowUp, "Follow-up systemInstruction must remain 100% byte-identical so prior Q+A stays KV-cached")
        XCTAssertTrue(followUpReq.messages.last?.text?.contains("Stateful Follow-Up Refinement Rubric") == true)

        // Static custom instructions must appear BEFORE Interview Memory Context
        let presetCustomRange = sys1.range(of: "Preset Custom Instructions")
        let userCustomRange = sys1.range(of: "Custom User Instructions")
        let memoryRange = sys1.range(of: "### Interview Memory Context")
        XCTAssertNotNil(presetCustomRange)
        XCTAssertNotNil(userCustomRange)
        XCTAssertNotNil(memoryRange)
        if let p = presetCustomRange, let u = userCustomRange, let m = memoryRange {
            XCTAssertLessThan(p.lowerBound, m.lowerBound)
            XCTAssertLessThan(u.lowerBound, m.lowerBound)
        }

        // Volatile live memory must live in the user message, NOT in systemInstruction
        XCTAssertFalse(sys2.contains("Committed to consistent hashing over prefix blocks"))
        XCTAssertFalse(sys2.contains("Strict 200ms TTFT SLA"))
        XCTAssertTrue(req2.messages.first?.text?.contains("### Live Local Session Memory") == true)
        XCTAssertTrue(req2.messages.first?.text?.contains("Committed to consistent hashing over prefix blocks") == true)
        XCTAssertTrue(req2.messages.first?.text?.contains("Strict 200ms TTFT SLA") == true)
        XCTAssertTrue(followUpReq.messages.last?.text?.contains("Committed to consistent hashing over prefix blocks") == true)
    }

    // MARK: - 3. Interactions API Unary + Streaming Encoding, Thought Summaries & Cached Tokens

    func testInteractionsUnaryAndSSEStreamingEncodeMultimodalAndDecodeCachedTokensAndThoughts() async throws {
        let testKey = "AQ.test_interactions_secret"
        let fakeJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        let fakeWAV = Data("RIFF\u{24}\u{00}\u{00}\u{00}WAVE".utf8)

        // 3A. Unary warm-up interaction returning `steps`, `id`, and `usage`
        PrefixCacheMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/interactions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), testKey)
            let body = try XCTUnwrap(Self.requestBodyData(request))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(json["model"] as? String, "gemini-4-helium")
            XCTAssertEqual(json["system_instruction"] as? String, "Static interview preamble")
            XCTAssertNil(json["previous_interaction_id"])
            XCTAssertNil(json["stream"])
            let genCfg = try XCTUnwrap(json["generation_config"] as? [String: Any])
            XCTAssertEqual(genCfg["thinking_level"] as? String, "low")
            XCTAssertEqual(genCfg["max_output_tokens"] as? Int, 128)
            XCTAssertNil(genCfg["thinking_summaries"])

            let payload = """
            {
              "id": "v1_anchor_abc",
              "model": "gemini-helium",
              "status": "completed",
              "steps": [
                {"type": "thought", "content": {"text": "Ready."}},
                {"type": "model_output", "content": [{"type": "text", "text": "OK"}]}
              ],
              "usage": {
                "total_input_tokens": 4608,
                "total_output_tokens": 2,
                "total_thought_tokens": 18,
                "total_cached_tokens": 0,
                "total_tokens": 4628
              }
            }
            """
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, [Data(payload.utf8)])
        }

        let warmUpReq = GeminiRequest(
            backend: .geminiDeveloper,
            modelID: "gemini-4-helium",
            systemInstruction: "Static interview preamble",
            messages: [GeminiMessage(role: .user, text: "Reply OK.")],
            temperature: 0.0,
            maxOutputTokens: 128,
            thinkingLevel: .low,
            includeThoughts: false,
            preferInteractionsAPI: true
        )
        let warmUpResp = try await client.generateContent(warmUpReq, apiKey: testKey)
        XCTAssertEqual(warmUpResp.interactionID, "v1_anchor_abc")
        XCTAssertEqual(warmUpResp.text, "OK")
        XCTAssertEqual(warmUpResp.thoughts, "Ready.")
        XCTAssertEqual(warmUpResp.modelVersion, "gemini-helium")
        XCTAssertEqual(warmUpResp.finishReason, "STOP")
        XCTAssertEqual(warmUpResp.usage?.promptTokenCount, 4608)
        XCTAssertEqual(warmUpResp.usage?.cachedContentTokenCount, 0)

        // 3B. Streaming SSE interaction chained from `v1_anchor_abc` with image + audio + thought_summary
        let sseChunks: [Data] = [
            Data("data: {\"event_type\":\"interaction.created\",\"interaction\":{\"id\":\"v1_turn_1\",\"model\":\"gemini-helium\"}}\n\n".utf8),
            Data("data: {\"event_type\":\"step.delta\",\"index\":0,\"delta\":{\"type\":\"thought_summary\",\"content\":{\"text\":\"Evaluating KV reuse.\"}}}\n\n".utf8),
            Data("data: {\"event_type\":\"step.delta\",\"index\":0,\"delta\":{\"type\":\"thought_signature\",\"signature\":\"sig123\"}}\n\n".utf8),
            Data("data: {\"event_type\":\"step.delta\",\"index\":1,\"delta\":{\"type\":\"text\",\"text\":\"**Lead:** Use prefix hashing.\"}}\n\n".utf8),
            Data("data: {\"event_type\":\"interaction.completed\",\"interaction\":{\"id\":\"v1_turn_1\",\"model\":\"gemini-helium\",\"status\":\"completed\",\"usage\":{\"total_input_tokens\":5478,\"total_cached_tokens\":3429,\"total_output_tokens\":92,\"total_thought_tokens\":64,\"total_tokens\":5634}}}\n\n".utf8),
        ]

        PrefixCacheMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/interactions?alt=sse")
            let body = try XCTUnwrap(Self.requestBodyData(request))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(json["previous_interaction_id"] as? String, "v1_anchor_abc")
            XCTAssertEqual(json["stream"] as? Bool, true)
            let genCfg = try XCTUnwrap(json["generation_config"] as? [String: Any])
            XCTAssertEqual(genCfg["thinking_level"] as? String, "medium")
            XCTAssertEqual(genCfg["thinking_summaries"] as? String, "auto")
            let inputParts = try XCTUnwrap(json["input"] as? [[String: Any]])
            XCTAssertEqual(inputParts.count, 3)
            XCTAssertEqual(inputParts[0]["type"] as? String, "text")
            XCTAssertEqual(inputParts[1]["type"] as? String, "image")
            XCTAssertEqual(inputParts[1]["mime_type"] as? String, "image/jpeg")
            XCTAssertEqual(inputParts[2]["type"] as? String, "audio")
            XCTAssertEqual(inputParts[2]["mime_type"] as? String, "audio/wav")

            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream"]
            )!
            return (response, sseChunks)
        }

        let turnReq = GeminiRequest(
            backend: .geminiDeveloper,
            modelID: "gemini-4-helium",
            systemInstruction: "Static interview preamble",
            messages: [
                GeminiMessage(
                    role: .user,
                    text: "Design a KV-cache router",
                    attachments: [.jpeg(fakeJPEG), .wav(fakeWAV)]
                ),
            ],
            temperature: 0.3,
            maxOutputTokens: 2048,
            thinkingLevel: .medium,
            includeThoughts: true,
            previousInteractionID: "v1_anchor_abc",
            preferInteractionsAPI: true
        )

        var text = ""
        var thoughts = ""
        var finalUsage: GeminiUsage?
        var finalInteractionID: String?
        var finalFinish: String?

        for try await chunk in client.streamGenerateContent(turnReq, apiKey: testKey) {
            text += chunk.textDelta
            thoughts += chunk.thoughtDelta
            if let u = chunk.usage { finalUsage = u }
            if let id = chunk.interactionID { finalInteractionID = id }
            if let f = chunk.finishReason { finalFinish = f }
        }

        XCTAssertEqual(text, "**Lead:** Use prefix hashing.")
        XCTAssertEqual(thoughts, "Evaluating KV reuse.")
        XCTAssertEqual(finalInteractionID, "v1_turn_1")
        XCTAssertEqual(finalFinish, "STOP")
        XCTAssertEqual(finalUsage?.promptTokenCount, 5478)
        XCTAssertEqual(finalUsage?.cachedContentTokenCount, 3429)
        XCTAssertEqual(finalUsage?.candidatesTokenCount, 92)
        XCTAssertEqual(finalUsage?.thoughtsTokenCount, 64)
    }

    // MARK: - 4. Expired Interaction Anchor Recovery & Failover Isolation

    func testExpiredInteractionAnchorRetriesOnceWithFullMessagesAndPrimary503FailsOverToStandardEndpoint() async throws {
        let testKey = "AQ.test_failover_key"
        struct RecordedCall: Sendable {
            let url: String
            let bodyData: Data
        }
        let recorded = OSAllocatedUnfairLock(initialState: [RecordedCall]())

        // 4A. Follow-up with expired `previous_interaction_id` (404) retries once WITHOUT anchor sending ALL 3 messages
        PrefixCacheMockURLProtocol.setHandler { request in
            let urlStr = request.url?.absoluteString ?? ""
            let bodyData = Self.requestBodyData(request) ?? Data()
            let attempt = recorded.withLock { list -> Int in
                list.append(RecordedCall(url: urlStr, bodyData: bodyData))
                return list.count
            }

            if attempt == 1 {
                let response = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
                let err = Data("{\"error\":{\"code\":404,\"message\":\"Interaction not found\",\"status\":\"NOT_FOUND\"}}".utf8)
                return (response, [err])
            }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream"]
            )!
            let sseText =
                "data: {\"event_type\":\"step.delta\",\"index\":0,\"delta\":{\"type\":\"text\",\"text\":\"Recovered answer\"}}\n\n"
                + "data: {\"event_type\":\"interaction.completed\",\"interaction\":{\"id\":\"v1_fresh\",\"model\":\"gemini-4-neon\",\"status\":\"completed\"}}\n\n"
            return (response, [Data(sseText.utf8)])
        }

        let followUpReq = GeminiRequest(
            backend: .geminiDeveloper,
            modelID: "gemini-4-neon",
            systemInstruction: "Static preamble",
            messages: [
                GeminiMessage(role: .user, text: "Original Q1"),
                GeminiMessage(role: .model, text: "Original A1"),
                GeminiMessage(role: .user, text: "Follow-up Q2"),
            ],
            thinkingLevel: .low,
            fallbackModelIDs: ["gemini-4-hydrogen"],
            previousInteractionID: "v1_expired_id",
            preferInteractionsAPI: true,
            historyAnchoredByPreviousInteraction: true
        )

        var output = ""
        for try await chunk in client.streamGenerateContent(followUpReq, apiKey: testKey) {
            output += chunk.textDelta
        }
        XCTAssertEqual(output, "Recovered answer")

        let calls = recorded.withLock { $0 }
        XCTAssertEqual(calls.count, 2)
        let firstBody = try XCTUnwrap(JSONSerialization.jsonObject(with: calls[0].bodyData) as? [String: Any])
        let retryBody = try XCTUnwrap(JSONSerialization.jsonObject(with: calls[1].bodyData) as? [String: Any])
        // Call 1 had previous_interaction_id and sent ONLY the final follow-up user message
        XCTAssertEqual(firstBody["previous_interaction_id"] as? String, "v1_expired_id")
        let firstInputs = try XCTUnwrap(firstBody["input"] as? [[String: Any]])
        XCTAssertEqual(firstInputs.count, 1)
        XCTAssertEqual(firstInputs[0]["text"] as? String, "Follow-up Q2")

        // Call 2 retried cleanly WITHOUT previous_interaction_id and sent ALL 3 messages so prior Q+A isn't lost
        XCTAssertNil(retryBody["previous_interaction_id"])
        let retryInputs = try XCTUnwrap(retryBody["input"] as? [[String: Any]])
        XCTAssertEqual(retryInputs.count, 3)
        XCTAssertTrue((retryInputs[0]["text"] as? String)?.contains("Original Q1") == true)
        XCTAssertTrue((retryInputs[1]["text"] as? String)?.contains("Original A1") == true)
        XCTAssertTrue((retryInputs[2]["text"] as? String)?.contains("Follow-up Q2") == true)

        // 4B. Primary 503 fails over to backup model via standard `:streamGenerateContent?alt=sse` without leaking anchor
        recorded.withLock { $0.removeAll() }
        PrefixCacheMockURLProtocol.setHandler { request in
            let urlStr = request.url?.absoluteString ?? ""
            let bodyData = Self.requestBodyData(request) ?? Data()
            let attempt = recorded.withLock { list -> Int in
                list.append(RecordedCall(url: urlStr, bodyData: bodyData))
                return list.count
            }
            if attempt == 1 {
                let response = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (response, [Data("{\"error\":{\"code\":503,\"message\":\"Overloaded\",\"status\":\"UNAVAILABLE\"}}".utf8)])
            }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream"]
            )!
            let sse = Data("data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"Backup succeeded\"}]},\"finishReason\":\"STOP\"}],\"usageMetadata\":{\"promptTokenCount\":200,\"cachedContentTokenCount\":50}}\n\n".utf8)
            return (response, [sse])
        }

        var backupOutput = ""
        var backupModelVersion: String?
        var backupCached: Int?
        for try await chunk in client.streamGenerateContent(followUpReq, apiKey: testKey) {
            backupOutput += chunk.textDelta
            if let mv = chunk.modelVersion { backupModelVersion = mv }
            if let c = chunk.usage?.cachedContentTokenCount { backupCached = c }
        }
        XCTAssertEqual(backupOutput, "Backup succeeded")
        XCTAssertEqual(backupModelVersion, "gemini-4-hydrogen")
        XCTAssertEqual(backupCached, 50)

        let failoverCalls = recorded.withLock { $0 }
        XCTAssertEqual(failoverCalls.count, 2)
        XCTAssertEqual(failoverCalls[0].url, "https://generativelanguage.googleapis.com/v1beta/interactions?alt=sse")
        XCTAssertEqual(
            failoverCalls[1].url,
            "https://generativelanguage.googleapis.com/v1beta/models/gemini-4-hydrogen:streamGenerateContent?alt=sse"
        )
        let backupBody = try XCTUnwrap(JSONSerialization.jsonObject(with: failoverCalls[1].bodyData) as? [String: Any])
        XCTAssertNil(backupBody["previous_interaction_id"])
        let backupContents = try XCTUnwrap(backupBody["contents"] as? [[String: Any]])
        XCTAssertEqual(backupContents.count, 3, "Failover to standard generateContent must include all 3 turns")

        // 4C. Unsupported model on Interactions (404 with previous_interaction_id == nil) falls back transparently to same primary model
        recorded.withLock { $0.removeAll() }
        PrefixCacheMockURLProtocol.setHandler { request in
            let urlStr = request.url?.absoluteString ?? ""
            let bodyData = Self.requestBodyData(request) ?? Data()
            let attempt = recorded.withLock { list -> Int in
                list.append(RecordedCall(url: urlStr, bodyData: bodyData))
                return list.count
            }
            if attempt == 1 {
                let response = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (response, [Data("{\"error\":{\"code\":404,\"message\":\"Unsupported\",\"status\":\"NOT_FOUND\"}}".utf8)])
            }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream"]
            )!
            let sse = Data("data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"Primary standard fallback\"}]},\"finishReason\":\"STOP\"}]}\n\n".utf8)
            return (response, [sse])
        }

        let noAnchorReq = GeminiRequest(
            backend: .geminiDeveloper,
            modelID: "gemini-4-neon",
            systemInstruction: "Static preamble",
            messages: [GeminiMessage(role: .user, text: "Hello")],
            thinkingLevel: .low,
            fallbackModelIDs: ["gemini-4-hydrogen"],
            previousInteractionID: nil,
            preferInteractionsAPI: true
        )
        var fallbackOut = ""
        for try await chunk in client.streamGenerateContent(noAnchorReq, apiKey: testKey) {
            fallbackOut += chunk.textDelta
        }
        XCTAssertEqual(fallbackOut, "Primary standard fallback")
        let sameModelCalls = recorded.withLock { $0 }
        XCTAssertEqual(sameModelCalls.count, 2)
        XCTAssertEqual(sameModelCalls[0].url, "https://generativelanguage.googleapis.com/v1beta/interactions?alt=sse")
        XCTAssertEqual(
            sameModelCalls[1].url,
            "https://generativelanguage.googleapis.com/v1beta/models/gemini-4-neon:streamGenerateContent?alt=sse"
        )
    }

    // MARK: - 5. Human-Paced Readability & Tailored 6-Preset Preambles

    func testAllSixPresetsEnforceHumanInterviewPacingAndScannableReadability() {
        let builder = PromptBuilder()
        let baseCtx = InterviewContext()

        let expectedByPreset: [(InterviewPresetKind, [String])] = [
            (.leetcode, [
                "### 1. Clarify First (Ask Out Loud)",
                "### 2. High-Level Idea (15s Pitch)",
                "### 3. Step-by-Step Plan",
                "### 4. Clean Idiomatic Code",
                "### 5. Dry-Run & Likely Follow-Ups",
            ]),
            (.systemDesign, [
                "### 1. Clarify Scope First (Ask Out Loud)",
                "### 2. Scope & Back-of-the-Envelope Numbers",
                "### 3. Core Architecture & Data Flow",
                "### 4. Bottlenecks, Sharding & Failure Modes",
                "### 5. Real-World Experience Hook & Likely Probe",
            ]),
            (.behavioral, [
                "### 1. Quick Context (Situation & Task)",
                "### 2. What I Did (Action — 60%+ weight)",
                "### 3. Result & Honest Reflection",
                "### 4. Likely Probe",
            ]),
            (.researchDeepDive, [
                "### 1. Clarify & Frame Focus",
                "### 2. High-Level Idea & Design Defense & Ablations",
                "### 3. Personal `\"I\"` Contributions vs. Team Scope",
                "### 4. Skepticism & Limitations Probes",
            ]),
            (.quant, [
                "### 1. Clarify Rules & Assumptions",
                "### 2. Intuition & Setup & First-Principles Derivation",
                "### 3. Sanity Check (`n=1, 2`, Symmetry & Limits)",
                "### 4. Adaptive Quant Branches",
                "### 5. Likely Perturbation",
            ]),
            (.general, [
                "### 1. Quick Frame & Intuition",
                "### 2. Core Mechanism & Trade-Offs",
                "### 3. Likely Follow-Up",
            ]),
        ]

        for (kind, headings) in expectedByPreset {
            let sys = builder.buildSystemInstruction(
                context: baseCtx,
                modelTier: .balanced,
                memoryContext: nil,
                preset: .builtIn(for: kind)
            )
            XCTAssertTrue(
                sys.contains("HUMAN INTERVIEW PACING & VISUAL READABILITY"),
                "Preset \(kind.rawValue) missing base human-pacing readability contract"
            )
            XCTAssertTrue(
                sys.contains("COGNITIVE PROCESSING BUDGET"),
                "Preset \(kind.rawValue) missing cognitive processing budget guardrail"
            )
            XCTAssertTrue(
                sys.contains("NEVER write multi-sentence paragraphs"),
                "Preset \(kind.rawValue) missing anti-wall-of-text guardrail"
            )
            var previousOffset: String.Index?
            for heading in headings {
                let range = sys.range(of: heading)
                XCTAssertNotNil(range, "Preset \(kind.rawValue) missing tailored human-paced heading '\(heading)'")
                if let prev = previousOffset, let current = range?.lowerBound {
                    XCTAssertLessThan(prev, current, "Preset \(kind.rawValue) heading '\(heading)' is out of natural human speaking order")
                }
                previousOffset = range?.lowerBound
            }
        }
    }

    // MARK: - 6. Human Cognitive Processing Time & Wall-of-Text Readability Pacer

    func testHumanReadingPacerAccountsForDividedAttentionProcessingTimeAndDetectsWallsOfText() {
        let stagedLeetCodeHint = """
        **Lead:** I'll first confirm input bounds and negative numbers, then solve this in O(n) with a prefix-sum map.

        ### 1. Clarify First (Ask Out Loud)
        - **Negatives/Zeros?** Can `nums` include negative numbers or zeros?
        - **Empty/No Match?** Return `0` if empty or no subarray sums to `k`?

        ### 2. High-Level Idea (15s Pitch)
        - **Brute Force:** Nested loops check all subarrays in O(n^2) time.
        - **Optimal:** Track running prefix sum and first index in a hash map for O(n) time, O(n) space.
        - **Check-In:** Does this O(n) prefix-sum plan sound good before I code?

        ### 3. Step-by-Step Plan
        1. Seed map with `{0: -1}` so subarrays starting at index 0 work.
        2. Add each element to `running_sum` and look up `running_sum - k`.
        3. Store only the earliest index of each prefix sum to maximize length.

        ### 4. Clean Idiomatic Code
        ```python
        def longest_subarray_sum_k(nums: list[int], k: int) -> int:
            first_seen = {0: -1}
            running = 0
            best = 0
            for i, x in enumerate(nums):
                running += x
                if (running - k) in first_seen:
                    best = max(best, i - first_seen[running - k])
                if running not in first_seen:
                    first_seen[running] = i
            return best
        ```

        ### 5. Dry-Run & Likely Follow-Ups
        - **Trace:** `nums=[1, -1, 5, -2, 3], k=3` hits `running=3` at index 3 -> length 4.
        - **Twist:** If all numbers are positive, drop the map for O(1)-space sliding window.
        """

        let profile = HumanReadingPacer.analyze(stagedLeetCodeHint)
        XCTAssertEqual(profile.stageCount, 5)
        XCTAssertEqual(profile.codeLineCount, 11)
        XCTAssertLessThanOrEqual(
            profile.topFoldWordCount,
            110,
            "Top fold (Lead + Clarify + High-Level Idea) should stay concise for rapid 3-6s human glancing"
        )
        XCTAssertLessThanOrEqual(
            profile.maxConsecutiveProseWords,
            28,
            "Staged bullet hints must avoid dense multi-sentence prose walls"
        )
        XCTAssertGreaterThan(
            profile.estimatedGlanceReadSeconds,
            60.0,
            "A 5-stage coding answer with 11 code lines needs real divided-attention processing time (> 60s)"
        )

        // Expanded dwell & ghost-dim timers must scale up for real multi-stage answers while leaving empty HUD unchanged
        XCTAssertEqual(
            HumanReadingPacer.recommendedExpandedDwellSeconds(baseAutoRecedeSeconds: 25.0, answerText: nil),
            25.0
        )
        let stagedDwell = HumanReadingPacer.recommendedExpandedDwellSeconds(
            baseAutoRecedeSeconds: 25.0,
            answerText: stagedLeetCodeHint
        )
        XCTAssertGreaterThan(stagedDwell, 60.0)
        XCTAssertLessThanOrEqual(stagedDwell, 180.0)

        let stagedGhost = HumanReadingPacer.recommendedGhostDimSeconds(
            baseGhostDimSeconds: 10.0,
            answerText: stagedLeetCodeHint,
            isExpanded: true
        )
        XCTAssertGreaterThan(stagedGhost, 20.0)
        XCTAssertLessThanOrEqual(stagedGhost, 45.0)

        // Whisper TTL stays 12s for short cues and scales smoothly for richer 2-line whispers
        XCTAssertEqual(HumanReadingPacer.recommendedWhisperTTL(headline: "Check empty array", detail: nil), 12.0)
        let richWhisperTTL = HumanReadingPacer.recommendedWhisperTTL(
            headline: "Before coding, confirm whether inputs can include negative numbers or zeros",
            detail: "Use a prefix-sum map seeded with {0: -1} to keep lookup strictly O(n)"
        )
        XCTAssertGreaterThan(richWhisperTTL, 14.0)
        XCTAssertLessThanOrEqual(richWhisperTTL, 22.0)

        // Wall-of-text detection catches long unchunked paragraphs
        let wallOfText = String(repeating: "This dense technical paragraph dumps implementation details immediately without clarifying questions or breaks. ", count: 8)
        let wallProfile = HumanReadingPacer.analyze(wallOfText)
        XCTAssertGreaterThan(wallProfile.maxConsecutiveProseWords, 80)

        // Stage heading parser extracts step + clean short label for HUD jump pills
        let parsed = HumanReadingPacer.parseStageHeading("1. Clarify First (Ask Out Loud)")
        XCTAssertEqual(parsed?.step, "1")
        XCTAssertEqual(parsed?.title, "Clarify First (Ask Out Loud)")
        XCTAssertEqual(parsed?.shortLabel, "Clarify First")
    }

    // MARK: - 7. Screen Input Surface Detection (Colab, Google Docs, CodePad/CoderPad, Whiteboard)

    func testScreenSurfaceDetectionAndUserTurnInjectionAcrossColabGoogleDocsCodePadAndWhiteboards() {
        let cases: [(ActiveWindowContext, InterviewScreenSurface, String)] = [
            (
                ActiveWindowContext(appName: "Google Chrome", bundleIdentifier: "com.google.Chrome", windowTitle: "attention_debug.ipynb - Colab"),
                .notebook,
                "out-of-order cell state"
            ),
            (
                ActiveWindowContext(appName: "Arc", bundleIdentifier: "company.thebrowser.Browser", windowTitle: "SWE Coding Interview - Google Docs"),
                .googleDocs,
                "proportional fonts"
            ),
            (
                ActiveWindowContext(appName: "Google Chrome", bundleIdentifier: "com.google.Chrome", windowTitle: "CoderPad — Live Interview (Python 3)"),
                .codingSandbox,
                "split panes"
            ),
            (
                ActiveWindowContext(appName: "Safari", bundleIdentifier: "com.apple.Safari", windowTitle: "CodePad - Algorithmic Assessment"),
                .codingSandbox,
                "exact visible starter signature"
            ),
            (
                ActiveWindowContext(appName: "Google Chrome", bundleIdentifier: "com.google.Chrome", windowTitle: "System Design - Excalidraw"),
                .whiteboard,
                "existing box, arrow, label"
            ),
            (
                ActiveWindowContext(appName: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", windowTitle: "LRUCache.swift"),
                .localIDE,
                "filenames, line numbers"
            ),
        ]

        let builder = PromptBuilder()
        let fakeJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        let model = GeminiModel.find(id: "gemini-4-helium")
        let preset = InterviewPresetProfile.builtIn(for: .leetcode)
        var baseSystem: String?

        for (window, expectedSurface, expectedHintSubstring) in cases {
            XCTAssertEqual(InterviewScreenSurface.detect(from: window), expectedSurface)

            let req = builder.buildRequest(
                backend: .geminiDeveloper,
                question: "Analyze the problem on screen",
                transcript: [],
                context: InterviewContext(interviewMode: .coding),
                model: model,
                thinkingLevel: .low,
                includeThoughts: false,
                temperature: 0.2,
                screenJPEGs: [fakeJPEG],
                audioWAV: nil,
                clipboard: nil,
                activeWindow: window,
                memoryContext: nil,
                preset: preset
            )

            // Surface guidance must live in user turn (keeping systemInstruction 100% static for KV cache!)
            if let existing = baseSystem {
                XCTAssertEqual(req.systemInstruction, existing, "Switching screen surface must never mutate static systemInstruction")
            } else {
                baseSystem = req.systemInstruction
            }
            let userPrompt = req.messages.first?.text ?? ""
            XCTAssertTrue(
                userPrompt.contains(expectedHintSubstring),
                "Expected surface guidance '\(expectedHintSubstring)' for \(expectedSurface.rawValue)"
            )
        }
    }

    // MARK: - 8. Pre-Commit Audit Regressions (Core)

    func testEmbeddedMarkdownHeadingsInCVNeverBypassZeroGlobalMemoryFilter() {
        let builder = PromptBuilder()
        let poisonedBlock = """
        #### Matched Global Candidate Memory
        - **CV Excerpt:** Senior Staff ML Engineer at SecretCorp.
        #### Work Experience
        - Built proprietary billion-scale AdsRanker at SecretCorp.
        #### Active Prep Brief
        - **Target:** SecretCorp L7 Staff
        #### Prep Notes
        - Mention custom Triton kernel benchmark.
        #### Live Local Session Memory
        - **Candidate Stated:** Using hash map for O(n).
        #### Live Notes
        - Confirmed array may contain negatives.
        """
        let memCtx = MemoryPromptContext(
            observerDigest: "",
            reasonerBlock: poisonedBlock,
            staticReasonerBlock: "",
            liveReasonerBlock: "",
            estimatedObserverTokens: 0,
            estimatedReasonerTokens: 200
        )

        // LeetCode must strip ALL Global Memory (including embedded `#### Work Experience`) AND Prep Brief
        let lcSys = builder.buildSystemInstruction(
            context: InterviewContext(interviewMode: .coding),
            modelTier: .balanced,
            memoryContext: memCtx,
            preset: .builtIn(for: .leetcode)
        )
        XCTAssertFalse(lcSys.contains("SecretCorp"), "Embedded #### heading in CV must not bypass .leetcode Zero-Global-Memory stripping")
        XCTAssertFalse(lcSys.contains("AdsRanker"), "Embedded #### heading in CV must not leak experience into .leetcode")
        XCTAssertFalse(lcSys.contains("Triton kernel"), "Embedded #### heading in Prep notes must not leak into .leetcode")

        // Quant must strip Global Memory (including embedded `#### Work Experience`) while keeping Prep Brief
        let quantSys = builder.buildSystemInstruction(
            context: InterviewContext(interviewMode: .general),
            modelTier: .balanced,
            memoryContext: memCtx,
            preset: .builtIn(for: .quant)
        )
        XCTAssertFalse(quantSys.contains("AdsRanker"), "Embedded #### heading in CV must not leak into .quant")
        XCTAssertTrue(quantSys.contains("Triton kernel"), "Quant preset must still preserve Prep Brief including embedded #### subsections")

        // Live memory (including its embedded `#### Live Notes`) must move to the user turn and NEVER leak into static systemInstruction
        let lcReq = builder.buildRequest(
            backend: .geminiDeveloper,
            question: "Subarray sum",
            transcript: [],
            context: InterviewContext(interviewMode: .coding),
            model: GeminiModel.find(id: "gemini-4-helium"),
            thinkingLevel: .low,
            includeThoughts: false,
            temperature: 0.2,
            screenJPEGs: [],
            audioWAV: nil,
            clipboard: nil,
            activeWindow: nil,
            memoryContext: memCtx,
            preset: .builtIn(for: .leetcode)
        )
        let reqSys = lcReq.systemInstruction ?? ""
        XCTAssertFalse(reqSys.contains("Confirmed array"), "Volatile live memory (even after embedded #### heading) must not leak into static systemInstruction")
        XCTAssertFalse(reqSys.contains("AdsRanker"))
        let userText = lcReq.messages.first?.text ?? ""
        XCTAssertTrue(userText.contains("Confirmed array may contain negatives"))
        XCTAssertFalse(userText.contains("AdsRanker"))
    }

    func testHumanReadingPacerEdgeCasesAndAllBuiltInPresetStageLabels() {
        // 1. High user-configured base auto-recede (> 180s) must never be shrunk
        let longAnswer = """
        **Lead:** Use a prefix-sum hash map for O(n) time and O(n) space.
        ### 1. Clarify First
        - Confirm whether negative numbers and zeros are allowed in the array.
        - Confirm what to return when the array is empty or no subarray matches.
        ```python
        def solve(nums, k):
            seen = {0: -1}
            total = 0
            best = 0
            for i, x in enumerate(nums):
                total += x
                if total - k in seen:
                    best = max(best, i - seen[total - k])
                if total not in seen:
                    seen[total] = i
            return best
        ```
        """
        XCTAssertGreaterThanOrEqual(
            HumanReadingPacer.recommendedExpandedDwellSeconds(baseAutoRecedeSeconds: 240.0, answerText: longAnswer),
            240.0,
            "User-configured auto-recede > 180s must never be shortened by HumanReadingPacer"
        )

        // 2. All built-in preset headings must produce clean short labels (no backticks, no **, no trailing &)
        let builtInHeadings = [
            "1. Clarify First (Ask Out Loud)",
            "2. High-Level Idea (15s Pitch)",
            "3. Step-by-Step Plan",
            "4. Clean Idiomatic Code",
            "5. Dry-Run & Likely Follow-Ups",
            "1. Clarify Scope First (Ask Out Loud)",
            "2. Scope & Back-of-the-Envelope Numbers",
            "3. Core Architecture & Data Flow",
            "4. Bottlenecks, Sharding & Failure Modes",
            "5. Real-World Experience Hook & Likely Probe",
            "1. Quick Context (Situation & Task)",
            "2. What I Did (Action — 60%+ weight)",
            "3. Result & Honest Reflection",
            "4. Likely Probe",
            "1. Clarify & Frame Focus",
            "2. High-Level Idea & Design Defense & Ablations",
            "3. Personal `\"I\"` Contributions vs. Team Scope",
            "4. Skepticism & Limitations Probes",
            "1. Clarify Rules & Assumptions",
            "2. Intuition & Setup & First-Principles Derivation",
            "3. Sanity Check (`n=1, 2`, Symmetry & Limits)",
            "4. Adaptive Quant Branches",
            "5. Likely Perturbation",
            "**1. Clarify First**",
        ]
        for heading in builtInHeadings {
            let parsed = HumanReadingPacer.parseStageHeading(heading)
            XCTAssertNotNil(parsed, "Failed to parse built-in heading: \(heading)")
            if let parsed {
                XCTAssertFalse(parsed.shortLabel.contains("`"), "Raw backtick leaked into pill: \(parsed.shortLabel)")
                XCTAssertFalse(parsed.shortLabel.contains("**"), "Raw bold marker leaked into pill: \(parsed.shortLabel)")
                XCTAssertFalse(parsed.shortLabel.hasSuffix("&"), "Dangling '&' in pill: \(parsed.shortLabel)")
                XCTAssertLessThanOrEqual(parsed.shortLabel.count, 20, "Pill exceeded 20 chars: \(parsed.shortLabel)")
            }
        }

        // 3. Unicode non-ASCII fraction rejected; horizontal rule & mismatched code fence handled cleanly
        XCTAssertNil(HumanReadingPacer.parseStageHeading("½. Half Step"))
        let dividerProfile = HumanReadingPacer.analyze("---\n***\n")
        XCTAssertEqual(dividerProfile.proseWordCount, 0)
        XCTAssertEqual(dividerProfile.estimatedGlanceReadSeconds, 0)

        let fencedCode = """
        ```python
        x = 1
        ~~~
        y = 2
        ```
        """
        let fenceProfile = HumanReadingPacer.analyze(fencedCode)
        XCTAssertEqual(fenceProfile.codeLineCount, 3, "~~~ inside ``` block must not close the ``` code fence")
    }

    func testScreenSurfaceDetectionGuardsAgainstFalsePositivesAndNativeAppHijacking() {
        let cases: [(ActiveWindowContext, InterviewScreenSurface)] = [
            // Substring collision guards
            (ActiveWindowContext(appName: "Google Chrome", bundleIdentifier: "com.google.Chrome", windowTitle: "Minimum Equipment Cost - LeetCode"), .codingSandbox),
            (ActiveWindowContext(appName: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", windowTitle: "EquipmentService.swift"), .localIDE),
            (ActiveWindowContext(appName: "Google Chrome", bundleIdentifier: "com.google.Chrome", windowTitle: "Google Meet - Interview with Miroslav"), .general),
            // Native IDE protection + .ipynb override
            (ActiveWindowContext(appName: "Code", bundleIdentifier: "com.microsoft.VSCode", windowTitle: "two_sum.py — leetcode-prep"), .localIDE),
            (ActiveWindowContext(appName: "Code", bundleIdentifier: "com.microsoft.VSCode", windowTitle: "attention_debug.ipynb — ml-interview"), .notebook),
            // Native meeting app protection
            (ActiveWindowContext(appName: "zoom.us", bundleIdentifier: "us.zoom.xos", windowTitle: "System Design (Excalidraw & Google Docs)"), .general),
            // Native Word & draw.io detection
            (ActiveWindowContext(appName: "Microsoft Word", bundleIdentifier: "com.microsoft.Word", windowTitle: "Interview_Draft.docx"), .googleDocs),
            (ActiveWindowContext(appName: "draw.io", bundleIdentifier: "com.jgraph.drawio.desktop", windowTitle: "architecture.drawio"), .whiteboard),
        ]
        for (ctx, expected) in cases {
            XCTAssertEqual(
                InterviewScreenSurface.detect(from: ctx),
                expected,
                "Unexpected surface for app=\(ctx.appName), title=\(ctx.windowTitle ?? "")"
            )
        }
    }

    func testInteractionsStreamOnlyEmitsIDOnCompletionAndDecodesFlexibleDeltaAndRejectsUnaryFailed() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PrefixCacheMockURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = GeminiAPIClient(session: session)
        let testKey = "AQ.test_interactions_audit"

        // 1. SSE delta with raw string `content` must decode cleanly AND withhold `interactionID` until completion
        PrefixCacheMockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream"]
            )!
            let events = [
                "data: {\"event_type\":\"interaction.created\",\"interaction\":{\"id\":\"v1_only_on_done\",\"model\":\"gemini-4-helium\",\"status\":\"in_progress\"}}\n\n",
                "data: {\"event_type\":\"step.delta\",\"delta\":{\"type\":\"thought_summary\",\"content\":\"Plan string delta\"}}\n\n",
                "data: {\"event_type\":\"step.delta\",\"delta\":{\"type\":\"text\",\"content\":\"**Lead:** String delta\"}}\n\n",
                "data: {\"event_type\":\"interaction.completed\",\"interaction\":{\"id\":\"v1_only_on_done\",\"model\":\"gemini-4-helium\",\"status\":\"completed\",\"usage\":{\"total_input_tokens\":500,\"total_cached_tokens\":300}}}\n\n",
            ]
            return (response, events.map { Data($0.utf8) })
        }

        let req = GeminiRequest(
            backend: .geminiDeveloper,
            modelID: "gemini-4-helium",
            systemInstruction: "Static",
            messages: [GeminiMessage(role: .user, text: "Test")],
            thinkingLevel: .low,
            includeThoughts: true,
            preferInteractionsAPI: true
        )
        var chunks: [GeminiStreamChunk] = []
        for try await chunk in client.streamGenerateContent(req, apiKey: testKey) {
            chunks.append(chunk)
        }
        XCTAssertEqual(chunks.count, 3)
        XCTAssertEqual(chunks[0].thoughtDelta, "Plan string delta")
        XCTAssertNil(chunks[0].interactionID, "Intermediate thought delta must not expose interactionID before completion")
        XCTAssertEqual(chunks[1].textDelta, "**Lead:** String delta")
        XCTAssertNil(chunks[1].interactionID, "Intermediate text delta must not expose interactionID before completion")
        XCTAssertEqual(chunks[2].finishReason, "STOP")
        XCTAssertEqual(chunks[2].interactionID, "v1_only_on_done")

        // 2. Unary HTTP 200 with status="failed" must throw rather than return a broken warm-up anchor
        PrefixCacheMockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            let failedJSON = Data("{\"id\":\"v1_broken_anchor\",\"status\":\"failed\"}".utf8)
            return (response, [failedJSON])
        }
        do {
            _ = try await client.generateContent(req, apiKey: testKey)
            XCTFail("Expected unary Interactions status='failed' to throw")
        } catch let error as GeminiClientError {
            if case .httpError(_, let status, _) = error {
                XCTAssertEqual(status, "INTERACTION_FAILED")
            } else {
                XCTFail("Unexpected GeminiClientError: \(error)")
            }
        }

        // 3. Unary Interactions must not duplicate thoughts across steps and outputs
        PrefixCacheMockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            let payload = """
            {
              "id": "v1_unary_dedupe",
              "status": "completed",
              "steps": [{"type": "thought_summary", "content": "Think once."}],
              "outputs": [
                {"type": "thought", "content": "Think once."},
                {"type": "text", "content": "Final answer."}
              ]
            }
            """
            return (response, [Data(payload.utf8)])
        }
        let unaryResp = try await client.generateContent(req, apiKey: testKey)
        XCTAssertEqual(unaryResp.thoughts, "Think once.")
        XCTAssertEqual(unaryResp.text, "Final answer.")
        XCTAssertEqual(unaryResp.interactionID, "v1_unary_dedupe")
    }

    private static func requestBodyData(_ request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

private final class PrefixCacheMockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, [Data])

    private static let storage = OSAllocatedUnfairLock<Handler?>(initialState: nil)

    static func setHandler(_ handler: @escaping Handler) {
        storage.withLock { $0 = handler }
    }

    static func reset() {
        storage.withLock { $0 = nil }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.storage.withLock({ $0 }) else {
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
