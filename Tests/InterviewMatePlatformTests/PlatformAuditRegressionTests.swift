import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import InterviewMateCore
import os
import XCTest
@testable import InterviewMatePlatform

final class PlatformAuditRegressionTests: XCTestCase {
    @MainActor
    private func waitUntil(
        timeoutSeconds: TimeInterval = 2.0,
        pollIntervalNanos: UInt64 = 15_000_000,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeoutSeconds
        while ProcessInfo.processInfo.systemUptime < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(nanoseconds: pollIntervalNanos)
        }
        return condition()
    }

    // MARK: - 1. PCMChunkAccumulator must not retain consumed bytes

    func testChunkAccumulatorReleasesConsumedBytesAcrossLongSessions() {
        var accumulator = PCMChunkAccumulator(chunkSizeBytes: 3_200)
        let piece = Data((0..<1_000).map { UInt8(truncatingIfNeeded: $0) })

        var emittedBytes = 0
        var emittedChunks = 0
        var reassembled = Data()
        // ~10 MB total (~5 minutes of 16 kHz mono Int16LE audio).
        for iteration in 0..<10_000 {
            let chunks = accumulator.append(piece)
            for chunk in chunks {
                XCTAssertEqual(chunk.count, 3_200)
                XCTAssertEqual(chunk.startIndex, 0)
                emittedBytes += chunk.count
                emittedChunks += 1
                if iteration < 64 {
                    reassembled.append(chunk)
                }
            }
            XCTAssertLessThan(accumulator.pendingByteCount, 3_200)
            // The pending buffer must be compacted, never an ever-growing re-slice.
            XCTAssertEqual(accumulator.pendingStartIndex, 0, "Pending buffer leaked consumed prefix at iteration \(iteration)")
            if accumulator.pendingStartIndex != 0 { break }
        }

        XCTAssertEqual(emittedBytes + accumulator.pendingByteCount, 10_000 * 1_000)
        XCTAssertEqual(emittedChunks, (10_000 * 1_000) / 3_200)

        var expected = Data()
        while expected.count < reassembled.count {
            expected.append(piece)
        }
        XCTAssertEqual(reassembled, expected.prefix(reassembled.count))
    }

    func testRingBufferInitAndMakePCMBufferRejectExtremeValuesWithoutTrap() {
        let extremeRing = PCMResamplerRingBuffer(sampleRate: .max, maxDurationSeconds: 1e300)
        XCTAssertLessThanOrEqual(extremeRing.sampleRate, 384_000)
        XCTAssertLessThanOrEqual(extremeRing.maxDurationSeconds, 3_600.0)
        XCTAssertGreaterThan(extremeRing.capacityBytes, 0)
        XCTAssertTrue(extremeRing.recentPCMData(seconds: 1e300).isEmpty)

        let nanRing = PCMResamplerRingBuffer(sampleRate: -500, maxDurationSeconds: .nan)
        XCTAssertEqual(nanRing.sampleRate, 8_000)
        XCTAssertEqual(nanRing.maxDurationSeconds, 20.0)

        let pcm = Data(repeating: 0, count: 64)
        XCTAssertNil(PCMResamplerRingBuffer.makeFloat32PCMBuffer(fromPCM16LE: pcm, sampleRate: .infinity))
        XCTAssertNil(PCMResamplerRingBuffer.makeFloat32PCMBuffer(fromPCM16LE: pcm, sampleRate: 0))
        XCTAssertNil(PCMResamplerRingBuffer.makeFloat32PCMBuffer(fromPCM16LE: pcm, sampleRate: -16_000))
    }

    // MARK: - 2. DocumentImportService maxBytes overflow

    func testDocumentImportWithIntMaxByteLimitDoesNotTrap() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("InterviewMateAuditTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("notes.txt")
        try "Unbounded limit notes".write(to: fileURL, atomically: true, encoding: .utf8)

        let service = DocumentImportService(maxBytes: .max)
        XCTAssertLessThan(service.maxBytes, Int.max)
        let imported = try await service.extractText(from: fileURL)
        XCTAssertEqual(imported.text, "Unbounded limit notes")
    }

    // MARK: - 3. StealthWindowController mid-morph anchor snap & screen-parameter change

    @MainActor
    func testAnchorSnapDuringInFlightMorphPreservesTargetPresetSize() async throws {
        _ = NSApplication.shared
        let controller = StealthWindowController(windowGuard: StealthWindowGuard())
        defer {
            controller.hide()
            controller.panel.close()
        }

        controller.setAnchorPreset(.topCenter, animated: false)
        controller.setLayoutPreset(.ambientDormant, animated: false)
        controller.show()
        XCTAssertEqual(controller.panelFrame.width, 236, accuracy: 1.0)

        controller.setLayoutPreset(.standardHUD, animated: true)
        controller.setAnchorPreset(.topRight, animated: false)

        XCTAssertEqual(controller.layoutPreset, .standardHUD)
        XCTAssertEqual(controller.panelFrame.width, 780, accuracy: 1.5, "Anchor snap froze an intermediate morph width: \(controller.panelFrame)")
        XCTAssertEqual(controller.panelFrame.height, 560, accuracy: 1.5, "Anchor snap froze an intermediate morph height: \(controller.panelFrame)")

        let stayedSettled = await waitUntil(timeoutSeconds: 0.35) { false }
        XCTAssertFalse(stayedSettled)
        XCTAssertEqual(controller.panelFrame.width, 780, accuracy: 1.5)
        XCTAssertEqual(controller.panelFrame.height, 560, accuracy: 1.5)
        XCTAssertEqual(controller.panel.sharingType, .none)
    }

    @MainActor
    func testScreenParametersChangeDuringInFlightMorphSettlesTargetFrameAndMinSize() async throws {
        _ = NSApplication.shared
        let controller = StealthWindowController(windowGuard: StealthWindowGuard())
        defer {
            controller.hide()
            controller.panel.close()
        }

        controller.setAnchorPreset(.topCenter, animated: false)
        controller.setLayoutPreset(.ambientDormant, animated: false)
        controller.show()
        XCTAssertEqual(controller.panelFrame.width, 236, accuracy: 1.0)

        controller.setLayoutPreset(.standardHUD, animated: true)
        controller.handleScreenParametersChanged()

        XCTAssertEqual(controller.panelFrame.width, 780, accuracy: 1.5, "Screen change froze an intermediate morph width: \(controller.panelFrame)")
        XCTAssertEqual(controller.panelFrame.height, 560, accuracy: 1.5, "Screen change froze an intermediate morph height: \(controller.panelFrame)")
        XCTAssertGreaterThanOrEqual(controller.panel.minSize.width, min(560, controller.panelFrame.width) - 1.0)
        XCTAssertGreaterThanOrEqual(controller.panel.minSize.height, min(380, controller.panelFrame.height) - 1.0)

        let stayedSettled = await waitUntil(timeoutSeconds: 0.35) { false }
        XCTAssertFalse(stayedSettled)
        XCTAssertEqual(controller.panelFrame.width, 780, accuracy: 1.5)
        XCTAssertEqual(controller.panelFrame.height, 560, accuracy: 1.5)
        XCTAssertEqual(controller.panel.sharingType, .none)
    }

    // MARK: - 4. DynamicScreenWatcher & ContextMonitorService concurrent start() races

    private func allStreamsFinishPromptly<Element: Sendable>(
        _ streams: [AsyncStream<Element>],
        timeoutSeconds: TimeInterval = 2.0
    ) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            for stream in streams {
                group.addTask {
                    for await _ in stream {}
                    return true
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                return false
            }
            var finishedCount = 0
            for await ok in group {
                if !ok {
                    group.cancelAll()
                    return false
                }
                finishedCount += 1
                if finishedCount == streams.count {
                    group.cancelAll()
                    return true
                }
            }
            return finishedCount == streams.count
        }
    }

    func testDynamicScreenWatcherConcurrentStartsFinishAllSupersededStreams() async throws {
        let watcher = DynamicScreenWatcher { _ in
            throw PlatformError.screenCaptureFailed("synthetic")
        }

        for round in 0..<25 {
            var streams: [AsyncStream<DiffGatedFrame>] = []
            try await withThrowingTaskGroup(of: AsyncStream<DiffGatedFrame>.self) { group in
                for _ in 0..<6 {
                    group.addTask {
                        try await watcher.start(mode: .dynamicOnDemand, fps: 1.0, diffThreshold: 0.02)
                    }
                }
                for try await stream in group {
                    streams.append(stream)
                }
            }
            await watcher.stop()

            let finishedAll = await allStreamsFinishPromptly(streams)
            XCTAssertTrue(finishedAll, "Superseded DynamicScreenWatcher stream hung in round \(round)")
        }
    }

    func testContextMonitorConcurrentStartsFinishAllSupersededStreams() async throws {
        let monitor = ContextMonitorService()
        defer { monitor.stopMonitoring() }

        for round in 0..<25 {
            let streams = await withTaskGroup(of: AsyncStream<ContextUpdateEvent>.self) { group in
                for _ in 0..<6 {
                    group.addTask {
                        monitor.startMonitoring(includeClipboard: false, includeActiveWindow: false)
                    }
                }
                var collected: [AsyncStream<ContextUpdateEvent>] = []
                for await stream in group {
                    collected.append(stream)
                }
                return collected
            }
            monitor.stopMonitoring()

            let finishedAll = await allStreamsFinishPromptly(streams)
            XCTAssertTrue(finishedAll, "Superseded ContextMonitorService stream hung in round \(round)")
        }
    }

    // MARK: - 5. ContextMonitorService Data slice safety, negative maxCharacters & extra sensitive types

    func testContextMonitorRejectsDataSlicesNegativeMaxCharsAndExtraSensitiveTypes() throws {
        // Non-zero startIndex Data slice > 32 KB previously trapped in `validUTF8BoundaryEnd`.
        let backing = Data(repeating: 0x61, count: 100_000)
        let slice = backing[60_000...]
        XCTAssertNotEqual(slice.startIndex, 0)

        let decoded = try XCTUnwrap(ContextMonitorService.decodeAndTruncateClipboardData(slice))
        XCTAssertEqual(decoded.count, ContextMonitorService.maxClipboardCharacters)

        // Negative maxCharacters must return nil instead of trapping String.index(_:offsetBy:limitedBy:).
        XCTAssertNil(
            ContextMonitorService.decodeAndTruncateClipboardData(
                Data("secret".utf8),
                maxCharacters: -1
            )
        )
        XCTAssertNil(
            ContextMonitorService.decodeAndTruncateClipboardData(
                Data("secret".utf8),
                maxCharacters: 0
            )
        )

        // Additional password-manager and transient pasteboard markers must be ignored.
        let sensitiveTypes = [
            "com.agilebits.onepassword",
            "de.petermaurer.TransientPasteboardType",
            "com.typeit4me.clipping",
            "Pasteboard generator type",
            "net.antelle.keeweb",
        ]
        for identifier in sensitiveTypes {
            XCTAssertTrue(
                ContextMonitorService.shouldIgnorePasteboardTypes([
                    .string,
                    NSPasteboard.PasteboardType(identifier),
                ]),
                "Expected pasteboard marker '\(identifier)' to be excluded"
            )
        }
    }

    // MARK: - 6. FrameDiffGate backward wall-clock jump recovery

    func testFrameDiffGateDoesNotStallOnBackwardClockStep() {
        var gate = FrameDiffGate(minInterval: 1.0, heartbeatInterval: 15.0)
        let t0 = Date(timeIntervalSince1970: 10_000)

        let initial = gate.evaluate(
            luma64x36: [UInt8](repeating: 20, count: FrameDiffGate.expectedPixelCount),
            now: t0
        )
        XCTAssertTrue(initial.shouldEmit)

        // Simulate a 1-hour backward NTP/manual clock jump with a strongly changed frame.
        let backwardTime = t0.addingTimeInterval(-3_600)
        let afterClockStep = gate.evaluate(
            luma64x36: [UInt8](repeating: 220, count: FrameDiffGate.expectedPixelCount),
            now: backwardTime
        )
        XCTAssertTrue(afterClockStep.shouldEmit, "Backward clock jump wedged FrameDiffGate: \(afterClockStep.reason)")
        XCTAssertEqual(afterClockStep.reason, "changed_pixel_ratio")
    }

    // MARK: - 7. CoreAudioAndMicStreamService superseded start() finishes superseded stream

    func testCoreAudioAndMicStreamServiceConcurrentStartFinishesSupersededStream() async throws {
        let enteredAuth = AsyncStream<Void>.makeStream()
        let authGate = AsyncStream<Void>.makeStream()
        let service = CoreAudioAndMicStreamService(
            microphoneAuthorizationProvider: {
                enteredAuth.continuation.yield()
                for await _ in authGate.stream {
                    return true
                }
                return false
            }
        )

        let firstTask = Task {
            try await service.start(mode: .microphoneOnly)
        }

        // Wait deterministically until firstTask enters microphoneAuthorizationProvider,
        // then supersede it with `stop()` before releasing the gate.
        var enteredIter = enteredAuth.stream.makeAsyncIterator()
        _ = await enteredIter.next()
        await service.stop()
        authGate.continuation.yield()
        authGate.continuation.finish()

        let returnedStream = try await firstTask.value
        let finishedPromptly = await allStreamsFinishPromptly([returnedStream])
        XCTAssertTrue(finishedPromptly, "Superseded CoreAudioAndMicStreamService stream never finished")

        // Also verify concurrent `start()` displacing an in-flight `start()` finishes the displaced stream.
        let enteredSecond = AsyncStream<Void>.makeStream()
        let secondGate = AsyncStream<Void>.makeStream()
        let attemptLock = OSAllocatedUnfairLock(initialState: 0)
        let racingService = CoreAudioAndMicStreamService(
            microphoneAuthorizationProvider: {
                let currentAttempt = attemptLock.withLock { count -> Int in
                    count += 1
                    return count
                }
                if currentAttempt == 1 {
                    enteredSecond.continuation.yield()
                    for await _ in secondGate.stream {
                        return false
                    }
                }
                return false
            }
        )

        let firstStart = Task {
            try await racingService.start(mode: .microphoneOnly)
        }
        var enteredSecondIter = enteredSecond.stream.makeAsyncIterator()
        _ = await enteredSecondIter.next()

        // Second `start()` denies mic permission and throws, displacing `firstStart` mid-auth.
        do {
            _ = try await racingService.start(mode: .microphoneOnly)
            XCTFail("Expected second start to throw microphonePermissionDenied")
        } catch let error as PlatformError {
            XCTAssertEqual(error, .microphonePermissionDenied)
        }

        secondGate.continuation.yield()
        secondGate.continuation.finish()

        let displacedStream = try await firstStart.value
        let displacedFinished = await allStreamsFinishPromptly([displacedStream])
        XCTAssertTrue(displacedFinished, "Displaced stream from concurrent start() never finished")
    }

    func testContextMonitorSameAppBrowserTabPollingEmitsUpdatedActiveWindow() async throws {
        let tabs: [ActiveWindowContext] = [
            ActiveWindowContext(appName: "Google Chrome", bundleIdentifier: "com.google.Chrome", windowTitle: "Meet - Interview"),
            ActiveWindowContext(appName: "Google Chrome", bundleIdentifier: "com.google.Chrome", windowTitle: "attention_debug.ipynb - Colab"),
            ActiveWindowContext(appName: "Google Chrome", bundleIdentifier: "com.google.Chrome", windowTitle: "Coding Round - Google Docs"),
            ActiveWindowContext(appName: "Google Chrome", bundleIdentifier: "com.google.Chrome", windowTitle: "CoderPad — Live Interview"),
        ]
        let indexLock = OSAllocatedUnfairLock(initialState: 0)
        let monitor = ContextMonitorService(
            pollInterval: .milliseconds(25),
            activeWindowProbeOverride: {
                let idx = indexLock.withLock { current -> Int in
                    let value = min(current, tabs.count - 1)
                    if current < tabs.count - 1 {
                        current += 1
                    }
                    return value
                }
                return tabs[idx]
            }
        )

        let stream = monitor.startMonitoring(includeClipboard: false, includeActiveWindow: true)
        defer { monitor.stopMonitoring() }

        let collector = Task<[String], Never> {
            var observedTitles: [String] = []
            for await event in stream {
                if case .activeWindow(let ctx) = event, let title = ctx.windowTitle {
                    observedTitles.append(title)
                    if observedTitles.contains("CoderPad — Live Interview") {
                        break
                    }
                }
            }
            return observedTitles
        }

        let deadline = Task {
            try? await Task.sleep(for: .seconds(3))
            monitor.stopMonitoring()
        }
        let observed = await collector.value
        deadline.cancel()

        XCTAssertTrue(observed.contains("attention_debug.ipynb - Colab"), "Expected Colab same-app tab switch event, got: \(observed)")
        XCTAssertTrue(observed.contains("Coding Round - Google Docs"), "Expected Google Docs same-app tab switch event, got: \(observed)")
        XCTAssertTrue(observed.contains("CoderPad — Live Interview"), "Expected CoderPad same-app tab switch event, got: \(observed)")
    }
}
