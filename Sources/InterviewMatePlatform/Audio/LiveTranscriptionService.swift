@preconcurrency import AVFoundation
import Foundation
import InterviewMateCore
@preconcurrency import Speech
import os

/// Classic local macOS Speech fallback using `SFSpeechRecognizer` and
/// `SFSpeechAudioBufferRecognitionRequest`, fed from `CoreAudioAndMicStreamService`
/// (zero persistent `SCStream` indicator) with proactive 50-second session rotation
/// to seamlessly beat Apple's 60-second recognition task ceiling.
public final class LiveTranscriptionService: LiveTranscriptionServiceProtocol, @unchecked Sendable {
    /// Proactive rotation interval before Apple's 60-second speech recognition limit.
    public static let rollingSessionRotationSeconds: TimeInterval = 50.0
    private static let initialErrorBackoffMs: UInt64 = 250
    private static let maxErrorBackoffMs: UInt64 = 5_000

    private struct Box<T>: @unchecked Sendable {
        let value: T
    }

    private struct RotationResult: @unchecked Sendable {
        let oldRequest: SFSpeechAudioBufferRecognitionRequest?
        let oldTask: SFSpeechRecognitionTask?
        let oldRetryTask: Task<Void, Never>?
        let pendingSegmentID: UUID
        let pendingText: String
        let shouldStartNew: Bool
        let newGeneration: UInt64
        let newSegmentID: UUID
        let newRequest: SFSpeechAudioBufferRecognitionRequest?
    }

    private struct StopSnapshot: @unchecked Sendable {
        let request: SFSpeechAudioBufferRecognitionRequest?
        let task: SFSpeechRecognitionTask?
        let retryTask: Task<Void, Never>?
        let segmentID: UUID
        let pendingText: String
    }

    private final class SpeakerSessionState: @unchecked Sendable {
        var request: SFSpeechAudioBufferRecognitionRequest?
        var task: SFSpeechRecognitionTask?
        var retryTask: Task<Void, Never>?
        var activeSegmentID: UUID = UUID()
        var latestPartialText: String = ""
        var isActive: Bool = false
        var generation: UInt64 = 0
        var consecutiveErrorCount: Int = 0
    }

    private final class SpeakerPipeline: @unchecked Sendable {
        let speaker: TranscriptSpeaker
        let recognizer: SFSpeechRecognizer
        let preferOnDevice: Bool
        let continuation: AsyncStream<TranscriptUpdate>.Continuation
        let lock = OSAllocatedUnfairLock(initialState: SpeakerSessionState())

        init(
            speaker: TranscriptSpeaker,
            recognizer: SFSpeechRecognizer,
            preferOnDevice: Bool,
            continuation: AsyncStream<TranscriptUpdate>.Continuation
        ) {
            self.speaker = speaker
            self.recognizer = recognizer
            self.preferOnDevice = preferOnDevice
            self.continuation = continuation
        }

        func start() {
            lock.withLock { state in
                state.isActive = true
                state.consecutiveErrorCount = 0
            }
            rotateSession(finalizeCurrentText: false)
        }

        func appendPCM16kMonoLE(_ pcmData: Data) {
            guard let buffer = PCMResamplerRingBuffer.makeFloat32PCMBuffer(fromPCM16LE: pcmData) else {
                return
            }
            // Extract active request under lock, then append strictly OUTSIDE lock so
            // Speech framework callbacks can never self-deadlock on OSAllocatedUnfairLock.
            let activeRequest: Box<SFSpeechAudioBufferRecognitionRequest?> = lock.withLock { state in
                guard state.isActive else { return Box(value: nil) }
                return Box(value: state.request)
            }
            activeRequest.value?.append(buffer)
        }

        func rotateSession(finalizeCurrentText: Bool, expectedGeneration: UInt64? = nil) {
            // Instantiate new SFSpeechAudioBufferRecognitionRequest strictly OUTSIDE lock.
            let shouldPrepareNew = lock.withLock { state -> Bool in
                guard state.isActive else { return false }
                if let expectedGeneration, state.generation != expectedGeneration {
                    return false
                }
                return true
            }

            let preparedRequest: SFSpeechAudioBufferRecognitionRequest?
            if shouldPrepareNew {
                let req = SFSpeechAudioBufferRecognitionRequest()
                req.shouldReportPartialResults = true
                req.addsPunctuation = true
                req.requiresOnDeviceRecognition = preferOnDevice && recognizer.supportsOnDeviceRecognition
                preparedRequest = req
            } else {
                preparedRequest = nil
            }
            let preparedBox = Box(value: preparedRequest)

            let previous: RotationResult = lock.withLock { state in
                if let expectedGeneration, state.generation != expectedGeneration {
                    return RotationResult(
                        oldRequest: nil,
                        oldTask: nil,
                        oldRetryTask: nil,
                        pendingSegmentID: UUID(),
                        pendingText: "",
                        shouldStartNew: false,
                        newGeneration: state.generation,
                        newSegmentID: UUID(),
                        newRequest: nil
                    )
                }

                let oldRequest = state.request
                let oldTask = state.task
                let oldRetryTask = state.retryTask
                let pendingSegmentID = state.activeSegmentID
                let pendingText = state.latestPartialText.trimmingCharacters(in: .whitespacesAndNewlines)

                state.request = nil
                state.task = nil
                state.retryTask = nil
                state.latestPartialText = ""

                guard state.isActive, let nextRequest = preparedBox.value else {
                    return RotationResult(
                        oldRequest: oldRequest,
                        oldTask: oldTask,
                        oldRetryTask: oldRetryTask,
                        pendingSegmentID: pendingSegmentID,
                        pendingText: pendingText,
                        shouldStartNew: false,
                        newGeneration: state.generation,
                        newSegmentID: UUID(),
                        newRequest: nil
                    )
                }

                state.generation &+= 1
                let nextGen = state.generation
                let nextSegmentID = UUID()
                state.activeSegmentID = nextSegmentID
                state.request = nextRequest

                return RotationResult(
                    oldRequest: oldRequest,
                    oldTask: oldTask,
                    oldRetryTask: oldRetryTask,
                    pendingSegmentID: pendingSegmentID,
                    pendingText: pendingText,
                    shouldStartNew: true,
                    newGeneration: nextGen,
                    newSegmentID: nextSegmentID,
                    newRequest: nextRequest
                )
            }

            // Perform all side effects & ObjC calls strictly OUTSIDE lock.
            previous.oldRetryTask?.cancel()

            if finalizeCurrentText && !previous.pendingText.isEmpty {
                continuation.yield(
                    TranscriptUpdate(
                        segmentID: previous.pendingSegmentID,
                        speaker: speaker,
                        text: previous.pendingText,
                        isFinal: true,
                        timestamp: Date()
                    )
                )
            }

            previous.oldRequest?.endAudio()
            previous.oldTask?.cancel()

            guard previous.shouldStartNew, let nextRequest = previous.newRequest else {
                return
            }

            let newGeneration = previous.newGeneration
            let segmentID = previous.newSegmentID

            let task = recognizer.recognitionTask(with: nextRequest) { [weak self] result, error in
                guard let self else { return }
                self.handleRecognitionCallback(
                    generation: newGeneration,
                    segmentID: segmentID,
                    result: result,
                    error: error
                )
            }

            let taskBox = Box(value: task)
            let accepted: Bool = lock.withLock { state in
                if state.isActive && state.generation == newGeneration {
                    state.task = taskBox.value
                    return true
                }
                return false
            }

            if !accepted {
                // Cancel strictly OUTSIDE lock to prevent re-entrant callback deadlock.
                task.cancel()
            }
        }

        func stop() {
            let cleanup: StopSnapshot = lock.withLock { state in
                state.isActive = false
                state.generation &+= 1
                let req = state.request
                let task = state.task
                let retryTask = state.retryTask
                let segID = state.activeSegmentID
                let text = state.latestPartialText.trimmingCharacters(in: .whitespacesAndNewlines)
                state.request = nil
                state.task = nil
                state.retryTask = nil
                state.latestPartialText = ""
                return StopSnapshot(
                    request: req,
                    task: task,
                    retryTask: retryTask,
                    segmentID: segID,
                    pendingText: text
                )
            }

            cleanup.retryTask?.cancel()

            if !cleanup.pendingText.isEmpty {
                continuation.yield(
                    TranscriptUpdate(
                        segmentID: cleanup.segmentID,
                        speaker: speaker,
                        text: cleanup.pendingText,
                        isFinal: true,
                        timestamp: Date()
                    )
                )
            }

            cleanup.request?.endAudio()
            cleanup.task?.cancel()
        }

        private func handleRecognitionCallback(
            generation: UInt64,
            segmentID: UUID,
            result: SFSpeechRecognitionResult?,
            error: Error?
        ) {
            if let result {
                let transcriptText = result.bestTranscription.formattedString
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                // Atomically validate generation AND update/clear latestPartialText BEFORE yielding
                // so a concurrent 50s rotation can never double-emit a final transcript.
                let accepted: Bool = lock.withLock { state in
                    guard state.isActive && state.generation == generation else {
                        return false
                    }
                    if !transcriptText.isEmpty {
                        state.consecutiveErrorCount = 0
                        state.latestPartialText = result.isFinal ? "" : transcriptText
                    } else if result.isFinal {
                        state.latestPartialText = ""
                    }
                    return true
                }
                guard accepted else { return }

                if !transcriptText.isEmpty {
                    continuation.yield(
                        TranscriptUpdate(
                            segmentID: segmentID,
                            speaker: speaker,
                            text: transcriptText,
                            isFinal: result.isFinal,
                            timestamp: Date()
                        )
                    )
                }

                if result.isFinal {
                    rotateSession(finalizeCurrentText: false, expectedGeneration: generation)
                    return
                }
            }

            if let error {
                let isCurrentGeneration = lock.withLock {
                    $0.isActive && $0.generation == generation
                }
                guard isCurrentGeneration else { return }

                if Self.isFatalSpeechError(error, recognizer: recognizer) {
                    stop()
                    return
                }

                // Schedule asynchronous rotation with bounded exponential backoff (250ms -> 5s)
                // to prevent 100% CPU XPC spin-loops on repeated speech recognition errors.
                let backoffMs: UInt64? = lock.withLock { state in
                    guard state.isActive && state.generation == generation else { return nil }
                    let shift = min(state.consecutiveErrorCount, 5)
                    state.consecutiveErrorCount += 1
                    let delay = min(
                        LiveTranscriptionService.initialErrorBackoffMs << shift,
                        LiveTranscriptionService.maxErrorBackoffMs
                    )
                    return delay
                }

                guard let delayMs = backoffMs else { return }

                let retryTask = Task.detached(priority: .utility) { [weak self] in
                    do {
                        try await Task.sleep(for: .milliseconds(delayMs))
                    } catch {
                        return
                    }
                    guard !Task.isCancelled, let self else { return }
                    self.rotateSession(finalizeCurrentText: true, expectedGeneration: generation)
                }

                let previousRetry: Task<Void, Never>? = lock.withLock { state in
                    guard state.isActive && state.generation == generation else {
                        return retryTask
                    }
                    let old = state.retryTask
                    state.retryTask = retryTask
                    return old
                }
                previousRetry?.cancel()
            }
        }

        private static func isFatalSpeechError(_ error: Error, recognizer: SFSpeechRecognizer) -> Bool {
            let auth = SFSpeechRecognizer.authorizationStatus()
            if auth == .denied || auth == .restricted {
                return true
            }
            if !recognizer.isAvailable {
                return true
            }
            let nsError = error as NSError
            // kLSRErrorDomain / SFSpeechRecognizer fatal permission or unsupported locale codes.
            if nsError.domain == "kAFAssistantErrorDomain" && (nsError.code == 1700 || nsError.code == 201) {
                return true
            }
            return false
        }
    }

    private struct ServiceState {
        var sessionID: UInt64 = 0
        var isStarting: Bool = false
        var continuation: AsyncStream<TranscriptUpdate>.Continuation?
        var pipelines: [TranscriptSpeaker: SpeakerPipeline] = [:]
        var pumpTask: Task<Void, Never>?
        var rotationTask: Task<Void, Never>?
    }

    private let audioStreamService: any RawAudioStreamServiceProtocol
    private let stateLock = OSAllocatedUnfairLock(initialState: ServiceState())

    public init(audioStreamService: any RawAudioStreamServiceProtocol = CoreAudioAndMicStreamService()) {
        self.audioStreamService = audioStreamService
    }

    deinit {
        let didTeardown = teardownSynchronously(matchingSessionID: nil, finishContinuation: true)
        if didTeardown {
            let audioService = audioStreamService
            Task.detached(priority: .utility) {
                await audioService.stop()
            }
        }
    }

    public func start(
        mode: AudioSourceMode,
        localeIdentifier: String,
        preferOnDevice: Bool
    ) async throws -> AsyncStream<TranscriptUpdate> {
        await stop()

        // Reserve sessionID BEFORE any `await` and atomically supersede any prior resources
        // so concurrent `start()`/`stop()` calls cannot leak pipelines or kill a newer session.
        let (sessionID, displaced) = stateLock.withLock { state -> (
            UInt64,
            (
                didTeardown: Bool,
                continuation: AsyncStream<TranscriptUpdate>.Continuation?,
                pipelines: [SpeakerPipeline],
                pumpTask: Task<Void, Never>?,
                rotationTask: Task<Void, Never>?
            )
        ) in
            let snap = Self.extractTeardownSnapshot(&state, incrementSessionID: true)
            state.isStarting = true
            return (state.sessionID, snap)
        }
        if displaced.didTeardown {
            displaced.rotationTask?.cancel()
            displaced.pumpTask?.cancel()
            for pipeline in displaced.pipelines {
                pipeline.stop()
            }
            displaced.continuation?.finish()
            if isSessionCurrent(sessionID) {
                await audioStreamService.stop()
            }
        }

        let (outputStream, streamContinuation) = AsyncStream.makeStream(
            of: TranscriptUpdate.self,
            bufferingPolicy: .bufferingNewest(128)
        )

        let authorized = await ensureSpeechAuthorization()
        guard isSessionCurrent(sessionID) else {
            streamContinuation.finish()
            return outputStream
        }
        guard authorized else {
            clearStartingFlag(forSessionID: sessionID)
            streamContinuation.finish()
            throw PlatformError.speechRecognitionPermissionDenied
        }

        let locale = Locale(identifier: localeIdentifier)
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(),
              recognizer.isAvailable
        else {
            clearStartingFlag(forSessionID: sessionID)
            streamContinuation.finish()
            throw PlatformError.speechRecognizerUnavailable(localeIdentifier)
        }

        let audioStream: AsyncStream<RawAudioChunk>
        do {
            audioStream = try await audioStreamService.start(mode: mode)
        } catch {
            clearStartingFlag(forSessionID: sessionID)
            streamContinuation.finish()
            throw error
        }
        guard isSessionCurrent(sessionID) else {
            streamContinuation.finish()
            // Only stop audioStreamService if no newer session superseded us while awaiting.
            await stopAudioIfStillUnowned(priorSessionID: sessionID)
            return outputStream
        }

        var pipelines: [TranscriptSpeaker: SpeakerPipeline] = [:]
        if mode == .interviewerOnly || mode == .both {
            let p = SpeakerPipeline(
                speaker: .interviewer,
                recognizer: recognizer,
                preferOnDevice: preferOnDevice,
                continuation: streamContinuation
            )
            p.start()
            pipelines[.interviewer] = p
        }
        if mode == .microphoneOnly || mode == .both {
            let p = SpeakerPipeline(
                speaker: .candidate,
                recognizer: recognizer,
                preferOnDevice: preferOnDevice,
                continuation: streamContinuation
            )
            p.start()
            pipelines[.candidate] = p
        }

        let capturedPipelines = pipelines

        streamContinuation.onTermination = { [weak self] _ in
            guard let self else { return }
            let didTeardown = self.teardownSynchronously(
                matchingSessionID: sessionID,
                finishContinuation: false
            )
            if didTeardown {
                let audioService = self.audioStreamService
                Task.detached(priority: .utility) {
                    await audioService.stop()
                }
            }
        }

        let pumpTask = Task.detached(priority: .userInitiated) { [weak self] in
            for await chunk in audioStream {
                if Task.isCancelled { break }
                if let pipeline = capturedPipelines[chunk.speaker] {
                    pipeline.appendPCM16kMonoLE(chunk.pcm16kMonoLE)
                } else if let fallback = capturedPipelines.values.first {
                    fallback.appendPCM16kMonoLE(chunk.pcm16kMonoLE)
                }
            }
            guard !Task.isCancelled, let self else { return }
            await self.stopIfSessionMatches(sessionID)
        }

        let rotationIntervalNanos = UInt64(Self.rollingSessionRotationSeconds * 1_000_000_000)
        let rotationTask = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: rotationIntervalNanos)
                } catch {
                    break
                }
                if Task.isCancelled { break }
                guard let self else { break }
                let activePipelines: [SpeakerPipeline] = self.stateLock.withLock { state in
                    guard state.sessionID == sessionID else { return [] }
                    return Array(state.pipelines.values)
                }
                guard !activePipelines.isEmpty else { break }
                for pipeline in activePipelines {
                    pipeline.rotateSession(finalizeCurrentText: true)
                }
            }
        }

        let installed: Bool = stateLock.withLock { state in
            guard state.sessionID == sessionID else {
                return false
            }
            state.isStarting = false
            state.continuation = streamContinuation
            state.pipelines = capturedPipelines
            state.pumpTask = pumpTask
            state.rotationTask = rotationTask
            return true
        }

        if !installed {
            pumpTask.cancel()
            rotationTask.cancel()
            for pipeline in capturedPipelines.values {
                pipeline.stop()
            }
            streamContinuation.finish()
            await stopAudioIfStillUnowned(priorSessionID: sessionID)
        }

        return outputStream
    }

    public func stop() async {
        _ = teardownSynchronously(matchingSessionID: nil, finishContinuation: true)
        await audioStreamService.stop()
    }

    private func isSessionCurrent(_ expectedSessionID: UInt64) -> Bool {
        stateLock.withLock { $0.sessionID == expectedSessionID }
    }

    private func clearStartingFlag(forSessionID sessionID: UInt64) {
        stateLock.withLock { state in
            if state.sessionID == sessionID {
                state.isStarting = false
            }
        }
    }

    private func stopAudioIfStillUnowned(priorSessionID: UInt64) async {
        let hasNewerActiveSession = stateLock.withLock { state in
            state.sessionID != priorSessionID && (state.isStarting || state.continuation != nil || !state.pipelines.isEmpty)
        }
        if !hasNewerActiveSession {
            await audioStreamService.stop()
        }
    }

    private func stopIfSessionMatches(_ expectedSessionID: UInt64) async {
        let didTeardown = teardownSynchronously(
            matchingSessionID: expectedSessionID,
            finishContinuation: true
        )
        if didTeardown {
            await audioStreamService.stop()
        }
    }

    @discardableResult
    private func teardownSynchronously(
        matchingSessionID: UInt64?,
        finishContinuation: Bool
    ) -> Bool {
        let snapshot = stateLock.withLock { state -> (
            didTeardown: Bool,
            continuation: AsyncStream<TranscriptUpdate>.Continuation?,
            pipelines: [SpeakerPipeline],
            pumpTask: Task<Void, Never>?,
            rotationTask: Task<Void, Never>?
        ) in
            if let matchingSessionID, state.sessionID != matchingSessionID {
                return (false, nil, [], nil, nil)
            }
            return Self.extractTeardownSnapshot(&state, incrementSessionID: matchingSessionID == nil)
        }

        guard snapshot.didTeardown else { return false }

        snapshot.rotationTask?.cancel()
        snapshot.pumpTask?.cancel()
        for pipeline in snapshot.pipelines {
            pipeline.stop()
        }
        if finishContinuation {
            snapshot.continuation?.finish()
        }
        return true
    }

    private static func extractTeardownSnapshot(
        _ state: inout ServiceState,
        incrementSessionID: Bool
    ) -> (
        didTeardown: Bool,
        continuation: AsyncStream<TranscriptUpdate>.Continuation?,
        pipelines: [SpeakerPipeline],
        pumpTask: Task<Void, Never>?,
        rotationTask: Task<Void, Never>?
    ) {
        // Always bump sessionID and clear starting state on unconditional teardown so any in-flight `start()` invalidates.
        if incrementSessionID {
            state.sessionID &+= 1
        }
        state.isStarting = false

        let hasResources = state.continuation != nil
            || !state.pipelines.isEmpty
            || state.pumpTask != nil
            || state.rotationTask != nil
        guard hasResources else {
            return (false, nil, [], nil, nil)
        }

        let snap = (
            true,
            state.continuation,
            Array(state.pipelines.values),
            state.pumpTask,
            state.rotationTask
        )
        state.continuation = nil
        state.pipelines = [:]
        state.pumpTask = nil
        state.rotationTask = nil
        return snap
    }

    public func recentAudioWAV(seconds: Double) async -> Data? {
        await audioStreamService.recentAudioWAV(seconds: seconds)
    }

    // MARK: - Authorization

    private func ensureSpeechAuthorization() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }
}
