import AVFoundation
import CoreAudio
import CoreMedia
import Foundation
import InterviewMateCore
@preconcurrency import ScreenCaptureKit
import os

/// Streams 16 kHz mono Int16LE PCM audio from:
/// - **System Audio (Interviewer)**: macOS 14.2+ CoreAudio Process Tap (`AudioHardwareCreateProcessTap`
///   with `CATapDescription` excluding own PID) — ZERO `SCStream`, ZERO purple screen-capture pill.
///   Automatically falls back to audio-only `SCStream` on macOS 14.0–14.1.
/// - **Microphone (Candidate)**: `AVAudioEngine` input tap (macOS 14+ compatible non-throwing overload).
/// Maintains independent per-speaker 20-second ring buffers that saturate-mix cleanly on
/// `recentAudioWAV(seconds:)` when `.both` mode is active, and keeps CoreAudio HAL IOProcs
/// completely lock-free from `AVAudioConverter` and `AsyncStream` yielding.
public final class CoreAudioAndMicStreamService: RawAudioStreamServiceProtocol, @unchecked Sendable {
    private static let silenceRMSThreshold: Float = 0.0015

    private struct Box<T>: @unchecked Sendable {
        let value: T
    }

    private struct TeardownSnapshot: @unchecked Sendable {
        let didTeardown: Bool
        let tapID: AudioObjectID
        let aggregateDeviceID: AudioObjectID
        let ioProcID: AudioDeviceIOProcID?
        let fallbackStream: SCStream?
        let micEngine: AVAudioEngine?
        let micTapInstalled: Bool
        let continuation: AsyncStream<RawAudioChunk>.Continuation?
    }

    /// Confined exclusively to a single serial DispatchQueue (never shared concurrently).
    private final class SerialResamplePipeline: @unchecked Sendable {
        let resampler = AudioPCMResampler()
        var accumulator = PCMChunkAccumulator()

        func reset() {
            resampler.reset()
            accumulator.reset()
        }
    }

    private final class SessionState: @unchecked Sendable {
        var sessionID: UInt64 = 0
        var mode: AudioSourceMode = .interviewerOnly
        var continuation: AsyncStream<RawAudioChunk>.Continuation?
        var isRunning: Bool = false

        // CoreAudio Process Tap handles (macOS 14.2+)
        var tapID: AudioObjectID = kAudioObjectUnknown
        var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
        var ioProcID: AudioDeviceIOProcID?

        // macOS 14.0–14.1 fallback SCStream
        var fallbackStream: SCStream?
        var fallbackOutput: SCStreamAudioFallbackOutput?

        // Microphone AVAudioEngine
        var micEngine: AVAudioEngine?
        var micTapInstalled: Bool = false
    }

    private let interviewerRingBuffer: PCMResamplerRingBuffer
    private let candidateRingBuffer: PCMResamplerRingBuffer
    private let microphoneAuthorizationProvider: @Sendable () async -> Bool
    private let stateLock = OSAllocatedUnfairLock(initialState: SessionState())

    // HAL IOProc callback queue (copy-only, zero lock contention with resampling/yielding).
    private let systemHALQueue = DispatchQueue(label: "com.interviewmate.audio.systemhal", qos: .userInteractive)
    // Dedicated serial worker queues owning their own resampler & accumulator.
    private let systemWorkerQueue = DispatchQueue(label: "com.interviewmate.audio.systemworker", qos: .userInitiated)
    private let micWorkerQueue = DispatchQueue(label: "com.interviewmate.audio.micworker", qos: .userInitiated)

    private let systemPipeline = SerialResamplePipeline()
    private let micPipeline = SerialResamplePipeline()

    public convenience init(ringBufferDurationSeconds: Double = 20.0) {
        self.init(
            ringBufferDurationSeconds: ringBufferDurationSeconds,
            microphoneAuthorizationProvider: Self.defaultMicrophoneAuthorization
        )
    }

    internal init(
        ringBufferDurationSeconds: Double = 20.0,
        microphoneAuthorizationProvider: @escaping @Sendable () async -> Bool
    ) {
        self.interviewerRingBuffer = PCMResamplerRingBuffer(
            sampleRate: PCMResamplerRingBuffer.targetSampleRate,
            maxDurationSeconds: ringBufferDurationSeconds
        )
        self.candidateRingBuffer = PCMResamplerRingBuffer(
            sampleRate: PCMResamplerRingBuffer.targetSampleRate,
            maxDurationSeconds: ringBufferDurationSeconds
        )
        self.microphoneAuthorizationProvider = microphoneAuthorizationProvider
    }

    deinit {
        teardownSynchronously(matchingSessionID: nil, detachFallbackStop: true)
    }

    public func start(mode: AudioSourceMode) async throws -> AsyncStream<RawAudioChunk> {
        await stop()

        let (stream, streamContinuation) = AsyncStream.makeStream(
            of: RawAudioChunk.self,
            bufferingPolicy: .bufferingNewest(64)
        )

        // Reserve a fresh sessionID and atomically displace any prior session inside the same lock
        // so concurrent `start()` calls never leak handles or leave continuations unfinished.
        let (expectedSessionID, displaced): (UInt64, TeardownSnapshot) = stateLock.withLock { state in
            let old = Self.extractTeardownSnapshot(&state, incrementSessionID: false)
            state.sessionID &+= 1
            state.mode = mode
            state.continuation = streamContinuation
            state.isRunning = true
            return (state.sessionID, old)
        }

        streamContinuation.onTermination = { [weak self] _ in
            self?.teardownSynchronously(matchingSessionID: expectedSessionID, detachFallbackStop: true)
        }

        if displaced.didTeardown {
            Self.releaseResources(displaced, detachFallbackStop: false)
            if let fallbackStream = displaced.fallbackStream {
                try? await fallbackStream.stopCapture()
                guard isSessionActive(expectedSessionID) else {
                    streamContinuation.finish()
                    return stream
                }
            }
        }

        interviewerRingBuffer.clear()
        candidateRingBuffer.clear()
        systemWorkerQueue.async { [pipeline = systemPipeline] in
            pipeline.reset()
        }
        micWorkerQueue.async { [pipeline = micPipeline] in
            pipeline.reset()
        }

        let needsSystem = (mode == .interviewerOnly || mode == .both)
        let needsMic = (mode == .microphoneOnly || mode == .both)

        do {
            if needsMic {
                let granted = await ensureMicrophoneAuthorization()
                guard isSessionActive(expectedSessionID) else {
                    streamContinuation.finish()
                    return stream
                }
                guard granted else {
                    throw PlatformError.microphonePermissionDenied
                }
            }

            if needsSystem {
                try await startSystemAudioCapture(expectedSessionID: expectedSessionID)
                guard isSessionActive(expectedSessionID) else {
                    streamContinuation.finish()
                    return stream
                }
            }

            if needsMic {
                try startMicrophoneCapture(expectedSessionID: expectedSessionID)
                guard isSessionActive(expectedSessionID) else {
                    streamContinuation.finish()
                    return stream
                }
            }
        } catch {
            streamContinuation.finish()
            await stopIfSessionMatches(expectedSessionID)
            throw error
        }

        return stream
    }

    public func stop() async {
        let snapshot = teardownSynchronously(matchingSessionID: nil, detachFallbackStop: false)
        if let fallbackStream = snapshot.fallbackStream {
            try? await fallbackStream.stopCapture()
        }
    }

    public func recentAudioWAV(seconds: Double) async -> Data? {
        Self.exportMixedWAV(
            interviewerBuffer: interviewerRingBuffer,
            candidateBuffer: candidateRingBuffer,
            seconds: seconds
        )
    }

    internal static func exportMixedWAV(
        interviewerBuffer: PCMResamplerRingBuffer,
        candidateBuffer: PCMResamplerRingBuffer,
        seconds: Double
    ) -> Data? {
        let interviewerPCM = interviewerBuffer.recentPCMData(seconds: seconds)
        let candidatePCM = candidateBuffer.recentPCMData(seconds: seconds)

        let combinedPCM: Data
        switch (interviewerPCM.isEmpty, candidatePCM.isEmpty) {
        case (true, true):
            return nil
        case (false, true):
            combinedPCM = interviewerPCM
        case (true, false):
            combinedPCM = candidatePCM
        case (false, false):
            combinedPCM = PCMResamplerRingBuffer.mixMonoInt16LE(interviewerPCM, candidatePCM)
        }

        guard !combinedPCM.isEmpty else { return nil }
        return PCMResamplerRingBuffer.encodeWAV(
            pcm16LEData: combinedPCM,
            sampleRate: interviewerBuffer.sampleRate,
            channels: PCMResamplerRingBuffer.targetChannels
        )
    }

    private func isSessionActive(_ expectedSessionID: UInt64) -> Bool {
        stateLock.withLock { $0.isRunning && $0.sessionID == expectedSessionID }
    }

    private func stopIfSessionMatches(_ expectedSessionID: UInt64) async {
        let snapshot = teardownSynchronously(matchingSessionID: expectedSessionID, detachFallbackStop: false)
        if let fallbackStream = snapshot.fallbackStream {
            try? await fallbackStream.stopCapture()
        }
    }

    // MARK: - System Audio (CoreAudio Process Tap on macOS 14.2+, SCStream fallback on 14.0–14.1)

    private func startSystemAudioCapture(expectedSessionID: UInt64) async throws {
        if #available(macOS 14.2, *) {
            try startCoreAudioProcessTap(expectedSessionID: expectedSessionID)
        } else {
            try await startSCStreamAudioFallback(expectedSessionID: expectedSessionID)
        }
    }

    @available(macOS 14.2, *)
    private func startCoreAudioProcessTap(expectedSessionID: UInt64) throws {
        guard isSessionActive(expectedSessionID) else { return }

        let excludedProcesses = Self.ownAudioProcessObjectID().map { [$0] } ?? []
        let tapDescription = CATapDescription(monoGlobalTapButExcludeProcesses: excludedProcesses)
        tapDescription.name = "InterviewMate System Audio Tap"
        tapDescription.isPrivate = true
        tapDescription.isMixdown = true
        tapDescription.isMono = true
        tapDescription.muteBehavior = .unmuted

        let tapUID = tapDescription.uuid.uuidString

        var tapID: AudioObjectID = kAudioObjectUnknown
        let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &tapID)
        guard tapStatus == noErr, tapID != kAudioObjectUnknown else {
            throw PlatformError.audioCaptureFailed(
                "CoreAudio Process Tap creation failed (OSStatus \(tapStatus)). Ensure System Audio Recording permission is granted."
            )
        }

        var tapASBD = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var formatAddress = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let formatStatus = AudioObjectGetPropertyData(tapID, &formatAddress, 0, nil, &asbdSize, &tapASBD)

        let aggregateUID = "com.interviewmate.processtap.aggregate.\(UUID().uuidString)"
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "InterviewMate Process Tap Aggregate",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tapUID,
                ]
            ],
        ]

        var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
        let aggStatus = AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &aggregateDeviceID)
        guard aggStatus == noErr, aggregateDeviceID != kAudioObjectUnknown else {
            _ = AudioHardwareDestroyProcessTap(tapID)
            throw PlatformError.audioCaptureFailed(
                "Failed to create private aggregate device for Process Tap (OSStatus \(aggStatus))."
            )
        }

        // Fall back to reading stream format from the aggregate device input scope if tap format query failed.
        if formatStatus != noErr || tapASBD.mSampleRate <= 0 {
            var deviceFormatAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreamFormat,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            let devFmtStatus = AudioObjectGetPropertyData(
                aggregateDeviceID,
                &deviceFormatAddress,
                0,
                nil,
                &asbdSize,
                &tapASBD
            )
            guard devFmtStatus == noErr, tapASBD.mSampleRate > 0 else {
                _ = AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
                _ = AudioHardwareDestroyProcessTap(tapID)
                throw PlatformError.audioCaptureFailed(
                    "Unable to query CoreAudio Process Tap stream format (OSStatus \(devFmtStatus))."
                )
            }
        }

        let tapIDValue = tapID
        let aggregateDeviceIDValue = aggregateDeviceID
        let capturedASBD = tapASBD

        var ioProcID: AudioDeviceIOProcID?
        let ioProcStatus = AudioDeviceCreateIOProcIDWithBlock(
            &ioProcID,
            aggregateDeviceIDValue,
            systemHALQueue
        ) { [weak self] _, inInputData, _, _, _ in
            guard let self,
                  let packet = Self.copyCoreAudioPacket(inInputData, asbd: capturedASBD)
            else {
                return
            }
            // Offload resampling, chunking, ring-buffer append, and AsyncStream yielding off HAL callback.
            self.systemWorkerQueue.async { [weak self] in
                self?.processCopiedSystemAudioPacket(packet, expectedSessionID: expectedSessionID)
            }
        }

        guard ioProcStatus == noErr, let createdIOProcID = ioProcID else {
            _ = AudioHardwareDestroyAggregateDevice(aggregateDeviceIDValue)
            _ = AudioHardwareDestroyProcessTap(tapIDValue)
            throw PlatformError.audioCaptureFailed(
                "Failed to register CoreAudio IOProc on Process Tap device (OSStatus \(ioProcStatus))."
            )
        }

        let ioProcBox = Box(value: createdIOProcID)
        let attached: Bool = stateLock.withLock { state in
            guard state.isRunning && state.sessionID == expectedSessionID else {
                return false
            }
            state.tapID = tapIDValue
            state.aggregateDeviceID = aggregateDeviceIDValue
            state.ioProcID = ioProcBox.value
            return true
        }

        guard attached else {
            _ = AudioDeviceDestroyIOProcID(aggregateDeviceIDValue, createdIOProcID)
            _ = AudioHardwareDestroyAggregateDevice(aggregateDeviceIDValue)
            _ = AudioHardwareDestroyProcessTap(tapIDValue)
            return
        }

        let startStatus = AudioDeviceStart(aggregateDeviceIDValue, createdIOProcID)
        guard startStatus == noErr else {
            teardownSynchronously(matchingSessionID: expectedSessionID, detachFallbackStop: true)
            throw PlatformError.audioCaptureFailed(
                "Failed to start CoreAudio Process Tap device (OSStatus \(startStatus))."
            )
        }
    }

    private func processCopiedSystemAudioPacket(
        _ packet: CopiedCoreAudioPacket,
        expectedSessionID: UInt64
    ) {
        guard let continuation = activeContinuationIfMatching(expectedSessionID) else {
            return
        }
        let pcm = systemPipeline.resampler.resampleCopiedPacket(packet)
        let chunks = systemPipeline.accumulator.append(pcm)
        emitChunks(chunks, speaker: .interviewer, continuation: continuation)
    }

    private func startSCStreamAudioFallback(expectedSessionID: UInt64) async throws {
        guard CGPreflightScreenCaptureAccess() else {
            throw PlatformError.systemAudioPermissionDenied
        }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard isSessionActive(expectedSessionID) else { return }

        guard let display = content.displays.first else {
            throw PlatformError.audioCaptureFailed("No active display available for macOS 14.0–14.1 SCStream audio fallback.")
        }

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 1
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.queueDepth = 3
        config.showsCursor = false

        let output = SCStreamAudioFallbackOutput { [weak self] sampleBuffer in
            self?.handleFallbackSampleBuffer(sampleBuffer, expectedSessionID: expectedSessionID)
        }
        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: systemWorkerQueue)
        try await stream.startCapture()

        let streamBox = Box(value: stream)
        let attached: Bool = stateLock.withLock { state in
            guard state.isRunning && state.sessionID == expectedSessionID else {
                return false
            }
            state.fallbackStream = streamBox.value
            state.fallbackOutput = output
            return true
        }

        if !attached {
            try? await stream.stopCapture()
        }
    }

    private func handleFallbackSampleBuffer(
        _ sampleBuffer: CMSampleBuffer,
        expectedSessionID: UInt64
    ) {
        guard let continuation = activeContinuationIfMatching(expectedSessionID) else {
            return
        }
        let pcm = systemPipeline.resampler.resampleCMSampleBuffer(sampleBuffer)
        let chunks = systemPipeline.accumulator.append(pcm)
        emitChunks(chunks, speaker: .interviewer, continuation: continuation)
    }

    // MARK: - Microphone Capture (AVAudioEngine — macOS 14+ Standard Tap)

    private func ensureMicrophoneAuthorization() async -> Bool {
        await microphoneAuthorizationProvider()
    }

    private static func defaultMicrophoneAuthorization() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    private func startMicrophoneCapture(expectedSessionID: UInt64) throws {
        guard isSessionActive(expectedSessionID) else { return }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)

        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw PlatformError.audioCaptureFailed(
                "Microphone input device reported an invalid audio format (sampleRate=\(format.sampleRate), channels=\(format.channelCount))."
            )
        }

        // Standard macOS 14+ installTap(onBus:bufferSize:format:block:) overload.
        inputNode.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self, let copied = Self.copyPCMBuffer(buffer) else { return }
            let bufferBox = Box(value: copied)
            self.micWorkerQueue.async { [weak self] in
                guard let self else { return }
                self.handleMicPCMBuffer(bufferBox.value, expectedSessionID: expectedSessionID)
            }
        }

        // Prepare & start BEFORE publishing `state.micEngine` so a concurrent `stop()` can never
        // tear down an unstarted engine only for this call to start it afterwards as an orphan.
        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            throw PlatformError.audioCaptureFailed("AVAudioEngine failed to start microphone capture: \(error.localizedDescription)")
        }

        let engineBox = Box(value: engine)
        let attached: Bool = stateLock.withLock { state in
            guard state.isRunning && state.sessionID == expectedSessionID else {
                return false
            }
            state.micEngine = engineBox.value
            state.micTapInstalled = true
            return true
        }

        guard attached else {
            inputNode.removeTap(onBus: 0)
            engine.stop()
            return
        }
    }

    private func handleMicPCMBuffer(_ buffer: AVAudioPCMBuffer, expectedSessionID: UInt64) {
        guard let continuation = activeContinuationIfMatching(expectedSessionID) else {
            return
        }
        let pcm = micPipeline.resampler.resampleToPCM16kMonoLE(buffer)
        let chunks = micPipeline.accumulator.append(pcm)
        emitChunks(chunks, speaker: .candidate, continuation: continuation)
    }

    private func activeContinuationIfMatching(
        _ expectedSessionID: UInt64
    ) -> AsyncStream<RawAudioChunk>.Continuation? {
        stateLock.withLock { state in
            guard state.isRunning && state.sessionID == expectedSessionID else { return nil }
            return state.continuation
        }
    }

    private func emitChunks(
        _ chunks: [Data],
        speaker: TranscriptSpeaker,
        continuation: AsyncStream<RawAudioChunk>.Continuation
    ) {
        guard !chunks.isEmpty else { return }
        let targetRingBuffer = (speaker == .candidate) ? candidateRingBuffer : interviewerRingBuffer
        for chunkData in chunks {
            targetRingBuffer.append(pcm16LEData: chunkData)
            let rms = PCMResamplerRingBuffer.computeRMS(pcm16LEData: chunkData)
            let chunk = RawAudioChunk(
                speaker: speaker,
                pcm16kMonoLE: chunkData,
                rmsLevel: rms,
                isSilentHint: rms < Self.silenceRMSThreshold,
                timestamp: Date()
            )
            continuation.yield(chunk)
        }
    }

    // MARK: - Clean Synchronous Teardown

    @discardableResult
    private func teardownSynchronously(
        matchingSessionID: UInt64?,
        detachFallbackStop: Bool
    ) -> TeardownSnapshot {
        let snapshot: TeardownSnapshot = stateLock.withLock { state in
            if let matchingSessionID, state.sessionID != matchingSessionID {
                return TeardownSnapshot(
                    didTeardown: false,
                    tapID: kAudioObjectUnknown,
                    aggregateDeviceID: kAudioObjectUnknown,
                    ioProcID: nil,
                    fallbackStream: nil,
                    micEngine: nil,
                    micTapInstalled: false,
                    continuation: nil
                )
            }
            return Self.extractTeardownSnapshot(&state, incrementSessionID: matchingSessionID == nil)
        }

        guard snapshot.didTeardown else { return snapshot }
        Self.releaseResources(snapshot, detachFallbackStop: detachFallbackStop)
        return snapshot
    }

    private static func extractTeardownSnapshot(
        _ state: inout SessionState,
        incrementSessionID: Bool
    ) -> TeardownSnapshot {
        if incrementSessionID {
            state.sessionID &+= 1
        }

        let hasResources = state.isRunning
            || state.tapID != kAudioObjectUnknown
            || state.aggregateDeviceID != kAudioObjectUnknown
            || state.ioProcID != nil
            || state.fallbackStream != nil
            || state.micEngine != nil
            || state.continuation != nil

        let snap = TeardownSnapshot(
            didTeardown: hasResources,
            tapID: state.tapID,
            aggregateDeviceID: state.aggregateDeviceID,
            ioProcID: state.ioProcID,
            fallbackStream: state.fallbackStream,
            micEngine: state.micEngine,
            micTapInstalled: state.micTapInstalled,
            continuation: state.continuation
        )
        state.isRunning = false
        state.tapID = kAudioObjectUnknown
        state.aggregateDeviceID = kAudioObjectUnknown
        state.ioProcID = nil
        state.fallbackStream = nil
        state.fallbackOutput = nil
        state.micEngine = nil
        state.micTapInstalled = false
        state.continuation = nil
        return snap
    }

    private static func releaseResources(
        _ snapshot: TeardownSnapshot,
        detachFallbackStop: Bool
    ) {
        if let engine = snapshot.micEngine {
            if snapshot.micTapInstalled {
                engine.inputNode.removeTap(onBus: 0)
            }
            engine.stop()
        }

        if snapshot.aggregateDeviceID != kAudioObjectUnknown {
            if let ioProcID = snapshot.ioProcID {
                _ = AudioDeviceStop(snapshot.aggregateDeviceID, ioProcID)
                _ = AudioDeviceDestroyIOProcID(snapshot.aggregateDeviceID, ioProcID)
            }
            _ = AudioHardwareDestroyAggregateDevice(snapshot.aggregateDeviceID)
        }

        if #available(macOS 14.2, *), snapshot.tapID != kAudioObjectUnknown {
            _ = AudioHardwareDestroyProcessTap(snapshot.tapID)
        }

        if detachFallbackStop, let fallbackStream = snapshot.fallbackStream {
            let streamBox = Box(value: fallbackStream)
            Task.detached(priority: .utility) {
                try? await streamBox.value.stopCapture()
            }
        }

        snapshot.continuation?.finish()
    }

    // MARK: - CoreAudio & Buffer Helpers

    private static func copyCoreAudioPacket(
        _ bufferList: UnsafePointer<AudioBufferList>,
        asbd: AudioStreamBasicDescription
    ) -> CopiedCoreAudioPacket? {
        guard asbd.mBytesPerFrame > 0, asbd.mSampleRate > 0, asbd.mChannelsPerFrame > 0 else {
            return nil
        }
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferList))
        guard let first = buffers.first, first.mDataByteSize > 0 else {
            return nil
        }
        let frameCount = first.mDataByteSize / asbd.mBytesPerFrame
        guard frameCount > 0 else { return nil }

        var channelBuffers: [Data] = []
        channelBuffers.reserveCapacity(buffers.count)
        for buffer in buffers {
            let byteCount = Int(buffer.mDataByteSize)
            if let src = buffer.mData, byteCount > 0 {
                channelBuffers.append(Data(bytes: src, count: byteCount))
            } else {
                channelBuffers.append(Data(count: max(byteCount, 0)))
            }
        }
        return CopiedCoreAudioPacket(asbd: asbd, channelBuffers: channelBuffers, frameCount: frameCount)
    }

    private static func ownAudioProcessObjectID() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid = ProcessInfo.processInfo.processIdentifier
        var processObjectID: AudioObjectID = kAudioObjectUnknown
        var dataSize = UInt32(MemoryLayout<AudioObjectID>.size)

        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &pid,
            &dataSize,
            &processObjectID
        )
        guard status == noErr, processObjectID != kAudioObjectUnknown else {
            return nil
        }
        return processObjectID
    }

    private static func copyPCMBuffer(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard source.frameLength > 0,
              let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength)
        else {
            return nil
        }
        copy.frameLength = source.frameLength

        let srcList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: source.audioBufferList))
        let dstList = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for i in 0..<dstList.count {
            guard let dstData = dstList[i].mData else { continue }
            let dstBytes = Int(dstList[i].mDataByteSize)
            guard dstBytes > 0 else { continue }

            if i < srcList.count, let srcData = srcList[i].mData {
                let copyBytes = min(Int(srcList[i].mDataByteSize), dstBytes)
                if copyBytes > 0 {
                    memcpy(dstData, srcData, copyBytes)
                }
                if copyBytes < dstBytes {
                    memset(dstData.advanced(by: copyBytes), 0, dstBytes - copyBytes)
                }
            } else {
                memset(dstData, 0, dstBytes)
            }
        }
        return copy
    }
}

private final class SCStreamAudioFallbackOutput: NSObject, SCStreamOutput, @unchecked Sendable {
    private let handler: @Sendable (CMSampleBuffer) -> Void

    init(handler: @escaping @Sendable (CMSampleBuffer) -> Void) {
        self.handler = handler
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .audio else { return }
        handler(sampleBuffer)
    }
}
