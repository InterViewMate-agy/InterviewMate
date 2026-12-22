import AppKit
import CoreGraphics
import Foundation
import InterviewMateCore
import os

/// Dynamic, event-driven screen watcher that avoids persistent `SCStream` capture.
/// - `.off` & `.dynamicOnDemand`: ZERO background polling or workspace screen captures.
/// - `.windowSwitchDiffGated`: observes `NSWorkspace.didActivateApplicationNotification`,
///   waits ~250ms for window settle, performs single-shot `SCScreenshotManager.captureImage`,
///   and filters via `FrameDiffGate` BEFORE encoding expensive 2048px JPEGs.
/// - `.continuous1FPSDiffGated`: opt-in timer running single-shot captures gated by `FrameDiffGate`.
public final class DynamicScreenWatcher: ContinuousScreenWatcherProtocol, Sendable {
    public typealias ImageCaptureProvider = @Sendable (Int) async throws -> CGImage

    private static let observerMaxWidth: Int = 1024
    private static let observerQuality: Double = 0.60
    private static let reasonerMaxWidth: Int = 2048
    private static let reasonerQuality: Double = 0.82
    private static let windowSwitchSettleDelayNanos: UInt64 = 250_000_000

    private struct ObserverBox: @unchecked Sendable {
        let value: NSObjectProtocol
    }

    private final class WatcherState: @unchecked Sendable {
        var sessionID: UInt64 = 0
        var nextCaptureSeq: UInt64 = 0
        var latestAppliedSeq: UInt64 = 0
        var continuation: AsyncStream<DiffGatedFrame>.Continuation?
        var mode: VisionTriggerMode = .dynamicOnDemand
        var diffGate = FrameDiffGate()
        var latestReasonerJPEG: Data?
        var pollingTask: Task<Void, Never>?
        var settleTask: Task<Void, Never>?
        var workspaceObserver: ObserverBox?
        var isRunning: Bool = false
    }

    private struct TeardownSnapshot: Sendable {
        let didTeardown: Bool
        let continuation: AsyncStream<DiffGatedFrame>.Continuation?
        let pollingTask: Task<Void, Never>?
        let settleTask: Task<Void, Never>?
        let observer: ObserverBox?
    }

    private let captureProvider: ImageCaptureProvider
    private let captureService: (any ScreenCaptureServiceProtocol)?
    private let stateLock = OSAllocatedUnfairLock(initialState: WatcherState())

    public init(captureService: ScreenCaptureKitService = ScreenCaptureKitService()) {
        self.captureService = captureService
        self.captureProvider = { maxWidth in
            try await captureService.captureActiveDisplayCGImage(maxWidth: maxWidth)
        }
    }

    public init(captureProvider: @escaping ImageCaptureProvider) {
        self.captureService = nil
        self.captureProvider = captureProvider
    }

    deinit {
        teardownSynchronously(matchingSessionID: nil)
    }

    public func setCaptureTargetMode(_ mode: ScreenCaptureTargetMode) {
        captureService?.setCaptureTargetMode(mode)
        // Reset FrameDiffGate baseline so switching capture target display emits fresh frames immediately.
        stateLock.withLock { state in
            state.diffGate.reset()
        }
    }

    public func start(
        mode: VisionTriggerMode,
        fps: Double,
        diffThreshold: Double
    ) async throws -> AsyncStream<DiffGatedFrame> {
        await stop()

        let safeFPS = fps.isFinite ? fps : 1.0
        let safeThreshold = diffThreshold.isFinite ? diffThreshold : FrameDiffGate.defaultChangedRatioThreshold
        let clampedFPS = min(max(safeFPS, 0.2), 2.0)
        let clampedDiffThreshold = min(max(safeThreshold, 0.001), 0.5)
        let minInterval = max(0.5, 1.0 / clampedFPS)

        let (stream, streamContinuation) = AsyncStream.makeStream(
            of: DiffGatedFrame.self,
            bufferingPolicy: .bufferingNewest(8)
        )

        // Atomically supersede and extract any prior session inside the same lock that installs
        // the new continuation so concurrent `start()` calls never leak or orphan a stream.
        let (expectedSessionID, displaced) = stateLock.withLock { state -> (UInt64, TeardownSnapshot) in
            let old = Self.extractTeardownSnapshot(&state, incrementSessionID: false)
            state.sessionID &+= 1
            state.nextCaptureSeq = 0
            state.latestAppliedSeq = 0
            state.continuation = streamContinuation
            state.mode = mode
            state.diffGate = FrameDiffGate(
                pixelDeltaThreshold: FrameDiffGate.defaultPixelDeltaThreshold,
                changedRatioThreshold: clampedDiffThreshold,
                madThreshold: FrameDiffGate.defaultMADThreshold,
                minInterval: minInterval,
                heartbeatInterval: FrameDiffGate.defaultHeartbeatInterval
            )
            state.isRunning = true
            return (state.sessionID, old)
        }

        if displaced.didTeardown {
            Self.releaseResources(displaced)
        }

        streamContinuation.onTermination = { [weak self] _ in
            self?.teardownSynchronously(matchingSessionID: expectedSessionID)
        }

        switch mode {
        case .off, .dynamicOnDemand:
            // Zero background polling, zero persistent SCStream, zero unsolicited captures.
            break

        case .windowSwitchDiffGated:
            installWindowSwitchObserver(
                expectedSessionID: expectedSessionID,
                diffThreshold: clampedDiffThreshold
            )

        case .continuous1FPSDiffGated:
            startPollingLoop(
                expectedSessionID: expectedSessionID,
                fps: clampedFPS,
                diffThreshold: clampedDiffThreshold,
                minInterval: minInterval
            )
        }

        return stream
    }

    public func triggerSingleShotInspection(reason: String) async throws -> DiffGatedFrame {
        let (sessionAtStart, seq): (UInt64, UInt64) = stateLock.withLock { state in
            state.nextCaptureSeq &+= 1
            return (state.sessionID, state.nextCaptureSeq)
        }

        let image = try await captureProvider(Self.reasonerMaxWidth)
        let luma = ScreenCaptureKitService.extractLuma64x36(from: image)

        guard let observerJPEG = ScreenCaptureKitService.encodeJPEG(
            image,
            maxWidth: Self.observerMaxWidth,
            quality: Self.observerQuality
        ),
            let reasonerJPEG = ScreenCaptureKitService.encodeJPEG(
                image,
                maxWidth: Self.reasonerMaxWidth,
                quality: Self.reasonerQuality
            )
        else {
            throw PlatformError.screenCaptureFailed("Failed to encode single-shot inspection JPEG.")
        }

        let now = Date()
        let result: (metrics: (changedRatio: Double, meanAbsDiff: Double), continuation: AsyncStream<DiffGatedFrame>.Continuation?) =
            stateLock.withLock { state in
                if state.sessionID == sessionAtStart && seq >= state.latestAppliedSeq {
                    state.latestAppliedSeq = seq
                    state.latestReasonerJPEG = reasonerJPEG
                    let metrics = state.diffGate.forceRecordBaseline(luma64x36: luma, now: now)
                    return (metrics, state.isRunning ? state.continuation : nil)
                } else if !state.isRunning {
                    state.latestReasonerJPEG = reasonerJPEG
                    let metrics = state.diffGate.forceRecordBaseline(luma64x36: luma, now: now)
                    return (metrics, nil)
                }
                return ((1.0, 1.0), nil)
            }

        let frame = DiffGatedFrame(
            observerJPEG: observerJPEG,
            reasonerJPEG: reasonerJPEG,
            changedRatio: result.metrics.changedRatio,
            meanAbsDiff: result.metrics.meanAbsDiff,
            triggerReason: reason,
            timestamp: now
        )

        result.continuation?.yield(frame)
        return frame
    }

    public func stop() async {
        teardownSynchronously(matchingSessionID: nil)
    }

    public func latestReasonerJPEG() async -> Data? {
        stateLock.withLock { $0.latestReasonerJPEG }
    }

    // MARK: - Event-Driven Modes

    private func installWindowSwitchObserver(expectedSessionID: UInt64, diffThreshold: Double) {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let center = NSWorkspace.shared.notificationCenter

        let observer = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let self else { return }
            let stillCurrent = self.stateLock.withLock {
                $0.isRunning && $0.sessionID == expectedSessionID
            }
            guard stillCurrent else { return }

            if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               app.processIdentifier == ownPID
            {
                return
            }

            let appName = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                .localizedName ?? "app"
            self.scheduleWindowSwitchCapture(
                expectedSessionID: expectedSessionID,
                appName: appName,
                diffThreshold: diffThreshold
            )
        }

        let observerBox = ObserverBox(value: observer)
        let accepted = stateLock.withLock { state -> Bool in
            guard state.isRunning && state.sessionID == expectedSessionID else { return false }
            state.workspaceObserver = observerBox
            return true
        }
        if !accepted {
            center.removeObserver(observer)
        }
    }

    private func scheduleWindowSwitchCapture(
        expectedSessionID: UInt64,
        appName: String,
        diffThreshold: Double
    ) {
        let newTask = Task.detached(priority: .utility) { [weak self] in
            do {
                try await Task.sleep(nanoseconds: Self.windowSwitchSettleDelayNanos)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            await self.captureAndEvaluateIfRunning(
                expectedSessionID: expectedSessionID,
                reasonPrefix: "window_switch(\(appName))",
                changedRatioThreshold: diffThreshold,
                minInterval: 0.4
            )
        }

        let previousTask: Task<Void, Never>? = stateLock.withLock { state in
            guard state.isRunning && state.sessionID == expectedSessionID else {
                return newTask
            }
            let prev = state.settleTask
            state.settleTask = newTask
            return prev
        }
        previousTask?.cancel()
    }

    private func startPollingLoop(
        expectedSessionID: UInt64,
        fps: Double,
        diffThreshold: Double,
        minInterval: TimeInterval
    ) {
        let intervalNanos = UInt64((1.0 / fps) * 1_000_000_000)

        let task = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let running = self.stateLock.withLock { $0.isRunning && $0.sessionID == expectedSessionID }
                guard running else { break }

                await self.captureAndEvaluateIfRunning(
                    expectedSessionID: expectedSessionID,
                    reasonPrefix: "continuous_1fps",
                    changedRatioThreshold: diffThreshold,
                    minInterval: minInterval
                )

                do {
                    try await Task.sleep(nanoseconds: intervalNanos)
                } catch {
                    break
                }
            }
        }

        let accepted = stateLock.withLock { state -> Bool in
            guard state.isRunning && state.sessionID == expectedSessionID else { return false }
            state.pollingTask = task
            return true
        }
        if !accepted {
            task.cancel()
        }
    }

    private func captureAndEvaluateIfRunning(
        expectedSessionID: UInt64,
        reasonPrefix: String,
        changedRatioThreshold: Double,
        minInterval: TimeInterval
    ) async {
        let seq: UInt64? = stateLock.withLock { state in
            guard state.isRunning && state.sessionID == expectedSessionID else { return nil }
            state.nextCaptureSeq &+= 1
            return state.nextCaptureSeq
        }
        guard let captureSeq = seq else { return }

        guard let image = try? await captureProvider(Self.reasonerMaxWidth) else {
            return
        }
        guard !Task.isCancelled else { return }

        // Extract 64x36 luma and run FrameDiffGate FIRST — avoid encoding 1600px JPEG on unchanged frames!
        let luma = ScreenCaptureKitService.extractLuma64x36(from: image)
        let now = Date()

        let evaluation: (
            valid: Bool,
            decision: FrameDiffDecision,
            needsInitialCache: Bool,
            continuation: AsyncStream<DiffGatedFrame>.Continuation?
        ) = stateLock.withLock { state in
            guard state.isRunning,
                  state.sessionID == expectedSessionID,
                  captureSeq >= state.latestAppliedSeq
            else {
                return (
                    false,
                    FrameDiffDecision(shouldEmit: false, changedRatio: 0, meanAbsDiff: 0, reason: "stale"),
                    false,
                    nil
                )
            }
            state.latestAppliedSeq = captureSeq
            let decision = state.diffGate.evaluate(
                luma64x36: luma,
                now: now,
                changedRatioThreshold: changedRatioThreshold,
                minInterval: minInterval
            )
            let needsCache = (state.latestReasonerJPEG == nil)
            return (true, decision, needsCache, state.continuation)
        }

        guard evaluation.valid,
              evaluation.decision.shouldEmit || evaluation.needsInitialCache
        else {
            return
        }

        guard let reasonerJPEG = ScreenCaptureKitService.encodeJPEG(
            image,
            maxWidth: Self.reasonerMaxWidth,
            quality: Self.reasonerQuality
        ) else {
            return
        }

        // Persist cached high-res JPEG only if this capture is still the newest applied frame.
        let stillCurrent: Bool = stateLock.withLock { state in
            guard state.isRunning,
                  state.sessionID == expectedSessionID,
                  captureSeq >= state.latestAppliedSeq
            else {
                return false
            }
            state.latestReasonerJPEG = reasonerJPEG
            return true
        }

        guard stillCurrent,
              evaluation.decision.shouldEmit,
              let observerJPEG = ScreenCaptureKitService.encodeJPEG(
                  image,
                  maxWidth: Self.observerMaxWidth,
                  quality: Self.observerQuality
              )
        else {
            return
        }

        let frame = DiffGatedFrame(
            observerJPEG: observerJPEG,
            reasonerJPEG: reasonerJPEG,
            changedRatio: evaluation.decision.changedRatio,
            meanAbsDiff: evaluation.decision.meanAbsDiff,
            triggerReason: "\(reasonPrefix):\(evaluation.decision.reason)",
            timestamp: now
        )
        evaluation.continuation?.yield(frame)
    }

    private func teardownSynchronously(matchingSessionID: UInt64?) {
        let cleanup = stateLock.withLock { state -> TeardownSnapshot in
            if let matchingSessionID, state.sessionID != matchingSessionID {
                return TeardownSnapshot(
                    didTeardown: false,
                    continuation: nil,
                    pollingTask: nil,
                    settleTask: nil,
                    observer: nil
                )
            }
            return Self.extractTeardownSnapshot(&state, incrementSessionID: matchingSessionID == nil)
        }

        guard cleanup.didTeardown else { return }
        Self.releaseResources(cleanup)
    }

    private static func extractTeardownSnapshot(
        _ state: inout WatcherState,
        incrementSessionID: Bool
    ) -> TeardownSnapshot {
        if incrementSessionID {
            state.sessionID &+= 1
        }
        let hasResources = state.isRunning
            || state.continuation != nil
            || state.pollingTask != nil
            || state.settleTask != nil
            || state.workspaceObserver != nil
        let snap = TeardownSnapshot(
            didTeardown: hasResources,
            continuation: state.continuation,
            pollingTask: state.pollingTask,
            settleTask: state.settleTask,
            observer: state.workspaceObserver
        )
        state.isRunning = false
        state.continuation = nil
        state.pollingTask = nil
        state.settleTask = nil
        state.workspaceObserver = nil
        return snap
    }

    private static func releaseResources(_ snapshot: TeardownSnapshot) {
        snapshot.pollingTask?.cancel()
        snapshot.settleTask?.cancel()
        if let observer = snapshot.observer?.value {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        snapshot.continuation?.finish()
    }
}

/// Alias matching architecture documentation naming.
public typealias ScreenCaptureKitWatcher = DynamicScreenWatcher
