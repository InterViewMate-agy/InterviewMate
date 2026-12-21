import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import InterviewMateCore
import XCTest
@testable import InterviewMatePlatform

final class InterviewMatePlatformTests: XCTestCase {
    func testPlatformMatchesCoreVersion() {
        XCTAssertEqual(InterviewMatePlatformModule.coreVersion, InterviewMateCoreModule.version)
    }

    @MainActor
    func testPlatformServiceFactoryWiresConcreteImplementations() {
        let bundle = PlatformServiceFactory.makeDefault()
        XCTAssertTrue(bundle.windowGuard is StealthWindowGuard)
        XCTAssertTrue(bundle.windowController is StealthWindowController)
        XCTAssertTrue(bundle.maintenanceWindow is MaintenanceWindowController)
        XCTAssertTrue(bundle.screenCapture is ScreenCaptureKitService)
        XCTAssertTrue(bundle.screenWatcher is DynamicScreenWatcher)
        XCTAssertTrue(bundle.contextMonitor is ContextMonitorService)
        XCTAssertTrue(bundle.rawAudioStream is CoreAudioAndMicStreamService)
        XCTAssertTrue(bundle.localTranscription is LiveTranscriptionService)
        XCTAssertTrue(bundle.hotKeys is CarbonHotKeyService)
        XCTAssertTrue(bundle.permissions is PermissionsService)
        XCTAssertTrue(bundle.documentImport is DocumentImportService)
    }
}

// MARK: - Stealth Window & Anti-Leak Guard Tests

@MainActor
final class StealthWindowTests: XCTestCase {
    func testStealthPanelConfigurationAndHardLockedSharingType() {
        _ = NSApplication.shared
        let panel = StealthPanel(contentRect: CGRect(x: 100, y: 100, width: 480, height: 520))

        XCTAssertEqual(panel.sharingType, .none)
        // Attempting to relax sharingType must remain hard-locked to .none.
        panel.sharingType = .readOnly
        XCTAssertEqual(panel.sharingType, .none)

        XCTAssertTrue(panel.styleMask.contains(.borderless))
        XCTAssertTrue(panel.styleMask.contains(.resizable))
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))

        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(panel.collectionBehavior.contains(.transient))
        XCTAssertFalse(panel.collectionBehavior.contains(.stationary))
        XCTAssertTrue(panel.collectionBehavior.contains(.ignoresCycle))
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllApplications))

        XCTAssertEqual(panel.level, .floating)
        XCTAssertTrue(panel.isFloatingPanel)
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertFalse(panel.isOpaque)
        XCTAssertEqual(panel.backgroundColor, .clear)
        XCTAssertFalse(panel.hasShadow)
        XCTAssertTrue(panel.isMovableByWindowBackground)

        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertFalse(panel.canBecomeKey)

        panel.allowsKeyInput = true
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)

        panel.allowsKeyInput = false
        XCTAssertFalse(panel.canBecomeKey)

        panel.ignoresMouseEvents = true
        XCTAssertTrue(panel.ignoresMouseEvents)

        panel.applyPanelLevel(.statusBar)
        XCTAssertEqual(panel.level, .statusBar)

        panel.close()
    }

    func testStealthWindowControllerStateAndControls() {
        _ = NSApplication.shared
        let guardService = StealthWindowGuard()
        let controller = StealthWindowController(
            initialSize: CGSize(width: 460, height: 500),
            defaultOpacity: 0.85,
            level: .floating,
            windowGuard: guardService
        )

        XCTAssertEqual(controller.panel.sharingType, .none)
        XCTAssertEqual(controller.panelOpacity, 0.85, accuracy: 0.001)
        XCTAssertFalse(controller.isClickThrough)
        XCTAssertFalse(controller.allowsKeyInput)

        let view = NSView(frame: CGRect(x: 0, y: 0, width: 460, height: 500))
        controller.setContentView(view)
        XCTAssertTrue(controller.panel.contentView is StealthHoverTrackingView)
        XCTAssertTrue(controller.panel.hostedContentView === view)
        XCTAssertEqual(controller.panel.sharingType, .none)

        controller.setAllowsKeyInput(true)
        XCTAssertTrue(controller.allowsKeyInput)
        XCTAssertTrue(controller.panel.canBecomeKey)

        controller.setClickThrough(true)
        XCTAssertTrue(controller.isClickThrough)
        XCTAssertTrue(controller.panel.ignoresMouseEvents)
        // Click-through disables key input so the panel never intercepts clicks/focus.
        XCTAssertFalse(controller.allowsKeyInput)

        controller.setOpacity(0.05) // clamped to 0.2 minimum
        XCTAssertEqual(controller.panelOpacity, 0.2, accuracy: 0.001)

        controller.setOpacity(1.5) // clamped to 1.0 maximum
        XCTAssertEqual(controller.panelOpacity, 1.0, accuracy: 0.001)

        controller.setPanelLevel(.statusBar)
        XCTAssertEqual(controller.panel.level, .statusBar)
        // Re-enforcing stealth attributes must preserve `.statusBar` level.
        controller.panel.enforceStealthAttributes()
        XCTAssertEqual(controller.panel.level, .statusBar)

        let initialOrigin = controller.panelFrame.origin
        controller.moveBy(dx: 25, dy: -15)
        XCTAssertEqual(controller.panelFrame.origin.x, initialOrigin.x + 25, accuracy: 0.5)
        XCTAssertEqual(controller.panelFrame.origin.y, initialOrigin.y - 15, accuracy: 0.5)

        controller.setAllowsKeyInput(true)
        XCTAssertTrue(controller.allowsKeyInput)
        // Panic hide must immediately clear allowsKeyInput and hide panel.
        controller.hide()
        XCTAssertFalse(controller.allowsKeyInput)
        XCTAssertFalse(controller.isVisible)
        controller.panel.close()
    }

    func testStealthWindowControllerNudgeAnchorsAndLayoutPresets() {
        _ = NSApplication.shared
        let guardService = StealthWindowGuard()
        let controller = StealthWindowController(
            initialSize: CGSize(width: 780, height: 560),
            defaultOpacity: 0.88,
            level: .floating,
            windowGuard: guardService
        )
        defer { controller.panel.close() }

        XCTAssertEqual(controller.layoutPreset, .standardHUD)
        XCTAssertEqual(controller.currentAnchor, .topCenter)
        XCTAssertEqual(controller.currentAnchorPreset, .topCenter)

        // Verify pure geometry anchoring & clamping against a laptop visibleFrame (1280x775).
        let laptopVisible = CGRect(x: 0, y: 0, width: 1280, height: 775)
        let topRight = StealthWindowController.anchoredFrame(for: .topRight, size: CGSize(width: 780, height: 560), in: laptopVisible, margin: 20)
        XCTAssertEqual(topRight.maxX, 1260, accuracy: 0.5)
        XCTAssertEqual(topRight.maxY, 755, accuracy: 0.5)

        let topLeft = StealthWindowController.anchoredFrame(for: .topLeft, size: CGSize(width: 780, height: 560), in: laptopVisible, margin: 20)
        XCTAssertEqual(topLeft.minX, 20, accuracy: 0.5)
        XCTAssertEqual(topLeft.maxY, 755, accuracy: 0.5)

        let bottomRight = StealthWindowController.anchoredFrame(for: .bottomRight, size: CGSize(width: 780, height: 560), in: laptopVisible, margin: 20)
        XCTAssertEqual(bottomRight.maxX, 1260, accuracy: 0.5)
        XCTAssertEqual(bottomRight.minY, 20, accuracy: 0.5)

        let centered = StealthWindowController.anchoredFrame(for: .center, size: CGSize(width: 780, height: 560), in: laptopVisible, margin: 20)
        XCTAssertEqual(centered.midX, laptopVisible.midX, accuracy: 0.5)
        XCTAssertEqual(centered.midY, laptopVisible.midY, accuracy: 0.5)

        // Oversized wideDiff frame must clamp strictly inside small screen bounds.
        let smallVisible = CGRect(x: 10, y: 20, width: 900, height: 500)
        let clampedWide = StealthWindowController.clampedFrame(
            CGRect(x: -500, y: 900, width: 1040, height: 620),
            in: smallVisible
        )
        XCTAssertEqual(clampedWide.width, 900, accuracy: 0.5)
        XCTAssertEqual(clampedWide.height, 500, accuracy: 0.5)
        XCTAssertEqual(clampedWide.minX, 10, accuracy: 0.5)
        XCTAssertEqual(clampedWide.minY, 20, accuracy: 0.5)

        // Anchor cycling order: topCenter -> topRight -> topLeft -> bottomRight -> center -> topCenter.
        XCTAssertEqual(controller.cycleAnchorPreset(), .topRight)
        XCTAssertEqual(controller.cycleAnchorPreset(), .topLeft)
        XCTAssertEqual(controller.cycleAnchorPreset(), .bottomRight)
        XCTAssertEqual(controller.cycleAnchorPreset(), .center)
        XCTAssertEqual(controller.cycleAnchorPreset(), .topCenter)

        // Nudge works even when click-through is enabled and clamps inside screen bounds.
        controller.setClickThrough(true)
        XCTAssertTrue(controller.isClickThrough)
        let originBeforeNudge = controller.panelFrame.origin
        controller.nudge(dx: -48, dy: -48)
        XCTAssertNotEqual(controller.panelFrame.origin, originBeforeNudge)

        // Extreme nudge must remain clamped inside screen visibleFrame when a screen is present.
        controller.nudge(dx: -100_000, dy: 100_000)
        if let screen = controller.panel.screen ?? NSScreen.main ?? NSScreen.screens.first {
            XCTAssertGreaterThanOrEqual(controller.panelFrame.minX, screen.visibleFrame.minX - 1.0)
            XCTAssertLessThanOrEqual(controller.panelFrame.maxY, screen.visibleFrame.maxY + 1.0)
        }

        // Layout presets: compactPill -> wideDiff -> standardHUD.
        let standardSizeBeforeCollapse = controller.panelFrame.size
        controller.setLayoutPreset(.compactPill)
        XCTAssertEqual(controller.layoutPreset, .compactPill)
        XCTAssertEqual(controller.panelFrame.height, StealthWindowController.compactPillSize.height, accuracy: 1.0)
        XCTAssertEqual(controller.panelFrame.width, StealthWindowController.compactPillSize.width, accuracy: 1.0)
        XCTAssertEqual(controller.panel.sharingType, .none)
        XCTAssertFalse(controller.panel.hasShadow)

        controller.setLayoutPreset(.wideDiff)
        XCTAssertEqual(controller.layoutPreset, .wideDiff)
        XCTAssertGreaterThanOrEqual(controller.panelFrame.width, 680)
        XCTAssertGreaterThanOrEqual(controller.panelFrame.height, 340)

        controller.setLayoutPreset(.standardHUD)
        XCTAssertEqual(controller.layoutPreset, .standardHUD)
        XCTAssertEqual(controller.panelFrame.width, standardSizeBeforeCollapse.width, accuracy: 1.0)
        XCTAssertEqual(controller.panelFrame.height, standardSizeBeforeCollapse.height, accuracy: 1.0)
    }

    func testStealthWindowGuardEnforcesRogueWindowAndPassesSelfAudit() async {
        _ = NSApplication.shared
        let guardService = StealthWindowGuard()

        // Create a rogue standard NSWindow which defaults to sharingType == .readOnly.
        let rogueWindow = NSWindow(
            contentRect: CGRect(x: -5000, y: -5000, width: 200, height: 150),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        rogueWindow.isReleasedWhenClosed = false
        rogueWindow.title = "RogueTestWindow"
        rogueWindow.alphaValue = 0.0

        defer {
            guardService.stop()
            rogueWindow.orderOut(nil)
            rogueWindow.close()
        }

        XCTAssertEqual(rogueWindow.sharingType, .readOnly)

        // Ensure the window is registered in NSApp.windows.
        rogueWindow.orderBack(nil)

        let beforeAudit = await guardService.runSelfAudit(includeVisualCaptureTest: false)
        let rogueBefore = beforeAudit.windows.first { $0.title == "RogueTestWindow" }
        XCTAssertNotNil(rogueBefore)
        XCTAssertEqual(rogueBefore?.isStealthCompliant, false)
        XCTAssertFalse(beforeAudit.allWindowsCompliant)

        // Enforce stealth on all app windows.
        guardService.enforceAllWindows()
        XCTAssertEqual(rogueWindow.sharingType, .none)
        XCTAssertFalse(rogueWindow.hasShadow)
        XCTAssertTrue(rogueWindow.collectionBehavior.contains(.transient))
        XCTAssertFalse(rogueWindow.collectionBehavior.contains(.stationary))

        let afterAudit = await guardService.runSelfAudit(includeVisualCaptureTest: false)
        let rogueAfter = afterAudit.windows.first { $0.title == "RogueTestWindow" }
        XCTAssertNotNil(rogueAfter)
        XCTAssertEqual(rogueAfter?.nsSharingTypeRaw, NSWindow.SharingType.none.rawValue)
        XCTAssertEqual(rogueAfter?.isStealthCompliant, true)
        XCTAssertTrue(afterAudit.allWindowsCompliant)
        XCTAssertTrue(afterAudit.notes.contains("Mission Control hidden (.transient)."))
        XCTAssertTrue(afterAudit.notes.contains("No WindowServer shadow (hasShadow == false)."))
    }

    func testStealthWindowGuardLifecycleStartAndStop() {
        _ = NSApplication.shared
        let guardService = StealthWindowGuard()
        guardService.start()
        // Calling start twice must remain idempotent.
        guardService.start()
        guardService.enforceAllWindows()
        guardService.stop()
        guardService.stop()
    }
}

// MARK: - FrameDiffGate & Vision Pipeline Tests

final class FrameDiffGateTests: XCTestCase {
    private func solidFrame(value: UInt8) -> [UInt8] {
        [UInt8](repeating: value, count: FrameDiffGate.expectedPixelCount)
    }

    func testFirstFrameEmitsAndIdenticalFrameSkips() {
        var gate = FrameDiffGate()
        let t0 = Date(timeIntervalSince1970: 1_000)

        let first = gate.evaluate(luma64x36: solidFrame(value: 100), now: t0)
        XCTAssertTrue(first.shouldEmit)
        XCTAssertEqual(first.reason, "initial_frame")
        XCTAssertEqual(first.changedRatio, 1.0, accuracy: 0.0001)

        let second = gate.evaluate(luma64x36: solidFrame(value: 100), now: t0.addingTimeInterval(2.0))
        XCTAssertFalse(second.shouldEmit)
        XCTAssertEqual(second.reason, "unchanged")
        XCTAssertEqual(second.changedRatio, 0.0, accuracy: 0.0001)
        XCTAssertEqual(second.meanAbsDiff, 0.0, accuracy: 0.0001)
    }

    func testChangedPixelRatioAboveThresholdEmitsAndSubThresholdSkips() {
        var gate = FrameDiffGate(
            pixelDeltaThreshold: 12,
            changedRatioThreshold: 0.015,
            madThreshold: 0.008,
            minInterval: 1.0,
            heartbeatInterval: 15.0
        )
        let t0 = Date(timeIntervalSince1970: 2_000)
        let base = solidFrame(value: 100)
        _ = gate.evaluate(luma64x36: base, now: t0)

        // Change only 10 pixels (~0.43% < 1.5%) by +20 (> 12): MAD is tiny, should skip.
        var tinyChange = base
        for i in 0..<10 {
            tinyChange[i] = 120
        }
        let tinyDecision = gate.evaluate(luma64x36: tinyChange, now: t0.addingTimeInterval(2.0))
        XCTAssertFalse(tinyDecision.shouldEmit)
        XCTAssertEqual(tinyDecision.reason, "unchanged")

        // Change 50 pixels (~2.17% > 1.5%) by +40 (> 12): should emit!
        var bigChange = base
        for i in 0..<50 {
            bigChange[i] = 140
        }
        let bigDecision = gate.evaluate(luma64x36: bigChange, now: t0.addingTimeInterval(3.0))
        XCTAssertTrue(bigDecision.shouldEmit)
        XCTAssertEqual(bigDecision.reason, "changed_pixel_ratio")
        XCTAssertGreaterThan(bigDecision.changedRatio, 0.015)
    }

    func testMinIntervalDebounceBlocksRapidRepeatsWithoutOverwritingBaseline() {
        var gate = FrameDiffGate(minInterval: 1.0, heartbeatInterval: 15.0)
        let t0 = Date(timeIntervalSince1970: 3_000)

        let first = gate.evaluate(luma64x36: solidFrame(value: 20), now: t0)
        XCTAssertTrue(first.shouldEmit)

        // Completely white frame only 0.4s later -> must be debounced!
        let debounced = gate.evaluate(luma64x36: solidFrame(value: 240), now: t0.addingTimeInterval(0.4))
        XCTAssertFalse(debounced.shouldEmit)
        XCTAssertEqual(debounced.reason, "debounced_min_interval")
        XCTAssertEqual(debounced.changedRatio, 1.0, accuracy: 0.0001)

        // Same white frame at +1.2s -> baseline was NOT overwritten, so it now emits!
        let emitted = gate.evaluate(luma64x36: solidFrame(value: 240), now: t0.addingTimeInterval(1.2))
        XCTAssertTrue(emitted.shouldEmit)
        XCTAssertEqual(emitted.reason, "changed_pixel_ratio")
    }

    func testHeartbeatEmitsIdenticalFrameAfterInterval() {
        var gate = FrameDiffGate(minInterval: 1.0, heartbeatInterval: 15.0)
        let t0 = Date(timeIntervalSince1970: 4_000)
        let frame = solidFrame(value: 80)

        XCTAssertTrue(gate.evaluate(luma64x36: frame, now: t0).shouldEmit)
        XCTAssertFalse(gate.evaluate(luma64x36: frame, now: t0.addingTimeInterval(14.9)).shouldEmit)

        let heartbeat = gate.evaluate(luma64x36: frame, now: t0.addingTimeInterval(15.0))
        XCTAssertTrue(heartbeat.shouldEmit)
        XCTAssertEqual(heartbeat.reason, "heartbeat")

        // Next identical frame shortly after heartbeat should skip again.
        XCTAssertFalse(gate.evaluate(luma64x36: frame, now: t0.addingTimeInterval(18.0)).shouldEmit)
    }

    func testSyntheticCGImageLumaExtractionJPEGAndDynamicWatcherOnDemand() async throws {
        let image = try makeSolidCGImage(width: 2000, height: 1000, r: 40, g: 160, b: 220)

        let luma = ScreenCaptureKitService.extractLuma64x36(from: image)
        XCTAssertEqual(luma.count, FrameDiffGate.expectedPixelCount)
        XCTAssertGreaterThan(luma[0], 50)

        let jpeg = try XCTUnwrap(ScreenCaptureKitService.encodeJPEG(image, maxWidth: 1024, quality: 0.7))
        XCTAssertGreaterThan(jpeg.count, 100)
        // Standard JPEG SOI marker 0xFF 0xD8 0xFF.
        XCTAssertEqual(jpeg[0], 0xFF)
        XCTAssertEqual(jpeg[1], 0xD8)
        XCTAssertEqual(jpeg[2], 0xFF)

        // Verify scaled image dimensions respect maxWidth.
        let scaled = ScreenCaptureKitService.scaleImage(image, maxWidth: 1024)
        XCTAssertEqual(scaled.width, 1024)
        XCTAssertEqual(scaled.height, 512)

        // Verify DynamicScreenWatcher in .dynamicOnDemand does ZERO background captures
        // and caches high-res JPEG on explicit single-shot inspection.
        let captureCount = LockedCounter()
        let watcher = DynamicScreenWatcher { _ in
            captureCount.increment()
            return image
        }

        _ = try await watcher.start(mode: .dynamicOnDemand, fps: 1.0, diffThreshold: 0.015)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(captureCount.value, 0)
        let cachedBefore = await watcher.latestReasonerJPEG()
        XCTAssertNil(cachedBefore)

        let frame = try await watcher.triggerSingleShotInspection(reason: "observer_inspect_screen")
        XCTAssertEqual(captureCount.value, 1)
        XCTAssertEqual(frame.triggerReason, "observer_inspect_screen")
        XCTAssertGreaterThan(frame.observerJPEG.count, 100)
        XCTAssertGreaterThan(frame.reasonerJPEG.count, 100)
        let cachedAfter = await watcher.latestReasonerJPEG()
        XCTAssertEqual(cachedAfter, frame.reasonerJPEG)

        await watcher.stop()

        // Verify .off mode also triggers zero captures.
        _ = try await watcher.start(mode: .off, fps: 1.0, diffThreshold: 0.015)
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(captureCount.value, 1)
        await watcher.stop()
    }

    func testContextMonitorLifecycleWithoutScreenCaptureKit() async {
        let monitor = ContextMonitorService()
        let stream = monitor.startMonitoring(includeClipboard: false, includeActiveWindow: true)
        monitor.stopMonitoring()
        // Stream terminates cleanly after stopMonitoring().
        var eventCount = 0
        for await _ in stream {
            eventCount += 1
            if eventCount > 2 { break }
        }
        XCTAssertLessThanOrEqual(eventCount, 2)
    }

    private func makeSolidCGImage(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let context = try XCTUnwrap(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        )
        context.setFillColor(
            CGColor(
                red: CGFloat(r) / 255.0,
                green: CGFloat(g) / 255.0,
                blue: CGFloat(b) / 255.0,
                alpha: 1.0
            )
        )
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }
}

// MARK: - PCMResamplerRingBuffer & WAV Tests

final class PCMResamplerRingBufferTests: XCTestCase {
    func testRingBufferAppendsTruncatesTo20SecondsAndExportsValidWAV() throws {
        let buffer = PCMResamplerRingBuffer(sampleRate: 16_000, maxDurationSeconds: 20.0)
        XCTAssertNil(buffer.recentWAVData(seconds: 5.0))
        XCTAssertEqual(buffer.bufferedByteCount, 0)

        // Append 25 seconds of 16 kHz mono Int16 samples (1 second at a time)
        // with distinct per-second sample values so we can verify FIFO truncation keeps the tail.
        for second in 1...25 {
            let sampleValue = Int16(second * 400)
            let samples = [Int16](repeating: sampleValue, count: 16_000)
            buffer.append(int16Samples: samples)
        }

        // Capacity must cap strictly at 20 seconds = 640,000 bytes.
        XCTAssertEqual(buffer.bufferedByteCount, 20 * 16_000 * 2)
        XCTAssertEqual(buffer.bufferedDurationSeconds, 20.0, accuracy: 0.0001)

        // Last 1 second must hold second == 25 (sample value 10_000).
        let last1s = buffer.recentPCMData(seconds: 1.0)
        XCTAssertEqual(last1s.count, 16_000 * 2)
        let firstSampleOfLast1s = Int16(bitPattern: UInt16(last1s[0]) | (UInt16(last1s[1]) << 8))
        XCTAssertEqual(firstSampleOfLast1s, 25 * 400)

        // First sample of full 20-second window must be second == 6 (seconds 1..5 evicted).
        let full20s = buffer.recentPCMData(seconds: 20.0)
        XCTAssertEqual(full20s.count, 20 * 16_000 * 2)
        let oldestRetained = Int16(bitPattern: UInt16(full20s[0]) | (UInt16(full20s[1]) << 8))
        XCTAssertEqual(oldestRetained, 6 * 400)

        // Verify RIFF/WAVE header bytes for 2-second export.
        let wav = try XCTUnwrap(buffer.recentWAVData(seconds: 2.0))
        let expectedPCMBytes = 2 * 16_000 * 2
        XCTAssertEqual(wav.count, 44 + expectedPCMBytes)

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
    }

    func testRMSComputationAndFloat32Conversion() throws {
        // Silence -> 0.0 RMS.
        let silent = Data(repeating: 0, count: 3_200)
        XCTAssertEqual(PCMResamplerRingBuffer.computeRMS(pcm16LEData: silent), 0.0, accuracy: 0.0001)

        // Constant +/- 0.5 square wave -> RMS == 0.5.
        let floats = (0..<1_600).map { i -> Float in i.isMultiple(of: 2) ? 0.5 : -0.5 }
        let pcm = PCMResamplerRingBuffer.float32ToInt16LE(floats)
        XCTAssertEqual(pcm.count, 3_200)
        let rms = PCMResamplerRingBuffer.computeRMS(pcm16LEData: pcm)
        XCTAssertEqual(rms, 0.5, accuracy: 0.01)

        // Round-trip to AVAudioPCMBuffer for SFSpeechRecognizer.
        let avBuffer = try XCTUnwrap(PCMResamplerRingBuffer.makeFloat32PCMBuffer(fromPCM16LE: pcm))
        XCTAssertEqual(Int(avBuffer.frameLength), 1_600)
        XCTAssertEqual(avBuffer.format.sampleRate, 16_000)
        XCTAssertEqual(avBuffer.format.channelCount, 1)
    }

    func testChunkAccumulatorProduces100msChunks() {
        var accumulator = PCMChunkAccumulator(chunkSizeBytes: 3_200)
        XCTAssertTrue(accumulator.append(Data(repeating: 1, count: 1_000)).isEmpty)
        let emitted = accumulator.append(Data(repeating: 2, count: 5_500)) // total 6,500 -> 2 chunks + 100B remainder
        XCTAssertEqual(emitted.count, 2)
        XCTAssertEqual(emitted[0].count, 3_200)
        XCTAssertEqual(emitted[1].count, 3_200)
        XCTAssertEqual(accumulator.flushRemainder()?.count, 100)
        XCTAssertNil(accumulator.flushRemainder())
    }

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

// MARK: - Carbon Global Hotkeys & Permissions Tests

@MainActor
final class CarbonHotKeyAndPermissionsTests: XCTestCase {
    func testDefaultActionMappingsCoverAllActionsWithUniqueKeyCodes() {
        XCTAssertEqual(CarbonHotKeyService.defaultBindings.count, GlobalHotKeyAction.allCases.count)

        let expectedKeyCodes: [GlobalHotKeyAction: UInt32] = [
            .toggleHUD: UInt32(kVK_ANSI_H),
            .answerNow: UInt32(kVK_ANSI_A),
            .captureScreen: UInt32(kVK_ANSI_S),
            .toggleListening: UInt32(kVK_ANSI_L),
            .toggleClickThrough: UInt32(kVK_ANSI_T),
            .clearAnswer: UInt32(kVK_ANSI_C),
            .moveLeft: UInt32(kVK_LeftArrow),
            .moveRight: UInt32(kVK_RightArrow),
            .moveUp: UInt32(kVK_UpArrow),
            .moveDown: UInt32(kVK_DownArrow),
            .snapPosition: UInt32(kVK_Space),
            .scrollAnswerUp: UInt32(kVK_ANSI_LeftBracket),
            .scrollAnswerDown: UInt32(kVK_ANSI_RightBracket),
            .askRecentAudio: UInt32(kVK_ANSI_V),
            .toggleCompactBar: UInt32(kVK_ANSI_Z),
            .stageScreenshot: UInt32(kVK_ANSI_Q),
            .debugScreen: UInt32(kVK_ANSI_D),
            .moveNextDisplay: UInt32(kVK_ANSI_M),
            .toggleWhisper: UInt32(kVK_ANSI_W),
        ]

        var seenKeyCodes = Set<UInt32>()
        for action in GlobalHotKeyAction.allCases {
            let binding = CarbonHotKeyService.binding(for: action)
            XCTAssertNotNil(binding)
            XCTAssertEqual(binding?.keyCode, expectedKeyCodes[action])
            XCTAssertEqual(binding?.modifiers, UInt32(optionKey | shiftKey))
            XCTAssertEqual(CarbonHotKeyService.action(forHotKeyID: action.rawValue), action)
            if let keyCode = binding?.keyCode {
                seenKeyCodes.insert(keyCode)
            }
        }
        XCTAssertEqual(seenKeyCodes.count, GlobalHotKeyAction.allCases.count)
        XCTAssertNil(CarbonHotKeyService.action(forHotKeyID: 999))
    }

    func testRegisterDispatchAndUnregisterLifecycle() throws {
        let service = CarbonHotKeyService()
        var received: [GlobalHotKeyAction] = []

        XCTAssertEqual(service.registeredHotKeyCount, 0)
        try service.registerDefaults { action in
            received.append(action)
        }
        XCTAssertEqual(service.registeredHotKeyCount, GlobalHotKeyAction.allCases.count)

        service.dispatch(.toggleHUD)
        service.dispatch(.captureScreen)
        XCTAssertEqual(received, [.toggleHUD, .captureScreen])

        // Re-registering cleanly replaces prior registration without leaking.
        try service.registerDefaults { action in
            received.append(action)
        }
        XCTAssertEqual(service.registeredHotKeyCount, GlobalHotKeyAction.allCases.count)

        service.unregisterAll()
        XCTAssertEqual(service.registeredHotKeyCount, 0)

        // Dispatch after unregisterAll does nothing.
        service.dispatch(.clearAnswer)
        XCTAssertEqual(received, [.toggleHUD, .captureScreen])
    }

    func testPartialHotKeyConflictSkipsConflictingBindingWithoutFailingRemainingHotKeys() throws {
        let conflictingKeyCode = UInt32(kVK_Space)
        let service = CarbonHotKeyService { keyCode, modifiers, hotKeyID, target, outRef in
            if keyCode == conflictingKeyCode {
                return OSStatus(eventHotKeyExistsErr)
            }
            return RegisterEventHotKey(keyCode, modifiers, hotKeyID, target, 0, outRef)
        }

        try service.registerDefaults { _ in }
        XCTAssertEqual(service.registeredHotKeyCount, GlobalHotKeyAction.allCases.count - 1)
        XCTAssertEqual(service.conflictedActions[.snapPosition], OSStatus(eventHotKeyExistsErr))
        XCTAssertFalse(service.registeredActions.contains(.snapPosition))
        XCTAssertTrue(service.registeredActions.contains(.toggleHUD))
        XCTAssertTrue(service.registeredActions.contains(.debugScreen))

        service.unregisterAll()
        XCTAssertEqual(service.registeredHotKeyCount, 0)
        XCTAssertTrue(service.conflictedActions.isEmpty)
        XCTAssertTrue(service.registeredActions.isEmpty)
    }

    func testPermissionsServiceSettingsURLsAndStatusSnapshot() {
        let service = PermissionsService()
        let snapshot = service.currentStatus()
        // All fields must be valid PermissionState values without crashing or triggering prompts.
        let validStates: Set<PermissionState> = [.granted, .denied, .notDetermined, .restricted]
        XCTAssertTrue(validStates.contains(snapshot.screenRecording))
        XCTAssertTrue(validStates.contains(snapshot.systemAudio))
        XCTAssertTrue(validStates.contains(snapshot.microphone))
        XCTAssertTrue(validStates.contains(snapshot.speechRecognition))

        for pane in PrivacySettingsPane.allCases {
            let url = PermissionsService.settingsURL(for: pane)
            XCTAssertEqual(url.scheme, "x-apple.systempreferences")
            XCTAssertTrue(url.absoluteString.contains("Privacy_"))
        }
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count: Int = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}
