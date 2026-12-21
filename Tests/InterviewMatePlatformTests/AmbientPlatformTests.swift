import AppKit
import Foundation
import XCTest
@testable import InterviewMatePlatform

@MainActor
final class AmbientPlatformTests: XCTestCase {
    // MARK: - 1. Top-Center Geometry (Primary + Negative-Origin External Displays)

    func testTopCenterGeometryOnPrimaryAndNegativeOriginExternalDisplays() {
        let primaryVisible = CGRect(x: 0, y: 0, width: 1512, height: 950)
        let dormantPrimary = StealthWindowController.anchoredFrame(
            for: .topCenter,
            size: StealthWindowController.ambientDormantSize,
            in: primaryVisible
        )
        XCTAssertEqual(dormantPrimary.width, 236, accuracy: 0.5)
        XCTAssertEqual(dormantPrimary.height, 36, accuracy: 0.5)
        XCTAssertEqual(dormantPrimary.midX, primaryVisible.midX, accuracy: 0.5)
        XCTAssertEqual(dormantPrimary.maxY, primaryVisible.maxY - 8, accuracy: 0.5)
        XCTAssertTrue(primaryVisible.contains(dormantPrimary))

        let negativeLeftVisible = CGRect(x: -2560, y: 0, width: 2560, height: 1415)
        let dormantLeft = StealthWindowController.anchoredFrame(
            for: .topCenter,
            size: StealthWindowController.ambientDormantSize,
            in: negativeLeftVisible
        )
        XCTAssertEqual(dormantLeft.width, 236, accuracy: 0.5)
        XCTAssertEqual(dormantLeft.height, 36, accuracy: 0.5)
        XCTAssertEqual(dormantLeft.midX, negativeLeftVisible.midX, accuracy: 0.5)
        XCTAssertEqual(dormantLeft.maxY, negativeLeftVisible.maxY - 8, accuracy: 0.5)
        XCTAssertTrue(negativeLeftVisible.contains(dormantLeft))

        let offsetNegativeBothVisible = CGRect(x: -1920, y: -1080, width: 1920, height: 1055)
        let whisperOffset = StealthWindowController.anchoredFrame(
            for: .topCenter,
            size: StealthWindowController.ambientWhisperSize,
            in: offsetNegativeBothVisible
        )
        XCTAssertEqual(whisperOffset.width, 560, accuracy: 0.5)
        XCTAssertEqual(whisperOffset.height, 104, accuracy: 0.5)
        XCTAssertEqual(whisperOffset.midX, offsetNegativeBothVisible.midX, accuracy: 0.5)
        XCTAssertEqual(whisperOffset.maxY, offsetNegativeBothVisible.maxY - 8, accuracy: 0.5)
        XCTAssertTrue(offsetNegativeBothVisible.contains(whisperOffset))
    }

    // MARK: - 2. Top-Center Pinned Morph Sequence & Narrow-Display Clamping

    func testTopCenterPinnedMorphSequencePreservesMidXAndMaxYAcrossAllPresets() {
        let screens: [CGRect] = [
            CGRect(x: 0, y: 0, width: 1512, height: 950),        // Primary MacBook Pro 14"
            CGRect(x: -2560, y: 0, width: 2560, height: 1415),   // Negative-origin external monitor
        ]

        let sequence: [CGSize] = [
            StealthWindowController.ambientDormantSize,   // 236x36
            StealthWindowController.ambientWhisperSize,   // 560x104
            StealthWindowController.defaultStandardSize,  // 780x560
            StealthWindowController.wideDiffSize,         // 1040x620
            StealthWindowController.ambientDormantSize,   // 236x36 round-trip
        ]

        for visible in screens {
            let startFrame = StealthWindowController.anchoredFrame(
                for: .topCenter,
                size: StealthWindowController.ambientDormantSize,
                in: visible
            )
            let expectedMidX = startFrame.midX
            let expectedMaxY = startFrame.maxY

            var current = startFrame
            for targetSize in sequence {
                current = StealthWindowController.topCenterMorphFrame(
                    from: current,
                    targetSize: targetSize,
                    in: visible
                )
                XCTAssertEqual(current.width, targetSize.width, accuracy: 0.5)
                XCTAssertEqual(current.height, targetSize.height, accuracy: 0.5)
                XCTAssertEqual(current.midX, expectedMidX, accuracy: 1.0)
                XCTAssertEqual(current.maxY, expectedMaxY, accuracy: 1.0)
                XCTAssertTrue(visible.contains(current))
            }

            XCTAssertEqual(current, startFrame)
        }

        // Verify narrow-display minSize clamping & top-center morph clamping stay strictly inside screen bounds.
        let narrowVisible = CGRect(x: 0, y: 0, width: 500, height: 320)
        XCTAssertEqual(StealthWindowController.baseMinSize(for: .ambientDormant), NSSize(width: 196, height: 34))
        XCTAssertEqual(StealthWindowController.baseMinSize(for: .ambientWhisper), NSSize(width: 360, height: 74))
        XCTAssertEqual(StealthWindowController.baseMinSize(for: .compactPill), NSSize(width: 420, height: 44))
        XCTAssertEqual(StealthWindowController.baseMinSize(for: .standardHUD), NSSize(width: 560, height: 380))
        XCTAssertEqual(StealthWindowController.baseMinSize(for: .wideDiff), NSSize(width: 680, height: 340))

        let clampedStandardMin = StealthWindowController.clampedMinSize(
            StealthWindowController.baseMinSize(for: .standardHUD),
            in: narrowVisible
        )
        XCTAssertEqual(clampedStandardMin, NSSize(width: 500, height: 320))

        let narrowStart = StealthWindowController.anchoredFrame(
            for: .topCenter,
            size: StealthWindowController.ambientDormantSize,
            in: narrowVisible
        )
        let narrowWide = StealthWindowController.topCenterMorphFrame(
            from: narrowStart,
            targetSize: StealthWindowController.wideDiffSize,
            in: narrowVisible
        )
        XCTAssertEqual(narrowWide.width, 500, accuracy: 0.5)
        XCTAssertEqual(narrowWide.height, 320, accuracy: 0.5)
        XCTAssertTrue(narrowVisible.contains(narrowWide))
    }

    // MARK: - 3. Live Controller Morphing, Opacity Clamping & Hover Reset on Hide / Click-Through

    func testOpacityClampingHoverTrackingAndHideClickThroughReset() {
        _ = NSApplication.shared
        let guardService = StealthWindowGuard()
        let controller = StealthWindowController(windowGuard: guardService)
        defer {
            controller.hide()
            controller.panel.close()
        }

        // Hover tracking view must configure zero-Accessibility activeAlways + inVisibleRect tracking area.
        let trackingView = controller.panel.hoverTrackingView
        XCTAssertTrue(controller.panel.contentView === trackingView)
        XCTAssertFalse(trackingView.trackingAreas.isEmpty)
        if let area = trackingView.trackingAreas.first {
            XCTAssertTrue(area.options.contains(.mouseEnteredAndExited))
            XCTAssertTrue(area.options.contains(.activeAlways))
            XCTAssertTrue(area.options.contains(.inVisibleRect))
        }

        var hoverEvents: [Bool] = []
        controller.onHoverChanged = { hovered in
            hoverEvents.append(hovered)
        }

        controller.setAnchorPreset(.topCenter, animated: false)
        controller.setLayoutPreset(.ambientDormant, animated: false)
        XCTAssertEqual(controller.layoutPreset, .ambientDormant)
        XCTAssertEqual(controller.panelFrame.width, 236, accuracy: 1.0)
        XCTAssertEqual(controller.panelFrame.height, 36, accuracy: 1.0)

        controller.setLayoutPreset(.ambientWhisper, animated: false)
        XCTAssertEqual(controller.layoutPreset, .ambientWhisper)
        XCTAssertEqual(controller.panelFrame.width, 560, accuracy: 1.0)
        XCTAssertEqual(controller.panelFrame.height, 104, accuracy: 1.0)

        // Opacity clamping (0.2...1.0 + NaN safety).
        controller.setOpacity(0.05, animated: false, duration: 0.2)
        XCTAssertEqual(controller.panelOpacity, 0.2, accuracy: 0.001)
        controller.setOpacity(2.5, animated: false, duration: 0.2)
        XCTAssertEqual(controller.panelOpacity, 1.0, accuracy: 0.001)
        controller.setOpacity(.nan, animated: false, duration: 0.2)
        XCTAssertEqual(controller.panelOpacity, 0.88, accuracy: 0.001)
        controller.setOpacity(0.45, animated: false, duration: 0.25)
        XCTAssertEqual(controller.panelOpacity, 0.45, accuracy: 0.001)

        // Hover enters -> true; duplicate true ignored; hide() immediately resets to false.
        controller.show()
        trackingView.updateHoverState(true)
        trackingView.updateHoverState(true)
        XCTAssertTrue(controller.isHovered)
        XCTAssertEqual(hoverEvents, [true])

        controller.hide()
        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(controller.isHovered)
        XCTAssertEqual(hoverEvents, [true, false])

        // Click-through suppresses hover and resets any active hover immediately to false.
        controller.show()
        trackingView.updateHoverState(true)
        XCTAssertTrue(controller.isHovered)
        controller.setClickThrough(true)
        XCTAssertFalse(controller.isHovered)
        XCTAssertEqual(hoverEvents, [true, false, true, false])

        // While click-through is enabled, incoming hover updates remain suppressed.
        trackingView.updateHoverState(true)
        XCTAssertFalse(controller.isHovered)
        XCTAssertEqual(hoverEvents, [true, false, true, false])

        // Re-enabling interaction permits hover transitions again.
        controller.setClickThrough(false)
        trackingView.updateHoverState(true)
        XCTAssertTrue(controller.isHovered)
        XCTAssertEqual(hoverEvents, [true, false, true, false, true])

        // Animated opacity & animated morph preserve stealth attributes cleanly.
        controller.setOpacity(0.65, animated: true, duration: 0.05)
        controller.setLayoutPreset(.standardHUD, animated: true)
        XCTAssertEqual(controller.panel.sharingType, .none)
        XCTAssertFalse(controller.panel.hasShadow)
        XCTAssertTrue(controller.panel.collectionBehavior.contains(.transient))
    }

    // MARK: - Helpers

    private func waitUntil(
        timeoutSeconds: TimeInterval = 1.5,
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

    // MARK: - 3b. Animated Opacity & Frame Morph Convergence on Visible Non-Activating Panel

    func testAnimatedOpacityAndFrameMorphActuallyReachTargetValuesAndCancelCleanly() async throws {
        _ = NSApplication.shared
        let guardService = StealthWindowGuard()
        let controller = StealthWindowController(windowGuard: guardService)
        defer {
            controller.hide()
            controller.panel.close()
        }

        controller.setAnchorPreset(.topCenter, animated: false)
        controller.setLayoutPreset(.ambientDormant, animated: false)
        controller.setOpacity(0.88, animated: false, duration: 0)
        controller.show()

        let dormantMidX = controller.panelFrame.midX
        let dormantMaxY = controller.panelFrame.maxY
        XCTAssertEqual(controller.panelFrame.width, 236, accuracy: 1.0)
        XCTAssertEqual(controller.panelFrame.height, 36, accuracy: 1.0)
        XCTAssertEqual(controller.panelOpacity, 0.88, accuracy: 0.001)

        // 1. Animated Ghost Dim -> must genuinely reach 0.42 on a live visible borderless NSPanel!
        controller.setOpacity(0.42, animated: true, duration: 0.08)
        let dimmed = await waitUntil(timeoutSeconds: 1.5) {
            abs(controller.panelOpacity - 0.42) < 0.005
        }
        XCTAssertTrue(dimmed, "Expected animated ghost dim to reach 0.42, got \(controller.panelOpacity)")
        XCTAssertEqual(controller.panel.sharingType, .none)
        XCTAssertFalse(controller.panel.hasShadow)

        // 2. Animated Hover-to-Wake lift back to 0.88.
        controller.setOpacity(0.88, animated: true, duration: 0.08)
        let woken = await waitUntil(timeoutSeconds: 1.5) {
            abs(controller.panelOpacity - 0.88) < 0.005
        }
        XCTAssertTrue(woken, "Expected animated hover lift to reach 0.88, got \(controller.panelOpacity)")

        // 3. Animated morph 236x36 -> 560x104 -> 780x560 must converge accurately & stay pinned!
        controller.setLayoutPreset(.ambientWhisper, animated: true)
        let reachedWhisper = await waitUntil(timeoutSeconds: 1.5) {
            abs(controller.panelFrame.width - 560) < 1.0 && abs(controller.panelFrame.height - 104) < 1.0
        }
        XCTAssertTrue(reachedWhisper, "Expected morph to 560x104, got \(controller.panelFrame)")
        XCTAssertEqual(controller.panelFrame.midX, dormantMidX, accuracy: 1.5)
        XCTAssertEqual(controller.panelFrame.maxY, dormantMaxY, accuracy: 1.5)
        XCTAssertEqual(controller.panel.sharingType, .none)

        controller.setLayoutPreset(.standardHUD, animated: true)
        let reachedStandard = await waitUntil(timeoutSeconds: 1.5) {
            abs(controller.panelFrame.width - 780) < 1.0 && abs(controller.panelFrame.height - 560) < 1.0
        }
        XCTAssertTrue(reachedStandard, "Expected morph to 780x560, got \(controller.panelFrame)")
        XCTAssertEqual(controller.panelFrame.midX, dormantMidX, accuracy: 1.5)
        XCTAssertEqual(controller.panelFrame.maxY, dormantMaxY, accuracy: 1.5)
        XCTAssertEqual(controller.panel.sharingType, .none)

        // 4. Superseding instant opacity cancels an in-flight slow fade without being overwritten!
        controller.setOpacity(0.25, animated: true, duration: 0.40)
        try await Task.sleep(nanoseconds: 35_000_000)
        controller.setOpacity(0.95, animated: false, duration: 0)
        XCTAssertEqual(controller.panelOpacity, 0.95, accuracy: 0.001)
        try await Task.sleep(nanoseconds: 90_000_000)
        XCTAssertEqual(controller.panelOpacity, 0.95, accuracy: 0.001)

        // 5. Instant 0ms panic-hide cancels any in-flight morph cleanly.
        controller.setLayoutPreset(.ambientDormant, animated: true)
        controller.hide()
        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(controller.panel.sharingType, .none)
    }

    // MARK: - 3c. Mid-Morph Cancellation, Double-Tap ⌥⇧Z, Edge Anchors & Hover Tracking Regressions

    func testMidMorphHideMoveByNudgeAndDoubleTapPreserveTargetFrameMinSizeAndLastStandardSize() async throws {
        _ = NSApplication.shared
        let guardService = StealthWindowGuard()
        let controller = StealthWindowController(windowGuard: guardService)
        defer {
            controller.hide()
            controller.panel.close()
        }

        controller.setAnchorPreset(.topCenter, animated: false)
        controller.setLayoutPreset(.ambientDormant, animated: false)
        controller.show()

        // 1. Mid-morph hide() must orderOut immediately AND snap frame + minSize to target off-screen.
        controller.setLayoutPreset(.standardHUD, animated: true)
        try await Task.sleep(nanoseconds: 25_000_000)
        controller.hide()
        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(controller.panelFrame.width, 780, accuracy: 1.5)
        XCTAssertEqual(controller.panelFrame.height, 560, accuracy: 1.5)
        XCTAssertGreaterThanOrEqual(controller.panel.minSize.width, min(560, controller.panelFrame.width) - 1.0)
        XCTAssertGreaterThanOrEqual(controller.panel.minSize.height, min(380, controller.panelFrame.height) - 1.0)

        // 2. Rapid double-tap ⌥⇧Z (dormant -> standard animated -> dormant mid-morph) must NOT corrupt lastStandardSize!
        controller.setLayoutPreset(.ambientDormant, animated: false)
        controller.show()
        XCTAssertEqual(controller.currentLastStandardSize.width, 780, accuracy: 1.0)
        XCTAssertEqual(controller.currentLastStandardSize.height, 560, accuracy: 1.0)

        controller.setLayoutPreset(.standardHUD, animated: true)
        try await Task.sleep(nanoseconds: 25_000_000)
        // Collapse mid-morph before reaching 780x560.
        controller.setLayoutPreset(.ambientDormant, animated: true)
        let returnedDormant = await waitUntil(timeoutSeconds: 1.5) {
            abs(controller.panelFrame.width - 236) < 1.0 && abs(controller.panelFrame.height - 36) < 1.0
        }
        XCTAssertTrue(returnedDormant, "Expected double-tap collapse to reach 236x36, got \(controller.panelFrame)")
        XCTAssertEqual(controller.currentLastStandardSize.width, 780, accuracy: 1.0)
        XCTAssertEqual(controller.currentLastStandardSize.height, 560, accuracy: 1.0)

        // Expanding again must restore full 780x560, never a shrunk mid-morph dimension.
        controller.setLayoutPreset(.standardHUD, animated: false)
        XCTAssertEqual(controller.panelFrame.width, 780, accuracy: 1.0)
        XCTAssertEqual(controller.panelFrame.height, 560, accuracy: 1.0)

        // 3. Mid-morph moveBy() snaps target frame + minSize first, then applies dx/dy cleanly.
        controller.setLayoutPreset(.ambientWhisper, animated: true)
        try await Task.sleep(nanoseconds: 25_000_000)
        controller.moveBy(dx: 18, dy: -12)
        XCTAssertEqual(controller.panelFrame.width, 560, accuracy: 1.5)
        XCTAssertEqual(controller.panelFrame.height, 104, accuracy: 1.5)
        XCTAssertEqual(controller.panel.minSize.width, min(360, controller.panelFrame.width), accuracy: 1.5)

        // 4. Mid-morph nudge() snaps target frame + minSize first, then nudges cleanly inside screen.
        controller.setLayoutPreset(.ambientDormant, animated: true)
        try await Task.sleep(nanoseconds: 25_000_000)
        controller.nudge(dx: 12, dy: -8)
        XCTAssertEqual(controller.panelFrame.width, 236, accuracy: 1.5)
        XCTAssertEqual(controller.panelFrame.height, 36, accuracy: 1.5)
    }

    func testEdgeAnchorAmbientMorphsPreserveScreenEdgeAndShortScreenRestoresTopInset() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 950)

        // 1. .topRight ambient morphs preserve maxX and maxY (zero drift away from right edge).
        let topRightStandard = StealthWindowController.anchoredFrame(
            for: .topRight,
            size: StealthWindowController.defaultStandardSize,
            in: screen
        )
        let topRightDormant = StealthWindowController.morphedFrame(
            from: topRightStandard,
            targetSize: StealthWindowController.ambientDormantSize,
            anchor: .topRight,
            in: screen
        )
        XCTAssertEqual(topRightDormant.maxX, topRightStandard.maxX, accuracy: 0.5)
        XCTAssertEqual(topRightDormant.maxY, topRightStandard.maxY, accuracy: 0.5)
        XCTAssertEqual(topRightDormant.width, 236, accuracy: 0.5)

        let topRightWhisper = StealthWindowController.morphedFrame(
            from: topRightDormant,
            targetSize: StealthWindowController.ambientWhisperSize,
            anchor: .topRight,
            in: screen
        )
        XCTAssertEqual(topRightWhisper.maxX, topRightStandard.maxX, accuracy: 0.5)
        XCTAssertEqual(topRightWhisper.maxY, topRightStandard.maxY, accuracy: 0.5)

        // 2. .topLeft ambient morphs preserve minX and maxY (zero drift away from left edge).
        let topLeftStandard = StealthWindowController.anchoredFrame(
            for: .topLeft,
            size: StealthWindowController.defaultStandardSize,
            in: screen
        )
        let topLeftDormant = StealthWindowController.morphedFrame(
            from: topLeftStandard,
            targetSize: StealthWindowController.ambientDormantSize,
            anchor: .topLeft,
            in: screen
        )
        XCTAssertEqual(topLeftDormant.minX, topLeftStandard.minX, accuracy: 0.5)
        XCTAssertEqual(topLeftDormant.maxY, topLeftStandard.maxY, accuracy: 0.5)

        // 3. .bottomRight ambient morphs preserve maxX.
        let bottomRightStandard = StealthWindowController.anchoredFrame(
            for: .bottomRight,
            size: StealthWindowController.defaultStandardSize,
            in: screen
        )
        let bottomRightDormant = StealthWindowController.morphedFrame(
            from: bottomRightStandard,
            targetSize: StealthWindowController.ambientDormantSize,
            anchor: .bottomRight,
            in: screen
        )
        XCTAssertEqual(bottomRightDormant.maxX, bottomRightStandard.maxX, accuracy: 0.5)

        // 4. Short screen (height 620): collapsing from vertically clamped wideDiff restores 8pt top inset!
        let shortScreen = CGRect(x: 0, y: 0, width: 1280, height: 620)
        let shortDormantStart = StealthWindowController.anchoredFrame(
            for: .topCenter,
            size: StealthWindowController.ambientDormantSize,
            in: shortScreen
        )
        XCTAssertEqual(shortDormantStart.maxY, 612, accuracy: 0.5)

        let shortWide = StealthWindowController.morphedFrame(
            from: shortDormantStart,
            targetSize: StealthWindowController.wideDiffSize,
            anchor: .topCenter,
            in: shortScreen
        )
        // Vertically clamped flush against top (y=0, h=620 -> maxY=620).
        XCTAssertEqual(shortWide.height, 620, accuracy: 0.5)
        XCTAssertEqual(shortWide.maxY, 620, accuracy: 0.5)

        let shortDormantAfterWide = StealthWindowController.morphedFrame(
            from: shortWide,
            targetSize: StealthWindowController.ambientDormantSize,
            anchor: .topCenter,
            in: shortScreen
        )
        XCTAssertEqual(shortDormantAfterWide.maxY, shortScreen.maxY - 8, accuracy: 0.5)
        XCTAssertEqual(shortDormantAfterWide.midX, shortScreen.midX, accuracy: 0.5)

        // 5. Hotkey label parity for ⌥⇧Z.
        XCTAssertEqual(GlobalHotKeyAction.toggleCompactBar.shortcutDisplay, "⌥⇧Z")
        XCTAssertEqual(GlobalHotKeyAction.toggleCompactBar.label, "Expand / Collapse Ambient HUD")
    }

    func testHoverTrackingViewAssumeInsideAcrossMorphResizesAndStaleHoverRecovery() {
        _ = NSApplication.shared
        let guardService = StealthWindowGuard()
        let controller = StealthWindowController(windowGuard: guardService)
        defer {
            controller.hide()
            controller.panel.close()
        }

        let trackingView = controller.panel.hoverTrackingView
        var hoverLog: [Bool] = []
        controller.onHoverChanged = { hovered in
            hoverLog.append(hovered)
        }

        controller.setLayoutPreset(.standardHUD, animated: false)
        controller.show()

        // 1. Real pointer inside panel -> updateTrackingAreas preserves hover & includes `.assumeInside`.
        let insideScreenPoint = NSPoint(x: controller.panelFrame.midX, y: controller.panelFrame.midY)
        trackingView.mouseLocationProvider = { insideScreenPoint }
        trackingView.handleMouseEnteredEvent()
        XCTAssertTrue(trackingView.isHovered)
        XCTAssertTrue(trackingView.enteredViaMouseEvent)

        trackingView.updateTrackingAreas()
        XCTAssertTrue(trackingView.isHovered)
        XCTAssertTrue(trackingView.trackingAreas.last?.options.contains(.assumeInside) == true)

        // 2. Pointer moves outside during shrink/resize -> updateTrackingAreas clears stale hover & drops `.assumeInside`.
        let outsideScreenPoint = NSPoint(x: controller.panelFrame.minX - 500, y: controller.panelFrame.minY - 500)
        trackingView.mouseLocationProvider = { outsideScreenPoint }
        trackingView.updateTrackingAreas()
        XCTAssertFalse(trackingView.isHovered)
        XCTAssertFalse(trackingView.enteredViaMouseEvent)
        XCTAssertEqual(hoverLog, [true, false])
        XCTAssertFalse(trackingView.trackingAreas.last?.options.contains(.assumeInside) == true)

        // 3. Programmatic test hover (enteredViaMouseEvent == false) survives updateTrackingAreas with `.assumeInside`.
        trackingView.updateHoverState(true)
        XCTAssertTrue(trackingView.isHovered)
        XCTAssertFalse(trackingView.enteredViaMouseEvent)
        trackingView.updateTrackingAreas()
        XCTAssertTrue(trackingView.isHovered)
        XCTAssertTrue(trackingView.trackingAreas.last?.options.contains(.assumeInside) == true)
    }

    // MARK: - 4. Frosted Glass NSVisualEffectView (.hudWindow) Stealth Audit Compliance

    func testFrostedGlassNSVisualEffectViewInsideStealthPanelPassesSelfAuditWithZeroLeaks() async {
        _ = NSApplication.shared
        let guardService = StealthWindowGuard()
        let controller = StealthWindowController(windowGuard: guardService)
        defer {
            guardService.stop()
            controller.hide()
            controller.panel.close()
        }

        let visualEffectView = NSVisualEffectView(
            frame: NSRect(origin: .zero, size: StealthWindowController.ambientWhisperSize)
        )
        visualEffectView.material = .hudWindow
        visualEffectView.blendingMode = .behindWindow
        visualEffectView.state = .active
        visualEffectView.wantsLayer = true
        visualEffectView.layer?.cornerRadius = 14
        visualEffectView.layer?.masksToBounds = true

        guardService.start()
        controller.setContentView(visualEffectView)
        controller.setAnchorPreset(.topCenter, animated: false)
        controller.setLayoutPreset(.ambientWhisper, animated: false)
        controller.show()

        XCTAssertTrue(controller.panel.hostedContentView === visualEffectView)
        XCTAssertEqual(controller.panel.sharingType, .none)
        XCTAssertFalse(controller.panel.hasShadow)
        XCTAssertFalse(controller.panel.isOpaque)
        XCTAssertEqual(controller.panel.backgroundColor, .clear)
        XCTAssertTrue(controller.panel.collectionBehavior.contains(.transient))
        XCTAssertFalse(controller.panel.collectionBehavior.contains(.stationary))

        let audit = await guardService.runSelfAudit(includeVisualCaptureTest: false)
        XCTAssertTrue(audit.activationPolicyIsAccessory)
        XCTAssertTrue(audit.allWindowsCompliant)
        let panelSnapshots = audit.windows.filter { $0.windowClass.contains("StealthPanel") }
        let onScreenPanels = panelSnapshots.filter(\.isOnScreen)
        XCTAssertEqual(onScreenPanels.count, 1)
        XCTAssertTrue(panelSnapshots.allSatisfy(\.isStealthCompliant))
        XCTAssertEqual(onScreenPanels.first?.nsSharingTypeRaw, NSWindow.SharingType.none.rawValue)
        XCTAssertEqual(onScreenPanels.first?.isStealthCompliant, true)
        if let cgState = onScreenPanels.first?.cgSharingState {
            XCTAssertEqual(cgState, 0)
        }
        XCTAssertTrue(audit.notes.contains(where: { $0.contains(".transient") }))
        XCTAssertTrue(audit.notes.contains(where: { $0.contains("hasShadow == false") }))
    }
}
