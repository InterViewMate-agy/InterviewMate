import Foundation
import XCTest
@testable import InterviewMateCore

final class LiveObserverEngineTests: XCTestCase {

    // MARK: - LiveWireCodec Setup Encoding

    func testEncodeSetupIncludesRequiredFieldsAndOmitsThinkingConfig() throws {
        let config = LiveObserverConfig(
            backend: .geminiDeveloper,
            modelID: "gemini-4-live",
            systemInstruction: "Observe silently and call tools.",
            visionTriggerMode: .dynamicOnDemand,
            resumptionHandle: nil
        )

        let data = try LiveWireCodec.encodeSetup(config: config)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let setup = try XCTUnwrap(root["setup"] as? [String: Any])

        XCTAssertEqual(setup["model"] as? String, "models/gemini-4-live")

        let genConfig = try XCTUnwrap(setup["generationConfig"] as? [String: Any])
        XCTAssertEqual(genConfig["responseModalities"] as? [String], ["AUDIO"])
        XCTAssertEqual(genConfig["mediaResolution"] as? String, "MEDIA_RESOLUTION_LOW")
        XCTAssertNil(genConfig["thinkingConfig"])
        XCTAssertNil(genConfig["thinkingLevel"])

        let proactivity = try XCTUnwrap(setup["proactivity"] as? [String: Any])
        XCTAssertEqual(proactivity["proactiveAudio"] as? Bool, true)
        XCTAssertEqual(proactivity["proactiveVideo"] as? Bool, true)

        XCTAssertNotNil(setup["inputAudioTranscription"] as? [String: Any])
        XCTAssertNotNil(setup["outputAudioTranscription"] as? [String: Any])

        let compression = try XCTUnwrap(setup["contextWindowCompression"] as? [String: Any])
        XCTAssertNotNil(compression["slidingWindow"] as? [String: Any])

        let resumption = try XCTUnwrap(setup["sessionResumption"] as? [String: Any])
        XCTAssertNil(resumption["handle"])

        // Verify all 3 NON_BLOCKING function declarations when proactive whispers are enabled (default)
        let tools = try XCTUnwrap(setup["tools"] as? [[String: Any]])
        let decls = try XCTUnwrap(tools.first?["functionDeclarations"] as? [[String: Any]])
        XCTAssertEqual(decls.count, 3)

        let delegateDecl = try XCTUnwrap(decls.first(where: { $0["name"] as? String == "delegate_to_reasoner" }))
        XCTAssertEqual(delegateDecl["behavior"] as? String, "NON_BLOCKING")
        let delegateParams = try XCTUnwrap(delegateDecl["parameters"] as? [String: Any])
        let delegateProps = try XCTUnwrap(delegateParams["properties"] as? [String: Any])
        XCTAssertNotNil(delegateProps["question"])
        XCTAssertNotNil(delegateProps["summary_context"])
        XCTAssertNotNil(delegateProps["interview_mode"])
        XCTAssertNotNil(delegateProps["needs_screen_snapshot"])
        XCTAssertNotNil(delegateProps["urgency"])

        let inspectDecl = try XCTUnwrap(decls.first(where: { $0["name"] as? String == "inspect_screen" }))
        XCTAssertEqual(inspectDecl["behavior"] as? String, "NON_BLOCKING")
        let inspectParams = try XCTUnwrap(inspectDecl["parameters"] as? [String: Any])
        let inspectProps = try XCTUnwrap(inspectParams["properties"] as? [String: Any])
        XCTAssertNotNil(inspectProps["reason"])

        let whisperDecl = try XCTUnwrap(decls.first(where: { $0["name"] as? String == "emit_ambient_whisper" }))
        XCTAssertEqual(whisperDecl["behavior"] as? String, "NON_BLOCKING")

        // Reconnect with resumption handle + Vertex Express model naming
        let vertexConfig = LiveObserverConfig(
            backend: .vertexExpress,
            modelID: "gemini-4-live",
            systemInstruction: "Silent observer",
            resumptionHandle: "resume-handle-xyz"
        )
        let reconnectData = try LiveWireCodec.encodeSetup(config: vertexConfig)
        let reconnectRoot = try XCTUnwrap(JSONSerialization.jsonObject(with: reconnectData) as? [String: Any])
        let reconnectSetup = try XCTUnwrap(reconnectRoot["setup"] as? [String: Any])
        XCTAssertEqual(reconnectSetup["model"] as? String, "publishers/google/models/gemini-4-live")
        let reconnectResumption = try XCTUnwrap(reconnectSetup["sessionResumption"] as? [String: Any])
        XCTAssertEqual(reconnectResumption["handle"] as? String, "resume-handle-xyz")
    }

    func testEncodeRealtimeMediaContextAndSilentToolResponse() throws {
        let pcm = Data([0x01, 0x02, 0x03, 0x04])
        let audioData = try LiveWireCodec.encodeAudioPCM16k(pcm)
        let audioJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: audioData) as? [String: Any])
        let audioBlob = try XCTUnwrap((audioJSON["realtimeInput"] as? [String: Any])?["audio"] as? [String: Any])
        XCTAssertEqual(audioBlob["mimeType"] as? String, "audio/pcm;rate=16000")
        XCTAssertEqual(audioBlob["data"] as? String, pcm.base64EncodedString())

        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let videoData = try LiveWireCodec.encodeVideoFrameJPEG(jpeg)
        let videoJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: videoData) as? [String: Any])
        let videoBlob = try XCTUnwrap((videoJSON["realtimeInput"] as? [String: Any])?["video"] as? [String: Any])
        XCTAssertEqual(videoBlob["mimeType"] as? String, "image/jpeg")
        XCTAssertEqual(videoBlob["data"] as? String, jpeg.base64EncodedString())

        let ctxData = try LiveWireCodec.encodeContextUpdate("Switched to Xcode")
        let ctxJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: ctxData) as? [String: Any])
        let clientContent = try XCTUnwrap(ctxJSON["clientContent"] as? [String: Any])
        XCTAssertEqual(clientContent["turnComplete"] as? Bool, false)

        let toolData = try LiveWireCodec.encodeToolResponseSilent(
            callID: "call-42",
            functionName: "delegate_to_reasoner",
            result: "delegated"
        )
        let toolJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: toolData) as? [String: Any])
        let responses = try XCTUnwrap((toolJSON["toolResponse"] as? [String: Any])?["functionResponses"] as? [[String: Any]])
        XCTAssertEqual(responses.count, 1)
        XCTAssertEqual(responses[0]["id"] as? String, "call-42")
        XCTAssertEqual(responses[0]["name"] as? String, "delegate_to_reasoner")
        let body = try XCTUnwrap(responses[0]["response"] as? [String: Any])
        XCTAssertEqual(body["result"] as? String, "delegated")
        XCTAssertEqual(body["scheduling"] as? String, "SILENT")
    }

    // MARK: - LiveWireCodec Decoding (Binary .data AND Text .string)

    func testDecodeBinaryAndStringFramesIncludingToolsModelTurnSilenceGoAwayAndResumption() throws {
        // 1. setupComplete inside binary .data frame (production Gemini Live behavior)
        let setupDecoded = try LiveWireCodec.decodeFrame(.data(Data("{\"setupComplete\":{}}".utf8)))
        XCTAssertTrue(setupDecoded.isSetupComplete)
        XCTAssertTrue(setupDecoded.events.isEmpty)

        // 2. modelTurn audio bytes MUST be discarded; transcripts and observer notes still emitted
        let serverContentJSON = """
        {
          "serverContent": {
            "modelTurn": {
              "parts": [
                { "inlineData": { "mimeType": "audio/pcm;rate=24000", "data": "AAAA////" } }
              ]
            },
            "inputTranscription": { "text": "Design a rate limiter.", "finished": true },
            "interimInputTranscription": { "text": "How would you handle burst..." },
            "outputTranscription": { "text": "Silent note" }
          }
        }
        """
        let contentDecoded = try LiveWireCodec.decodeFrame(.data(Data(serverContentJSON.utf8)))
        XCTAssertEqual(
            contentDecoded.events,
            [
                .inputTranscript(text: "Design a rate limiter.", isInterim: false),
                .inputTranscript(text: "How would you handle burst...", isInterim: true),
                .observerNote("Silent note"),
            ]
        )

        // 3. delegate_to_reasoner + inspect_screen tool calls in binary .data frame
        let toolsJSON = """
        {
          "toolCall": {
            "functionCalls": [
              {
                "id": "call-inspect-1",
                "name": "inspect_screen",
                "args": { "reason": "Interviewer pointed to bug on line 14" }
              },
              {
                "id": "call-del-2",
                "name": "delegate_to_reasoner",
                "args": {
                  "question": "Fix the race condition in this cache",
                  "summary_context": "Swift actor cache shown in Xcode",
                  "interview_mode": "coding",
                  "needs_screen_snapshot": true,
                  "urgency": "immediate"
                }
              }
            ]
          }
        }
        """
        let toolsDecoded = try LiveWireCodec.decodeFrame(.data(Data(toolsJSON.utf8)))
        XCTAssertEqual(toolsDecoded.events.count, 2)
        XCTAssertEqual(
            toolsDecoded.events[0],
            .screenInspectionRequested(callID: "call-inspect-1", reason: "Interviewer pointed to bug on line 14")
        )
        if case .delegatedQuestion(let delegated) = toolsDecoded.events[1] {
            XCTAssertEqual(delegated.id, "call-del-2")
            XCTAssertEqual(delegated.question, "Fix the race condition in this cache")
            XCTAssertEqual(delegated.summaryContext, "Swift actor cache shown in Xcode")
            XCTAssertEqual(delegated.interviewMode, .coding)
            XCTAssertTrue(delegated.needsScreenSnapshot)
            XCTAssertEqual(delegated.urgency, "immediate")
        } else {
            XCTFail("Expected delegatedQuestion event")
        }

        // 4. toolCallCancellation, sessionResumptionUpdate, goAway in text .string frames
        let cancelDecoded = try LiveWireCodec.decodeFrame(
            .string("{\"toolCallCancellation\":{\"ids\":[\"call-del-2\"]}}")
        )
        XCTAssertEqual(cancelDecoded.events, [.cancelledDelegation(ids: ["call-del-2"])])

        let resumeDecoded = try LiveWireCodec.decodeFrame(
            .string("{\"sessionResumptionUpdate\":{\"newHandle\":\"h_abc123\",\"resumable\":true}}")
        )
        XCTAssertEqual(resumeDecoded.resumptionHandle, "h_abc123")
        XCTAssertEqual(resumeDecoded.isResumable, true)
        XCTAssertEqual(resumeDecoded.events, [.resumptionHandleUpdated("h_abc123")])

        let goAwayDecoded = try LiveWireCodec.decodeFrame(
            .data(Data("{\"goAway\":{\"timeLeft\":\"28.5s\"}}".utf8))
        )
        XCTAssertEqual(goAwayDecoded.goAwayTimeLeftSeconds, 28.5)
        XCTAssertEqual(goAwayDecoded.events, [.goAway(timeLeftSeconds: 28.5)])
    }

    // MARK: - GeminiLiveWebSocketClient Transparent Rollover & Auth Header

    func testLiveClientAuthenticatesViaHeaderAndRollsOverOnGoAwayWithResumptionHandle() async throws {
        let testKey = "AQ.live_ws_key_secret"
        let coordinator = MockLiveConnectionCoordinator()

        let conn1 = MockLiveWebSocketConnection(scriptedFrames: [
            .data(Data("{\"setupComplete\":{}}".utf8)),
            .data(Data("{\"sessionResumptionUpdate\":{\"newHandle\":\"handle-gen-1\",\"resumable\":true}}".utf8)),
            .data(Data("{\"goAway\":{\"timeLeft\":\"15s\"}}".utf8)),
        ])
        let conn2 = MockLiveWebSocketConnection(scriptedFrames: [
            .data(Data("{\"setupComplete\":{}}".utf8)),
            .data(Data("{\"serverContent\":{\"inputTranscription\":{\"text\":\"Welcome back\",\"finished\":true}}}".utf8)),
        ], holdOpenAfterScript: true)
        coordinator.enqueue(conn1)
        coordinator.enqueue(conn2)

        let client = GeminiLiveWebSocketClient(
            connectionFactory: { request in
                coordinator.record(request: request)
            },
            maxReconnectAttempts: 2,
            baseReconnectDelayNanoseconds: 10_000_000
        )

        let config = LiveObserverConfig(
            backend: .geminiDeveloper,
            modelID: "gemini-4-live",
            systemInstruction: "Silent observer"
        )
        let stream = try await client.connect(config: config, apiKey: testKey)

        var collectedEvents: [LiveObserverEvent] = []
        for await event in stream {
            collectedEvents.append(event)
            if case .inputTranscript(let text, false) = event, text == "Welcome back" {
                break
            }
        }
        await client.disconnect()

        // Verify exact WS URL & header auth (never query param)
        let requests = coordinator.recordedRequests()
        XCTAssertEqual(requests.count, 2)
        for req in requests {
            XCTAssertEqual(
                req.url?.absoluteString,
                "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
            )
            XCTAssertEqual(req.value(forHTTPHeaderField: "x-goog-api-key"), testKey)
            XCTAssertFalse(req.url?.absoluteString.contains(testKey) ?? true)
        }

        // Verify second connection's setup frame carried cached resumption handle
        let conn2Sent = conn2.sentTexts()
        XCTAssertGreaterThanOrEqual(conn2Sent.count, 1)
        let setup2Obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(conn2Sent[0].utf8)) as? [String: Any])
        let setup2 = try XCTUnwrap(setup2Obj["setup"] as? [String: Any])
        let resumption2 = try XCTUnwrap(setup2["sessionResumption"] as? [String: Any])
        XCTAssertEqual(resumption2["handle"] as? String, "handle-gen-1")

        // Verify state transition sequence across rollover
        XCTAssertTrue(collectedEvents.contains(.stateChanged(.connecting)))
        XCTAssertTrue(collectedEvents.contains(.stateChanged(.ready)))
        XCTAssertTrue(collectedEvents.contains(.resumptionHandleUpdated("handle-gen-1")))
        XCTAssertTrue(collectedEvents.contains(.goAway(timeLeftSeconds: 15.0)))
        XCTAssertTrue(collectedEvents.contains(.stateChanged(.reconnecting)))
        XCTAssertTrue(collectedEvents.contains(.inputTranscript(text: "Welcome back", isInterim: false)))
    }

    func testLiveClientAutoReconnectsAfterTransientDisconnectAndSendsFramesWhenReady() async throws {
        let coordinator = MockLiveConnectionCoordinator()
        // First connection delivers setupComplete + resumption handle, then drops unexpectedly
        let conn1 = MockLiveWebSocketConnection(scriptedFrames: [
            .data(Data("{\"setupComplete\":{}}".utf8)),
            .data(Data("{\"sessionResumptionUpdate\":{\"newHandle\":\"transient-h1\",\"resumable\":true}}".utf8)),
        ], holdOpenAfterScript: false)
        // Second connection recovers with the cached resumption handle and stays open
        let conn2 = MockLiveWebSocketConnection(scriptedFrames: [
            .data(Data("{\"setupComplete\":{}}".utf8)),
            .data(Data("{\"serverContent\":{\"inputTranscription\":{\"text\":\"Recovered after drop\",\"finished\":true}}}".utf8)),
        ], holdOpenAfterScript: true)
        coordinator.enqueue(conn1)
        coordinator.enqueue(conn2)

        let client = GeminiLiveWebSocketClient(
            connectionFactory: { request in
                coordinator.record(request: request)
            },
            maxReconnectAttempts: 3,
            baseReconnectDelayNanoseconds: 5_000_000
        )

        let config = LiveObserverConfig(
            modelID: "gemini-4-live",
            systemInstruction: "Silent observer"
        )
        let stream = try await client.connect(config: config, apiKey: "AQ.reconnect_key")

        var events: [LiveObserverEvent] = []
        for await event in stream {
            events.append(event)
            if case .inputTranscript(let text, false) = event, text == "Recovered after drop" {
                try await client.sendAudioPCM16k(Data([0x01, 0x02, 0x03, 0x04]))
                try await client.sendVideoFrameJPEG(Data([0xFF, 0xD8, 0xFF, 0xD9]))
                try await client.sendContextUpdate("Active window: Xcode")
                try await client.sendToolResponseSilent(
                    callID: "call-9",
                    functionName: "inspect_screen",
                    result: "captured"
                )
                break
            }
        }
        await client.disconnect()

        XCTAssertEqual(coordinator.recordedRequests().count, 2)
        XCTAssertTrue(events.contains(.stateChanged(.reconnecting)))

        // conn2 should have sent setup (with transient-h1) + 4 client frames (audio, video, context, toolResponse)
        let conn2Sent = conn2.sentTexts()
        XCTAssertEqual(conn2Sent.count, 5)
        XCTAssertTrue(conn2Sent[0].contains("transient-h1"))
        XCTAssertTrue(conn2Sent[1].contains("audio/pcm;rate=16000"))
        XCTAssertTrue(conn2Sent[2].contains("image/jpeg"))
        XCTAssertTrue(conn2Sent[3].contains("Active window: Xcode"))
        XCTAssertTrue(conn2Sent[4].contains("SILENT"))
    }
}

// MARK: - Deterministic Mock Live WebSocket Connection

private final class MockLiveConnectionCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [MockLiveWebSocketConnection] = []
    private var requests: [URLRequest] = []

    func enqueue(_ connection: MockLiveWebSocketConnection) {
        lock.withLock {
            queue.append(connection)
        }
    }

    func record(request: URLRequest) -> MockLiveWebSocketConnection {
        lock.withLock {
            requests.append(request)
            if !queue.isEmpty {
                return queue.removeFirst()
            }
            return MockLiveWebSocketConnection(scriptedFrames: [])
        }
    }

    func recordedRequests() -> [URLRequest] {
        lock.withLock { requests }
    }
}

private final class MockLiveWebSocketConnection: LiveWebSocketConnectionProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [LiveWebSocketFrame]
    private var sent: [String] = []
    private var isClosed = false
    private let holdOpenAfterScript: Bool
    private var parkedContinuation: CheckedContinuation<LiveWebSocketFrame, Error>?

    init(scriptedFrames: [LiveWebSocketFrame], holdOpenAfterScript: Bool = false) {
        self.frames = scriptedFrames
        self.holdOpenAfterScript = holdOpenAfterScript
    }

    func resume() {}

    func sendText(_ text: String) async throws {
        lock.withLock {
            sent.append(text)
        }
    }

    func receiveFrame() async throws -> LiveWebSocketFrame {
        enum NextAction {
            case closed
            case frame(LiveWebSocketFrame)
            case disconnect
            case park
        }

        let action: NextAction = lock.withLock {
            if isClosed { return .closed }
            if !frames.isEmpty { return .frame(frames.removeFirst()) }
            return holdOpenAfterScript ? .park : .disconnect
        }

        switch action {
        case .closed:
            throw URLError(.cancelled)
        case .frame(let frame):
            return frame
        case .disconnect:
            throw URLError(.networkConnectionLost)
        case .park:
            return try await withCheckedThrowingContinuation { continuation in
                let closedNow: Bool = lock.withLock {
                    if isClosed { return true }
                    parkedContinuation = continuation
                    return false
                }
                if closedNow {
                    continuation.resume(throwing: URLError(.cancelled))
                }
            }
        }
    }

    func close(code: URLSessionWebSocketTask.CloseCode, reason: String?) {
        let cont: CheckedContinuation<LiveWebSocketFrame, Error>? = lock.withLock {
            isClosed = true
            let current = parkedContinuation
            parkedContinuation = nil
            return current
        }
        cont?.resume(throwing: URLError(.cancelled))
    }

    func currentCloseInfo() -> (code: Int, reason: String?) {
        (0, nil)
    }

    func sentTexts() -> [String] {
        lock.withLock { sent }
    }
}
