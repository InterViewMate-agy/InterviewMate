import Foundation
import InterviewMateCore
import InterviewMatePlatform
@testable import InterviewMateUI
import Observation
import os
import XCTest

@MainActor
final class InterviewSessionViewModelTests: XCTestCase {

    // MARK: - 1. Stale Cancelled Stream Isolation (`activeGenerationID`)

    func testStaleCancelledStreamDoesNotClobberActiveStream() async throws {
        let harness = ViewModelTestHarness()
        let vm = harness.viewModel
        _ = vm.createSession(company: "Stripe", role: "Staff", roundMode: .coding, jd: "Cache")
        await vm.flushPendingSaves()

        let streamState = OSAllocatedUnfairLock(initialState: (
            contA: Optional<AsyncThrowingStream<GeminiStreamChunk, Error>.Continuation>.none,
            contB: Optional<AsyncThrowingStream<GeminiStreamChunk, Error>.Continuation>.none,
            aCancelled: false
        ))
        let streamAStarted = AsyncGate()
        let streamBStarted = AsyncGate()
        let streamACancelled = AsyncGate()

        harness.geminiClient.setStreamHandler { request, _ in
            let latestPrompt = request.messages.last?.text ?? ""
            if latestPrompt.contains("Question Alpha") {
                return AsyncThrowingStream { cont in
                    cont.onTermination = { _ in
                        streamState.withLock { $0.aCancelled = true }
                        Task { await streamACancelled.open() }
                    }
                    streamState.withLock { $0.contA = cont }
                    Task { await streamAStarted.open() }
                }
            } else {
                return AsyncThrowingStream { cont in
                    streamState.withLock { $0.contB = cont }
                    Task { await streamBStarted.open() }
                }
            }
        }

        // Start Stream A and emit one chunk
        await vm.submitQuickQuestion("Question Alpha")
        await streamAStarted.wait()
        let answerAID = try XCTUnwrap(vm.answers.first?.id)
        streamState.withLock { $0.contA }?.yield(GeminiStreamChunk(textDelta: "Partial A"))

        let gotPartialA = await waitUntil {
            vm.answers.first(where: { $0.id == answerAID })?.answerText == "Partial A"
        }
        XCTAssertTrue(gotPartialA)
        XCTAssertTrue(vm.isGeneratingAnswer)
        XCTAssertEqual(vm.answers.first(where: { $0.id == answerAID })?.isStreaming, true)

        // Start Stream B -> must cancel Stream A cleanly
        await vm.submitQuickQuestion("Question Beta")
        await streamBStarted.wait()
        await streamACancelled.wait()

        // Try finishing/failing stale Stream A while Stream B is active
        streamState.withLock { $0.contA }?.yield(GeminiStreamChunk(textDelta: " stale trailing"))
        streamState.withLock { $0.contA }?.finish(throwing: GeminiClientError.networkError("stale error"))
        try await Task.sleep(for: .milliseconds(30))

        let answerBID = try XCTUnwrap(vm.answers.first?.id)
        XCTAssertNotEqual(answerAID, answerBID)
        XCTAssertTrue(vm.isGeneratingAnswer, "Cancelled Stream A must NOT clobber active Stream B's isGeneratingAnswer")
        XCTAssertNil(vm.generationError, "Cancelled Stream A must NOT overwrite generationError for active Stream B")
        XCTAssertEqual(vm.answers.first(where: { $0.id == answerAID })?.isStreaming, false)
        XCTAssertEqual(vm.answers.first(where: { $0.id == answerBID })?.isStreaming, true)
        XCTAssertEqual(
            harness.memoryOrchestrator.liveMemoryDeltaCallCount,
            0,
            "Cancelled partial Answer A must NOT trigger async live memory extraction"
        )

        // Complete Stream B -> finishes generation and triggers live memory extraction ONCE
        streamState.withLock { $0.contB }?.yield(GeminiStreamChunk(textDelta: "Complete Answer Beta", finishReason: "STOP"))
        streamState.withLock { $0.contB }?.finish()

        let finishedB = await waitUntil { !vm.isGeneratingAnswer }
        XCTAssertTrue(finishedB)
        XCTAssertEqual(vm.answers.first(where: { $0.id == answerBID })?.isStreaming, false)
        XCTAssertEqual(vm.answers.first(where: { $0.id == answerBID })?.answerText, "Complete Answer Beta")

        let extractedOnce = await waitUntil { harness.memoryOrchestrator.liveMemoryDeltaCallCount == 1 }
        XCTAssertTrue(extractedOnce, "Completed Answer B should trigger live memory extraction exactly once")

        await vm.shutdown()
    }

    // MARK: - 2. Coalesced SSE Streaming + First-Token Flush + Fallback Notice + Single Failover

    func testCoalescedSSEFirstTokenFlushAndFallbackNotice() async throws {
        var settings = AppSettings.default
        settings.enableModeAwareModelRouting = false
        settings.selectedModelID = "gemini-4-neon"
        settings.enableAsyncLiveMemoryUpdates = false
        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel

        let contBox = OSAllocatedUnfairLock<AsyncThrowingStream<GeminiStreamChunk, Error>.Continuation?>(initialState: nil)
        let started = AsyncGate()

        harness.geminiClient.setStreamHandler { _, _ in
            AsyncThrowingStream { cont in
                contBox.withLock { $0 = cont }
                Task { await started.open() }
            }
        }

        await vm.submitQuickQuestion("Explain Raft log replication")
        await started.wait()

        // Emit very first token with a fallback modelVersion — must flush immediately (0ms TTFT)
        contBox.withLock { $0 }?.yield(
            GeminiStreamChunk(
                textDelta: "First ",
                thoughtDelta: "Planning ",
                modelVersion: "gemini-4-hydrogen-001"
            )
        )

        let immediateFirstToken = await waitUntil(timeoutSeconds: 0.5) {
            vm.currentAnswer?.answerText == "First "
        }
        XCTAssertTrue(immediateFirstToken, "First token must flush immediately without waiting for coalesce window")
        XCTAssertEqual(vm.currentAnswer?.thoughtSummary, "Planning ")
        XCTAssertEqual(vm.currentAnswer?.fallbackNotice, "Fallback: gemini-4-hydrogen-001")

        // Burst of 8 rapid chunks -> coalesced cleanly and flushed completely on finish
        for i in 1...8 {
            contBox.withLock { $0 }?.yield(
                GeminiStreamChunk(
                    textDelta: "tok\(i) ",
                    thoughtDelta: "t\(i) ",
                    usage: i == 8 ? GeminiUsage(promptTokenCount: 100, candidatesTokenCount: 50, totalTokenCount: 150) : nil,
                    modelVersion: "gemini-4-hydrogen-001"
                )
            )
        }
        contBox.withLock { $0 }?.finish()

        let finished = await waitUntil { !(vm.currentAnswer?.isStreaming ?? true) }
        XCTAssertTrue(finished)
        XCTAssertEqual(vm.currentAnswer?.answerText, "First tok1 tok2 tok3 tok4 tok5 tok6 tok7 tok8 ")
        XCTAssertEqual(vm.currentAnswer?.thoughtSummary, "Planning t1 t2 t3 t4 t5 t6 t7 t8 ")
        XCTAssertEqual(vm.currentAnswer?.usage?.totalTokenCount, 150)
        XCTAssertEqual(
            harness.geminiClient.streamInvocationCount,
            1,
            "ViewModel must invoke geminiClient.streamGenerateContent once (no double failover amplification)"
        )

        // Error path: ViewModel must surface the error and NOT trigger a second retry/failover pass
        harness.geminiClient.setStreamHandler { _, _ in
            AsyncThrowingStream { cont in
                cont.finish(throwing: GeminiClientError.httpError(statusCode: 503, status: "UNAVAILABLE", message: "Backend busy"))
            }
        }
        await vm.submitQuickQuestion("Trigger server error", forceStandalone: true)
        let errored = await waitUntil { !vm.isGeneratingAnswer && vm.generationError != nil }
        XCTAssertTrue(errored)
        XCTAssertEqual(vm.currentAnswer?.isStreaming, false)
        XCTAssertEqual(
            harness.geminiClient.streamInvocationCount,
            2,
            "ViewModel must invoke streamGenerateContent once per request even on HTTP 503 (failover lives strictly in GeminiAPIClient)"
        )

        await vm.shutdown()
    }

    // MARK: - 3. Auto-Delegation Clears `pendingDelegatedQuestion` & Manual Consumes Once

    func testAutoDelegationClearsPendingAndManualConsumesOnce() async throws {
        var settings = AppSettings.default
        settings.autoDelegateFromObserver = true
        settings.enableAsyncLiveMemoryUpdates = false
        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel

        await vm.startListening()
        harness.liveClient.emit(.stateChanged(.ready))

        // Part A: Auto-delegation clears pendingDelegatedQuestion
        let q1 = DelegatedQuestion(
            id: "deleg-1",
            question: "What is the time complexity of Heapify?",
            summaryContext: "Algorithms discussion",
            interviewMode: .coding
        )
        harness.liveClient.emit(.delegatedQuestion(q1))

        let autoAnswered = await waitUntil {
            vm.answers.first?.question == q1.question && vm.answers.first?.isStreaming == false
        }
        XCTAssertTrue(autoAnswered)
        XCTAssertNil(vm.pendingDelegatedQuestion, "Auto-delegation must leave pendingDelegatedQuestion == nil")

        // Next manual answerNow() MUST answer fresh transcript, NOT stale q1
        vm.transcriptSegments = [
            TranscriptSegment(speaker: .interviewer, text: "How does Raft elect a leader?", isFinal: true)
        ]
        await vm.answerNow()
        let freshAnswered = await waitUntil {
            vm.answers.first?.question == "How does Raft elect a leader?" && vm.answers.first?.isStreaming == false
        }
        XCTAssertTrue(freshAnswered)

        // Part B: Manual delegation (autoDelegateFromObserver == false) stores and consumes once
        vm.settings.autoDelegateFromObserver = false
        let prevCount = harness.geminiClient.streamInvocationCount
        let q2 = DelegatedQuestion(
            id: "deleg-2",
            question: "How would you shard a hot partition key?",
            summaryContext: "System design",
            interviewMode: .systemDesign
        )
        harness.liveClient.emit(.delegatedQuestion(q2))

        let pendingSet = await waitUntil { vm.pendingDelegatedQuestion == q2 }
        XCTAssertTrue(pendingSet)
        XCTAssertEqual(harness.geminiClient.streamInvocationCount, prevCount, "Manual mode must not auto-start stream")

        // First answerNow() consumes q2 and clears pendingDelegatedQuestion
        await vm.answerNow()
        XCTAssertNil(vm.pendingDelegatedQuestion)
        let manualQ2Answered = await waitUntil {
            vm.answers.first?.question == q2.question && vm.answers.first?.isStreaming == false
        }
        XCTAssertTrue(manualQ2Answered)

        // Second answerNow() answers fresh transcript (q2 was consumed once)
        vm.transcriptSegments = [
            TranscriptSegment(speaker: .interviewer, text: "Explain consistent hashing?", isFinal: true)
        ]
        await vm.answerNow()
        let secondFreshAnswered = await waitUntil {
            vm.answers.first?.question == "Explain consistent hashing?" && vm.answers.first?.isStreaming == false
        }
        XCTAssertTrue(secondFreshAnswered)

        await vm.shutdown()
    }

    // MARK: - 4. Pre-Stream `requestEpoch` & Staged Screenshot Preservation

    func testPreStreamRequestEpochAndStagedScreenshotPreservation() async throws {
        var settings = AppSettings.default
        settings.enableAsyncLiveMemoryUpdates = false
        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel

        // Part A: stageScreenshot() during suspended captureScreenAndSolve() preserves newly staged frame
        let s1Data = Data("frame-s1".utf8)
        let s1 = StagedScreenshot(
            jpegData: s1Data,
            thumbnail: nil,
            capturedAt: Date().addingTimeInterval(-10) // older than 2s so captureScreenAndSolve captures fresh frame
        )
        vm.stagedScreenshots = [s1]

        let captureGate1 = AsyncGate()
        harness.screenCapture.setNextSingleShotBytes(TestMediaFixture.tinyJPEG)
        // Gate ONLY the 2048px captureScreenAndSolve() call, allowing 1600px stageScreenshot() to run immediately!
        harness.screenCapture.setCaptureGate(captureGate1, forMaxWidth: 2048)

        let solveTask = Task { @MainActor in
            await vm.captureScreenAndSolve()
        }
        await captureGate1.waitUntilEntered()

        // While captureScreenAndSolve is suspended, stage a NEW screenshot S2
        await vm.stageScreenshot()
        XCTAssertEqual(vm.stagedScreenshots.count, 2)
        let s2ID = try XCTUnwrap(vm.stagedScreenshots.last?.id)
        XCTAssertNotEqual(s2ID, s1.id)

        // Release capture gate -> S1 consumed, fresh frame captured, S2 PRESERVED!
        await captureGate1.open()
        await solveTask.value

        let solveFinished = await waitUntil { !(vm.currentAnswer?.isStreaming ?? true) }
        XCTAssertTrue(solveFinished)
        XCTAssertEqual(vm.currentAnswer?.attachedScreenCount, 2, "Should include S1 + fresh capture")
        XCTAssertEqual(vm.stagedScreenshots.map(\.id), [s2ID], "Newly staged S2 must be preserved after solve")

        // Part B: Newer trigger bumps requestEpoch and preempts stale suspended captureScreenAndSolve()
        let captureGate2 = AsyncGate()
        harness.screenCapture.setCaptureGate(captureGate2, forMaxWidth: 2048)
        vm.stagedScreenshots.removeAll()

        let staleSolveTask = Task { @MainActor in
            await vm.captureScreenAndSolve()
        }
        await captureGate2.waitUntilEntered()

        // Trigger a faster text question while screen capture is still blocked
        await vm.submitQuickQuestion("Faster preempting question")
        let fasterFinished = await waitUntil {
            vm.currentAnswer?.question == "Faster preempting question" && vm.currentAnswer?.isStreaming == false
        }
        XCTAssertTrue(fasterFinished)
        let requestsAfterFaster = harness.geminiClient.streamInvocationCount

        // Now release the stale capture gate -> stale capture MUST drop without starting a stream
        await captureGate2.open()
        await staleSolveTask.value
        try await Task.sleep(for: .milliseconds(25))

        XCTAssertEqual(
            harness.geminiClient.streamInvocationCount,
            requestsAfterFaster,
            "Stale captureScreenAndSolve must not start a stream after requestEpoch advanced"
        )
        XCTAssertEqual(vm.currentAnswer?.question, "Faster preempting question")

        await vm.shutdown()
    }

    // MARK: - 5. Listening Lifecycle `listeningEpoch` Race & Document Import Guard

    func testListeningEpochStopRaceAndDocumentImportBlock() async throws {
        let harness = ViewModelTestHarness()
        let vm = harness.viewModel

        // Part A: stopListening() while startListening() is suspended inside liveClient.connect()
        let connectGate = AsyncGate()
        harness.liveClient.setConnectGate(connectGate)

        let startTask = Task { @MainActor in
            await vm.startListening()
        }
        await connectGate.waitUntilEntered()
        XCTAssertTrue(vm.isListening)

        // User stops listening before WebSocket handshake finishes
        await vm.stopListening()
        XCTAssertFalse(vm.isListening)
        XCTAssertEqual(vm.liveSessionState, .disconnected)

        let disconnectsBeforeRelease = harness.liveClient.disconnectCount
        await connectGate.open()
        await startTask.value

        XCTAssertFalse(vm.isListening, "Stale startListening must leave isListening == false")
        XCTAssertEqual(vm.liveSessionState, .disconnected)
        XCTAssertEqual(harness.rawAudioStream.startCount, 0, "Stale startListening must never start audio capture")
        XCTAssertEqual(harness.screenWatcher.startCount, 0, "Stale startListening must never start screen watcher")
        XCTAssertGreaterThan(
            harness.liveClient.disconnectCount,
            disconnectsBeforeRelease,
            "Newly connected stale Live WebSocket must be disconnected cleanly"
        )

        // Part B: startListening() blocked while isImportingDocument == true
        harness.liveClient.setConnectGate(nil)
        let pickGate = AsyncGate()
        harness.documentImport.setPickGate(pickGate)

        let importTask = Task { @MainActor in
            await vm.pickAndImportCVFile()
        }
        await pickGate.waitUntilEntered()
        XCTAssertTrue(vm.isImportingDocument)

        let connectsBeforeImportAttempt = harness.liveClient.connectCount
        await vm.startListening()
        XCTAssertFalse(vm.isListening, "startListening() must be blocked while pre-call document picker is active")
        XCTAssertEqual(harness.liveClient.connectCount, connectsBeforeImportAttempt)

        await pickGate.open()
        await importTask.value
        XCTAssertFalse(vm.isImportingDocument)

        await vm.shutdown()
    }

    // MARK: - 6. Cross-Session Memory Safety, Re-Entrancy & Promotion Rollback

    func testCrossSessionMemorySafetyReentrancyAndPromotionRollback() async throws {
        let harness = ViewModelTestHarness()
        let vm = harness.viewModel

        // Create Session A (with existing prep brief notes) and Session B
        var sessionA = vm.createSession(company: "Stripe", role: "Staff", roundMode: .coding, jd: "LRU Cache")
        sessionA.prepBrief = PrepBrief(topicCheatsheets: [], customPrepNotes: "Initial notes")
        vm.activeSession = sessionA
        vm.saveActiveSession(debounced: false)
        await vm.flushPendingSaves()

        let sessionB = vm.createSession(company: "Anthropic", role: "Research", roundMode: .systemDesign, jd: "Serving")
        await vm.flushPendingSaves()

        // Switch back to Session A
        vm.selectSession(id: sessionA.id)
        let selectedA = await waitUntil { vm.activeSession?.id == sessionA.id }
        XCTAssertTrue(selectedA)

        // Part A: runPrepSession() suspended while user edits customPrepNotes and switches to Session B
        let prepGate = AsyncGate()
        let generatedBrief = PrepBrief(
            topicCheatsheets: [TopicCheatsheet(topic: "Lock Striping", keyAngles: ["32 shards"])],
            customPrepNotes: "Model default notes",
            modelID: "gemini-4-neon"
        )
        harness.memoryOrchestrator.setPrepBrief(gate: prepGate, result: generatedBrief)

        let prepTask = Task { @MainActor in
            await vm.runPrepSession()
        }
        await prepGate.waitUntilEntered()

        // Re-entrancy guard: second concurrent runPrepSession() must be ignored
        await vm.runPrepSession()
        XCTAssertEqual(harness.memoryOrchestrator.prepBriefCallCount, 1)

        // Edit customPrepNotes on Session A while prep is in flight, then switch to Session B
        vm.updatePrepNotes("Edited during flight")
        vm.selectSession(id: sessionB.id)
        let switchedToB = await waitUntil { vm.activeSession?.id == sessionB.id }
        XCTAssertTrue(switchedToB)

        // Release prepGate and await completion
        await prepGate.open()
        await prepTask.value

        // Session B MUST remain completely uncorrupted!
        XCTAssertEqual(vm.activeSession?.id, sessionB.id)
        XCTAssertNil(vm.activeSession?.prepBrief, "Switching sessions must never overwrite the newly active session's prepBrief")

        // Session A persisted in store MUST have the new brief AND preserve edited customPrepNotes!
        let reloadedA = try XCTUnwrap(try harness.memoryStore.loadSession(id: sessionA.id))
        XCTAssertEqual(reloadedA.prepBrief?.topicCheatsheets.first?.topic, "Lock Striping")
        XCTAssertEqual(
            reloadedA.prepBrief?.customPrepNotes,
            "Edited during flight",
            "User-edited customPrepNotes must be preserved when in-flight prep brief completes"
        )

        // Part B: generateReviewPromotions() re-entrancy guard & cross-session isolation
        let reviewGate = AsyncGate()
        let rawCandidate = MemoryPromotionCandidate(
            category: .project,
            title: "Inference Router",
            proposedContent: "Cut p99 latency 42%",
            rationale: "New metric",
            status: .approved // intentionally marked approved to confirm ViewModel forces .pending!
        )
        harness.memoryOrchestrator.setPromotion(gate: reviewGate, results: [rawCandidate])

        let reviewTask1 = Task { @MainActor in
            await vm.generateReviewPromotions()
        }
        await reviewGate.waitUntilEntered()

        // Concurrent second call must be ignored
        await vm.generateReviewPromotions()
        XCTAssertEqual(harness.memoryOrchestrator.promotionCallCount, 1)

        // Switch away to Session A while Session B's review is in flight
        vm.selectSession(id: sessionA.id)
        let switchedBackToA = await waitUntil { vm.activeSession?.id == sessionA.id }
        XCTAssertTrue(switchedBackToA)

        await reviewGate.open()
        await reviewTask1.value

        XCTAssertTrue(vm.activeSession?.promotionCandidates.isEmpty ?? true, "Session A must not receive Session B's review candidates")
        let reloadedB = try XCTUnwrap(try harness.memoryStore.loadSession(id: sessionB.id))
        XCTAssertEqual(reloadedB.promotionCandidates.count, 1)
        XCTAssertEqual(reloadedB.promotionCandidates.first?.status, .pending, "Generated candidates must always start .pending")

        // Part C: commitApprovedPromotions() promotes ONLY .approved non-.studyGap AND preserves candidates on save error
        let approvedProject = MemoryPromotionCandidate(
            category: .project,
            title: "Striped LRU Cache",
            proposedContent: "Built 32-shard cache at 200k QPS",
            proposedMetrics: ["200k QPS"],
            rationale: "Validated metric",
            status: .approved
        )
        let approvedStudyGap = MemoryPromotionCandidate(
            category: .studyGap,
            title: "Review B-Tree splitting",
            proposedContent: "Practice B-Tree edge cases",
            rationale: "Study reminder",
            status: .approved
        )
        let pendingFact = MemoryPromotionCandidate(
            category: .permanentFact,
            title: "Language preference",
            proposedContent: "Prefer Swift for concurrency questions",
            rationale: "Not approved yet",
            status: .pending
        )
        vm.activeSession?.promotionCandidates = [approvedProject, approvedStudyGap, pendingFact]

        // Simulate disk failure on saveGlobalMemory -> MUST NOT strip candidates or mutate globalMemory!
        harness.memoryStore.shouldThrowOnSaveGlobalMemory = true
        vm.commitApprovedPromotions()
        XCTAssertTrue(vm.memoryStatusIsError)
        XCTAssertTrue(vm.globalMemory.projects.isEmpty, "Failed save must not mutate in-memory globalMemory")
        XCTAssertEqual(
            vm.activeSession?.promotionCandidates.count,
            3,
            "Failed save must preserve all candidates for retry"
        )

        // Restore healthy disk -> ONLY approved non-studyGap project promotes and is stripped
        harness.memoryStore.shouldThrowOnSaveGlobalMemory = false
        vm.commitApprovedPromotions()
        XCTAssertFalse(vm.memoryStatusIsError)
        XCTAssertEqual(vm.globalMemory.projects.map(\.name), ["Striped LRU Cache"])
        XCTAssertTrue(vm.globalMemory.permanentFacts.isEmpty, "Pending fact must not be promoted")
        XCTAssertEqual(
            Set(vm.activeSession?.promotionCandidates.map(\.id) ?? []),
            Set([approvedStudyGap.id, pendingFact.id]),
            "Only committed approved non-studyGap candidate should be removed from queue"
        )

        await vm.shutdown()
    }

    // MARK: - 7. Mode-Aware Dual Model Routing, Validation & ThinkingLevel Clamping

    func testModeAwareRoutingValidationAndThinkingClamp() async {
        var settings = AppSettings.default
        settings.enableModeAwareModelRouting = true
        settings.selectedModelID = "gemini-4-hydrogen"
        settings.screenAnalysisModelID = "gemini-4-neon"
        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel

        // Routing matrix when enabled
        XCTAssertEqual(vm.resolveReasonerModel(for: .general, hasScreenAttachment: false, isDebug: false).id, "gemini-4-hydrogen")
        XCTAssertEqual(vm.resolveReasonerModel(for: .behavioral, hasScreenAttachment: false, isDebug: false).id, "gemini-4-hydrogen")
        XCTAssertEqual(vm.resolveReasonerModel(for: .coding, hasScreenAttachment: false, isDebug: false).id, "gemini-4-neon")
        XCTAssertEqual(vm.resolveReasonerModel(for: .systemDesign, hasScreenAttachment: false, isDebug: false).id, "gemini-4-neon")
        XCTAssertEqual(vm.resolveReasonerModel(for: .screenAnalysis, hasScreenAttachment: false, isDebug: false).id, "gemini-4-neon")
        XCTAssertEqual(vm.resolveReasonerModel(for: .general, hasScreenAttachment: true, isDebug: false).id, "gemini-4-neon")
        XCTAssertEqual(vm.resolveReasonerModel(for: .behavioral, hasScreenAttachment: false, isDebug: true).id, "gemini-4-neon")

        // Routing disabled -> always selectedModelID
        vm.setModeAwareModelRouting(false)
        XCTAssertEqual(vm.resolveReasonerModel(for: .coding, hasScreenAttachment: true, isDebug: true).id, "gemini-4-hydrogen")
        vm.setModeAwareModelRouting(true)

        // Custom model ID validation rejects invalid/traversal inputs and pre-Gemini 4 models
        XCTAssertFalse(vm.selectReasonerModel("models/"))
        XCTAssertFalse(vm.selectReasonerModel("../foo"))
        XCTAssertFalse(vm.selectReasonerModel("bad id"))
        XCTAssertFalse(vm.selectReasonerModel("gemini..4"))
        XCTAssertFalse(vm.selectReasonerModel("gemini-3.5-flash-lite"))
        XCTAssertFalse(vm.selectScreenAnalysisModel("   "))
        XCTAssertFalse(vm.selectLiveObserverModel("models/bad/path"))
        XCTAssertEqual(vm.settings.selectedModelID, "gemini-4-hydrogen")
        XCTAssertEqual(vm.settings.screenAnalysisModelID, "gemini-4-neon")
        XCTAssertNotNil(vm.modelRefreshStatus)

        // Normalization strips valid prefixes cleanly for Gemini 4+ models
        XCTAssertTrue(vm.selectReasonerModel("models/gemini-4-hydrogen"))
        XCTAssertEqual(vm.settings.selectedModelID, "gemini-4-hydrogen")
        XCTAssertTrue(vm.selectScreenAnalysisModel("publishers/google/models/gemini-4-neon"))
        XCTAssertEqual(vm.settings.screenAnalysisModelID, "gemini-4-neon")

        // selectScreenAnalysisModel clamps unsupported thinkingLevel when Deep model is active
        vm.settings.context.interviewMode = .coding
        vm.selectThinkingLevel(.xhigh)
        XCTAssertEqual(vm.settings.thinkingLevel, .xhigh)
        // gemini-4-carbon supports [.auto, .low, .medium, .high] (NOT .xhigh), default .medium
        XCTAssertTrue(vm.selectScreenAnalysisModel("gemini-4-carbon"))
        XCTAssertEqual(
            vm.settings.thinkingLevel,
            .medium,
            "Switching screenAnalysisModelID to gemini-4-carbon must clamp unsupported .xhigh to .medium"
        )

        // Gemini 4+ upgrades legacy .minimal to .low cleanly
        vm.settings.context.interviewMode = .general
        vm.selectThinkingLevel(.minimal)
        XCTAssertEqual(vm.settings.thinkingLevel, .low)

        await vm.shutdown()
    }

    // MARK: - 8. Focus (`allowsKeyInput`), Click-Through & Compact Pill State Machine

    func testFocusClickThroughAndCompactPillStateMachine() async {
        var settings = AppSettings.default
        settings.enableAsyncLiveMemoryUpdates = false
        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel
        let win = harness.windowController

        // Starts non-activating (allowsKeyInput == false)
        XCTAssertFalse(win.allowsKeyInput)

        // Quick Ask enables key input
        vm.prepareQuickAskInput()
        XCTAssertTrue(vm.isQuickAskFocused)
        XCTAssertTrue(win.allowsKeyInput)

        // openDrawer clears isQuickAskFocused while keeping allowsKeyInput == true for drawer editing
        vm.openDrawer(.models)
        XCTAssertFalse(vm.isQuickAskFocused)
        XCTAssertEqual(vm.activeDrawer, .models)
        XCTAssertTrue(win.allowsKeyInput)

        // closeDrawer drops allowsKeyInput
        vm.closeDrawer()
        XCTAssertEqual(vm.activeDrawer, .none)
        XCTAssertFalse(win.allowsKeyInput)

        // hideHUD closes open drawers and drops key focus
        vm.openDrawer(.settings)
        XCTAssertTrue(win.allowsKeyInput)
        vm.hideHUD()
        XCTAssertFalse(vm.isHUDVisible)
        XCTAssertEqual(vm.activeDrawer, .none)
        XCTAssertFalse(vm.isQuickAskFocused)
        XCTAssertFalse(win.allowsKeyInput)

        // showHUD + Quick Ask -> setClickThrough(true) drops allowsKeyInput
        vm.showHUD()
        vm.prepareQuickAskInput()
        XCTAssertTrue(win.allowsKeyInput)
        vm.setClickThrough(true)
        XCTAssertTrue(vm.isClickThrough)
        XCTAssertFalse(vm.isQuickAskFocused)
        XCTAssertFalse(win.allowsKeyInput)

        // setClickThrough(false) + Quick Ask -> toggleCompactPillMode drops focus & shrinks layout
        vm.setClickThrough(false)
        vm.prepareQuickAskInput()
        XCTAssertTrue(win.allowsKeyInput)
        vm.toggleCompactPillMode()
        XCTAssertTrue(vm.isCompactPillMode)
        XCTAssertFalse(vm.isQuickAskFocused)
        XCTAssertFalse(win.allowsKeyInput)
        XCTAssertEqual(win.layoutPreset, .compactPill)

        // New streaming answer auto-expands Compact Pill back to standard HUD
        await vm.submitQuickQuestion("Expand from compact pill")
        let expanded = await waitUntil { !vm.isCompactPillMode && !(vm.currentAnswer?.isStreaming ?? true) }
        XCTAssertTrue(expanded, "Starting a new Reasoner stream must auto-expand from compact pill mode")
        XCTAssertEqual(win.layoutPreset, .standardHUD)

        await vm.shutdown()
    }

    // MARK: - 9. `AudioMeterState` Deadband, `isAudioSilentWarning` Gating & `hasAnswers` Transitions

    func testAudioMeterDeadbandSilenceWarningAndHasAnswersTransitions() async {
        var settings = AppSettings.default
        settings.enableAsyncLiveMemoryUpdates = false
        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel

        // Part A: AudioMeterState epsilon deadband (>= 0.015) and zero snap (< 0.005)
        let meter = vm.audioMeter
        meter.update(level: 0.50)
        XCTAssertEqual(meter.level, 0.50, accuracy: 0.0001)

        let tinyDeltaNotified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = meter.level
        } onChange: {
            tinyDeltaNotified.withLock { $0 = true }
        }
        meter.update(level: 0.51) // delta = 0.01 < 0.015 -> must NOT mutate or notify
        XCTAssertFalse(tinyDeltaNotified.withLock { $0 })
        XCTAssertEqual(meter.level, 0.50, accuracy: 0.0001)

        meter.update(level: 0.002) // < 0.005 -> snaps cleanly to 0
        XCTAssertEqual(meter.level, 0.0, accuracy: 0.0001)

        // Part B: isAudioSilentWarning transition gating (only notifies on false<->true edges)
        let t0 = Date(timeIntervalSince1970: 1_000)
        vm.processIncomingAudioChunk(RawAudioChunk(speaker: .interviewer, pcm16kMonoLE: Data(), rmsLevel: 0.0, isSilentHint: true, timestamp: t0))
        XCTAssertFalse(vm.isAudioSilentWarning)

        vm.processIncomingAudioChunk(RawAudioChunk(speaker: .interviewer, pcm16kMonoLE: Data(), rmsLevel: 0.0, isSilentHint: true, timestamp: t0.addingTimeInterval(6.5)))
        XCTAssertTrue(vm.isAudioSilentWarning)

        // Repeated silent chunk when already true -> must NOT trigger @Observable invalidation
        let redundantSilentNotified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = vm.isAudioSilentWarning
        } onChange: {
            redundantSilentNotified.withLock { $0 = true }
        }
        vm.processIncomingAudioChunk(RawAudioChunk(speaker: .interviewer, pcm16kMonoLE: Data(), rmsLevel: 0.0, isSilentHint: true, timestamp: t0.addingTimeInterval(8.0)))
        XCTAssertFalse(redundantSilentNotified.withLock { $0 })

        // Audible chunk clears warning once
        vm.processIncomingAudioChunk(RawAudioChunk(speaker: .interviewer, pcm16kMonoLE: Data(), rmsLevel: 0.2, isSilentHint: false, timestamp: t0.addingTimeInterval(9.0)))
        XCTAssertFalse(vm.isAudioSilentWarning)

        // Repeated audible chunk when already false -> must NOT trigger @Observable invalidation
        let redundantAudibleNotified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = vm.isAudioSilentWarning
        } onChange: {
            redundantAudibleNotified.withLock { $0 = true }
        }
        vm.processIncomingAudioChunk(RawAudioChunk(speaker: .interviewer, pcm16kMonoLE: Data(), rmsLevel: 0.25, isSilentHint: false, timestamp: t0.addingTimeInterval(9.5)))
        XCTAssertFalse(redundantAudibleNotified.withLock { $0 })

        // Part C: hasAnswers only transitions on empty <-> non-empty (NOT on streaming chunks!)
        XCTAssertFalse(vm.hasAnswers)
        let contBox = OSAllocatedUnfairLock<AsyncThrowingStream<GeminiStreamChunk, Error>.Continuation?>(initialState: nil)
        let started = AsyncGate()
        harness.geminiClient.setStreamHandler { _, _ in
            AsyncThrowingStream { cont in
                contBox.withLock { $0 = cont }
                Task { await started.open() }
            }
        }

        await vm.submitQuickQuestion("Track hasAnswers")
        await started.wait()
        XCTAssertTrue(vm.hasAnswers)

        let hasAnswersNotifiedOnChunk = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = vm.hasAnswers
        } onChange: {
            hasAnswersNotifiedOnChunk.withLock { $0 = true }
        }

        contBox.withLock { $0 }?.yield(GeminiStreamChunk(textDelta: "Chunk 1"))
        contBox.withLock { $0 }?.yield(GeminiStreamChunk(textDelta: " Chunk 2"))
        contBox.withLock { $0 }?.finish()

        let finished = await waitUntil { !(vm.currentAnswer?.isStreaming ?? true) }
        XCTAssertTrue(finished)
        XCTAssertFalse(hasAnswersNotifiedOnChunk.withLock { $0 }, "Streaming chunks must NOT invalidate hasAnswers")

        vm.clearCurrentAnswer()
        XCTAssertFalse(vm.hasAnswers)

        await vm.shutdown()
    }

    // MARK: - 10. Live Observer `inspect_screen` Tool Handling (`.dynamicOnDemand` vs `.off`)

    func testLiveObserverInspectScreenDynamicVsOff() async {
        var settings = AppSettings.default
        settings.visionTriggerMode = .dynamicOnDemand
        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel

        // Dynamic On-Demand: captures ONE dual-res shot, sends observer JPEG + silent tool response
        await vm.startListening()
        harness.liveClient.emit(.stateChanged(.ready))
        harness.liveClient.emit(.screenInspectionRequested(callID: "call-dyn-1", reason: "Read coding problem"))

        let dynamicHandled = await waitUntil {
            harness.liveClient.sentToolResponses.contains(
                MockGeminiLiveClient.ToolResponseRecord(
                    callID: "call-dyn-1",
                    functionName: "inspect_screen",
                    result: "screen_frame_sent"
                )
            )
        }
        XCTAssertTrue(dynamicHandled)
        XCTAssertEqual(harness.screenCapture.dualShotCalls, 1)
        XCTAssertEqual(harness.liveClient.sentVideoFrames.count, 1)
        XCTAssertEqual(harness.screenWatcher.startCount, 0, "Dynamic On-Demand must NEVER start continuous screen watcher")

        // Vision Off: zero ScreenCaptureKit calls, responds screen_capture_disabled
        await vm.stopListening()
        vm.settings.visionTriggerMode = .off
        await vm.startListening()
        harness.liveClient.emit(.stateChanged(.ready))
        harness.liveClient.emit(.screenInspectionRequested(callID: "call-off-2", reason: "Check screen"))

        let offHandled = await waitUntil {
            harness.liveClient.sentToolResponses.contains(
                MockGeminiLiveClient.ToolResponseRecord(
                    callID: "call-off-2",
                    functionName: "inspect_screen",
                    result: "screen_capture_disabled"
                )
            )
        }
        XCTAssertTrue(offHandled)
        XCTAssertEqual(harness.screenCapture.dualShotCalls, 1, "Vision .off must make zero additional capture calls")
        XCTAssertEqual(harness.screenCapture.singleShotCalls, 0)
        XCTAssertEqual(harness.liveClient.sentVideoFrames.count, 1)

        await vm.shutdown()
    }

    // MARK: - 11. v0.0.2 Dual-Mode Separation & Strict Interview Locking

    func testDualModeSeparationAndStrictInterviewLocking() async throws {
        var settings = AppSettings.default
        settings.selectedModelID = "gemini-4-hydrogen"
        settings.screenAnalysisModelID = "gemini-4-neon"
        settings.fallbackModelChain = ["gemini-4-carbon", "gemini-4-hydrogen"]
        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel

        // Starts cleanly in visible Maintenance Mode
        XCTAssertEqual(vm.operatingMode, .maintenance)
        XCTAssertFalse(vm.isInterviewModeLocked)
        XCTAssertFalse(harness.windowGuard.started)

        var hotkeysRegistered = 0
        var hotkeysUnregistered = 0
        vm.onRegisterInterviewHotKeys = { hotkeysRegistered += 1 }
        vm.onUnregisterInterviewHotKeys = { hotkeysUnregistered += 1 }

        // Enter locked Stealth Interview Mode
        await vm.enterInterviewMode(preset: .leetcode)
        XCTAssertEqual(vm.operatingMode, .interview)
        XCTAssertTrue(vm.isInterviewModeLocked)
        XCTAssertFalse(harness.maintenanceWindow.isVisible)
        XCTAssertEqual(harness.maintenanceWindow.hideCount, 1)
        XCTAssertTrue(harness.windowGuard.started)
        XCTAssertTrue(harness.windowController.isVisible)
        XCTAssertEqual(hotkeysRegistered, 1)

        // ALL configuration, credential, model, fallback, memory, preset & file-picker mutations MUST be blocked!
        let originalKey = try harness.secretStore.loadAPIKey()
        let originalPrimary = vm.settings.selectedModelID
        let originalDeep = vm.settings.screenAnalysisModelID
        let originalChain = vm.settings.fallbackModelChain
        let originalPreset = vm.settings.selectedPreset
        let originalUpdatedAt = vm.globalMemory.updatedAt

        vm.saveAPIKey("AIzaShouldBeBlockedInInterviewMode")
        XCTAssertEqual(try harness.secretStore.loadAPIKey(), originalKey)

        XCTAssertFalse(vm.selectReasonerModel("gemini-4-carbon"))
        XCTAssertEqual(vm.settings.selectedModelID, originalPrimary)

        XCTAssertFalse(vm.selectScreenAnalysisModel("gemini-4-carbon"))
        XCTAssertEqual(vm.settings.screenAnalysisModelID, originalDeep)

        vm.updateFallbackModelChain(["gemini-4-hydrogen"])
        XCTAssertEqual(vm.settings.fallbackModelChain, originalChain)

        XCTAssertFalse(vm.addFallbackModel("gemini-5-flash"))
        XCTAssertEqual(vm.settings.fallbackModelChain, originalChain)

        vm.selectPreset(.behavioral)
        XCTAssertEqual(vm.settings.selectedPreset, originalPreset)

        vm.saveGlobalMemory(debounced: false)
        XCTAssertEqual(vm.globalMemory.updatedAt, originalUpdatedAt)

        vm.addProjectCard(name: "Blocked Project", role: "Lead", summary: "Nope", metricsCSV: "", stackCSV: "")
        XCTAssertTrue(vm.globalMemory.projects.isEmpty)

        await vm.pickAndImportCVFile()
        XCTAssertEqual(harness.documentImport.pickCallCount, 0, "Document picker must never open in Interview Mode")

        vm.openDrawer(.settings)
        XCTAssertEqual(vm.activeDrawer, .none, "Drawers must stay locked closed in Interview Mode")

        // Safe read-only manual fallback cycling ONLY steps through preconfigured fallback chain
        vm.cycleToNextFallbackModel()
        XCTAssertEqual(vm.activeManualFallbackModelID, "gemini-4-carbon")
        XCTAssertEqual(vm.resolveReasonerModel(for: .coding, hasScreenAttachment: false, isDebug: false).id, "gemini-4-carbon")
        vm.cycleToNextFallbackModel()
        XCTAssertEqual(vm.activeManualFallbackModelID, "gemini-4-hydrogen")
        vm.cycleToNextFallbackModel()
        XCTAssertNil(vm.activeManualFallbackModelID, "Third step wraps cleanly back to primary model")
        XCTAssertEqual(hotkeysUnregistered, 0)

        await vm.shutdown()
    }

    // MARK: - 12. v0.0.2 Accident-Proof Guarded Exit Back to Maintenance Mode

    func testGuardedExitToMaintenanceFlow() async {
        let harness = ViewModelTestHarness()
        let vm = harness.viewModel

        var session = vm.createSession(company: "Stripe", role: "Staff", roundMode: .systemDesign)
        session.liveMemory.qaTakeaways = [
            QATakeaway(question: "Sharding?", keyAnswerPoint: "Cell-based merchant sharding")
        ]
        vm.activeSession = session
        vm.saveActiveSession(debounced: false)
        await vm.flushPendingSaves()

        var unregisteredCount = 0
        vm.onUnregisterInterviewHotKeys = { unregisteredCount += 1 }

        await vm.enterInterviewMode(preset: .systemDesign)
        await vm.startListening()
        XCTAssertTrue(vm.isListening)
        XCTAssertEqual(vm.operatingMode, .interview)
        XCTAssertFalse(harness.maintenanceWindow.isVisible)

        // Single-click request opens inline Exit Guard WITHOUT leaving Interview Mode or stopping listening
        vm.requestExitToMaintenance()
        XCTAssertTrue(vm.isShowingExitGuard)
        XCTAssertEqual(vm.operatingMode, .interview)
        XCTAssertTrue(vm.isListening)
        XCTAssertFalse(harness.maintenanceWindow.isVisible)
        XCTAssertTrue(harness.windowGuard.started)

        // Pressing Esc cancels exit guard cleanly while remaining in Interview Mode
        XCTAssertTrue(vm.handleEscapeKey())
        XCTAssertFalse(vm.isShowingExitGuard)
        XCTAssertEqual(vm.operatingMode, .interview)

        // Completing the 1.5s hold invokes confirmExitToMaintenanceMode()
        vm.requestExitToMaintenance()
        await vm.confirmExitToMaintenanceMode()

        XCTAssertFalse(vm.isShowingExitGuard)
        XCTAssertEqual(vm.operatingMode, .maintenance)
        XCTAssertFalse(vm.isListening, "Exiting Interview Mode must stop listening")
        XCTAssertFalse(harness.windowController.isVisible, "Exiting Interview Mode must hide StealthPanel")
        XCTAssertFalse(harness.windowGuard.started, "Exiting Interview Mode must stop StealthWindowGuard")
        XCTAssertTrue(harness.maintenanceWindow.isVisible, "Exiting Interview Mode must reopen MaintenanceWindow")
        XCTAssertGreaterThanOrEqual(harness.maintenanceWindow.showCount, 1)
        XCTAssertEqual(unregisteredCount, 1)
        XCTAssertEqual(vm.selectedMaintenanceTab, .prepReview, "New live takeaways should highlight Prep & Review tab")
        XCTAssertEqual(vm.selectedMemoryTab, .review)

        await vm.shutdown()
    }

    // MARK: - 13. v0.0.2 Gemini 4+ Only Model Validation & Explicit Fallback Chain Forwarding

    func testGemini4OnlyValidationAndCustomFallbackChainForwarding() async throws {
        var settings = AppSettings.default
        settings.enableModeAwareModelRouting = false
        settings.enableAsyncLiveMemoryUpdates = false
        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel

        // Reject all Gemini 3.x / 2.x and retired gemini-4-argon across every model slot
        XCTAssertFalse(vm.selectReasonerModel("gemini-3.5-flash-lite"))
        XCTAssertFalse(vm.selectReasonerModel("gemini-3.8-flash"))
        XCTAssertFalse(vm.selectScreenAnalysisModel("gemini-2.5-pro"))
        XCTAssertFalse(vm.selectReasonerModel("gemini-4-argon"))
        XCTAssertFalse(vm.selectLiveObserverModel("gemini-3.8-live"))
        XCTAssertFalse(vm.addFallbackModel("gemini-3.5-flash-lite"))

        // Accept Gemini 4+ and future Gemini 5+ models
        XCTAssertTrue(vm.selectReasonerModel("gemini-4-neon"))
        XCTAssertEqual(vm.settings.selectedModelID, "gemini-4-neon")
        XCTAssertTrue(vm.selectScreenAnalysisModel("gemini-5-flash"))
        XCTAssertEqual(vm.settings.screenAnalysisModelID, "gemini-5-flash")
        XCTAssertTrue(vm.selectLiveObserverModel("gemini-5-live"))
        XCTAssertEqual(vm.settings.liveObserverModelID, "gemini-5-live")

        // Configure explicit custom ordered Fallback Model Chain (filtering invalid entries)
        vm.updateFallbackModelChain(["gemini-4-carbon", "gemini-3.8-flash", "gemini-4-hydrogen", "gemini-5-flash"])
        XCTAssertEqual(vm.settings.fallbackModelChain, ["gemini-4-carbon", "gemini-4-hydrogen", "gemini-5-flash"])

        // Reorder and verify order persists
        vm.moveFallbackModelDown(at: 0)
        XCTAssertEqual(vm.settings.fallbackModelChain, ["gemini-4-hydrogen", "gemini-4-carbon", "gemini-5-flash"])
        vm.moveFallbackModelUp(at: 2)
        XCTAssertEqual(vm.settings.fallbackModelChain, ["gemini-4-hydrogen", "gemini-5-flash", "gemini-4-carbon"])

        // Enter Interview Mode and submit a question -> GeminiRequest.fallbackModelIDs MUST match custom order!
        await vm.enterInterviewMode(preset: .general)
        await vm.submitQuickQuestion("Explain MVCC snapshot isolation")

        let completed = await waitUntil { !(vm.currentAnswer?.isStreaming ?? true) }
        XCTAssertTrue(completed)
        let lastReq = try XCTUnwrap(harness.geminiClient.recordedRequests.last)
        XCTAssertEqual(lastReq.modelID, "gemini-4-neon")
        XCTAssertEqual(
            lastReq.fallbackModelIDs,
            ["gemini-4-hydrogen", "gemini-5-flash", "gemini-4-carbon"],
            "Custom fallbackModelChain ordering must be forwarded verbatim into GeminiRequest.fallbackModelIDs"
        )

        await vm.shutdown()
    }

    // MARK: - 14. v0.0.2 Five Interview Presets (LeetCode Zero Global Memory vs Research Deep Dive)

    func testFiveInterviewPresetsMemoryIsolationAndQuickChips() async throws {
        var settings = AppSettings.default
        settings.enableAsyncLiveMemoryUpdates = false
        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel

        // Verify all 6 presets have valid Gemini 4+ defaults and distinct quick chips
        XCTAssertEqual(InterviewPresetKind.allCases.count, 6)
        for kind in InterviewPresetKind.allCases {
            let profile = InterviewPresetProfile.builtIn(for: kind)
            XCTAssertTrue(GeminiModel.isSupportedGemini4OrNewer(profile.defaultPrimaryModelID))
            XCTAssertFalse(profile.quickChips.isEmpty)
        }

        // Seed Global Memory with unique identifiable CV + Research Project Deck + Prep Brief
        vm.globalMemory.cvText = "SECRET_CV_MARKER_PAYMENT_LEDGER_2026"
        vm.globalMemory.projects = [
            ProjectMemoryCard(
                name: "SECRET_PROJECT_KV_QUANTIZER",
                summary: "2.3x throughput gain on 128K context",
                metrics: ["2.3x throughput"]
            )
        ]
        vm.upsertContextDocument(
            kind: .researchDeck,
            title: "Speculative KV Quantization Deck",
            filename: "kv_quant_deck.pdf",
            extractedText: "RESEARCH_DECK_MARKER_SPECULATIVE_KV_FP8_ABLATION",
            pageCount: 16
        )
        var session = vm.createSession(company: "OpenAI", role: "Research", roundMode: .coding)
        session.prepBrief = PrepBrief(
            topicCheatsheets: [TopicCheatsheet(topic: "SECRET_PREP_BRIEF_MARKER", keyAngles: ["Angle"])],
            customPrepNotes: "SECRET_PREP_NOTES_MARKER"
        )
        vm.activeSession = session
        vm.saveActiveSession(debounced: false)
        await vm.flushPendingSaves()

        // Part A: LeetCode preset -> usesGlobalMemory == false, LeetCode chips, ZERO Global Memory/CV injected!
        vm.selectPreset(.leetcode)
        XCTAssertFalse(vm.activePresetProfile.usesGlobalMemory)
        XCTAssertFalse(vm.activePresetProfile.usesPrepBrief)
        XCTAssertTrue(vm.activePresetProfile.quickChips.contains(where: { $0.label == "Optimize Big-O" }))
        XCTAssertTrue(vm.activePresetProfile.quickChips.contains(where: { $0.label == "Dry-Run Trace" }))

        await vm.submitQuickQuestion("Solve median of two sorted arrays in O(log(min(m,n)))", forceStandalone: true)
        let leetDone = await waitUntil { !(vm.currentAnswer?.isStreaming ?? true) }
        XCTAssertTrue(leetDone)
        let leetSystem = try XCTUnwrap(harness.geminiClient.recordedRequests.last?.systemInstruction)
        XCTAssertFalse(leetSystem.contains("SECRET_CV_MARKER_PAYMENT_LEDGER_2026"), "LeetCode preset must emit ZERO CV/Global Memory")
        XCTAssertFalse(leetSystem.contains("SECRET_PROJECT_KV_QUANTIZER"), "LeetCode preset must emit ZERO Global project cards")
        XCTAssertFalse(leetSystem.contains("RESEARCH_DECK_MARKER_SPECULATIVE_KV_FP8_ABLATION"), "LeetCode preset must emit ZERO research docs")
        XCTAssertFalse(leetSystem.contains("SECRET_PREP_BRIEF_MARKER"), "LeetCode preset must omit Prep Brief")

        // Part B: Research & Project Deep Dive preset -> enables Global Memory + Research chips!
        vm.selectPreset(.researchDeepDive)
        XCTAssertTrue(vm.activePresetProfile.usesGlobalMemory)
        XCTAssertTrue(vm.activePresetProfile.quickChips.contains(where: { $0.label == "Cite Metrics" }))
        XCTAssertTrue(vm.activePresetProfile.quickChips.contains(where: { $0.label == "Ablation / Eval" }))

        await vm.submitQuickQuestion("Defend the KV quantization ablation results", forceStandalone: true)
        let resDone = await waitUntil { !(vm.currentAnswer?.isStreaming ?? true) }
        XCTAssertTrue(resDone)
        let researchSystem = try XCTUnwrap(harness.geminiClient.recordedRequests.last?.systemInstruction)
        XCTAssertTrue(
            researchSystem.contains("SECRET_PROJECT_KV_QUANTIZER")
                || researchSystem.contains("RESEARCH_DECK_MARKER_SPECULATIVE_KV_FP8_ABLATION")
                || researchSystem.contains("Speculative KV Quantization Deck"),
            "Research Deep Dive preset must inject Global Memory / Research Deck context"
        )

        // Part C: Quant / Trading preset -> excludes Global Memory/CV/Decks while keeping Prep Brief, Quant chips & Carbon routing!
        vm.selectPreset(.quant, applyRecommendedModels: true)
        XCTAssertFalse(vm.activePresetProfile.usesGlobalMemory)
        XCTAssertTrue(vm.activePresetProfile.usesPrepBrief)
        XCTAssertEqual(vm.settings.selectedModelID, "gemini-4-carbon")
        XCTAssertEqual(vm.settings.screenAnalysisModelID, "gemini-4-carbon")
        XCTAssertTrue(vm.activePresetProfile.quickChips.contains(where: { $0.label == "Check Math" }))
        XCTAssertTrue(vm.activePresetProfile.quickChips.contains(where: { $0.label == "Market Making" }))

        await vm.submitQuickQuestion("What is the expected number of fair coin flips to see HTH?", forceStandalone: true)
        let quantDone = await waitUntil { !(vm.currentAnswer?.isStreaming ?? true) }
        XCTAssertTrue(quantDone)
        let quantRequest = try XCTUnwrap(harness.geminiClient.recordedRequests.last)
        XCTAssertEqual(quantRequest.modelID, "gemini-4-carbon")
        let quantSystem = try XCTUnwrap(quantRequest.systemInstruction)
        XCTAssertFalse(quantSystem.contains("SECRET_CV_MARKER_PAYMENT_LEDGER_2026"), "Quant preset must omit CV/Global Memory")
        XCTAssertFalse(quantSystem.contains("SECRET_PROJECT_KV_QUANTIZER"), "Quant preset must omit Global project cards")
        XCTAssertFalse(quantSystem.contains("RESEARCH_DECK_MARKER_SPECULATIVE_KV_FP8_ABLATION"), "Quant preset must omit uploaded Research Decks")
        XCTAssertFalse(quantSystem.contains("Speculative KV Quantization Deck"), "Quant preset must omit uploaded Research Deck titles")
        XCTAssertTrue(quantSystem.contains("SECRET_PREP_BRIEF_MARKER"), "Quant preset must preserve Active Prep Brief")

        await vm.shutdown()
    }

    // MARK: - 15. v0.0.2 Context Document Upload, SHA-256 Update Logic & Pending Extraction

    func testContextDocumentUploadSHA256UpdateAndPendingExtraction() async throws {
        let harness = ViewModelTestHarness()
        let vm = harness.viewModel

        // 1. Uploading a CV syncs cvText, cvSourceFilename, and records exact SHA-256 in GlobalMemory.documents
        let cvTextV1 = "Staff Engineer — Distributed Payment Systems v1"
        harness.documentImport.setNextExtractedDocument(
            ImportedDocument(filename: "cv_v1.pdf", fileExtension: "pdf", text: cvTextV1, pageCount: 2)
        )
        await vm.importCVFromURL(URL(fileURLWithPath: "/tmp/cv_v1.pdf"))

        XCTAssertEqual(vm.globalMemory.cvText, cvTextV1)
        XCTAssertEqual(vm.globalMemory.cvSourceFilename, "cv_v1.pdf")
        let cvDocV1 = try XCTUnwrap(vm.globalMemory.documents.first(where: { $0.kind == .cvResume }))
        XCTAssertEqual(cvDocV1.contentHash, InterviewSessionViewModel.sha256Hex(of: cvTextV1))
        XCTAssertEqual(cvDocV1.pageCount, 2)

        // 2. Uploading CV v2 replaces/updates the active CV record cleanly without duplicating
        let cvTextV2 = "Principal Engineer — Distributed Payment Systems + Inference Router v2"
        harness.documentImport.setNextExtractedDocument(
            ImportedDocument(filename: "cv_v2.pdf", fileExtension: "pdf", text: cvTextV2, pageCount: 2)
        )
        await vm.importCVFromURL(URL(fileURLWithPath: "/tmp/cv_v2.pdf"))
        XCTAssertEqual(vm.globalMemory.documents.filter { $0.kind == .cvResume }.count, 1)
        XCTAssertEqual(vm.globalMemory.cvText, cvTextV2)
        XCTAssertEqual(
            vm.globalMemory.documents.first(where: { $0.kind == .cvResume })?.contentHash,
            InterviewSessionViewModel.sha256Hex(of: cvTextV2)
        )

        // 3. Uploading Research Project Deck v1, then updating to v2 preserves record ID & caches v1 for diff extraction
        let deckV1Text = "Sparse Attention Deck v1 — 1.4x speedup on 32K context."
        let deckV1 = try XCTUnwrap(
            vm.upsertContextDocument(
                kind: .researchDeck,
                title: "Sparse Attention Deck",
                filename: "sparse_v1.pdf",
                extractedText: deckV1Text,
                pageCount: 12
            )?.record
        )
        XCTAssertEqual(vm.globalMemory.documents.filter { $0.kind == .researchDeck }.count, 1)

        let deckV2Text = "Sparse Attention Deck v2 — 2.6x speedup on 128K context with zero accuracy drop."
        let updateOutcome = try XCTUnwrap(
            vm.upsertContextDocument(
                kind: .researchDeck,
                title: "Sparse Attention Deck",
                filename: "sparse_v2.pdf",
                extractedText: deckV2Text,
                pageCount: 15,
                replacingDocumentID: deckV1.id
            )
        )
        XCTAssertFalse(updateOutcome.unchanged)
        XCTAssertEqual(updateOutcome.record.id, deckV1.id, "Replacing a Research Deck must update the existing record ID")
        XCTAssertEqual(updateOutcome.previous?.contentHash, deckV1.contentHash)
        XCTAssertEqual(updateOutcome.record.contentHash, InterviewSessionViewModel.sha256Hex(of: deckV2Text))
        XCTAssertEqual(vm.globalMemory.documents.filter { $0.kind == .researchDeck }.count, 1)

        // Identical SHA-256 re-upload reports unchanged == true
        let unchangedOutcome = try XCTUnwrap(
            vm.upsertContextDocument(
                kind: .researchDeck,
                title: "Sparse Attention Deck",
                filename: "sparse_v2.pdf",
                extractedText: deckV2Text,
                pageCount: 15,
                replacingDocumentID: deckV1.id
            )
        )
        XCTAssertTrue(unchangedOutcome.unchanged)

        // 4. analyzeDocumentForUpdates passes v2 + cached previous v1 and stages .pending cards WITHOUT auto-mutating GlobalMemory
        let mockCandidate = MemoryPromotionCandidate(
            category: .project,
            title: "Sparse Attention 128K Engine",
            proposedContent: "Achieved 2.6x speedup on 128K context with zero accuracy drop.",
            proposedMetrics: ["2.6x speedup", "128K context"],
            rationale: "Updated metric from Sparse Attention Deck v2",
            status: .approved // intentionally marked approved to verify ViewModel forces .pending!
        )
        harness.memoryOrchestrator.setDocumentExtractionResults([mockCandidate])

        await vm.analyzeDocumentForUpdates(documentID: deckV1.id)
        XCTAssertEqual(harness.memoryOrchestrator.documentExtractionCallCount, 1)
        XCTAssertEqual(harness.memoryOrchestrator.lastExtractedDocument?.contentHash, InterviewSessionViewModel.sha256Hex(of: deckV2Text))
        XCTAssertEqual(harness.memoryOrchestrator.lastPreviousDocument?.contentHash, deckV1.contentHash)
        XCTAssertEqual(vm.pendingDocumentCandidates.count, 1)
        XCTAssertEqual(vm.pendingDocumentCandidates.first?.status, .pending, "Extracted document cards must always start .pending")
        XCTAssertTrue(vm.globalMemory.projects.isEmpty, "Analyzing a document must NEVER auto-mutate GlobalMemory")

        // Approving and committing persists into GlobalMemory cleanly
        let candidateID = try XCTUnwrap(vm.pendingDocumentCandidates.first?.id)
        vm.setDocumentCandidateStatus(id: candidateID, status: .approved)
        vm.commitApprovedDocumentCandidates()
        XCTAssertEqual(vm.globalMemory.projects.map(\.name), ["Sparse Attention 128K Engine"])
        XCTAssertTrue(vm.pendingDocumentCandidates.isEmpty)

        await vm.shutdown()
    }

    // MARK: - 16. v0.0.2 Multi-Display Routing, Interview-Mode Locking & Safe Next-Display Cycling

    func testMultiDisplayRoutingLockingAndInterviewNextDisplayCycling() async {
        let harness = ViewModelTestHarness()
        let vm = harness.viewModel

        // Connected displays populated on init & refresh
        XCTAssertEqual(vm.connectedDisplays.count, 2)
        XCTAssertEqual(vm.hudDisplaySummaryLabel, "Active Display")
        XCTAssertEqual(vm.captureDisplaySummaryLabel, "Interview App")

        // In Maintenance Mode: setters mutate settings & update display labels
        vm.setHUDDisplayMode(.specific(displayID: 1))
        vm.setCaptureDisplayMode(.specific(displayID: 2))
        XCTAssertEqual(vm.settings.hudDisplayMode, .specific(displayID: 1))
        XCTAssertEqual(vm.settings.captureDisplayMode, .specific(displayID: 2))
        XCTAssertEqual(vm.hudDisplaySummaryLabel, "Built-in Retina Display")
        XCTAssertEqual(vm.captureDisplaySummaryLabel, "External Studio Display")

        // Entering Interview Mode applies BOTH hudDisplayMode and captureDisplayMode to platform services!
        await vm.enterInterviewMode(preset: .leetcode)
        XCTAssertEqual(harness.windowController.movedDisplayModes, [.specific(displayID: 1)])
        XCTAssertEqual(harness.screenCapture.captureTargetModes, [.specific(displayID: 2)])
        XCTAssertEqual(harness.screenWatcher.captureTargetModes, [.specific(displayID: 2)])
        XCTAssertEqual(harness.windowController.currentDisplayID, 1)

        // While locked in Interview Mode: display configuration setters MUST be strictly blocked (no-op)!
        vm.setHUDDisplayMode(.primaryDisplay)
        vm.setCaptureDisplayMode(.primaryDisplay)
        XCTAssertEqual(vm.settings.hudDisplayMode, .specific(displayID: 1))
        XCTAssertEqual(vm.settings.captureDisplayMode, .specific(displayID: 2))

        // moveHUDToNextDisplay() (⌥⇧M) MUST keep working during Interview Mode — even with Click-Through + Compact Pill active!
        vm.setClickThrough(true)
        vm.setCompactPillMode(true)
        XCTAssertTrue(vm.isClickThrough)
        XCTAssertTrue(vm.isCompactPillMode)

        vm.moveHUDToNextDisplay()
        XCTAssertEqual(harness.windowController.moveToNextDisplayCount, 1)
        XCTAssertEqual(harness.windowController.currentDisplayID, 2)
        XCTAssertEqual(vm.lastObserverNote, "HUD moved to External Studio Display")

        vm.moveHUDToNextDisplay()
        XCTAssertEqual(harness.windowController.moveToNextDisplayCount, 2)
        XCTAssertEqual(harness.windowController.currentDisplayID, 1)
        XCTAssertEqual(vm.lastObserverNote, "HUD moved to Built-in Retina Display")

        await vm.shutdown()
    }

    // MARK: - 17. Dual-Mode & Persistence Regressions

    func testPreCommitAuditBugFixesRegressions() async throws {
        var settings = AppSettings.default
        settings.enableModeAwareModelRouting = false
        settings.enableAsyncLiveMemoryUpdates = false
        settings.selectedModelID = "gemini-4-neon"
        settings.fallbackModelChain = ["gemini-4-neon", "gemini-4-hydrogen", "gemini-4-carbon"]
        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel

        // 1. CV upsert updates resumeSummary; deleting CV clears cvText, cvSourceFilename, resumeSummary & orphaned filter
        let cvDoc = try XCTUnwrap(
            vm.upsertContextDocument(
                kind: .cvResume,
                title: "My CV",
                filename: "cv.pdf",
                extractedText: "Principal Systems Engineer — 10yrs Swift & Distributed Storage"
            )?.record
        )
        XCTAssertEqual(vm.settings.context.resumeSummary, "Principal Systems Engineer — 10yrs Swift & Distributed Storage")
        vm.selectedDocumentKindFilter = .cvResume
        vm.deleteContextDocument(id: cvDoc.id)
        XCTAssertTrue(vm.globalMemory.cvText.isEmpty)
        XCTAssertNil(vm.globalMemory.cvSourceFilename)
        XCTAssertTrue(vm.settings.context.resumeSummary.isEmpty, "Deleting CV must clear stale settings.context.resumeSummary")
        XCTAssertNil(vm.selectedDocumentKindFilter, "Deleting the last document of a filtered kind must reset selectedDocumentKindFilter")

        // 2. Disconnected pinned display reports "(Disconnected)" cleanly
        vm.setHUDDisplayMode(.specific(displayID: 999))
        vm.setCaptureDisplayMode(.specific(displayID: 888))
        XCTAssertEqual(vm.hudDisplaySummaryLabel, "Display #999 (Disconnected)")
        XCTAssertEqual(vm.captureDisplaySummaryLabel, "Display #888 (Disconnected)")

        // 3. Empty fallback chain (or chain matching only primary) yields nil (activating default Gemini 4+ failover ladder)
        vm.updateFallbackModelChain([])
        XCTAssertNil(vm.effectiveFallbackModelIDs(excluding: "gemini-4-neon"))
        vm.updateFallbackModelChain(["gemini-4-neon"])
        XCTAssertNil(vm.effectiveFallbackModelIDs(excluding: "gemini-4-neon"))

        // Restore chain starting with primary model to test cycleToNextFallbackModel() skipping active primary
        vm.updateFallbackModelChain(["gemini-4-neon", "gemini-4-hydrogen", "gemini-4-carbon"])

        // Stale non-compliant Maintenance audit report must NOT poison Interview Mode HUD indicator
        vm.stealthAuditReport = StealthAuditReport(
            activationPolicyIsAccessory: false,
            lsUIElementEnabled: false,
            windows: [],
            allWindowsCompliant: false,
            notes: ["Maintenance window visible"]
        )
        vm.statusBanner = HUDStatusBanner(kind: .warning, message: "Stale maintenance notice")

        await vm.enterInterviewMode(preset: .general)
        XCTAssertNil(vm.statusBanner, "enterInterviewMode must clear stale Maintenance banners")
        let freshCompliant = await waitUntil { vm.stealthAuditReport?.allWindowsCompliant == true }
        XCTAssertTrue(freshCompliant, "enterInterviewMode must clear stale Maintenance audit and run fresh Interview Mode audit")

        // 4. cycleToNextFallbackModel() skips already-active primary ("gemini-4-neon") on first click!
        vm.cycleToNextFallbackModel()
        XCTAssertEqual(
            vm.activeManualFallbackModelID,
            "gemini-4-hydrogen",
            "First click must skip already-active primary gemini-4-neon and step immediately to gemini-4-hydrogen"
        )
        vm.cycleToNextFallbackModel()
        XCTAssertEqual(vm.activeManualFallbackModelID, "gemini-4-carbon")
        vm.cycleToNextFallbackModel()
        XCTAssertNil(vm.activeManualFallbackModelID)

        // 5. Panic hide, click-through, and compact pill ALL clear isShowingExitGuard immediately!
        vm.requestExitToMaintenance()
        XCTAssertTrue(vm.isShowingExitGuard)
        vm.hideHUD()
        XCTAssertFalse(vm.isShowingExitGuard, "hideHUD must immediately dismiss Exit Guard")

        vm.showHUD()
        vm.requestExitToMaintenance()
        XCTAssertTrue(vm.isShowingExitGuard)
        vm.setClickThrough(true)
        XCTAssertFalse(vm.isShowingExitGuard, "setClickThrough(true) must immediately dismiss Exit Guard")

        vm.setClickThrough(false)
        vm.requestExitToMaintenance()
        XCTAssertTrue(vm.isShowingExitGuard)
        vm.setCompactPillMode(true)
        XCTAssertFalse(vm.isShowingExitGuard, "setCompactPillMode(true) must immediately dismiss Exit Guard")
        vm.setCompactPillMode(false)

        // 6. Additional locked Interview Mode guards (manual live memory edits, status, review)
        vm.addLiveCommitment("Blocked manual commitment")
        vm.updateSessionStatus(.archived)
        await vm.endInterviewAndGenerateReview()
        XCTAssertEqual(vm.operatingMode, .interview)
        XCTAssertNil(vm.activeSession)

        // 7. confirmExitToMaintenanceMode() unregisters Interview hotkeys SYNCHRONOUSLY BEFORE stopListening()!
        await vm.startListening()
        let disconnectsBeforeExit = harness.liveClient.disconnectCount
        let audioStopsBeforeExit = harness.rawAudioStream.stopCount
        var disconnectsAtUnregister: Int?
        var audioStopsAtUnregister: Int?
        vm.onUnregisterInterviewHotKeys = {
            disconnectsAtUnregister = harness.liveClient.disconnectCount
            audioStopsAtUnregister = harness.rawAudioStream.stopCount
        }

        vm.requestExitToMaintenance()
        await vm.confirmExitToMaintenanceMode()
        XCTAssertEqual(vm.operatingMode, .maintenance)
        XCTAssertEqual(disconnectsAtUnregister, disconnectsBeforeExit, "Hotkeys must unregister BEFORE liveClient.disconnect()")
        XCTAssertEqual(audioStopsAtUnregister, audioStopsBeforeExit, "Hotkeys must unregister BEFORE rawAudioStream.stop()")
        XCTAssertGreaterThan(harness.liveClient.disconnectCount, disconnectsBeforeExit)

        // 8. Empty fallback chain submits fallbackModelIDs == nil in GeminiRequest
        vm.updateFallbackModelChain([])
        await vm.submitQuickQuestion("Verify nil fallbackModelIDs on empty chain", forceStandalone: true)
        let reqDone = await waitUntil { !(vm.currentAnswer?.isStreaming ?? true) }
        XCTAssertTrue(reqDone)
        XCTAssertNil(
            harness.geminiClient.recordedRequests.last?.fallbackModelIDs,
            "Empty user fallback chain must pass nil so GeminiAPIClient falls back to default Gemini 4+ ladder"
        )

        await vm.shutdown()
    }

    // MARK: - 18. Security & Concurrency Audit Regression Tests

    func testPersistenceCancellationDeleteResurrectionAndFlushBarrier() async throws {
        let harness = ViewModelTestHarness()
        let vm = harness.viewModel

        // 1. Synchronous createSession + deleteSession must NEVER let cancelled create task resurrect deleted session
        let ephemeral = vm.createSession(company: "DeleteMeImmediately", role: "SWE", roundMode: .coding)
        vm.deleteSession(id: ephemeral.id)
        await vm.flushPendingSaves()

        XCTAssertNil(try harness.memoryStore.loadSession(id: ephemeral.id), "Deleted session must not be resurrected by cancelled createSession task")
        XCTAssertNil(try harness.memoryStore.activeSessionID(), "activeSessionID must stay nil after deleting the only session")

        // 2. Back-to-back non-debounced settings saves followed by flushPendingSaves must persist ONLY the newest value
        XCTAssertTrue(vm.selectReasonerModel("gemini-4-hydrogen"))
        XCTAssertTrue(vm.selectReasonerModel("gemini-4-neon"))
        await vm.flushPendingSaves()
        XCTAssertEqual(harness.settingsStore.load().selectedModelID, "gemini-4-neon")

        // 3. Repeated saveActiveSession(debounced: false) + flushPendingSaves must drain in-flight persistenceQueue writes
        let kept = vm.createSession(company: "InitialCo", role: "Eng", roundMode: .coding)
        await vm.flushPendingSaves()

        let barrierState = OSAllocatedUnfairLock(initialState: (entered: false, exited: false))
        harness.memoryStore.setSaveSessionTiming(
            delaySeconds: 0.06,
            onEnter: { barrierState.withLock { $0.entered = true } },
            onExit: { barrierState.withLock { $0.exited = true } }
        )
        vm.updateActiveSessionMetadata(company: "UpdatedCo", debounced: false)
        let enteredSave = await waitUntil { barrierState.withLock { $0.entered } }
        XCTAssertTrue(enteredSave)

        // pendingSessionToSave is already nil at this point — flushPendingSaves() MUST still wait for persistenceQueue to drain!
        await vm.flushPendingSaves()
        XCTAssertTrue(barrierState.withLock { $0.exited }, "flushPendingSaves must wait for in-flight persistenceQueue writes to complete")
        harness.memoryStore.setSaveSessionTiming(delaySeconds: 0)

        let reloaded = try XCTUnwrap(try harness.memoryStore.loadSession(id: kept.id))
        XCTAssertEqual(reloaded.companyName, "UpdatedCo")

        // 4. Deleting an unrelated inactive session must NOT cancel or invalidate the active session's
        // in-flight OR debounced save (only target-matching pending saves are cancelled; deletedIDs blocks the deleted one)
        let unrelatedInFlight = vm.createSession(company: "UnrelatedInFlight", role: "SWE", roundMode: .coding)
        await vm.flushPendingSaves()
        vm.selectSession(id: kept.id)
        let switchedToKept1 = await waitUntil { vm.activeSession?.id == kept.id }
        XCTAssertTrue(switchedToKept1)

        let unrelatedBarrier = OSAllocatedUnfairLock(initialState: (entered: false, exited: false))
        harness.memoryStore.setSaveSessionTiming(
            delaySeconds: 0.06,
            onEnter: { unrelatedBarrier.withLock { $0.entered = true } },
            onExit: { unrelatedBarrier.withLock { $0.exited = true } }
        )
        vm.updateActiveSessionMetadata(company: "KeptAcrossUnrelatedDelete", debounced: false)
        let enteredForKept = await waitUntil { unrelatedBarrier.withLock { $0.entered } }
        XCTAssertTrue(enteredForKept)
        vm.deleteSession(id: unrelatedInFlight.id)
        await vm.flushPendingSaves()
        harness.memoryStore.setSaveSessionTiming(delaySeconds: 0)
        XCTAssertNil(try harness.memoryStore.loadSession(id: unrelatedInFlight.id))
        XCTAssertEqual(try harness.memoryStore.loadSession(id: kept.id)?.companyName, "KeptAcrossUnrelatedDelete")

        let unrelatedDebounced = vm.createSession(company: "UnrelatedDebounced", role: "SWE", roundMode: .coding)
        await vm.flushPendingSaves()
        vm.selectSession(id: kept.id)
        let switchedToKept2 = await waitUntil { vm.activeSession?.id == kept.id }
        XCTAssertTrue(switchedToKept2)

        vm.updateActiveSessionMetadata(company: "KeptDebouncedAfterDelete", debounced: true)
        vm.deleteSession(id: unrelatedDebounced.id)
        // Wait for the debounced save naturally without calling flushPendingSaves() to prove sessionSaveTask survived
        let debouncedKeptSaved = await waitUntil(timeoutSeconds: 2.0) {
            (try? harness.memoryStore.loadSession(id: kept.id)?.companyName) == "KeptDebouncedAfterDelete"
        }
        XCTAssertTrue(debouncedKeptSaved, "Deleting an unrelated session must not cancel active session's debounced save")
        XCTAssertNil(try harness.memoryStore.loadSession(id: unrelatedDebounced.id))

        // 5. Entering scratch Interview Mode while an active session save is in-flight must drain the save BEFORE clearing activeSessionID
        let scratchBarrier = OSAllocatedUnfairLock(initialState: (entered: false, exited: false))
        harness.memoryStore.setSaveSessionTiming(
            delaySeconds: 0.06,
            onEnter: { scratchBarrier.withLock { $0.entered = true } },
            onExit: { scratchBarrier.withLock { $0.exited = true } }
        )
        vm.updateActiveSessionMetadata(company: "KeptBeforeScratch", debounced: false)
        let enteredBeforeScratch = await waitUntil { scratchBarrier.withLock { $0.entered } }
        XCTAssertTrue(enteredBeforeScratch)

        await vm.enterInterviewMode(preset: .leetcode, useScratchSession: true)
        harness.memoryStore.setSaveSessionTiming(delaySeconds: 0)
        XCTAssertTrue(scratchBarrier.withLock { $0.exited })
        XCTAssertNil(vm.activeSession)
        XCTAssertNil(try harness.memoryStore.activeSessionID(), "Scratch entry must drain in-flight save before clearing activeSessionID")
        XCTAssertEqual(try harness.memoryStore.loadSession(id: kept.id)?.companyName, "KeptBeforeScratch")
        await vm.confirmExitToMaintenanceMode()

        await vm.shutdown()
    }

    func testStaleMaintenanceStealthAuditCannotPoisonInterviewMode() async throws {
        let harness = ViewModelTestHarness()
        let vm = harness.viewModel

        let maintenanceAuditGate = AsyncGate()
        harness.windowGuard.nextAuditCompliant = false
        harness.windowGuard.auditGate = maintenanceAuditGate

        let staleAuditTask = Task { @MainActor in
            await vm.runStealthAudit(includeVisualCaptureTest: false)
        }
        await maintenanceAuditGate.waitUntilEntered()

        // Transition into Interview Mode while Maintenance audit is still suspended
        harness.windowGuard.nextAuditCompliant = true
        await vm.enterInterviewMode(preset: .leetcode)

        let interviewAuditRan = await waitUntil {
            vm.stealthAuditReport?.allWindowsCompliant == true
        }
        XCTAssertTrue(interviewAuditRan, "Interview Mode audit must not be skipped when stale Maintenance audit was pending")

        // Release stale Maintenance audit — must NOT overwrite Interview Mode compliant report!
        await maintenanceAuditGate.open()
        await staleAuditTask.value

        XCTAssertEqual(vm.stealthAuditReport?.allWindowsCompliant, true)
        XCTAssertTrue(vm.isStealthCompliant)

        await vm.shutdown()
    }

    func testStaleLiveObserverScreenInspectionDroppedAfterStopListening() async throws {
        var settings = AppSettings.default
        settings.visionTriggerMode = .dynamicOnDemand
        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel

        let dualGate = AsyncGate()
        harness.screenCapture.setDualShotGate(dualGate)

        await vm.startListening()
        harness.liveClient.emit(.stateChanged(.ready))
        harness.liveClient.emit(.screenInspectionRequested(callID: "stale-call-1", reason: "Check board"))
        await dualGate.waitUntilEntered()

        // Stop listening while screen capture is suspended
        await vm.stopListening()
        let responsesAtStop = harness.liveClient.sentToolResponses.count
        let framesAtStop = harness.liveClient.sentVideoFrames.count

        // Restart a fresh listening session before releasing stale capture
        await vm.startListening()
        harness.liveClient.emit(.stateChanged(.ready))

        await dualGate.open()
        try await Task.sleep(for: .milliseconds(30))

        XCTAssertEqual(harness.liveClient.sentToolResponses.count, responsesAtStop, "Stale inspect_screen must not send toolResponse into new session")
        XCTAssertEqual(harness.liveClient.sentVideoFrames.count, framesAtStop, "Stale inspect_screen must not send video frame into new session")
        XCTAssertNil(vm.statusBanner)

        await vm.shutdown()
    }

    func testFollowUpThinkingClampedAndPresetCaptureModeAligned() async throws {
        var settings = AppSettings.default
        settings.enableModeAwareModelRouting = true
        settings.enableAsyncLiveMemoryUpdates = false
        settings.selectedModelID = "gemini-4-neon"       // supports .xhigh
        settings.screenAnalysisModelID = "gemini-4-carbon" // max .high, default .medium
        settings.selectedPreset = .general
        settings.thinkingLevel = .xhigh
        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel

        vm.answers = [
            SuggestedAnswer(
                question: "Write LRU cache",
                answerText: "Use map + doubly linked list.",
                modelID: "gemini-4-carbon",
                mode: .coding,
                isStreaming: false
            )
        ]

        // Follow-up routes to gemini-4-carbon (because previous.mode == .coding) and MUST clamp .xhigh via effectiveThinkingLevel
        await vm.submitQuickQuestion("What is space complexity?")
        let followDone = await waitUntil { !(vm.currentAnswer?.isStreaming ?? true) }
        XCTAssertTrue(followDone)
        let followReq = try XCTUnwrap(harness.geminiClient.recordedRequests.last)
        XCTAssertEqual(followReq.modelID, "gemini-4-carbon")
        XCTAssertEqual(followReq.thinkingLevel, .medium, "Follow-up request must clamp thinkingLevel to routed model's supported levels")

        // Entering Interview Mode with preset + mismatched session roundMode must keep preset's interviewMode for captureScreenAndSolve
        let generalSession = vm.createSession(company: "Databricks", role: "Staff", roundMode: .general)
        await vm.flushPendingSaves()
        vm.selectPreset(.leetcode) // temporary change so sessionID switch reloads generalSession
        await vm.enterInterviewMode(preset: .systemDesign, sessionID: generalSession.id)
        await vm.captureScreenAndSolve()
        let capDone = await waitUntil { !(vm.currentAnswer?.isStreaming ?? true) }
        XCTAssertTrue(capDone)
        XCTAssertEqual(vm.currentAnswer?.mode, .systemDesign)

        await vm.shutdown()
    }

    func testLockedInterviewModeBlocksAdditionalMutatorsAndStaleCVExtraction() async throws {
        let harness = ViewModelTestHarness()
        let vm = harness.viewModel

        // Stale CV extraction cancelled/dropped when CV deleted mid-flight
        let doc = try XCTUnwrap(
            vm.upsertContextDocument(
                kind: .cvResume,
                title: "CV",
                filename: "cv.pdf",
                extractedText: "Staff Distributed Systems CV"
            )?.record
        )
        let cvGate = AsyncGate()
        harness.memoryOrchestrator.setCVExtraction(
            gate: cvGate,
            results: [
                MemoryPromotionCandidate(
                    category: .project,
                    title: "Stale Project",
                    proposedContent: "Should not appear after CV delete",
                    rationale: "Stale"
                )
            ]
        )
        let extractTask = Task { @MainActor in
            await vm.extractProfileCardsFromCV()
        }
        await cvGate.waitUntilEntered()
        vm.deleteContextDocument(id: doc.id)
        await cvGate.open()
        await extractTask.value
        XCTAssertTrue(vm.cvProfileCandidates.isEmpty, "Deleting CV during extraction must drop stale CV candidates")

        // Enter Interview Mode and verify additional guarded mutators strictly no-op
        await vm.enterInterviewMode(preset: .leetcode)
        let origThoughts = vm.settings.includeThoughts
        let origAutoDel = vm.settings.autoDelegateFromObserver
        let origAsyncLive = vm.settings.enableAsyncLiveMemoryUpdates
        let origClip = vm.settings.includeClipboardContext
        let origWin = vm.settings.includeActiveWindowContext

        vm.setIncludeThoughts(!origThoughts)
        vm.setAutoDelegateFromObserver(!origAutoDel)
        vm.setEnableAsyncLiveMemoryUpdates(!origAsyncLive)
        vm.setIncludeClipboardContext(!origClip)
        vm.setIncludeActiveWindowContext(!origWin)
        vm.setActiveSessionRoundMode(.behavioral)
        vm.updateActiveSessionMetadata(company: "BlockedCo", role: "BlockedRole", jobDescription: "BlockedJD", debounced: false)

        XCTAssertEqual(vm.settings.includeThoughts, origThoughts)
        XCTAssertEqual(vm.settings.autoDelegateFromObserver, origAutoDel)
        XCTAssertEqual(vm.settings.enableAsyncLiveMemoryUpdates, origAsyncLive)
        XCTAssertEqual(vm.settings.includeClipboardContext, origClip)
        XCTAssertEqual(vm.settings.includeActiveWindowContext, origWin)
        XCTAssertNil(vm.activeSession)

        await vm.shutdown()
    }

    // MARK: - 14. Gemini 4 KV-Cache Prefix Warm-Up, Branching, Follow-Up Chaining & Helium Alias Match

    func testEnterInterviewModeWarmsPrefixCacheBranchesFreshTurnsAndChainsFollowUps() async throws {
        // Default setting keeps KV-cache Interactions prefill OFF for lowest live TTFT (~1.7s)
        XCTAssertFalse(AppSettings.default.enablePrefixCachePrefill)

        var settings = AppSettings.default
        settings.enableModeAwareModelRouting = false
        settings.selectedModelID = "gemini-4-helium"
        settings.enableAsyncLiveMemoryUpdates = false
        settings.enablePrefixCachePrefill = true
        let harness = ViewModelTestHarness(settings: settings, enableAutomaticPrefixWarmUp: true)
        let vm = harness.viewModel

        // Populate rich CV + Research Deck + Prep Brief (>= 2,400 est. tokens) so warm-up activates
        let richCV = String(
            repeating: "Senior Staff ML Infrastructure Engineer: disaggregated prefill/decode H100 clusters, FP8 KV-cache quantization, RadixAttention consistent hashing, multi-region Raft ledger at 85k TPS. ",
            count: 25
        )
        let richDeck = String(
            repeating: "Research Deck Slide: layer-pipelined GPUDirect RDMA over 400Gbps InfiniBand cuts p99 TTFT from 1420ms to 290ms while preserving 79% KV-cache prefix reuse across 512 GPU nodes. ",
            count: 15
        )
        _ = vm.upsertContextDocument(kind: .cvResume, title: "Staff CV", filename: "cv.pdf", extractedText: richCV)
        _ = vm.upsertContextDocument(kind: .researchDeck, title: "Serving Deck", filename: "deck.pdf", extractedText: richDeck)
        var session = vm.createSession(company: "FrontierAI", role: "Staff ML Infra", roundMode: .systemDesign, jd: "LLM inference at scale")
        session.prepBrief = PrepBrief(
            topicCheatsheets: [
                TopicCheatsheet(
                    topic: "Disaggregated Prefill vs Decode",
                    keyAngles: ["Prefill compute-bound vs decode HBM3 bandwidth-bound", "Layer-pipelined GPUDirect RDMA"],
                    pitfallsToAvoid: ["Hot prefix worker saturation"]
                )
            ],
            customPrepNotes: String(repeating: "Anchor every design trade-off in H100 FLOPs vs 3.35 TB/s HBM3 bandwidth. ", count: 12)
        )
        vm.activeSession = session
        await vm.flushPendingSaves()

        harness.geminiClient.setGenerateHandler { request, _ in
            XCTAssertTrue(request.preferInteractionsAPI)
            XCTAssertNil(request.previousInteractionID)
            XCTAssertEqual(request.modelID, "gemini-4-helium")
            XCTAssertEqual(request.maxOutputTokens, 128)
            XCTAssertEqual(request.thinkingLevel, .low)
            return GeminiResponse(
                text: "OK",
                finishReason: "STOP",
                usage: GeminiUsage(promptTokenCount: 4500, candidatesTokenCount: 2, totalTokenCount: 4502, cachedContentTokenCount: 0),
                modelVersion: "gemini-helium",
                interactionID: "v1_warmup_anchor"
            )
        }

        let turnCounter = OSAllocatedUnfairLock(initialState: 0)
        harness.geminiClient.setStreamHandler { request, _ in
            let n = turnCounter.withLock { c -> Int in
                c += 1
                return c
            }
            return AsyncThrowingStream { cont in
                cont.yield(
                    GeminiStreamChunk(
                        textDelta: "**Lead:** Answer \(n)",
                        finishReason: "STOP",
                        usage: GeminiUsage(
                            promptTokenCount: 4700 + n * 100,
                            candidatesTokenCount: 80,
                            totalTokenCount: 4780 + n * 100,
                            cachedContentTokenCount: 2500 + n * 100
                        ),
                        // Real Gemini 4 API reports "gemini-helium" when serving "gemini-4-helium"
                        modelVersion: "gemini-helium",
                        interactionID: "v1_turn_\(n)"
                    )
                )
                cont.finish()
            }
        }

        await vm.enterInterviewMode(preset: .systemDesign)
        let warmed = await waitUntil { vm.isPrefixCacheWarmed }
        XCTAssertTrue(warmed, "enterInterviewMode must silently prefill the static system prefix into KV cache")
        XCTAssertEqual(harness.geminiClient.recordedGenerateRequests.count, 1)

        // Turn 1: fresh question branches from clean warm-up anchor
        await vm.submitQuickQuestion("Explain disaggregated prefill vs decode", forceStandalone: true)
        let turn1Done = await waitUntil { !vm.isGeneratingAnswer && vm.answers.count == 1 }
        XCTAssertTrue(turn1Done)

        let req1 = try XCTUnwrap(harness.geminiClient.recordedStreamRequests.first)
        XCTAssertTrue(req1.preferInteractionsAPI)
        XCTAssertEqual(req1.previousInteractionID, "v1_warmup_anchor")
        XCTAssertFalse(req1.historyAnchoredByPreviousInteraction)
        XCTAssertEqual(vm.answers.first?.interactionID, "v1_turn_1")
        XCTAssertNil(
            vm.answers.first?.fallbackNotice,
            "Served modelVersion 'gemini-helium' must match requested 'gemini-4-helium' with no false fallback notice"
        )
        XCTAssertEqual(vm.lastCachedTokenCount, 2600)
        XCTAssertEqual(vm.lastPromptTokenCount, 4800)

        // Turn 2: follow-up chains directly onto Turn 1's interactionID with server-anchored history
        await vm.submitQuickQuestion("How do you bound KV transfer latency over RDMA?", forceStandalone: false)
        let turn2Done = await waitUntil { !vm.isGeneratingAnswer && vm.answers.count == 2 }
        XCTAssertTrue(turn2Done)

        let req2 = try XCTUnwrap(harness.geminiClient.recordedStreamRequests.dropFirst(1).first)
        XCTAssertTrue(req2.preferInteractionsAPI)
        XCTAssertEqual(req2.previousInteractionID, "v1_turn_1")
        XCTAssertTrue(req2.historyAnchoredByPreviousInteraction)
        XCTAssertEqual(vm.answers.first?.interactionID, "v1_turn_2")

        // Turn 3: unrelated standalone question branches back from clean warm-up anchor (NOT Turn 2)
        await vm.submitQuickQuestion("Design a distributed rate limiter", forceStandalone: true)
        let turn3Done = await waitUntil { !vm.isGeneratingAnswer && vm.answers.count == 3 }
        XCTAssertTrue(turn3Done)

        let req3 = try XCTUnwrap(harness.geminiClient.recordedStreamRequests.dropFirst(2).first)
        XCTAssertEqual(req3.previousInteractionID, "v1_warmup_anchor")
        XCTAssertFalse(req3.historyAnchoredByPreviousInteraction)

        // Exiting to Maintenance clears warm-up anchor & telemetry
        await vm.confirmExitToMaintenanceMode()
        XCTAssertFalse(vm.isPrefixCacheWarmed)
        XCTAssertNil(vm.lastCachedTokenCount)
        XCTAssertNil(vm.lastPromptTokenCount)

        // Lean preset (`.leetcode`, Global Memory + Prep Brief disabled, < 2,400 est. tokens) skips unproductive warm-up
        let generateCountBeforeLeetCode = harness.geminiClient.recordedGenerateRequests.count
        await vm.enterInterviewMode(preset: .leetcode)
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(
            harness.geminiClient.recordedGenerateRequests.count,
            generateCountBeforeLeetCode,
            "Short static preambles below Gemini 4's KV-cache threshold must skip unproductive background warm-up"
        )
        XCTAssertFalse(vm.isPrefixCacheWarmed)

        // Setting is strictly locked inside Interview Mode
        vm.setEnablePrefixCachePrefill(false)
        XCTAssertTrue(vm.settings.enablePrefixCachePrefill, "setEnablePrefixCachePrefill must no-op inside Locked Interview Mode")

        // Turning the toggle OFF in Maintenance disables warm-up & uses lowest-latency streamGenerateContent
        await vm.confirmExitToMaintenanceMode()
        vm.setEnablePrefixCachePrefill(false)
        XCTAssertFalse(vm.settings.enablePrefixCachePrefill)

        let generateCountWithToggleOff = harness.geminiClient.recordedGenerateRequests.count
        await vm.enterInterviewMode(preset: .systemDesign)
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(
            harness.geminiClient.recordedGenerateRequests.count,
            generateCountWithToggleOff,
            "Background KV-cache warm-up must stay skipped when enablePrefixCachePrefill is false"
        )
        await vm.submitQuickQuestion("Design a distributed cache", forceStandalone: true)
        let offTurnDone = await waitUntil { !vm.isGeneratingAnswer && vm.answers.count == 4 }
        XCTAssertTrue(offTurnDone)
        let offReq = try XCTUnwrap(harness.geminiClient.recordedStreamRequests.last)
        XCTAssertFalse(offReq.preferInteractionsAPI, "With toggle OFF, requests must stay on lowest-latency :streamGenerateContent")
        XCTAssertNil(offReq.previousInteractionID)

        await vm.shutdown()
    }

    // MARK: - 15. Human Processing Time: Content-Aware Expanded HUD Dwell Scaling

    func testExpandedHUDAutoRecedeScalesWithHumanProcessingTimeForMultiStageAnswers() async throws {
        var settings = AppSettings.default
        settings.enableAsyncLiveMemoryUpdates = false
        settings.ambient.presenceStyle = .ambientAutoExpand
        settings.ambient.ghostDimEnabled = true
        settings.ambient.ghostDimDelaySeconds = 4.0
        settings.ambient.autoRecedeEnabled = true
        settings.ambient.autoRecedeDelaySeconds = 8.0
        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel
        vm.ambientTimingScale = 0.015 // 8s base -> 120ms, ~90s human dwell -> ~1.35s

        let richStagedAnswer = """
        **Lead:** First I'll confirm input bounds and negative numbers, then solve this in O(n) with a prefix-sum map.

        ### 1. Clarify First (Ask Out Loud)
        - **Negatives/Zeros?** Can `nums` include negative numbers or zeros?
        - **Empty Input?** Return `0` when empty or no subarray sums to `k`?

        ### 2. High-Level Idea (15s Pitch)
        - **Brute Force:** Check every subarray in O(n^2) time.
        - **Optimal:** Track running sum and earliest index in a hash map for O(n) time, O(n) space.
        - **Check-In:** Does this O(n) approach sound good before I code?

        ### 3. Step-by-Step Plan
        1. Seed map with `{0: -1}` for subarrays starting at index 0.
        2. Update `running` and check `running - k` in map.
        3. Record only the first index of each prefix sum.

        ### 4. Clean Idiomatic Code
        ```python
        def longest_subarray(nums: list[int], k: int) -> int:
            first_seen = {0: -1}
            running = 0
            best = 0
            for i, x in enumerate(nums):
                running += x
                if running - k in first_seen:
                    best = max(best, i - first_seen[running - k])
                if running not in first_seen:
                    first_seen[running] = i
            return best
        ```

        ### 5. Dry-Run & Likely Follow-Ups
        - **Trace:** `nums=[1, -1, 5, -2, 3], k=3` gives length 4 at index 3.
        - **Twist:** All-positive input enables an O(1)-space sliding window.
        """

        harness.geminiClient.setStreamHandler { request, _ in
            AsyncThrowingStream { cont in
                cont.yield(
                    GeminiStreamChunk(
                        textDelta: richStagedAnswer,
                        finishReason: "STOP",
                        modelVersion: request.modelID
                    )
                )
                cont.finish()
            }
        }

        await vm.enterInterviewMode(preset: .leetcode)
        await vm.submitQuickQuestion("Longest subarray with sum k", forceStandalone: true)
        let generated = await waitUntil { !vm.isGeneratingAnswer && vm.answers.count == 1 }
        XCTAssertTrue(generated)
        XCTAssertEqual(vm.ambientStage, .expanded)

        // Past the 8s base auto-recede window (120ms scaled -> wait 240ms), the HUD MUST STILL remain
        // expanded because human processing time for a 5-stage coding hint + code is >> 8s!
        try await Task.sleep(for: .milliseconds(240))
        XCTAssertEqual(
            vm.ambientStage,
            .expanded,
            "Expanded HUD must NOT auto-collapse past the 8s base timer while a human is still processing a multi-stage coding hint"
        )

        // Once the full scaled human processing window elapses, it calmly recedes to dormant
        let recededEventually = await waitUntil(timeoutSeconds: 3.5) { vm.ambientStage == .dormant }
        XCTAssertTrue(recededEventually, "Expanded HUD should still recede cleanly after the scaled human reading window finishes")

        await vm.shutdown()
    }

    func testCrossPresetExitClearsInteractionIDAndCancelledStreamNeverCommitsAnchor() async throws {
        var settings = AppSettings()
        settings.enableAsyncLiveMemoryUpdates = false
        settings.enablePrefixCachePrefill = true
        settings.selectedModelID = "gemini-4-helium"
        settings.enableModeAwareModelRouting = false

        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel

        harness.geminiClient.setStreamHandler { _, _ in
            AsyncThrowingStream { cont in
                cont.yield(
                    GeminiStreamChunk(
                        textDelta: "**Lead:** Partition state by tenant hash.",
                        finishReason: "STOP",
                        modelVersion: "gemini-helium",
                        interactionID: "v1_sysdesign_turn_1"
                    )
                )
                cont.finish()
            }
        }

        // 1. Run Turn 1 in System Design -> commits completed interactionID
        await vm.enterInterviewMode(preset: .systemDesign)
        await vm.submitQuickQuestion("Design multi-tenant rate limiter", forceStandalone: true)
        let turn1Done = await waitUntil { !vm.isGeneratingAnswer && vm.answers.count == 1 }
        XCTAssertTrue(turn1Done)
        XCTAssertEqual(vm.answers.first?.interactionID, "v1_sysdesign_turn_1")

        // 2. Exit to Maintenance Mode and switch to LeetCode (Zero Global Memory)
        await vm.confirmExitToMaintenanceMode()
        XCTAssertNil(vm.answers.first?.interactionID, "Exiting to Maintenance must clear stale server interactionIDs on prior answers")
        await vm.enterInterviewMode(preset: .leetcode)
        await vm.submitQuickQuestion("Follow up with edge cases", forceStandalone: false)
        let turn2Done = await waitUntil { !vm.isGeneratingAnswer && vm.answers.count == 2 }
        XCTAssertTrue(turn2Done)

        let leetCodeFollowUp = try XCTUnwrap(harness.geminiClient.recordedStreamRequests.last)
        XCTAssertNil(
            leetCodeFollowUp.previousInteractionID,
            "Follow-up after switching from .systemDesign to .leetcode must NEVER chain onto the prior .systemDesign interactionID"
        )
        XCTAssertFalse(leetCodeFollowUp.historyAnchoredByPreviousInteraction)

        // 3. Mid-stream failed Interactions stream must NEVER commit an interactionID onto SuggestedAnswer
        harness.geminiClient.setStreamHandler { _, _ in
            AsyncThrowingStream { cont in
                cont.yield(
                    GeminiStreamChunk(
                        textDelta: "**Lead:** Partial output before drop",
                        finishReason: nil,
                        modelVersion: "gemini-helium",
                        interactionID: "v1_should_not_commit"
                    )
                )
                cont.finish(throwing: GeminiClientError.httpError(statusCode: 500, status: "INTERACTION_FAILED", message: "Mid-stream drop"))
            }
        }
        await vm.submitQuickQuestion("Another LeetCode problem", forceStandalone: true)
        let failedDone = await waitUntil { !vm.isGeneratingAnswer && vm.answers.count == 3 }
        XCTAssertTrue(failedDone)
        XCTAssertNil(
            vm.answers.first?.interactionID,
            "Mid-stream failed Interactions response must NEVER retain an interactionID"
        )

        await vm.shutdown()
    }
}
