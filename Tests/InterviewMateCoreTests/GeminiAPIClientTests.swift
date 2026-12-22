import Foundation
import XCTest
@testable import InterviewMateCore

final class GeminiAPIClientTests: XCTestCase {
    private var session: URLSession!
    private var client: GeminiAPIClient!

    override func setUp() {
        super.setUp()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        session = URLSession(configuration: config)
        client = GeminiAPIClient(session: session)
    }

    override func tearDown() {
        MockURLProtocol.reset()
        session.invalidateAndCancel()
        session = nil
        client = nil
        super.tearDown()
    }

    // MARK: - SSELineParser Edge Cases

    func testSSELineParserHandlesChunkedUTF8MultiLineDataAndKeepalives() {
        var parser = SSELineParser()
        let raw = "\u{FEFF}: keepalive\r\ndata: {\"a\": \"héllo 🚀\"}\r\n\r\n"
            + "event: message\n"
            + "data: line1\n"
            + "data: line2\n\n"
            + "data: trailing-without-final-blank"

        // Feed 1 byte at a time to stress-test multi-byte UTF-8 and CRLF splitting across chunks.
        var collected: [String] = []
        for byte in Data(raw.utf8) {
            collected.append(contentsOf: parser.append(Data([byte])))
        }
        collected.append(contentsOf: parser.finish())

        XCTAssertEqual(
            collected,
            [
                "{\"a\": \"héllo 🚀\"}",
                "line1\nline2",
                "trailing-without-final-blank",
            ]
        )
    }

    // MARK: - SSE Streaming, Thought vs Text Separation & Header Auth

    func testStreamGenerateContentSeparatesThoughtsFromTextAndUsesHeaderAuth() async throws {
        let testKey = "AQ.test_secret_key_do_not_leak"
        let sseChunks: [Data] = [
            Data(": ping\n\n".utf8),
            Data("data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"Let me think...\",\"thought\":true}]}}],\"modelVersion\":\"gemini-4-hydrogen\"}\n\n".utf8),
            // Split a multi-byte UTF-8 answer event across two network chunks
            Data("data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"Use a hash map — O(n)".utf8),
            Data(" time!\",\"thought\":false}]}}]}\n\n".utf8),
            Data("data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\" Done.\"}]},\"finishReason\":\"STOP\"}],\"usageMetadata\":{\"promptTokenCount\":120,\"candidatesTokenCount\":45,\"thoughtsTokenCount\":30,\"totalTokenCount\":195}}\n\n".utf8),
            Data("data: [DONE]\n\n".utf8),
        ]

        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(
                request.url?.absoluteString,
                "https://generativelanguage.googleapis.com/v1beta/models/gemini-4-hydrogen:streamGenerateContent?alt=sse"
            )
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), testKey)
            XCTAssertFalse(request.url?.absoluteString.contains(testKey) ?? true)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")

            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream"]
            )!
            return (response, sseChunks)
        }

        let request = GeminiRequest(
            backend: .geminiDeveloper,
            modelID: "gemini-4-hydrogen",
            systemInstruction: "Be concise.",
            messages: [GeminiMessage(role: .user, text: "Explain Two Sum")],
            temperature: 0.3,
            maxOutputTokens: 2048,
            thinkingLevel: .low,
            includeThoughts: true
        )

        var receivedText = ""
        var receivedThoughts = ""
        var finalReason: String?
        var finalUsage: GeminiUsage?
        var modelVersion: String?

        for try await chunk in client.streamGenerateContent(request, apiKey: testKey) {
            receivedText += chunk.textDelta
            receivedThoughts += chunk.thoughtDelta
            if let reason = chunk.finishReason { finalReason = reason }
            if let usage = chunk.usage { finalUsage = usage }
            if let version = chunk.modelVersion { modelVersion = version }
        }

        XCTAssertEqual(receivedThoughts, "Let me think...")
        XCTAssertEqual(receivedText, "Use a hash map — O(n) time! Done.")
        XCTAssertFalse(receivedText.contains("Let me think"))
        XCTAssertEqual(finalReason, "STOP")
        XCTAssertEqual(modelVersion, "gemini-4-hydrogen")
        XCTAssertEqual(
            finalUsage,
            GeminiUsage(
                promptTokenCount: 120,
                candidatesTokenCount: 45,
                thoughtsTokenCount: 30,
                totalTokenCount: 195
            )
        )
    }

    // MARK: - ThinkingConfig Validation Rules

    func testThinkingConfigRulesPreventInvalidLevelsAndOmitWhenNil() throws {
        func decodedThinkingConfig(modelID: String, level: ThinkingLevel, includeThoughts: Bool = false) throws -> [String: Any]? {
            let req = GeminiRequest(
                modelID: modelID,
                messages: [GeminiMessage(role: .user, text: "Hi")],
                thinkingLevel: level,
                includeThoughts: includeThoughts
            )
            let body = try client.buildRequestBody(req)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let genConfig = json["generationConfig"] as? [String: Any]
            return genConfig?["thinkingConfig"] as? [String: Any]
        }

        // gemini-4-* must NEVER receive MINIMAL (upgrades safely to LOW)
        let g4Minimal = try XCTUnwrap(decodedThinkingConfig(modelID: "gemini-4-hydrogen", level: .minimal))
        XCTAssertEqual(g4Minimal["thinkingLevel"] as? String, "LOW")
        XCTAssertNil(g4Minimal["thinkingBudget"])

        // models/ prefixed ID normalizes properly before resolving
        let g4PrefixedMinimal = try XCTUnwrap(decodedThinkingConfig(modelID: "models/gemini-4-neon", level: .minimal))
        XCTAssertEqual(g4PrefixedMinimal["thinkingLevel"] as? String, "LOW")

        // gemini-5-* also upgrades MINIMAL -> LOW and supports XHIGH
        let g5XHigh = try XCTUnwrap(decodedThinkingConfig(modelID: "gemini-5-flash", level: .xhigh))
        XCTAssertEqual(g5XHigh["thinkingLevel"] as? String, "XHIGH")

        // gemini-4-neon supports XHIGH; gemini-4-carbon clamps to HIGH
        let neonXHigh = try XCTUnwrap(decodedThinkingConfig(modelID: "gemini-4-neon", level: .xhigh, includeThoughts: true))
        XCTAssertEqual(neonXHigh["thinkingLevel"] as? String, "XHIGH")
        XCTAssertEqual(neonXHigh["includeThoughts"] as? Bool, true)

        let carbonXHigh = try XCTUnwrap(decodedThinkingConfig(modelID: "gemini-4-carbon", level: .xhigh))
        XCTAssertEqual(carbonXHigh["thinkingLevel"] as? String, "HIGH")

        // .auto resolves to nil -> omit thinkingConfig completely
        XCTAssertNil(try decodedThinkingConfig(modelID: "gemini-4-hydrogen", level: .auto))

        // Unknown non-gemini custom model -> resolvedAPILevel is nil -> omit thinkingConfig completely
        XCTAssertNil(try decodedThinkingConfig(modelID: "custom-model-v1", level: .low))

        XCTAssertTrue(GeminiModel.isSupportedGemini4OrNewer("gemini-4-helium"))
        XCTAssertTrue(GeminiModel.isSupportedGemini4OrNewer("gemini-helium"))
        XCTAssertEqual(GeminiModel.failoverChain(startingFrom: "gemini-helium"), ["gemini-4-hydrogen"])
        XCTAssertEqual(ThinkingLevel.xhigh.resolvedAPILevel(for: "gemini-4-helium"), "XHIGH")
        XCTAssertEqual(ThinkingLevel.xhigh.resolvedAPILevel(for: "gemini-helium"), "XHIGH")
        XCTAssertEqual(ThinkingLevel.xhigh.resolvedAPILevel(for: "gemini-4-carbon"), "HIGH")

        // Legacy Gemini 3.x and retired gemini-4-argon MUST be rejected cleanly
        for unsupported in ["gemini-3.5-flash-lite", "gemini-3.8-flash", "gemini-2.5-flash", "gemini-4-argon"] {
            XCTAssertThrowsError(try decodedThinkingConfig(modelID: unsupported, level: .low)) { error in
                guard case GeminiClientError.httpError(let code, _, _) = error else {
                    XCTFail("Expected HTTP 400 error for \(unsupported), got \(error)")
                    return
                }
                XCTAssertEqual(code, 400)
            }
        }
    }

    // MARK: - Multimodal InlineData & Vertex Express Backend

    func testMultimodalInlineDataBase64EncodingAndVertexBackendURL() throws {
        let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02])
        let wavBytes = WAVEncoder.encode(samples: [100, -100, 250, -250])

        let request = GeminiRequest(
            backend: .vertexExpress,
            modelID: "gemini-4-neon",
            systemInstruction: "Analyze screen and audio.",
            messages: [
                GeminiMessage(
                    role: .user,
                    text: "Solve this problem",
                    attachments: [.jpeg(jpegBytes), .wav(wavBytes)]
                ),
            ],
            thinkingLevel: .medium
        )

        let urlRequest = try client.buildGenerateURLRequest(request, apiKey: "AQ.vertex_key", streaming: false)
        XCTAssertEqual(
            urlRequest.url?.absoluteString,
            "https://aiplatform.googleapis.com/v1beta1/publishers/google/models/gemini-4-neon:generateContent"
        )
        XCTAssertEqual(urlRequest.value(forHTTPHeaderField: "x-goog-api-key"), "AQ.vertex_key")

        let body = try XCTUnwrap(urlRequest.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let contents = try XCTUnwrap(json["contents"] as? [[String: Any]])
        let parts = try XCTUnwrap(contents.first?["parts"] as? [[String: Any]])
        XCTAssertEqual(parts.count, 3)
        XCTAssertEqual(parts[0]["text"] as? String, "Solve this problem")

        let jpegInline = try XCTUnwrap(parts[1]["inlineData"] as? [String: Any])
        XCTAssertEqual(jpegInline["mimeType"] as? String, "image/jpeg")
        XCTAssertEqual(jpegInline["data"] as? String, jpegBytes.base64EncodedString())

        let wavInline = try XCTUnwrap(parts[2]["inlineData"] as? [String: Any])
        XCTAssertEqual(wavInline["mimeType"] as? String, "audio/wav")
        XCTAssertEqual(wavInline["data"] as? String, wavBytes.base64EncodedString())
    }

    // MARK: - Typed Error Handling (401, 429, 400, Missing Key)

    func testErrorHandlingForMissingKeyAndHTTPStatusCodes() async {
        let sampleRequest = GeminiRequest(
            modelID: "gemini-4-hydrogen",
            messages: [GeminiMessage(role: .user, text: "Hi")]
        )

        // Missing API key
        do {
            _ = try await client.generateContent(sampleRequest, apiKey: "   ")
            XCTFail("Expected missingAPIKey error")
        } catch let error as GeminiClientError {
            XCTAssertEqual(error, .missingAPIKey)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        // 401 Unauthorized on SSE streaming (must check status BEFORE streaming)
        let secretKey = "AIzaSy_SUPER_SECRET_KEY"
        MockURLProtocol.setHandler { request in
            let body = Data("{\"error\":{\"code\":401,\"message\":\"API key not valid.\",\"status\":\"UNAUTHENTICATED\"}}".utf8)
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (response, [body])
        }
        do {
            for try await _ in client.streamGenerateContent(sampleRequest, apiKey: secretKey) {
                XCTFail("Should not yield chunks on HTTP 401")
            }
            XCTFail("Expected unauthorized error")
        } catch let error as GeminiClientError {
            XCTAssertEqual(error, .unauthorized("API key not valid."))
            XCTAssertFalse(error.localizedDescription.contains(secretKey))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        // 429 Rate limited
        MockURLProtocol.setHandler { request in
            let body = Data("{\"error\":{\"code\":429,\"message\":\"Quota exceeded\",\"status\":\"RESOURCE_EXHAUSTED\"}}".utf8)
            let response = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!
            return (response, [body])
        }
        do {
            _ = try await client.generateContent(sampleRequest, apiKey: secretKey)
            XCTFail("Expected rateLimited error")
        } catch let error as GeminiClientError {
            XCTAssertEqual(error, .rateLimited("Quota exceeded"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        // 400 Bad Request
        MockURLProtocol.setHandler { request in
            let body = Data("{\"error\":{\"code\":400,\"message\":\"Invalid thinkingLevel\",\"status\":\"INVALID_ARGUMENT\"}}".utf8)
            let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
            return (response, [body])
        }
        do {
            _ = try await client.generateContent(sampleRequest, apiKey: secretKey)
            XCTFail("Expected httpError 400")
        } catch let error as GeminiClientError {
            XCTAssertEqual(
                error,
                .httpError(statusCode: 400, status: "INVALID_ARGUMENT", message: "Invalid thinkingLevel")
            )
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - Model Listing, Pagination, Filtering & Curated Merge

    func testListModelsPaginatesFiltersUnwantedModelsAndMergesCuratedPresets() async throws {
        MockURLProtocol.setHandler { request in
            let urlString = request.url?.absoluteString ?? ""
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "AQ.list_key")

            if urlString.contains("pageToken=page-2") {
                let page2 = """
                {
                  "models": [
                    {
                      "name": "models/gemini-4.5-pro-preview",
                      "displayName": "Gemini 4.5 Pro Preview",
                      "description": "Next-gen preview reasoner",
                      "inputTokenLimit": 2097152,
                      "outputTokenLimit": 65536,
                      "supportedGenerationMethods": ["generateContent"]
                    },
                    {
                      "name": "models/gemini-5-flash",
                      "displayName": "Gemini 5 Flash",
                      "description": "Gemini 5 generation model",
                      "inputTokenLimit": 2097152,
                      "outputTokenLimit": 65536,
                      "supportedGenerationMethods": ["generateContent"]
                    },
                    {
                      "name": "models/gemini-4.5-live-preview",
                      "displayName": "Gemini 4.5 Live Preview",
                      "description": "Next-gen live observer",
                      "inputTokenLimit": 262144,
                      "outputTokenLimit": 16384,
                      "supportedGenerationMethods": ["bidiGenerateContent"]
                    },
                    {
                      "name": "models/gemini-3.8-live",
                      "displayName": "Legacy Gemini 3.8 Live",
                      "supportedGenerationMethods": ["bidiGenerateContent"]
                    },
                    {
                      "name": "models/gemini-4-live-translate",
                      "displayName": "Live Translate",
                      "supportedGenerationMethods": ["bidiGenerateContent"]
                    },
                    {
                      "name": "models/gemini-4-live-transcribe",
                      "displayName": "Live Transcribe",
                      "supportedGenerationMethods": ["bidiGenerateContent"]
                    },
                    {
                      "name": "models/gemini-4-robotics-er-live",
                      "displayName": "Robotics Live",
                      "supportedGenerationMethods": ["bidiGenerateContent"]
                    }
                  ]
                }
                """
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, [Data(page2.utf8)])
            } else {
                XCTAssertTrue(urlString.contains("pageSize=100"))
                let page1 = """
                {
                  "models": [
                    {
                      "name": "models/gemini-4-hydrogen",
                      "displayName": "API Raw Hydrogen Name",
                      "inputTokenLimit": 2000000,
                      "outputTokenLimit": 65536,
                      "supportedGenerationMethods": ["generateContent"]
                    },
                    {
                      "name": "models/gemini-4-live",
                      "displayName": "API Live Raw",
                      "inputTokenLimit": 200000,
                      "outputTokenLimit": 8192,
                      "supportedGenerationMethods": ["bidiGenerateContent"]
                    },
                    {
                      "name": "models/gemini-3.5-flash-lite",
                      "supportedGenerationMethods": ["generateContent"]
                    },
                    {
                      "name": "models/gemini-3.8-flash",
                      "supportedGenerationMethods": ["generateContent"]
                    },
                    {
                      "name": "models/gemini-2.5-flash",
                      "supportedGenerationMethods": ["generateContent"]
                    },
                    {
                      "name": "models/gemini-4-helium",
                      "displayName": "Gemini 4 Helium",
                      "inputTokenLimit": 1048576,
                      "outputTokenLimit": 65536,
                      "thinking": true,
                      "supportedGenerationMethods": ["generateContent", "countTokens"]
                    },
                    {
                      "name": "models/gemini-helium",
                      "displayName": "Gemini Helium",
                      "inputTokenLimit": 1048576,
                      "outputTokenLimit": 65536,
                      "thinking": true,
                      "supportedGenerationMethods": ["generateContent", "countTokens"]
                    },
                    {
                      "name": "models/gemini-4-argon",
                      "supportedGenerationMethods": ["generateContent"]
                    },
                    {
                      "name": "models/gemini-4-flash-tts",
                      "supportedGenerationMethods": ["generateContent"]
                    },
                    {
                      "name": "models/gemini-4-flash-image",
                      "supportedGenerationMethods": ["generateContent"]
                    },
                    {
                      "name": "models/gemini-4-transcribe",
                      "supportedGenerationMethods": ["generateContent"]
                    },
                    {
                      "name": "models/gemini-embedding-001",
                      "supportedGenerationMethods": ["generateContent", "embedContent"]
                    },
                    {
                      "name": "models/imagen-4.0-generate-001",
                      "supportedGenerationMethods": ["generateContent"]
                    },
                    {
                      "name": "models/veo-3.0-generate-001",
                      "supportedGenerationMethods": ["generateContent"]
                    }
                  ],
                  "nextPageToken": "page-2"
                }
                """
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, [Data(page1.utf8)])
            }
        }

        let models = try await client.listModels(apiKey: "AQ.list_key")
        let reasoners = models.filter { !$0.supportsLiveAPI }
        let liveModels = models.filter { $0.supportsLiveAPI }

        // Curated ordering & metadata preserved, with token limit refreshed from API
        XCTAssertEqual(
            Array(reasoners.prefix(GeminiModel.curatedPresets.count)).map(\.id),
            GeminiModel.curatedPresets.map(\.id)
        )
        let hydrogen = try XCTUnwrap(reasoners.first(where: { $0.id == "gemini-4-hydrogen" }))
        XCTAssertEqual(hydrogen.displayName, "Gemini 4 Hydrogen")
        XCTAssertEqual(hydrogen.inputTokenLimit, 2_000_000)
        XCTAssertTrue(hydrogen.isCuratedPreset)

        // Curated Gemini 4 Helium included and duplicate unversioned gemini-helium alias deduplicated
        let helium = try XCTUnwrap(reasoners.first(where: { $0.id == "gemini-4-helium" }))
        XCTAssertEqual(helium.displayName, "Gemini 4 Helium")
        XCTAssertEqual(helium.outputTokenLimit, 65_536)
        XCTAssertTrue(helium.supportedThinkingLevels.contains(.xhigh))
        XCTAssertFalse(reasoners.contains(where: { $0.id == "gemini-helium" }))

        // Newly discovered valid Gemini 4+/5+ Reasoners surfaced
        let discoveredReasoner = try XCTUnwrap(reasoners.first(where: { $0.id == "gemini-4.5-pro-preview" }))
        XCTAssertFalse(discoveredReasoner.isCuratedPreset)
        XCTAssertEqual(discoveredReasoner.tier, .deepReasoning)
        XCTAssertTrue(reasoners.contains(where: { $0.id == "gemini-5-flash" && $0.tier == .fast }))

        // Legacy Gemini 1/2/3, retired gemini-4-argon, and non-text categories MUST NOT appear
        let allIDs = Set(models.map(\.id))
        XCTAssertFalse(allIDs.contains("gemini-3.5-flash-lite"))
        XCTAssertFalse(allIDs.contains("gemini-3.8-flash"))
        XCTAssertFalse(allIDs.contains("gemini-3.8-live"))
        XCTAssertFalse(allIDs.contains("gemini-2.5-flash"))
        XCTAssertFalse(allIDs.contains("gemini-4-argon"))
        XCTAssertFalse(allIDs.contains("gemini-4-flash-tts"))
        XCTAssertFalse(allIDs.contains("gemini-4-flash-image"))
        XCTAssertFalse(allIDs.contains("gemini-4-transcribe"))
        XCTAssertFalse(allIDs.contains("gemini-embedding-001"))
        XCTAssertFalse(allIDs.contains("imagen-4.0-generate-001"))
        XCTAssertFalse(allIDs.contains("veo-3.0-generate-001"))

        // Curated Live presets preserved + newly discovered Live model surfaced
        XCTAssertEqual(
            Array(liveModels.prefix(GeminiModel.curatedLivePresets.count)).map(\.id),
            GeminiModel.curatedLivePresets.map(\.id)
        )
        let g4Live = try XCTUnwrap(liveModels.first(where: { $0.id == "gemini-4-live" }))
        XCTAssertEqual(g4Live.inputTokenLimit, 200_000)
        XCTAssertTrue(liveModels.contains(where: { $0.id == "gemini-4.5-live-preview" && $0.supportsLiveAPI }))

        // Filtered-out Live categories must NOT appear
        XCTAssertFalse(allIDs.contains("gemini-4-live-translate"))
        XCTAssertFalse(allIDs.contains("gemini-4-live-transcribe"))
        XCTAssertFalse(allIDs.contains("gemini-4-robotics-er-live"))

        // No duplicate IDs across entire catalog
        XCTAssertEqual(allIDs.count, models.count)
    }

    // MARK: - Pre-First-Token Reasoner Failover

    func testStreamFailoverRetriesOn429WithValidThinkingConfigAndTagsFallbackModelVersion() async throws {
        let recorder = FailoverCallRecorder()

        MockURLProtocol.setHandler { request in
            let url = request.url?.absoluteString ?? ""
            let bodyData = readRequestBody(request)
            recorder.record(url: url, body: bodyData)

            if url.contains("/models/gemini-4-neon:") {
                let errBody = Data("{\"error\":{\"code\":429,\"message\":\"Quota exhausted\",\"status\":\"RESOURCE_EXHAUSTED\"}}".utf8)
                let response = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!
                return .chunks(response, [errBody])
            }

            // Fallback model gemini-4-helium succeeds and omits modelVersion in JSON
            let okBody = Data("data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"**Lead:** Fallback succeeded.\"}]},\"finishReason\":\"STOP\"}]}\n\n".utf8)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
            return .chunks(response, [okBody])
        }

        let failoverClient = GeminiAPIClient(session: session, enableFailover: true, failoverBaseDelayNanoseconds: 0)
        let request = GeminiRequest(
            modelID: "gemini-4-neon",
            messages: [GeminiMessage(role: .user, text: "Solve Two Sum")],
            thinkingLevel: .xhigh
        )

        var chunks: [GeminiStreamChunk] = []
        for try await chunk in failoverClient.streamGenerateContent(request, apiKey: "AQ.failover_key") {
            chunks.append(chunk)
        }

        XCTAssertEqual(chunks.count, 1)
        XCTAssertEqual(chunks[0].textDelta, "**Lead:** Fallback succeeded.")
        XCTAssertEqual(chunks[0].modelVersion, "gemini-4-helium")

        let calls = recorder.snapshot()
        XCTAssertEqual(calls.count, 2)
        XCTAssertTrue(calls[0].url.contains("/models/gemini-4-neon:streamGenerateContent"))
        XCTAssertTrue(calls[1].url.contains("/models/gemini-4-helium:streamGenerateContent"))

        // Verify fallback request preserved valid thinkingLevel ("XHIGH" supported by helium)
        let body2 = try XCTUnwrap(calls[1].body)
        let json2 = try XCTUnwrap(JSONSerialization.jsonObject(with: body2) as? [String: Any])
        let thinking2 = try XCTUnwrap((json2["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: Any])
        XCTAssertEqual(thinking2["thinkingLevel"] as? String, "XHIGH")
    }

    func testStreamFailoverWalksDownLadderOn5xxAndRecalculatesThinkingLevel() async throws {
        let recorder = FailoverCallRecorder()

        MockURLProtocol.setHandler { request in
            let url = request.url?.absoluteString ?? ""
            recorder.record(url: url, body: readRequestBody(request))

            if url.contains("/models/gemini-4-carbon:") {
                let response = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
                return .chunks(response, [Data("{\"error\":{\"code\":503,\"message\":\"Unavailable\",\"status\":\"UNAVAILABLE\"}}".utf8)])
            }
            if url.contains("/models/gemini-4-neon:") {
                let response = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
                return .chunks(response, [Data("{\"error\":{\"code\":500,\"message\":\"Internal\",\"status\":\"INTERNAL\"}}".utf8)])
            }
            if url.contains("/models/gemini-4-helium:") {
                let response = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
                return .chunks(response, [Data("{\"error\":{\"code\":503,\"message\":\"Overloaded\",\"status\":\"UNAVAILABLE\"}}".utf8)])
            }
            // Fourth step in Gemini 4+ ladder: gemini-4-hydrogen succeeds
            let okBody = Data("data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"Served by 4 Hydrogen\"}]},\"finishReason\":\"STOP\"}]}\n\n".utf8)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return .chunks(response, [okBody])
        }

        let failoverClient = GeminiAPIClient(session: session, enableFailover: true, failoverBaseDelayNanoseconds: 0)
        let request = GeminiRequest(
            modelID: "gemini-4-carbon",
            messages: [GeminiMessage(role: .user, text: "Explain Raft")],
            thinkingLevel: .xhigh
        )

        var collectedText = ""
        var servedVersion: String?
        for try await chunk in failoverClient.streamGenerateContent(request, apiKey: "AQ.failover_5xx") {
            collectedText += chunk.textDelta
            servedVersion = chunk.modelVersion
        }

        XCTAssertEqual(collectedText, "Served by 4 Hydrogen")
        XCTAssertEqual(servedVersion, "gemini-4-hydrogen")

        let calls = recorder.snapshot()
        XCTAssertEqual(calls.count, 4)
        XCTAssertTrue(calls[0].url.contains("/models/gemini-4-carbon:streamGenerateContent"))
        XCTAssertTrue(calls[1].url.contains("/models/gemini-4-neon:streamGenerateContent"))
        XCTAssertTrue(calls[2].url.contains("/models/gemini-4-helium:streamGenerateContent"))
        XCTAssertTrue(calls[3].url.contains("/models/gemini-4-hydrogen:streamGenerateContent"))

        // CRITICAL: gemini-4-carbon clamps XHIGH -> HIGH, while neon/helium/hydrogen receive XHIGH
        let body1 = try XCTUnwrap(calls[0].body)
        let json1 = try XCTUnwrap(JSONSerialization.jsonObject(with: body1) as? [String: Any])
        let thinking1 = try XCTUnwrap((json1["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: Any])
        XCTAssertEqual(thinking1["thinkingLevel"] as? String, "HIGH")

        let body3 = try XCTUnwrap(calls[2].body)
        let json3 = try XCTUnwrap(JSONSerialization.jsonObject(with: body3) as? [String: Any])
        let thinking3 = try XCTUnwrap((json3["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: Any])
        XCTAssertEqual(thinking3["thinkingLevel"] as? String, "XHIGH")

        let body4 = try XCTUnwrap(calls[3].body)
        let json4 = try XCTUnwrap(JSONSerialization.jsonObject(with: body4) as? [String: Any])
        let thinking4 = try XCTUnwrap((json4["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: Any])
        XCTAssertEqual(thinking4["thinkingLevel"] as? String, "XHIGH")
    }

    func testHeliumAliasFallbackAndNonThinkingDiscoveredModel() async throws {
        MockURLProtocol.setHandler { request in
            let body = """
            {
              "models": [
                {
                  "name": "models/gemini-helium",
                  "displayName": "Gemini Helium",
                  "inputTokenLimit": 1048576,
                  "outputTokenLimit": 65536,
                  "thinking": true,
                  "supportedGenerationMethods": ["generateContent", "countTokens"]
                },
                {
                  "name": "models/gemini-5-fast-nothink",
                  "displayName": "Gemini 5 Fast NoThink",
                  "inputTokenLimit": 1048576,
                  "outputTokenLimit": 65536,
                  "thinking": false,
                  "supportedGenerationMethods": ["generateContent"]
                }
              ]
            }
            """
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, [Data(body.utf8)])
        }

        let models = try await client.listModels(apiKey: "AQ.helium_alias_key")
        let heliumAlias = try XCTUnwrap(models.first(where: { $0.id == "gemini-helium" }))
        XCTAssertEqual(heliumAlias.tier, .fast)
        XCTAssertTrue(heliumAlias.supportedThinkingLevels.contains(.xhigh))
        XCTAssertFalse(heliumAlias.isCuratedPreset)

        let noThink = try XCTUnwrap(models.first(where: { $0.id == "gemini-5-fast-nothink" }))
        XCTAssertEqual(noThink.supportedThinkingLevels, [.auto])
        XCTAssertEqual(noThink.defaultThinkingLevel, .auto)
    }

    func testStreamFailoverDoesNotRetryOn401Or400OrWhenDisabled() async {
        let recorder = FailoverCallRecorder()

        // 1. HTTP 401 must NEVER fail over
        MockURLProtocol.setHandler { request in
            recorder.record(url: request.url?.absoluteString ?? "", body: nil)
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return .chunks(response, [Data("{\"error\":{\"code\":401,\"message\":\"Invalid key\",\"status\":\"UNAUTHENTICATED\"}}".utf8)])
        }

        let failoverClient = GeminiAPIClient(session: session, enableFailover: true, failoverBaseDelayNanoseconds: 0)
        let request = GeminiRequest(
            modelID: "gemini-4-neon",
            messages: [GeminiMessage(role: .user, text: "Hi")]
        )

        do {
            for try await _ in failoverClient.streamGenerateContent(request, apiKey: "AQ.bad_key") {}
            XCTFail("Expected unauthorized error")
        } catch let error as GeminiClientError {
            XCTAssertEqual(error, .unauthorized("Invalid key"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(recorder.snapshot().count, 1)

        // 1b. HTTP 400 Bad Request must NEVER fail over
        let badReqRecorder = FailoverCallRecorder()
        MockURLProtocol.setHandler { request in
            badReqRecorder.record(url: request.url?.absoluteString ?? "", body: nil)
            let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
            return .chunks(response, [Data("{\"error\":{\"code\":400,\"message\":\"Bad request\",\"status\":\"INVALID_ARGUMENT\"}}".utf8)])
        }
        do {
            for try await _ in failoverClient.streamGenerateContent(request, apiKey: "AQ.key") {}
            XCTFail("Expected httpError 400")
        } catch let error as GeminiClientError {
            XCTAssertEqual(error, .httpError(statusCode: 400, status: "INVALID_ARGUMENT", message: "Bad request"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(badReqRecorder.snapshot().count, 1)

        // 2. HTTP 429 with enableFailover: false must NOT fail over
        let disabledRecorder = FailoverCallRecorder()
        MockURLProtocol.setHandler { request in
            disabledRecorder.record(url: request.url?.absoluteString ?? "", body: nil)
            let response = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!
            return .chunks(response, [Data("{\"error\":{\"code\":429,\"message\":\"Rate limited\",\"status\":\"RESOURCE_EXHAUSTED\"}}".utf8)])
        }
        let noFailoverClient = GeminiAPIClient(session: session, enableFailover: false)
        do {
            for try await _ in noFailoverClient.streamGenerateContent(request, apiKey: "AQ.key") {}
            XCTFail("Expected rateLimited error")
        } catch let error as GeminiClientError {
            XCTAssertEqual(error, .rateLimited("Rate limited"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(disabledRecorder.snapshot().count, 1)
    }

    func testStreamFailoverDoesNotRetryAfterFirstTextDeltaHasBeenYielded() async {
        let recorder = FailoverCallRecorder()
        let errorGate = StreamErrorGate()

        MockURLProtocol.setHandler { request in
            recorder.record(url: request.url?.absoluteString ?? "", body: nil)
            let firstChunk = Data("data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"**Lead:** Partial answer\"}]}}]}\n\n".utf8)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
            return .chunksThenErrorAfterGate(response, [firstChunk], errorGate, URLError(.networkConnectionLost))
        }

        let failoverClient = GeminiAPIClient(session: session, enableFailover: true, failoverBaseDelayNanoseconds: 0)
        let request = GeminiRequest(
            modelID: "gemini-4-neon",
            messages: [GeminiMessage(role: .user, text: "Explain MVCC")]
        )

        var received = ""
        do {
            for try await chunk in failoverClient.streamGenerateContent(request, apiKey: "AQ.key") {
                received += chunk.textDelta
                errorGate.release()
            }
            XCTFail("Expected mid-stream networkError")
        } catch let error as GeminiClientError {
            if case .networkError = error {
                // expected
            } else {
                XCTFail("Expected networkError, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(received, "**Lead:** Partial answer")
        XCTAssertEqual(recorder.snapshot().count, 1)
    }
}

// MARK: - Failover Test Helpers

private final class StreamErrorGate: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)

    func release() {
        semaphore.signal()
    }

    func wait(timeoutSeconds: TimeInterval = 2.0) {
        _ = semaphore.wait(timeout: .now() + timeoutSeconds)
    }
}

private func readRequestBody(_ request: URLRequest) -> Data? {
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

private final class FailoverCallRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [(url: String, body: Data?)] = []

    func record(url: String, body: Data?) {
        lock.withLock {
            calls.append((url: url, body: body))
        }
    }

    func snapshot() -> [(url: String, body: Data?)] {
        lock.withLock { calls }
    }
}

// MARK: - Thread-Safe Mock URLProtocol

private enum MockURLResult: Sendable {
    case chunks(HTTPURLResponse, [Data])
    case chunksThenErrorAfterGate(HTTPURLResponse, [Data], StreamErrorGate, Error)
}

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> MockURLResult

    private final class HandlerStorage: @unchecked Sendable {
        private let lock = NSLock()
        private var handler: Handler?

        func set(_ newHandler: Handler?) {
            lock.lock()
            handler = newHandler
            lock.unlock()
        }

        func get() -> Handler? {
            lock.lock()
            defer { lock.unlock() }
            return handler
        }
    }

    private static let storage = HandlerStorage()

    static func setHandler(_ newHandler: @escaping Handler) {
        storage.set(newHandler)
    }

    static func setHandler(_ legacyHandler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, [Data])) {
        storage.set { request in
            let (response, chunks) = try legacyHandler(request)
            return .chunks(response, chunks)
        }
    }

    static func reset() {
        storage.set(nil)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let activeHandler = Self.storage.get() else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            switch try activeHandler(request) {
            case .chunks(let response, let chunks):
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                for chunk in chunks {
                    client?.urlProtocol(self, didLoad: chunk)
                }
                client?.urlProtocolDidFinishLoading(self)
            case .chunksThenErrorAfterGate(let response, let chunks, let gate, let streamError):
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                for chunk in chunks {
                    client?.urlProtocol(self, didLoad: chunk)
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    gate.wait()
                    self.client?.urlProtocol(self, didFailWithError: streamError)
                }
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
