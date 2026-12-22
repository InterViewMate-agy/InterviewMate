import Foundation
import Security
import XCTest
@testable import InterviewMateCore

final class PromptAndStorageTests: XCTestCase {

    // MARK: - PromptBuilder Tests

    func testPromptBuilderSystemInstructionsCoverModesStylesAndObserverSilence() {
        let builder = PromptBuilder()
        let context = InterviewContext(
            roleTitle: "Staff iOS Engineer",
            companyName: "Acme Corp",
            resumeSummary: "Led Swift concurrency migration cutting crashes by 60%.",
            jobDescription: "Distributed mobile sync, Swift 6, performance optimization.",
            customInstructions: "Always highlight Swift 6 Sendable guarantees.",
            interviewMode: .coding,
            answerStyle: .starFramework
        )

        let reasonerSystem = builder.buildSystemInstruction(context: context)
        XCTAssertTrue(reasonerSystem.contains("Staff iOS Engineer"))
        XCTAssertTrue(reasonerSystem.contains("Acme Corp"))
        XCTAssertTrue(reasonerSystem.contains("60%"))
        XCTAssertTrue(reasonerSystem.contains("Distributed mobile sync"))
        XCTAssertTrue(reasonerSystem.contains("Sendable guarantees"))
        XCTAssertTrue(reasonerSystem.contains("Time Complexity"))
        XCTAssertTrue(reasonerSystem.contains("Situation"))

        let observerDynamic = builder.buildLiveObserverSystemInstruction(
            context: context,
            visionTriggerMode: .dynamicOnDemand
        )
        XCTAssertTrue(observerDynamic.contains("NEVER speak out loud"))
        XCTAssertTrue(observerDynamic.contains("NEVER vocalize tool calls"))
        XCTAssertTrue(observerDynamic.contains("TURN-COMPLETION GATE"))
        XCTAssertTrue(observerDynamic.contains("NEGATIVE TRIGGER FILTER"))
        XCTAssertTrue(observerDynamic.contains("Can you hear me?"))
        XCTAssertTrue(observerDynamic.contains("DUPLICATE SUPPRESSION"))
        XCTAssertTrue(observerDynamic.contains("HIGH-SIGNAL HANDOFF PACKET"))
        XCTAssertTrue(observerDynamic.contains("ALREADY said"))
        XCTAssertTrue(observerDynamic.contains("FEW-SHOT CALIBRATION"))
        XCTAssertTrue(observerDynamic.contains("inspect_screen"))
        XCTAssertTrue(observerDynamic.contains("delegate_to_reasoner"))
        XCTAssertTrue(observerDynamic.contains("needs_screen_snapshot: true"))
        XCTAssertTrue(observerDynamic.contains("needs_screen_snapshot: false"))
        XCTAssertTrue(observerDynamic.contains("Staff iOS Engineer"))

        let observerOff = builder.buildLiveObserverSystemInstruction(
            context: context,
            visionTriggerMode: .off
        )
        XCTAssertTrue(observerOff.contains("NEVER call `inspect_screen`"))
        XCTAssertTrue(observerOff.contains("ALWAYS set `needs_screen_snapshot` to `false`"))
        XCTAssertFalse(observerOff.contains("needs_screen_snapshot: true"))
    }

    func testPromptBuilderReasonerIncludesLeadHookAntiClicheContinuityGroundingRubricsAndModelTier() {
        let builder = PromptBuilder()

        // 1. Core Reasoner quality guardrails + behavioral rubric
        let behavioralCtx = InterviewContext(
            roleTitle: "Senior Backend Engineer",
            companyName: "Stripe",
            resumeSummary: "Reduced checkout p99 latency from 420ms to 110ms.",
            interviewMode: .behavioral,
            answerStyle: .conciseBullets
        )
        let behavioralPrompt = builder.buildSystemInstruction(context: behavioralCtx)
        XCTAssertTrue(behavioralPrompt.contains("**Lead:** "))
        XCTAssertTrue(behavioralPrompt.contains("<= 16 words"))
        XCTAssertTrue(behavioralPrompt.contains("Great question!"))
        XCTAssertTrue(behavioralPrompt.contains("It is important to note"))
        XCTAssertTrue(behavioralPrompt.contains("CONVERSATION CONTINUITY"))
        XCTAssertTrue(behavioralPrompt.contains("ANTI-FABRICATION RESUME GROUNDING"))
        XCTAssertTrue(behavioralPrompt.contains("[your project]"))
        XCTAssertTrue(behavioralPrompt.contains("[your metric]"))
        XCTAssertTrue(behavioralPrompt.contains("60%+ weight"))

        // 2. System Design, Screen Analysis, and General rubrics
        let sdPrompt = builder.buildSystemInstruction(context: InterviewContext(interviewMode: .systemDesign))
        XCTAssertTrue(sdPrompt.contains("Scale & SLOs"))
        XCTAssertTrue(sdPrompt.contains("storage choice **and WHY**"))

        let screenPrompt = builder.buildSystemInstruction(context: InterviewContext(interviewMode: .screenAnalysis))
        XCTAssertTrue(screenPrompt.contains("exact function signatures"))
        XCTAssertTrue(screenPrompt.contains("Skip restating obvious screen text"))

        let generalPrompt = builder.buildSystemInstruction(context: InterviewContext(interviewMode: .general))
        XCTAssertTrue(generalPrompt.contains("Likely Follow-Up"))

        // 3. Model-Tier adaptation via buildRequest & buildDelegatedReasonerRequest
        let deepModel = GeminiModel.find(id: "gemini-4-neon")
        let deepReq = builder.buildRequest(
            backend: .geminiDeveloper,
            question: "Solve Edit Distance",
            transcript: [],
            context: InterviewContext(interviewMode: .coding),
            model: deepModel,
            thinkingLevel: .high,
            includeThoughts: true,
            temperature: 0.2,
            screenJPEG: nil,
            audioWAV: nil,
            clipboard: nil,
            activeWindow: nil
        )
        XCTAssertTrue(deepReq.systemInstruction?.contains("strictly inside internal thinking/thoughts") == true)
        XCTAssertTrue(deepReq.systemInstruction?.contains("Brute Force -> Optimal") == true)
        XCTAssertTrue(deepReq.messages[0].text?.contains("**Lead:** ") == true)

        let ultraFastModel = GeminiModel(
            id: "gemini-4-hydrogen-lite",
            displayName: "Gemini 4 Hydrogen Lite",
            description: "Ultra-fast Gemini 4 model",
            tier: .ultraFast,
            supportedThinkingLevels: [.auto, .low, .medium, .high],
            defaultThinkingLevel: .low
        )
        let delegated = DelegatedQuestion(
            id: "d-fast",
            question: "Explain CAP theorem trade-offs in DynamoDB",
            summaryContext: "Candidate just mentioned eventual consistency.",
            interviewMode: .general,
            needsScreenSnapshot: false,
            urgency: "immediate"
        )
        let fastReq = builder.buildDelegatedReasonerRequest(
            backend: .geminiDeveloper,
            delegated: delegated,
            transcript: [],
            context: InterviewContext(interviewMode: .general),
            model: ultraFastModel,
            thinkingLevel: .low,
            includeThoughts: false,
            temperature: 0.3,
            screenJPEG: nil,
            clipboard: nil,
            activeWindow: nil
        )
        XCTAssertTrue(fastReq.systemInstruction?.contains("120–200 words") == true)
    }

    func testPromptBuilderMultiScreenshotStatefulFollowUpAndDebugRefinementRequests() {
        let builder = PromptBuilder()
        let img1 = Data([0xFF, 0xD8, 0x01])
        let img2 = Data([0xFF, 0xD8, 0x02])
        let img3 = Data([0xFF, 0xD8, 0x03])

        // 1. Multi-screenshot chronological attachment ordering + prompt wording (skips empty Data)
        let multiReq = builder.buildRequest(
            backend: .geminiDeveloper,
            question: nil,
            transcript: [],
            context: InterviewContext(interviewMode: .general),
            model: GeminiModel.find(id: "gemini-4-neon"),
            thinkingLevel: .medium,
            includeThoughts: false,
            temperature: 0.3,
            screenJPEGs: [img1, Data(), img2, img3],
            audioWAV: nil,
            clipboard: nil,
            activeWindow: nil
        )
        XCTAssertEqual(multiReq.messages.count, 1)
        XCTAssertEqual(multiReq.messages[0].attachments, [.jpeg(img1), .jpeg(img2), .jpeg(img3)])
        let multiPrompt = multiReq.messages[0].text ?? ""
        XCTAssertTrue(multiPrompt.contains("3 chronological screenshots of the interview prompt/code are attached"))
        XCTAssertTrue(multiReq.systemInstruction?.contains("Screen Q&A") == true)

        // 2. Stateful multi-turn Follow-Up Request ([user, model, user])
        let previousAnswer = SuggestedAnswer(
            question: "Implement an LRU Cache with O(1) get and put",
            answerText: "**Lead:** Use a doubly-linked list plus hash map.\n```swift\nfinal class LRUCache {}\n```",
            modelID: "gemini-4-neon",
            mode: .coding,
            isStreaming: false
        )
        let followUpReq = builder.buildFollowUpRequest(
            backend: .geminiDeveloper,
            previousAnswer: previousAnswer,
            followUpPrompt: RefinementPreset.optimize.promptText,
            transcript: [TranscriptSegment(speaker: .interviewer, text: "Can you make it thread-safe?", isFinal: true)],
            context: InterviewContext(interviewMode: .general),
            model: GeminiModel.find(id: "gemini-4-neon"),
            thinkingLevel: .medium,
            includeThoughts: false,
            temperature: 0.3,
            screenJPEGs: [img1],
            clipboard: nil,
            activeWindow: ActiveWindowContext(appName: "Xcode", windowTitle: "LRUCache.swift")
        )
        XCTAssertEqual(followUpReq.messages.count, 3)
        XCTAssertEqual(followUpReq.messages[0].role, .user)
        XCTAssertEqual(followUpReq.messages[0].text, previousAnswer.question)
        XCTAssertEqual(followUpReq.messages[1].role, .model)
        XCTAssertEqual(followUpReq.messages[1].text, previousAnswer.answerText)
        XCTAssertEqual(followUpReq.messages[2].role, .user)
        XCTAssertEqual(followUpReq.messages[2].attachments, [.jpeg(img1)])
        XCTAssertTrue(followUpReq.messages[2].text?.contains(RefinementPreset.optimize.promptText) == true)
        XCTAssertTrue(followUpReq.messages[2].text?.contains("Stateful Follow-Up Refinement Rubric") == true)
        // Inherits coding mode from previousAnswer when context is .general while keeping systemInstruction immutable for KV cache
        XCTAssertTrue(followUpReq.systemInstruction?.contains("Interview Mode Rubric (Coding)") == true)

        // 3. Stateful multi-turn Debug & Fix Refinement Request
        let debugReq = builder.buildDebugRefinementRequest(
            backend: .geminiDeveloper,
            previousAnswer: previousAnswer,
            followUpNote: nil,
            currentScreenJPEGs: [img1, img2],
            transcript: [],
            context: InterviewContext(interviewMode: .general),
            model: GeminiModel.find(id: "gemini-4-neon"),
            thinkingLevel: .medium,
            includeThoughts: true,
            temperature: 0.2,
            clipboard: nil,
            activeWindow: nil
        )
        XCTAssertEqual(debugReq.messages.count, 3)
        XCTAssertEqual(debugReq.messages[0].role, .user)
        XCTAssertEqual(debugReq.messages[1].role, .model)
        XCTAssertEqual(debugReq.messages[2].role, .user)
        XCTAssertEqual(debugReq.messages[2].attachments, [.jpeg(img1), .jpeg(img2)])
        XCTAssertTrue(debugReq.messages[2].text?.contains("2 chronological screenshots") == true)
        XCTAssertTrue(debugReq.messages[2].text?.contains(RefinementPreset.debugScreen.promptText) == true)
        let debugTurnPrompt = debugReq.messages[2].text ?? ""
        XCTAssertTrue(debugTurnPrompt.contains("Debug & Fix Rubric"))
        XCTAssertTrue(debugTurnPrompt.contains("What Changed"))
        XCTAssertTrue(debugTurnPrompt.contains("Fixed Code"))
        XCTAssertTrue(debugTurnPrompt.contains("Complexity & Verification"))
        XCTAssertTrue(debugTurnPrompt.contains("CodeDiffEngine"))
        XCTAssertEqual(followUpReq.systemInstruction, debugReq.systemInstruction, "Follow-up and debug requests must keep systemInstruction byte-identical for KV-cache prefix reuse")
    }

    func testPromptBuilderDetectsQuestionsAndBuildsMultimodalAndDelegatedRequests() {
        let builder = PromptBuilder()
        let transcript = [
            TranscriptSegment(speaker: .interviewer, text: "Let's talk about caching in distributed systems.", isFinal: true),
            TranscriptSegment(speaker: .candidate, text: "Sure, I usually start with read-through vs write-through.", isFinal: true),
            TranscriptSegment(speaker: .interviewer, text: "How would you prevent cache stampedes under heavy load?", isFinal: true),
            TranscriptSegment(speaker: .candidate, text: "Good question, let me think for a second.", isFinal: true),
        ]

        let detected = builder.detectLatestQuestion(from: transcript)
        XCTAssertEqual(detected, "How would you prevent cache stampedes under heavy load?")

        // Short follow-up joins immediately preceding interviewer context
        let shortFollowUp = [
            TranscriptSegment(speaker: .interviewer, text: "We use Redis clusters across 3 regions.", isFinal: true),
            TranscriptSegment(speaker: .interviewer, text: "How does failover work?", isFinal: true),
        ]
        XCTAssertEqual(
            builder.detectLatestQuestion(from: shortFollowUp),
            "We use Redis clusters across 3 regions. How does failover work?"
        )

        // Imperative prompt without '?'
        let imperative = [
            TranscriptSegment(speaker: .interviewer, text: "Walk me through designing an LRU cache in Swift", isFinal: true),
        ]
        XCTAssertEqual(
            builder.detectLatestQuestion(from: imperative),
            "Walk me through designing an LRU cache in Swift"
        )

        // Build multimodal manual request
        let screenBytes = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let wavBytes = WAVEncoder.encode(samples: [10, 20, 30, 40])
        let req = builder.buildRequest(
            backend: .geminiDeveloper,
            question: nil,
            transcript: transcript,
            context: InterviewContext(interviewMode: .general, answerStyle: .conciseBullets),
            model: GeminiModel.find(id: "gemini-4-hydrogen"),
            thinkingLevel: .low,
            includeThoughts: false,
            temperature: 0.4,
            screenJPEG: screenBytes,
            audioWAV: wavBytes,
            clipboard: ClipboardContext(text: "func twoSum(_ nums: [Int], _ target: Int) -> [Int]", sourceAppName: "Xcode"),
            activeWindow: ActiveWindowContext(appName: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", windowTitle: "Solution.swift")
        )

        XCTAssertEqual(req.modelID, "gemini-4-hydrogen")
        XCTAssertEqual(req.thinkingLevel, .low)
        XCTAssertEqual(req.messages.count, 1)
        XCTAssertEqual(req.messages[0].attachments.count, 2)
        XCTAssertEqual(req.messages[0].attachments[0], .jpeg(screenBytes))
        XCTAssertEqual(req.messages[0].attachments[1], .wav(wavBytes))
        let promptText = req.messages[0].text ?? ""
        XCTAssertTrue(promptText.contains("cache stampedes"))
        XCTAssertTrue(promptText.contains("Xcode"))
        XCTAssertTrue(promptText.contains("func twoSum"))

        // Build delegated request overrides general mode with delegated interviewMode
        let delegated = DelegatedQuestion(
            id: "call-1",
            question: "Design a globally distributed URL shortener",
            summaryContext: "Must support 100k writes/sec and custom aliases",
            interviewMode: .systemDesign,
            needsScreenSnapshot: true,
            urgency: "immediate"
        )
        let delegatedReq = builder.buildDelegatedReasonerRequest(
            backend: .geminiDeveloper,
            delegated: delegated,
            transcript: transcript,
            context: InterviewContext(interviewMode: .general),
            model: GeminiModel.find(id: "gemini-4-neon"),
            thinkingLevel: .medium,
            includeThoughts: true,
            temperature: 0.3,
            screenJPEG: screenBytes,
            clipboard: nil,
            activeWindow: nil
        )
        XCTAssertTrue(delegatedReq.systemInstruction?.contains("System Design") == true)
        XCTAssertTrue(delegatedReq.messages[0].text?.contains("100k writes/sec") == true)
        XCTAssertEqual(delegatedReq.messages[0].attachments, [.jpeg(screenBytes)])
    }

    // MARK: - SettingsStore Tests

    func testSettingsStoreRoundTripResilientDecodeAndReset() {
        let suiteName = "com.interviewmate.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(userDefaults: defaults, storageKey: "test.settings")
        XCTAssertEqual(store.load(), .default)

        var custom = AppSettings.default
        custom.selectedModelID = "gemini-4-neon"
        custom.visionTriggerMode = .windowSwitchDiffGated
        custom.thinkingLevel = .high
        custom.hudOpacity = 0.72
        custom.context.roleTitle = "Principal Engineer"
        store.save(custom)

        XCTAssertEqual(store.load(), custom)

        // Resilient decoding of partial legacy JSON
        let partialJSON = Data("{\"selectedModelID\":\"gemini-4-carbon\",\"hudOpacity\":0.65}".utf8)
        defaults.set(partialJSON, forKey: "test.settings")
        let partialLoaded = store.load()
        XCTAssertEqual(partialLoaded.selectedModelID, "gemini-4-carbon")
        XCTAssertEqual(partialLoaded.hudOpacity, 0.65, accuracy: 0.0001)
        XCTAssertEqual(partialLoaded.visionTriggerMode, AppSettings.default.visionTriggerMode)

        // Corrupt JSON gracefully falls back to defaults
        defaults.set(Data("not-json-at-all{{{".utf8), forKey: "test.settings")
        XCTAssertEqual(store.load(), .default)

        // Reset removes stored payload
        store.save(custom)
        store.reset()
        XCTAssertEqual(store.load(), .default)
    }

    // MARK: - SecretStore Tests

    func testInMemorySecretStoreAndKeychainLifecycleWithEnvFallback() throws {
        let mem = InMemorySecretStore()
        XCTAssertNil(try mem.loadAPIKey())

        try mem.saveAPIKey("  AQ.sample_key_123 \n ")
        XCTAssertEqual(try mem.loadAPIKey(), "AQ.sample_key_123")

        try mem.saveAPIKey("   ")
        XCTAssertNil(try mem.loadAPIKey())

        try mem.saveAPIKey("AIzaSy_abc")
        try mem.deleteAPIKey()
        XCTAssertNil(try mem.loadAPIKey())

        // KeychainSecretStore full CRUD + GEMINI_API_KEY fallback using mock Keychain backend
        let backend = MockKeychainBackend()
        let keychain = KeychainSecretStore(
            service: "com.interviewmate.tests",
            account: "gemini-api-key",
            environmentLookup: { key in
                key == "GEMINI_API_KEY" ? "  AQ.env_fallback_key  " : nil
            },
            backend: backend
        )

        // When no item in Keychain, falls back to GEMINI_API_KEY env var
        XCTAssertEqual(try keychain.loadAPIKey(), "AQ.env_fallback_key")

        // Saving to Keychain takes precedence over env var
        try keychain.saveAPIKey("  AQ.keychain_stored_key  ")
        XCTAssertEqual(try keychain.loadAPIKey(), "AQ.keychain_stored_key")

        // Updating existing item in Keychain succeeds via update path
        try keychain.saveAPIKey("AIzaSy_updated_key")
        XCTAssertEqual(try keychain.loadAPIKey(), "AIzaSy_updated_key")

        // Deleting removes from Keychain and restores env fallback
        try keychain.deleteAPIKey()
        XCTAssertEqual(try keychain.loadAPIKey(), "AQ.env_fallback_key")

        // With no env var and no Keychain item, returns nil
        let keychainNoEnv = KeychainSecretStore(
            service: "com.interviewmate.tests",
            account: "gemini-api-key",
            environmentLookup: { _ in nil },
            backend: backend
        )
        XCTAssertNil(try keychainNoEnv.loadAPIKey())

        // Locked Keychain (errSecInteractionNotAllowed) still falls back to env var when set
        backend.forcedErrorStatus = errSecInteractionNotAllowed
        XCTAssertEqual(try keychain.loadAPIKey(), "AQ.env_fallback_key")
        XCTAssertThrowsError(try keychainNoEnv.loadAPIKey()) { error in
            XCTAssertEqual(error as? SecretStoreError, .keychainFailure(errSecInteractionNotAllowed))
        }
    }

    // MARK: - WAVEncoder Tests

    func testWAVEncoderProducesValidRIFFWaveHeaderAndPayload() {
        let samples: [Int16] = [0, 1000, -1000, Int16.max, Int16.min]
        let wav = WAVEncoder.encode(samples: samples, sampleRate: 16_000, channels: 1)

        let expectedPCMBytes = samples.count * 2
        XCTAssertEqual(wav.count, WAVEncoder.headerSize + expectedPCMBytes)

        // Header signatures
        XCTAssertEqual(String(data: wav.subdata(in: 0..<4), encoding: .ascii), "RIFF")
        XCTAssertEqual(readUInt32LE(wav, offset: 4), UInt32(36 + expectedPCMBytes))
        XCTAssertEqual(String(data: wav.subdata(in: 8..<12), encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: wav.subdata(in: 12..<16), encoding: .ascii), "fmt ")
        XCTAssertEqual(readUInt32LE(wav, offset: 16), 16)       // PCM fmt chunk size
        XCTAssertEqual(readUInt16LE(wav, offset: 20), 1)        // Linear PCM
        XCTAssertEqual(readUInt16LE(wav, offset: 22), 1)        // Mono
        XCTAssertEqual(readUInt32LE(wav, offset: 24), 16_000)   // Sample rate
        XCTAssertEqual(readUInt32LE(wav, offset: 28), 32_000)   // Byte rate
        XCTAssertEqual(readUInt16LE(wav, offset: 32), 2)        // Block align
        XCTAssertEqual(readUInt16LE(wav, offset: 34), 16)       // Bits per sample
        XCTAssertEqual(String(data: wav.subdata(in: 36..<40), encoding: .ascii), "data")
        XCTAssertEqual(readUInt32LE(wav, offset: 40), UInt32(expectedPCMBytes))

        // Verify sample payload round-trip
        let firstSample = Int16(bitPattern: readUInt16LE(wav, offset: 44))
        let secondSample = Int16(bitPattern: readUInt16LE(wav, offset: 46))
        let thirdSample = Int16(bitPattern: readUInt16LE(wav, offset: 48))
        XCTAssertEqual(firstSample, 0)
        XCTAssertEqual(secondSample, 1000)
        XCTAssertEqual(thirdSample, -1000)

        XCTAssertEqual(WAVEncoder.durationSeconds(pcmByteCount: 32_000), 1.0, accuracy: 0.0001)
    }

    // MARK: - CoreServiceFactory Wiring Test

    func testCoreServiceFactoryWiresConcreteImplementations() {
        let bundle = CoreServiceFactory.makeDefault()
        XCTAssertTrue(bundle.geminiClient is GeminiAPIClient)
        XCTAssertTrue(bundle.liveClient is GeminiLiveWebSocketClient)
        XCTAssertTrue(bundle.secretStore is KeychainSecretStore)
        XCTAssertTrue(bundle.settingsStore is SettingsStore)
        XCTAssertTrue(bundle.promptBuilder is PromptBuilder)
    }

    // MARK: - Helpers

    private func readUInt16LE(_ data: Data, offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func readUInt32LE(_ data: Data, offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}

private final class MockKeychainBackend: KeychainBackendProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    var forcedErrorStatus: OSStatus?

    private func key(service: String, account: String) -> String {
        "\(service)::\(account)"
    }

    func copyMatching(service: String, account: String) -> (status: OSStatus, data: Data?) {
        lock.withLock {
            if let forced = forcedErrorStatus {
                return (forced, nil)
            }
            if let data = items[key(service: service, account: account)] {
                return (errSecSuccess, data)
            }
            return (errSecItemNotFound, nil)
        }
    }

    func update(service: String, account: String, data: Data) -> OSStatus {
        lock.withLock {
            if let forced = forcedErrorStatus { return forced }
            let composite = key(service: service, account: account)
            guard items[composite] != nil else { return errSecItemNotFound }
            items[composite] = data
            return errSecSuccess
        }
    }

    func add(service: String, account: String, data: Data) -> OSStatus {
        lock.withLock {
            if let forced = forcedErrorStatus { return forced }
            let composite = key(service: service, account: account)
            guard items[composite] == nil else { return errSecDuplicateItem }
            items[composite] = data
            return errSecSuccess
        }
    }

    func delete(service: String, account: String) -> OSStatus {
        lock.withLock {
            if let forced = forcedErrorStatus { return forced }
            let composite = key(service: service, account: account)
            guard items.removeValue(forKey: composite) != nil else { return errSecItemNotFound }
            return errSecSuccess
        }
    }
}
