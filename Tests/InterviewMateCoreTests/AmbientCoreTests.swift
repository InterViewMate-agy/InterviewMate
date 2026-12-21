import Foundation
import XCTest
@testable import InterviewMateCore

final class AmbientCoreTests: XCTestCase {

    // MARK: - 1. AppSettings v0.0.2 Backward Compatibility & AmbientSettings Clamping

    func testAppSettingsV002BackwardCompatibilityAndAmbientSettingsRangeClamping() throws {
        // v0.0.2 persisted settings JSON without any `ambient` key must decode cleanly to `.default`
        let v002JSON = Data("""
        {
          "selectedModelID": "gemini-4-hydrogen",
          "screenAnalysisModelID": "gemini-4-neon",
          "fallbackModelChain": ["gemini-4-neon", "gemini-4-hydrogen"],
          "selectedPreset": "systemDesign",
          "hudOpacity": 0.82
        }
        """.utf8)

        let decoded = try JSONDecoder().decode(AppSettings.self, from: v002JSON)
        XCTAssertEqual(decoded.selectedPreset, .systemDesign)
        XCTAssertEqual(decoded.hudOpacity, 0.82, accuracy: 0.0001)
        XCTAssertEqual(decoded.ambient, .default)
        XCTAssertEqual(decoded.ambient.presenceStyle, .ambientWhisperFirst)
        XCTAssertEqual(decoded.ambient.surfaceStyle, .matteObsidian)
        XCTAssertTrue(decoded.ambient.enableProactiveWhispers)
        XCTAssertEqual(decoded.ambient.whisperCooldownSeconds, 12.0)
        XCTAssertTrue(decoded.ambient.ghostDimEnabled)
        XCTAssertEqual(decoded.ambient.ghostDimDelaySeconds, 10.0)
        XCTAssertEqual(decoded.ambient.ghostOpacity, 0.45)
        XCTAssertTrue(decoded.ambient.autoRecedeEnabled)
        XCTAssertEqual(decoded.ambient.autoRecedeDelaySeconds, 25.0)
        XCTAssertTrue(decoded.ambient.autoExpandOnCodeOrDiff)
        XCTAssertTrue(decoded.ambient.defaultAnchorTopCenter)

        // Non-finite values in init fall back cleanly to safe defaults
        let nonFinite = AmbientSettings(
            whisperCooldownSeconds: .nan,
            ghostDimDelaySeconds: .infinity,
            ghostOpacity: -.infinity,
            autoRecedeDelaySeconds: .nan
        )
        XCTAssertEqual(nonFinite.whisperCooldownSeconds, 12.0)
        XCTAssertEqual(nonFinite.ghostDimDelaySeconds, 10.0)
        XCTAssertEqual(nonFinite.ghostOpacity, 0.45)
        XCTAssertEqual(nonFinite.autoRecedeDelaySeconds, 25.0)

        // Out-of-range JSON values clamp strictly into documented bounds
        let extremeLowJSON = Data("""
        {
          "presenceStyle": "ambientAutoExpand",
          "surfaceStyle": "frostedGlass",
          "enableProactiveWhispers": false,
          "whisperCooldownSeconds": 1.0,
          "ghostDimDelaySeconds": 0.5,
          "ghostOpacity": 0.01,
          "autoRecedeDelaySeconds": 2.0
        }
        """.utf8)
        let clampedLow = try JSONDecoder().decode(AmbientSettings.self, from: extremeLowJSON)
        XCTAssertEqual(clampedLow.presenceStyle, .ambientAutoExpand)
        XCTAssertEqual(clampedLow.surfaceStyle, .frostedGlass)
        XCTAssertFalse(clampedLow.enableProactiveWhispers)
        XCTAssertEqual(clampedLow.whisperCooldownSeconds, 5.0)
        XCTAssertEqual(clampedLow.ghostDimDelaySeconds, 3.0)
        XCTAssertEqual(clampedLow.ghostOpacity, 0.2)
        XCTAssertEqual(clampedLow.autoRecedeDelaySeconds, 8.0)

        let extremeHighJSON = Data("""
        {
          "whisperCooldownSeconds": 999.0,
          "ghostDimDelaySeconds": 500.0,
          "ghostOpacity": 1.5,
          "autoRecedeDelaySeconds": 9999.0
        }
        """.utf8)
        let clampedHigh = try JSONDecoder().decode(AmbientSettings.self, from: extremeHighJSON)
        XCTAssertEqual(clampedHigh.whisperCooldownSeconds, 60.0)
        XCTAssertEqual(clampedHigh.ghostDimDelaySeconds, 120.0)
        XCTAssertEqual(clampedHigh.ghostOpacity, 0.85)
        XCTAssertEqual(clampedHigh.autoRecedeDelaySeconds, 300.0)
    }

    // MARK: - 2. LiveWireCodec Setup Declaration Gating for `emit_ambient_whisper`

    func testLiveWireCodecSetupIncludesEmitAmbientWhisperWhenEnabledAndOmitsWhenDisabled() throws {
        // Enabled (default): 3 NON_BLOCKING tools including emit_ambient_whisper
        let enabledConfig = LiveObserverConfig(
            modelID: "gemini-4-live",
            systemInstruction: "Silent observer",
            enableProactiveWhispers: true
        )
        let enabledData = try LiveWireCodec.encodeSetup(config: enabledConfig)
        let enabledRoot = try XCTUnwrap(JSONSerialization.jsonObject(with: enabledData) as? [String: Any])
        let enabledSetup = try XCTUnwrap(enabledRoot["setup"] as? [String: Any])
        let enabledTools = try XCTUnwrap(enabledSetup["tools"] as? [[String: Any]])
        let enabledDecls = try XCTUnwrap(enabledTools.first?["functionDeclarations"] as? [[String: Any]])

        XCTAssertEqual(enabledDecls.count, 3)
        let whisperDecl = try XCTUnwrap(enabledDecls.first(where: { $0["name"] as? String == "emit_ambient_whisper" }))
        XCTAssertEqual(whisperDecl["behavior"] as? String, "NON_BLOCKING")

        let params = try XCTUnwrap(whisperDecl["parameters"] as? [String: Any])
        let required = Set(params["required"] as? [String] ?? [])
        XCTAssertEqual(required, ["headline", "category"])

        let props = try XCTUnwrap(params["properties"] as? [String: Any])
        XCTAssertEqual((props["headline"] as? [String: Any])?["type"] as? String, "STRING")
        XCTAssertEqual((props["detail"] as? [String: Any])?["type"] as? String, "STRING")
        XCTAssertEqual((props["ttl_seconds"] as? [String: Any])?["type"] as? String, "NUMBER")
        let catEnum = Set(((props["category"] as? [String: Any])?["enum"] as? [String]) ?? [])
        XCTAssertEqual(catEnum, ["leadHook", "edgeCase", "complexity", "metricRecall", "storyCue", "followUp"])

        // Disabled: omit emit_ambient_whisper cleanly
        let disabledConfig = LiveObserverConfig(
            modelID: "gemini-4-live",
            systemInstruction: "Silent observer",
            enableProactiveWhispers: false
        )
        let disabledData = try LiveWireCodec.encodeSetup(config: disabledConfig)
        let disabledRoot = try XCTUnwrap(JSONSerialization.jsonObject(with: disabledData) as? [String: Any])
        let disabledSetup = try XCTUnwrap(disabledRoot["setup"] as? [String: Any])
        let disabledTools = try XCTUnwrap(disabledSetup["tools"] as? [[String: Any]])
        let disabledDecls = try XCTUnwrap(disabledTools.first?["functionDeclarations"] as? [[String: Any]])

        XCTAssertEqual(disabledDecls.count, 2)
        XCTAssertNil(disabledDecls.first(where: { $0["name"] as? String == "emit_ambient_whisper" }))
    }

    // MARK: - 3. LiveWireCodec Whisper Decoding, Clamping & Automatic SILENT Tool Ack

    func testLiveWireCodecDecodesEmitAmbientWhisperClampsFieldsSkipsBlankAndLiveClientAutoAcknowledges() async throws {
        // 3A. Decode valid whisper with oversized headline/detail & out-of-range ttl_seconds
        let longHeadline = String(repeating: "H", count: 180)
        let longDetail = String(repeating: "D", count: 160)
        let validFrame = """
        {
          "toolCall": {
            "functionCalls": [
              {
                "id": "call-whisper-1",
                "name": "emit_ambient_whisper",
                "args": {
                  "headline": "\(longHeadline)",
                  "detail": "\(longDetail)",
                  "category": "edgeCase",
                  "ttl_seconds": 99
                }
              },
              {
                "id": "call-whisper-low-ttl",
                "name": "emit_ambient_whisper",
                "args": {
                  "headline": "Check integer overflow on mid calculation",
                  "category": "edge_case",
                  "ttl_seconds": 1.5
                }
              },
              {
                "id": "call-whisper-blank",
                "name": "emit_ambient_whisper",
                "args": {
                  "headline": "   \n  ",
                  "category": "leadHook",
                  "ttl_seconds": true
                }
              }
            ]
          }
        }
        """

        let decoded = try LiveWireCodec.decodeFrame(.data(Data(validFrame.utf8)))
        // Blank headline skipped -> only 2 ambientWhisper events emitted
        XCTAssertEqual(decoded.events.count, 2)
        // All 3 tool calls receive silent auto-acknowledgements so Gemini Live never stalls
        XCTAssertEqual(decoded.autoAcknowledgements.count, 3)
        XCTAssertEqual(
            decoded.autoAcknowledgements[0],
            LiveToolAutoAcknowledgement(callID: "call-whisper-1", functionName: "emit_ambient_whisper", result: "whisper_displayed")
        )
        XCTAssertEqual(
            decoded.autoAcknowledgements[2],
            LiveToolAutoAcknowledgement(callID: "call-whisper-blank", functionName: "emit_ambient_whisper", result: "ignored_empty_headline")
        )

        if case .ambientWhisper(let w1) = decoded.events[0] {
            XCTAssertLessThanOrEqual(w1.headline.count, 140)
            XCTAssertTrue(w1.headline.hasSuffix("..."))
            XCTAssertLessThanOrEqual(w1.detail?.count ?? 0, 120)
            XCTAssertEqual(w1.category, .edgeCase)
            XCTAssertEqual(w1.ttlSeconds, 20.0)
            XCTAssertFalse(w1.isFromTier2Stream)
        } else {
            XCTFail("Expected first event to be .ambientWhisper")
        }

        if case .ambientWhisper(let w2) = decoded.events[1] {
            XCTAssertEqual(w2.headline, "Check integer overflow on mid calculation")
            XCTAssertNil(w2.detail)
            XCTAssertEqual(w2.category, .edgeCase)
            XCTAssertEqual(w2.ttlSeconds, 5.0)
        } else {
            XCTFail("Expected second event to be .ambientWhisper")
        }

        // 3B. Live mock client: verify enableProactiveWhispers forwarding AND automatic SILENT toolResponse on wire!
        let disabledConn = AmbientMockWSConnection(scriptedFrames: [
            .data(Data("{\"setupComplete\":{}}".utf8)),
        ])
        let disabledClient = GeminiLiveWebSocketClient(
            connectionFactory: { _ in disabledConn },
            maxReconnectAttempts: 0,
            baseReconnectDelayNanoseconds: 0
        )
        let disabledStream = try await disabledClient.connect(
            config: LiveObserverConfig(
                modelID: "gemini-4-live",
                systemInstruction: "Silent",
                enableProactiveWhispers: false
            ),
            apiKey: "AQ.ambient_disabled_key"
        )
        for await event in disabledStream {
            if case .stateChanged(.ready) = event { break }
        }
        await disabledClient.disconnect()
        let disabledSetupText = try XCTUnwrap(disabledConn.sentTexts().first)
        XCTAssertFalse(disabledSetupText.contains("emit_ambient_whisper"))

        let whisperFrame = """
        {
          "toolCall": {
            "functionCalls": [
              {
                "id": "call-live-w-42",
                "name": "emit_ambient_whisper",
                "args": {
                  "headline": "Mention p99 drop from 180ms to 42ms",
                  "detail": "Payments ledger outbox cutover metric",
                  "category": "metricRecall",
                  "ttl_seconds": 12
                }
              }
            ]
          }
        }
        """
        let liveConn = AmbientMockWSConnection(scriptedFrames: [
            .data(Data("{\"setupComplete\":{}}".utf8)),
            .data(Data(whisperFrame.utf8)),
        ])
        let liveClient = GeminiLiveWebSocketClient(
            connectionFactory: { _ in liveConn },
            maxReconnectAttempts: 0,
            baseReconnectDelayNanoseconds: 0
        )
        let liveStream = try await liveClient.connect(
            config: LiveObserverConfig(
                modelID: "gemini-4-live",
                systemInstruction: "Silent",
                enableProactiveWhispers: true
            ),
            apiKey: "AQ.ambient_enabled_key"
        )

        var receivedWhisper: AmbientWhisper?
        for await event in liveStream {
            if case .ambientWhisper(let whisper) = event {
                receivedWhisper = whisper
                break
            }
        }
        await liveClient.disconnect()

        let whisper = try XCTUnwrap(receivedWhisper)
        XCTAssertEqual(whisper.headline, "Mention p99 drop from 180ms to 42ms")
        XCTAssertEqual(whisper.detail, "Payments ledger outbox cutover metric")
        XCTAssertEqual(whisper.category, .metricRecall)
        XCTAssertEqual(whisper.ttlSeconds, 12.0)

        let sent = liveConn.sentTexts()
        XCTAssertGreaterThanOrEqual(sent.count, 2)
        XCTAssertTrue(sent[0].contains("emit_ambient_whisper"))

        let ackObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(sent[1].utf8)) as? [String: Any])
        let responses = try XCTUnwrap((ackObj["toolResponse"] as? [String: Any])?["functionResponses"] as? [[String: Any]])
        XCTAssertEqual(responses.count, 1)
        XCTAssertEqual(responses[0]["id"] as? String, "call-live-w-42")
        XCTAssertEqual(responses[0]["name"] as? String, "emit_ambient_whisper")
        let responseBody = try XCTUnwrap(responses[0]["response"] as? [String: Any])
        XCTAssertEqual(responseBody["result"] as? String, "whisper_displayed")
        XCTAssertEqual(responseBody["scheduling"] as? String, "SILENT")
    }

    // MARK: - 4. PromptBuilder: Streaming `extractLeadWhisper`, `containsCodeFence` & LeetCode Purity

    func testPromptBuilderExtractLeadWhisperStreamingContainsCodeFenceAndLeetCodeWhisperRules() {
        let builder = PromptBuilder()
        let lcPreset = InterviewPresetProfile.builtIn(for: .leetcode)
        let behPreset = InterviewPresetProfile.builtIn(for: .behavioral)
        let resPreset = InterviewPresetProfile.builtIn(for: .researchDeepDive)
        let genPreset = InterviewPresetProfile.builtIn(for: .general)

        // 4A. Streaming partial / broken markdown chunks MUST NOT emit premature fragments
        XCTAssertNil(builder.extractLeadWhisper(from: "", mode: .coding, preset: lcPreset))
        XCTAssertNil(builder.extractLeadWhisper(from: "**Le", mode: .coding, preset: lcPreset))
        XCTAssertNil(builder.extractLeadWhisper(from: "**Lead:**", mode: .coding, preset: lcPreset))
        XCTAssertNil(builder.extractLeadWhisper(from: "**Lead:** Use a", mode: .coding, preset: lcPreset))
        XCTAssertNil(builder.extractLeadWhisper(from: "**Lead:** Use a **hash map for", mode: .coding, preset: lcPreset))
        XCTAssertNil(builder.extractLeadWhisper(from: "**Lead:** Use `O(1", mode: .coding, preset: lcPreset))

        // 4B. Complete first sentence emits clean headline with zero dangling markdown markers
        let chunk1 = "**Lead:** Use a hash map plus doubly-linked list for O(1) get and put."
        let w1 = builder.extractLeadWhisper(from: chunk1, mode: .coding, preset: lcPreset)
        XCTAssertEqual(w1?.headline, "Use a hash map plus doubly-linked list for O(1) get and put.")
        XCTAssertNil(w1?.detail)
        XCTAssertEqual(w1?.category, .complexity)
        XCTAssertEqual(w1?.isFromTier2Stream, true)

        // 4C. Half-streamed second bullet with dangling `**` must NOT leak into detail
        let chunk2 = chunk1 + "\n- **Edge "
        let w2 = builder.extractLeadWhisper(from: chunk2, mode: .coding, preset: lcPreset)
        XCTAssertEqual(w2?.headline, "Use a hash map plus doubly-linked list for O(1) get and put.")
        XCTAssertNil(w2?.detail)

        // 4D. Completed second bullet populates crisp detail with markdown stripped
        let chunk3 = chunk1 + "\n- **Clarify:** Guard `capacity <= 0` and single-node eviction.\n```swift\nfinal class LRUCache {}\n```"
        let w3 = builder.extractLeadWhisper(from: chunk3, mode: .coding, preset: lcPreset)
        XCTAssertEqual(w3?.headline, "Use a hash map plus doubly-linked list for O(1) get and put.")
        XCTAssertEqual(w3?.detail, "Clarify: Guard capacity <= 0 and single-node eviction.")
        XCTAssertFalse(w3?.headline.contains("**") ?? true)
        XCTAssertFalse(w3?.detail?.contains("`") ?? true)

        // 4E. Preset/mode category accuracy
        let edgeWhisper = builder.extractLeadWhisper(
            from: "**Lead:** Root cause is an off-by-one overflow bug on empty input.\n",
            mode: .coding,
            preset: lcPreset
        )
        XCTAssertEqual(edgeWhisper?.category, .edgeCase)

        let storyWhisper = builder.extractLeadWhisper(
            from: "**Lead:** Led cross-team RFC to resolve schema ownership conflict.\n",
            mode: .behavioral,
            preset: behPreset
        )
        XCTAssertEqual(storyWhisper?.category, .storyCue)

        let metricWhisper = builder.extractLeadWhisper(
            from: "**Lead:** Asymmetric INT4 KV quantization delivered 3.4x compression and 1.8x throughput.\n",
            mode: .general,
            preset: resPreset
        )
        XCTAssertEqual(metricWhisper?.category, .metricRecall)

        let generalWhisper = builder.extractLeadWhisper(
            from: "**Lead:** Prefer read-through caching with bounded TTL to keep readers simple.\n",
            mode: .general,
            preset: genPreset
        )
        XCTAssertEqual(generalWhisper?.category, .leadHook)

        // 4F. containsCodeFence fast detection
        XCTAssertFalse(builder.containsCodeFence(""))
        XCTAssertFalse(builder.containsCodeFence("**Lead:** Inline `O(n)` code without a block."))
        XCTAssertTrue(builder.containsCodeFence("```swift\nlet x = 1\n```"))
        XCTAssertTrue(builder.containsCodeFence("**Lead:** Optimal solution.\r\n  ```python\ndef solve(): pass"))
        XCTAssertTrue(builder.containsCodeFence("Summary\n~~~go\nfunc main() {}"))

        // 4G. Observer system prompt includes emit_ambient_whisper anti-spam & LeetCode zero-Global-Memory rules
        let lcObserver = builder.buildLiveObserverSystemInstruction(
            context: InterviewContext(resumeSummary: "SECRET_CV_MUST_NOT_APPEAR"),
            visionTriggerMode: .dynamicOnDemand,
            memoryContext: nil,
            preset: lcPreset
        )
        XCTAssertTrue(lcObserver.contains("PROACTIVE MICRO-WHISPER POLICY (`emit_ambient_whisper`"))
        XCTAssertTrue(lcObserver.contains("within 12 seconds"))
        XCTAssertTrue(lcObserver.contains("NEVER cite CV, resume, past projects, or Global Memory"))
        XCTAssertFalse(lcObserver.contains("SECRET_CV_MUST_NOT_APPEAR"))

        let resObserver = builder.buildLiveObserverSystemInstruction(
            context: InterviewContext(),
            visionTriggerMode: .dynamicOnDemand,
            memoryContext: nil,
            preset: resPreset
        )
        XCTAssertTrue(resObserver.contains("Compact Interview Memory Digest"))
        XCTAssertTrue(resObserver.contains("emit_ambient_whisper"))
    }

    // MARK: - 5. Ambient Parsing & Live Client Regressions

    func testExtractLeadWhisperPreservesMathPointersDundersPrefersLeadAndNeverErasesDetailMidStream() {
        let builder = PromptBuilder()
        let lcPreset = InterviewPresetProfile.builtIn(for: .leetcode)

        // Math `*`, C++ pointers `Node*` / `int *ptr`, and Python dunders `__init__` / `self.__dict__`
        // MUST survive intact and NEVER stall streaming when unpaired.
        let mathStreaming = "**Lead:** Dynamic programming runs in O(N * M) using Node* prev and __init__ setup"
        let mathWhisper = builder.extractLeadWhisper(from: mathStreaming, mode: .coding, preset: lcPreset)
        XCTAssertEqual(mathWhisper?.headline, "Dynamic programming runs in O(N * M) using Node* prev and __init__ setup")
        XCTAssertEqual(mathWhisper?.category, .complexity)

        // Paired emphasis (`*monotonic*`, `__Key Point:__`) still strips cleanly while backticks protect verbatim
        let mixedMarkdown = "**Lead:** Use a *monotonic* stack for `O(N * M)` and `self.__dict__` lookup.\n- __Key Point:__ Guard `Node*` null dereference cleanly.\n"
        let mixedWhisper = builder.extractLeadWhisper(from: mixedMarkdown, mode: .coding, preset: lcPreset)
        XCTAssertEqual(mixedWhisper?.headline, "Use a monotonic stack for O(N * M) and self.__dict__ lookup.")
        XCTAssertEqual(mixedWhisper?.detail, "Key Point: Guard Node* null dereference cleanly.")

        // Mid-stream detail MUST NOT vanish when an unclosed backtick or bold opens at the tail
        let detailBeforeOpen = "**Lead:** Use a hash map plus doubly-linked list.\n- **Clarify:** Check capacity <= 0 and "
        let detailDuringOpenBacktick = detailBeforeOpen + "`O(1"
        let detailDuringOpenBold = detailBeforeOpen + "**empty"
        let wBefore = builder.extractLeadWhisper(from: detailBeforeOpen, mode: .coding, preset: lcPreset)
        let wDuringBacktick = builder.extractLeadWhisper(from: detailDuringOpenBacktick, mode: .coding, preset: lcPreset)
        let wDuringBold = builder.extractLeadWhisper(from: detailDuringOpenBold, mode: .coding, preset: lcPreset)
        XCTAssertEqual(wBefore?.detail, "Clarify: Check capacity <= 0 and")
        XCTAssertEqual(wDuringBacktick?.detail, "Clarify: Check capacity <= 0 and")
        XCTAssertEqual(wDuringBold?.detail, "Clarify: Check capacity <= 0 and")

        // Prefer explicit `**Lead:**` line over a preceding heading (`### Optimal Approach`)
        let headedMarkdown = """
        ### Optimal Approach
        **Lead:** Maintain two pointers converging from both ends in O(n) time.
        - **Clarify:** Input array can contain duplicate values.
        """
        let headedWhisper = builder.extractLeadWhisper(from: headedMarkdown, mode: .coding, preset: lcPreset)
        XCTAssertEqual(headedWhisper?.headline, "Maintain two pointers converging from both ends in O(n) time.")
        XCTAssertEqual(headedWhisper?.detail, "Clarify: Input array can contain duplicate values.")

        // Default PromptBuilderProtocol extension aligns 140/120 limits, `**Lead:**` preference, and matching fence markers
        let defaultBuilder = AmbientDefaultExtensionPromptBuilder()
        let nestedFenceMarkdown = """
        ~~~text
        ```ignored inside tilde fence
        ### Heading
        **Lead:** Should stay ignored inside tilde fence.
        ~~~
        ### Approach Overview
        **Lead:** \(String(repeating: "A", count: 160))
        - \(String(repeating: "B", count: 150))
        """
        let defaultWhisper = defaultBuilder.extractLeadWhisper(from: nestedFenceMarkdown, mode: .general, preset: nil)
        XCTAssertEqual(defaultWhisper?.headline.count, 140)
        XCTAssertTrue(defaultWhisper?.headline.hasPrefix("AAAA") == true)
        XCTAssertEqual(defaultWhisper?.detail?.count, 120)
        XCTAssertTrue(defaultWhisper?.detail?.hasPrefix("BBBB") == true)
    }

    func testClassifyLeadWhisperCategoryUsesWordBoundariesAndDigitAnchoredUnits() {
        let builder = PromptBuilder()
        let sdPreset = InterviewPresetProfile.builtIn(for: .systemDesign)
        let lcPreset = InterviewPresetProfile.builtIn(for: .leetcode)

        // Substring traps ("systems", "index ", "slow", "https", "0x10") MUST NOT misclassify as `.metricRecall`
        let sdPlain = builder.extractLeadWhisper(
            from: "**Lead:** Design distributed systems with slow index lookups over https using 0x10 flags.\n",
            mode: .systemDesign,
            preset: sdPreset
        )
        XCTAssertEqual(sdPlain?.category, .leadHook)

        // Substring traps ("debug", "lifecycle") MUST NOT misclassify as `.edgeCase`
        let lcPlain = builder.extractLeadWhisper(
            from: "**Lead:** Debug the component lifecycle cleanly with modular helpers.\n",
            mode: .coding,
            preset: lcPreset
        )
        XCTAssertEqual(lcPlain?.category, .leadHook)

        // Genuine digit-anchored metrics & whole-word units MUST classify as `.metricRecall`
        let sdMetricMS = builder.extractLeadWhisper(
            from: "**Lead:** Keep read path under 42ms using regional read replicas.\n",
            mode: .systemDesign,
            preset: sdPreset
        )
        XCTAssertEqual(sdMetricMS?.category, .metricRecall)

        let sdMetricX = builder.extractLeadWhisper(
            from: "**Lead:** Batching cuts write amplification by 3.5x across partitions.\n",
            mode: .systemDesign,
            preset: sdPreset
        )
        XCTAssertEqual(sdMetricX?.category, .metricRecall)

        // Genuine whole-word edge-case terms MUST classify as `.edgeCase`
        let lcRealBug = builder.extractLeadWhisper(
            from: "**Lead:** Fix the cycle detection bug when the graph is disconnected.\n",
            mode: .coding,
            preset: lcPreset
        )
        XCTAssertEqual(lcRealBug?.category, .edgeCase)
    }

    func testContractsResilientDecodingPreservesSettingsOnUnknownFutureEnumsAndClampsWhisperTTL() throws {
        // Unknown future enum values in AppSettings & AmbientSettings must NOT wipe persisted user preferences
        let futureSettingsJSON = Data("""
        {
          "apiBackend": "futureQuantumCloud",
          "selectedModelID": "gemini-4-carbon",
          "selectedPreset": "futurePairProgramming",
          "thinkingLevel": "futureOmega",
          "hudOpacity": 0.77,
          "ambient": {
            "presenceStyle": "futureHologram",
            "surfaceStyle": "futureLiquidGlass",
            "ghostOpacity": 0.62,
            "whisperCooldownSeconds": 18.0
          }
        }
        """.utf8)

        let decodedSettings = try JSONDecoder().decode(AppSettings.self, from: futureSettingsJSON)
        XCTAssertEqual(decodedSettings.apiBackend, AppSettings.default.apiBackend)
        XCTAssertEqual(decodedSettings.selectedModelID, "gemini-4-carbon")
        XCTAssertEqual(decodedSettings.selectedPreset, AppSettings.default.selectedPreset)
        XCTAssertEqual(decodedSettings.thinkingLevel, AppSettings.default.thinkingLevel)
        XCTAssertEqual(decodedSettings.hudOpacity, 0.77, accuracy: 0.0001)
        XCTAssertEqual(decodedSettings.ambient.presenceStyle, .ambientWhisperFirst)
        XCTAssertEqual(decodedSettings.ambient.surfaceStyle, .matteObsidian)
        XCTAssertEqual(decodedSettings.ambient.ghostOpacity, 0.62, accuracy: 0.0001)
        XCTAssertEqual(decodedSettings.ambient.whisperCooldownSeconds, 18.0, accuracy: 0.0001)

        // AmbientWhisper resilient decode falls back unknown category to `.leadHook` and clamps `ttlSeconds` into 3...60
        let futureWhisperLow = try JSONDecoder().decode(
            AmbientWhisper.self,
            from: Data("{\"headline\":\"Check bounds\",\"category\":\"futureAlert\",\"ttlSeconds\":0.5}".utf8)
        )
        XCTAssertEqual(futureWhisperLow.headline, "Check bounds")
        XCTAssertEqual(futureWhisperLow.category, .leadHook)
        XCTAssertEqual(futureWhisperLow.ttlSeconds, 3.0)

        let futureWhisperHigh = try JSONDecoder().decode(
            AmbientWhisper.self,
            from: Data("{\"headline\":\"Check bounds\",\"category\":\"complexity\",\"ttlSeconds\":999}".utf8)
        )
        XCTAssertEqual(futureWhisperHigh.category, .complexity)
        XCTAssertEqual(futureWhisperHigh.ttlSeconds, 60.0)
    }

    func testLiveClientDropsWhispersWhenDisabledAcksCombinedSetupFrameAndBlocksStaleSessionLeaks() async throws {
        // 1. Combined setupComplete + emit_ambient_whisper while enableProactiveWhispers == false:
        //    MUST still send SILENT toolResponse ACK on the wire AND drop `.ambientWhisper` from the stream!
        let combinedFrame = """
        {
          "setupComplete": {},
          "toolCall": {
            "functionCalls": [
              {
                "id": "call-disabled-w1",
                "name": "emit_ambient_whisper",
                "args": {
                  "headline": "Hallucinated whisper while disabled",
                  "category": "leadHook",
                  "ttl_seconds": 10
                }
              }
            ]
          },
          "serverContent": {
            "inputTranscription": { "text": "Hello candidate", "finished": true }
          }
        }
        """
        let disabledConn = AmbientMockWSConnection(scriptedFrames: [
            .data(Data(combinedFrame.utf8)),
        ])
        let client = GeminiLiveWebSocketClient(
            connectionFactory: { _ in disabledConn },
            maxReconnectAttempts: 0,
            baseReconnectDelayNanoseconds: 0
        )
        let stream1 = try await client.connect(
            config: LiveObserverConfig(
                modelID: "gemini-4-live",
                systemInstruction: "Silent",
                enableProactiveWhispers: false
            ),
            apiKey: "AQ.disabled_drop_key"
        )

        var events1: [LiveObserverEvent] = []
        for await event in stream1 {
            events1.append(event)
            if case .inputTranscript(let text, false) = event, text == "Hello candidate" {
                break
            }
        }
        await client.disconnect()

        XCTAssertFalse(events1.contains(where: { if case .ambientWhisper = $0 { return true }; return false }))
        let sent1 = disabledConn.sentTexts()
        XCTAssertTrue(sent1.contains(where: { $0.contains("call-disabled-w1") && $0.contains("SILENT") }))

        // 2. Stale session generation isolation across suspended ACK `await`:
        //    Conn A pauses inside `sendToolResponseSilent`; starting Conn B bumps sessionGeneration;
        //    releasing Conn A's send MUST NOT leak Conn A's events into Conn B's stream!
        let sendGate = AsyncTestGate()
        defer { sendGate.release() }
        let whisperFromA = """
        {
          "toolCall": {
            "functionCalls": [
              {
                "id": "call-stale-a",
                "name": "emit_ambient_whisper",
                "args": {
                  "headline": "STALE_WHISPER_FROM_GEN_1",
                  "category": "edgeCase"
                }
              }
            ]
          }
        }
        """
        let connA = AmbientMockWSConnection(
            scriptedFrames: [
                .data(Data("{\"setupComplete\":{}}".utf8)),
                .data(Data(whisperFromA.utf8)),
            ],
            pauseSendMatching: "call-stale-a",
            sendGate: sendGate
        )
        let connB = AmbientMockWSConnection(
            scriptedFrames: [
                .data(Data("{\"setupComplete\":{}}".utf8)),
                .data(Data("{\"serverContent\":{\"inputTranscription\":{\"text\":\"FRESH_GEN_2\",\"finished\":true}}}".utf8)),
            ]
        )
        let connQueue = AmbientConnectionQueue([connA, connB])
        let swapClient = GeminiLiveWebSocketClient(
            connectionFactory: { _ in connQueue.next() },
            maxReconnectAttempts: 0,
            baseReconnectDelayNanoseconds: 0
        )

        let streamA = try await swapClient.connect(
            config: LiveObserverConfig(modelID: "gemini-4-live", systemInstruction: "Gen 1", enableProactiveWhispers: true),
            apiKey: "AQ.gen1_key"
        )
        let drainATask = Task {
            for await _ in streamA {}
        }
        defer { drainATask.cancel() }

        // Wait until Conn A has entered `sendText` for `call-stale-a`
        await sendGate.waitUntilEntered()

        // Replace with Generation 2 while Generation 1 is suspended in ACK send
        let streamB = try await swapClient.connect(
            config: LiveObserverConfig(modelID: "gemini-4-live", systemInstruction: "Gen 2", enableProactiveWhispers: true),
            apiKey: "AQ.gen2_key"
        )
        // Release Generation 1's suspended send so its post-ACK guard executes while Gen 2 is active
        sendGate.release()
        await Task.yield()

        var eventsB: [LiveObserverEvent] = []
        for await event in streamB {
            eventsB.append(event)
            if case .inputTranscript(let text, false) = event, text == "FRESH_GEN_2" {
                break
            }
        }
        await swapClient.disconnect()
        await drainATask.value

        XCTAssertTrue(eventsB.contains(.inputTranscript(text: "FRESH_GEN_2", isInterim: false)))
        XCTAssertFalse(eventsB.contains(where: {
            if case .ambientWhisper(let w) = $0 { return w.headline.contains("STALE_WHISPER_FROM_GEN_1") }
            return false
        }))
    }
}

// MARK: - Deterministic Mock WebSocket Connection for Ambient Live Tests

private final class AsyncTestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var entered = false
    private var released = false
    private var enteredWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func signalEnteredAndWaitForRelease() async {
        let notifyEntered: CheckedContinuation<Void, Never>? = lock.withLock {
            entered = true
            let w = enteredWaiter
            enteredWaiter = nil
            return w
        }
        notifyEntered?.resume()

        let alreadyReleased: Bool = lock.withLock { released }
        if alreadyReleased { return }

        await withCheckedContinuation { cont in
            let doneNow: Bool = lock.withLock {
                if released { return true }
                releaseWaiter = cont
                return false
            }
            if doneNow { cont.resume() }
        }
    }

    func waitUntilEntered() async {
        let alreadyEntered: Bool = lock.withLock { entered }
        if alreadyEntered { return }
        await withCheckedContinuation { cont in
            let doneNow: Bool = lock.withLock {
                if entered { return true }
                enteredWaiter = cont
                return false
            }
            if doneNow { cont.resume() }
        }
    }

    func release() {
        let waiter: CheckedContinuation<Void, Never>? = lock.withLock {
            released = true
            let w = releaseWaiter
            releaseWaiter = nil
            return w
        }
        waiter?.resume()
    }
}

private final class AmbientConnectionQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [AmbientMockWSConnection]

    init(_ items: [AmbientMockWSConnection]) {
        self.items = items
    }

    func next() -> AmbientMockWSConnection {
        lock.withLock {
            items.isEmpty ? AmbientMockWSConnection(scriptedFrames: []) : items.removeFirst()
        }
    }
}

private struct AmbientDefaultExtensionPromptBuilder: PromptBuilderProtocol {
    func buildSystemInstruction(context: InterviewContext) -> String { "" }
    func buildLiveObserverSystemInstruction(context: InterviewContext, visionTriggerMode: VisionTriggerMode) -> String { "" }
    func buildRequest(
        backend: APIBackend,
        question: String?,
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        screenJPEG: Data?,
        audioWAV: Data?,
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?
    ) -> GeminiRequest {
        GeminiRequest(modelID: model.id, messages: [])
    }
    func buildDelegatedReasonerRequest(
        backend: APIBackend,
        delegated: DelegatedQuestion,
        transcript: [TranscriptSegment],
        context: InterviewContext,
        model: GeminiModel,
        thinkingLevel: ThinkingLevel,
        includeThoughts: Bool,
        temperature: Double,
        screenJPEG: Data?,
        clipboard: ClipboardContext?,
        activeWindow: ActiveWindowContext?
    ) -> GeminiRequest {
        GeminiRequest(modelID: model.id, messages: [])
    }
    func detectLatestQuestion(from transcript: [TranscriptSegment]) -> String? { nil }
}

private final class AmbientMockWSConnection: LiveWebSocketConnectionProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [LiveWebSocketFrame]
    private var sent: [String] = []
    private var isClosed = false
    private var parked: CheckedContinuation<LiveWebSocketFrame, Error>?
    private let pauseSendMatching: String?
    private let sendGate: AsyncTestGate?

    init(
        scriptedFrames: [LiveWebSocketFrame],
        pauseSendMatching: String? = nil,
        sendGate: AsyncTestGate? = nil
    ) {
        self.frames = scriptedFrames
        self.pauseSendMatching = pauseSendMatching
        self.sendGate = sendGate
    }

    func resume() {}

    func sendText(_ text: String) async throws {
        lock.withLock { sent.append(text) }
        if let token = pauseSendMatching, text.contains(token), let sendGate {
            await sendGate.signalEnteredAndWaitForRelease()
        }
    }

    func receiveFrame() async throws -> LiveWebSocketFrame {
        let nextFrame: LiveWebSocketFrame? = lock.withLock {
            if isClosed { return nil }
            return frames.isEmpty ? nil : frames.removeFirst()
        }
        if let nextFrame {
            return nextFrame
        }
        return try await withCheckedThrowingContinuation { continuation in
            let alreadyClosed: Bool = lock.withLock {
                if isClosed { return true }
                parked = continuation
                return false
            }
            if alreadyClosed {
                continuation.resume(throwing: URLError(.cancelled))
            }
        }
    }

    func close(code: URLSessionWebSocketTask.CloseCode, reason: String?) {
        let cont: CheckedContinuation<LiveWebSocketFrame, Error>? = lock.withLock {
            isClosed = true
            let current = parked
            parked = nil
            return current
        }
        cont?.resume(throwing: URLError(.cancelled))
    }

    func currentCloseInfo() -> (code: Int, reason: String?) { (0, nil) }

    func sentTexts() -> [String] {
        lock.withLock { sent }
    }
}
