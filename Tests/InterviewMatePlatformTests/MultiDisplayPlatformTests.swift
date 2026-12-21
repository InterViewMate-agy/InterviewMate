import AppKit
import CoreGraphics
import Foundation
import InterviewMateCore
import XCTest
@testable import InterviewMatePlatform

final class MultiDisplayPlatformTests: XCTestCase {
    // MARK: - 1. Multi-Display Cycling & Mixed-DPI / Negative-Origin Placement

    @MainActor
    func testNextDisplayIndexCyclesAndWrapsAcrossTwoAndThreeDisplays() {
        let builtIn = DisplayDescriptor(
            id: 1,
            name: "Built-in Retina Display",
            width: 1512,
            height: 982,
            scaleFactor: 2.0,
            isPrimary: true,
            isBuiltIn: true
        )
        let externalLeft1x = DisplayDescriptor(
            id: 2,
            name: "Dell U2723QE",
            width: 2560,
            height: 1440,
            scaleFactor: 1.0,
            isPrimary: false,
            isBuiltIn: false
        )
        let externalRight2x = DisplayDescriptor(
            id: 3,
            name: "Studio Display",
            width: 2560,
            height: 1440,
            scaleFactor: 2.0,
            isPrimary: false,
            isBuiltIn: false
        )

        // Empty list
        XCTAssertNil(StealthWindowController.nextDisplayIndex(currentDisplayID: 1, in: []))

        // 2-display wrap-around
        let two = [builtIn, externalLeft1x]
        XCTAssertEqual(StealthWindowController.nextDisplayIndex(currentDisplayID: 1, in: two), 1)
        XCTAssertEqual(StealthWindowController.nextDisplayIndex(currentDisplayID: 2, in: two), 0)
        XCTAssertEqual(StealthWindowController.nextDisplayIndex(currentDisplayID: nil, in: two), 0)
        XCTAssertEqual(StealthWindowController.nextDisplayIndex(currentDisplayID: 999, in: two), 0)

        // 3-display wrap-around
        let three = [builtIn, externalLeft1x, externalRight2x]
        XCTAssertEqual(StealthWindowController.nextDisplayIndex(currentDisplayID: 1, in: three), 1)
        XCTAssertEqual(StealthWindowController.nextDisplayIndex(currentDisplayID: 2, in: three), 2)
        XCTAssertEqual(StealthWindowController.nextDisplayIndex(currentDisplayID: 3, in: three), 0)

        // Negative-origin left monitor anchoring & clamping (e.g., monitor positioned left of primary)
        let negativeOriginVisible = CGRect(x: -2560, y: 0, width: 2560, height: 1415)
        let topRightOnLeftMonitor = StealthWindowController.anchoredFrame(
            for: .topRight,
            size: CGSize(width: 780, height: 560),
            in: negativeOriginVisible,
            margin: 20
        )
        XCTAssertEqual(topRightOnLeftMonitor.maxX, -20, accuracy: 0.5)
        XCTAssertEqual(topRightOnLeftMonitor.minX, -800, accuracy: 0.5)
        XCTAssertEqual(topRightOnLeftMonitor.maxY, 1395, accuracy: 0.5)
        XCTAssertTrue(negativeOriginVisible.contains(topRightOnLeftMonitor))
    }

    // MARK: - 2. DisplaySelectionMode Hot-Unplug Fallback

    @MainActor
    func testDisplaySelectionModeResolvesActivePrimarySpecificAndHotUnplugFallback() {
        let primary = DisplayDescriptor(
            id: 10,
            name: "Built-in Retina Display",
            width: 1512,
            height: 982,
            scaleFactor: 2.0,
            isPrimary: true,
            isBuiltIn: true
        )
        let external = DisplayDescriptor(
            id: 20,
            name: "LG UltraFine",
            width: 1920,
            height: 1080,
            scaleFactor: 1.0,
            isPrimary: false,
            isBuiltIn: false
        )
        let displays = [primary, external]

        // .followActive honors active display when connected
        XCTAssertEqual(
            StealthWindowController.resolveTargetDisplayID(
                mode: .followActive,
                availableDisplays: displays,
                activeDisplayID: 20,
                primaryDisplayID: 10
            ),
            20
        )

        // .primaryDisplay always picks primary
        XCTAssertEqual(
            StealthWindowController.resolveTargetDisplayID(
                mode: .primaryDisplay,
                availableDisplays: displays,
                activeDisplayID: 20,
                primaryDisplayID: 10
            ),
            10
        )

        // .specific connected -> picks exact pinned hardware display ID
        XCTAssertEqual(
            StealthWindowController.resolveTargetDisplayID(
                mode: .specific(displayID: 20),
                availableDisplays: displays,
                activeDisplayID: 10,
                primaryDisplayID: 10
            ),
            20
        )

        // .specific hot-unplugged (ID 99 disconnected) -> rescues cleanly to primary (10)
        XCTAssertEqual(
            StealthWindowController.resolveTargetDisplayID(
                mode: .specific(displayID: 99),
                availableDisplays: displays,
                activeDisplayID: 20,
                primaryDisplayID: 10
            ),
            10
        )
    }

    // MARK: - 3. ScreenCaptureTargetMode Prefers Frontmost External App Window Over Cursor

    func testScreenCaptureTargetModePrefersFrontmostInterviewAppWindowAndHandlesHotUnplug() {
        let primary = ScreenCaptureKitService.DisplayBoundsEntry(
            displayID: 1,
            bounds: CGRect(x: 0, y: 0, width: 1512, height: 982),
            isPrimary: true
        )
        let leftExternal = ScreenCaptureKitService.DisplayBoundsEntry(
            displayID: 2,
            bounds: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
            isPrimary: false
        )
        let rightExternal = ScreenCaptureKitService.DisplayBoundsEntry(
            displayID: 3,
            bounds: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
            isPrimary: false
        )
        let displays = [primary, leftExternal, rightExternal]

        // Case 1: CoderPad/IDE window is on right external display (3) while user's mouse cursor is on primary (1).
        let ideOnRight = CGRect(x: 1600, y: 80, width: 1800, height: 1100)
        XCTAssertEqual(
            ScreenCaptureKitService.resolveCaptureDisplayID(
                mode: .followInterviewApp,
                availableDisplays: displays,
                frontmostAppWindowBounds: ideOnRight,
                cursorDisplayID: 1,
                primaryDisplayID: 1
            ),
            3
        )

        // Case 2: Window spans primary (1) and left external (2) with 75% area on left external (2).
        let spanningWindow = CGRect(x: -900, y: 100, width: 1200, height: 700) // 900px on left, 300px on primary
        XCTAssertEqual(
            ScreenCaptureKitService.resolveCaptureDisplayID(
                mode: .followInterviewApp,
                availableDisplays: displays,
                frontmostAppWindowBounds: spanningWindow,
                cursorDisplayID: 1,
                primaryDisplayID: 1
            ),
            2
        )

        // Case 3: No frontmost external window -> falls back to cursor display (2).
        XCTAssertEqual(
            ScreenCaptureKitService.resolveCaptureDisplayID(
                mode: .followInterviewApp,
                availableDisplays: displays,
                frontmostAppWindowBounds: nil,
                cursorDisplayID: 2,
                primaryDisplayID: 1
            ),
            2
        )

        // Case 4: .primaryDisplay always returns primary (1).
        XCTAssertEqual(
            ScreenCaptureKitService.resolveCaptureDisplayID(
                mode: .primaryDisplay,
                availableDisplays: displays,
                frontmostAppWindowBounds: ideOnRight,
                cursorDisplayID: 3,
                primaryDisplayID: 1
            ),
            1
        )

        // Case 5: .specific connected (2) vs hot-unplugged (77 -> primary 1).
        XCTAssertEqual(
            ScreenCaptureKitService.resolveCaptureDisplayID(
                mode: .specific(displayID: 2),
                availableDisplays: displays,
                frontmostAppWindowBounds: ideOnRight,
                cursorDisplayID: 3,
                primaryDisplayID: 1
            ),
            2
        )
        XCTAssertEqual(
            ScreenCaptureKitService.resolveCaptureDisplayID(
                mode: .specific(displayID: 77),
                availableDisplays: displays,
                frontmostAppWindowBounds: ideOnRight,
                cursorDisplayID: 3,
                primaryDisplayID: 1
            ),
            1
        )
    }

    // MARK: - 4. Watcher Mode Forwarding & Live Connected Display Inspection

    @MainActor
    func testAvailableDisplaysAndCaptureTargetModeForwarding() {
        _ = NSApplication.shared
        let guardService = StealthWindowGuard()
        let controller = StealthWindowController(windowGuard: guardService)
        defer { controller.panel.close() }

        let displays = controller.availableDisplays()
        if !NSScreen.screens.isEmpty {
            XCTAssertGreaterThanOrEqual(displays.count, 1)
            let first = displays[0]
            XCTAssertGreaterThan(first.width, 0)
            XCTAssertGreaterThan(first.height, 0)
            XCTAssertGreaterThanOrEqual(first.scaleFactor, 1.0)
            XCTAssertFalse(first.name.isEmpty)

            // Live single/multi-monitor cycling & mode selection must stay compliant and crash-free.
            let next = controller.moveToNextDisplay()
            XCTAssertNotNil(next)
            controller.moveToDisplay(mode: .primaryDisplay)
            controller.moveToDisplay(mode: .specific(displayID: 999_999)) // hot-unplug fallback
            XCTAssertEqual(controller.panel.sharingType, .none)
        }

        // DynamicScreenWatcher forwards setCaptureTargetMode to its ScreenCaptureKitService.
        let captureService = ScreenCaptureKitService()
        let watcher = DynamicScreenWatcher(captureService: captureService)
        XCTAssertEqual(captureService.currentCaptureTargetMode, .followInterviewApp)

        watcher.setCaptureTargetMode(.specific(displayID: 42))
        XCTAssertEqual(captureService.currentCaptureTargetMode, .specific(displayID: 42))

        watcher.setCaptureTargetMode(.primaryDisplay)
        XCTAssertEqual(captureService.currentCaptureTargetMode, .primaryDisplay)
    }

    // MARK: - 5. Z-Order Focused Window Selection & Zero-Alpha Helper Filtering

    func testFocusedNormalWindowSelectionPrefersFrontmostZOrderOverLargerBackgroundWindow() {
        let chromePID: pid_t = 4200
        let otherPID: pid_t = 9999

        let macBookDisplay = ScreenCaptureKitService.DisplayBoundsEntry(
            displayID: 1,
            bounds: CGRect(x: 0, y: 0, width: 1512, height: 982),
            isPrimary: true
        )
        let external27Display = ScreenCaptureKitService.DisplayBoundsEntry(
            displayID: 2,
            bounds: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
            isPrimary: false
        )

        let focusedCoderPadBounds = CGRect(x: 120, y: 80, width: 1180, height: 780)
        let backgroundMeetBounds = CGRect(x: 1512, y: 0, width: 2560, height: 1440)

        // Front-to-back CGWindowListCopyWindowInfo Z-order:
        let zOrderedWindows: [ScreenCaptureKitService.WindowInfoEntry] = [
            // Another app on top
            .init(ownerPID: otherPID, layer: 0, alpha: 1.0, bounds: CGRect(x: 1600, y: 100, width: 1800, height: 1100)),
            // Invisible zero-alpha helper window of Chrome on the 27" monitor
            .init(ownerPID: chromePID, layer: 0, alpha: 0.0, bounds: CGRect(x: 1600, y: 100, width: 1900, height: 1200)),
            // Non-normal layer popup/overlay of Chrome on the 27" monitor
            .init(ownerPID: chromePID, layer: 25, alpha: 1.0, bounds: CGRect(x: 1800, y: 200, width: 500, height: 320)),
            // Tiny < 100x100 tooltip/PiP of Chrome on the 27" monitor
            .init(ownerPID: chromePID, layer: 0, alpha: 1.0, bounds: CGRect(x: 1700, y: 120, width: 70, height: 70)),
            // Focused CoderPad Chrome window on the 14" MacBook display
            .init(ownerPID: chromePID, layer: 0, alpha: 1.0, bounds: focusedCoderPadBounds),
            // Background maximized Google Meet Chrome window on the 27" monitor (much larger area!)
            .init(ownerPID: chromePID, layer: 0, alpha: 1.0, bounds: backgroundMeetBounds),
        ]

        let selectedBounds = ScreenCaptureKitService.selectFocusedNormalWindowBounds(
            forPID: chromePID,
            from: zOrderedWindows
        )
        XCTAssertEqual(selectedBounds, focusedCoderPadBounds)

        // End-to-end routing: .followInterviewApp captures MacBook display (1), not Meet's 27" display (2).
        let targetDisplay = ScreenCaptureKitService.resolveCaptureDisplayID(
            mode: .followInterviewApp,
            availableDisplays: [macBookDisplay, external27Display],
            frontmostAppWindowBounds: selectedBounds,
            cursorDisplayID: 2,
            primaryDisplayID: 1
        )
        XCTAssertEqual(targetDisplay, 1)
    }

    func testFocusedNormalWindowSelectionFallsBackToLargestVisible50x50WhenNo100x100Exists() {
        let appPID: pid_t = 5500
        let windows: [ScreenCaptureKitService.WindowInfoEntry] = [
            // Invisible large window must be ignored
            .init(ownerPID: appPID, layer: 0, alpha: 0.0, bounds: CGRect(x: 0, y: 0, width: 800, height: 600)),
            // Too small (< 50x50) must be ignored
            .init(ownerPID: appPID, layer: 0, alpha: 1.0, bounds: CGRect(x: 10, y: 10, width: 40, height: 40)),
            // Visible 60x60 candidate
            .init(ownerPID: appPID, layer: 0, alpha: 1.0, bounds: CGRect(x: 50, y: 50, width: 60, height: 60)),
            // Larger visible 85x90 candidate (still < 100x100, should win fallback)
            .init(ownerPID: appPID, layer: 0, alpha: 1.0, bounds: CGRect(x: 200, y: 200, width: 85, height: 90)),
        ]

        let selected = ScreenCaptureKitService.selectFocusedNormalWindowBounds(forPID: appPID, from: windows)
        XCTAssertEqual(selected, CGRect(x: 200, y: 200, width: 85, height: 90))

        // Only zero-alpha windows -> returns nil.
        let onlyHidden = [
            ScreenCaptureKitService.WindowInfoEntry(
                ownerPID: appPID,
                layer: 0,
                alpha: 0.0,
                bounds: CGRect(x: 0, y: 0, width: 1200, height: 800)
            )
        ]
        XCTAssertNil(ScreenCaptureKitService.selectFocusedNormalWindowBounds(forPID: appPID, from: onlyHidden))
    }

    // MARK: - 6. Cache Generation Monotonicity & Visual Audit Mismatched Display Rejection

    @MainActor
    func testCacheGenerationIncrementsAndVisualAuditCropRejectsMismatchedDisplay() {
        let service = ScreenCaptureKitService()
        let initialGen = service.cacheGeneration
        service.invalidateDisplayCache()
        XCTAssertEqual(service.cacheGeneration, initialGen + 1)
        service.invalidateDisplayCache()
        XCTAssertEqual(service.cacheGeneration, initialGen + 2)

        // HUD lives on Display B (right external), while ScreenCaptureKit fell back to Display A (primary).
        let hudOnExternal = CGRect(x: 1620, y: 200, width: 780, height: 560)
        let primaryScreenFrame = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let externalScreenFrame = CGRect(x: 1512, y: 0, width: 2560, height: 1440)

        // Mismatched display frame produces nil crop -> prevents false-positive visual stealth PASS!
        XCTAssertNil(
            StealthWindowGuard.imageCropRect(
                forWindowFrame: hudOnExternal,
                onScreenFrame: primaryScreenFrame,
                imageWidth: 1600,
                imageHeight: 1039
            )
        )

        // Matching captured display frame produces a valid non-empty pixel crop strictly inside bounds.
        let matchingCrop = StealthWindowGuard.imageCropRect(
            forWindowFrame: hudOnExternal,
            onScreenFrame: externalScreenFrame,
            imageWidth: 1600,
            imageHeight: 900
        )
        XCTAssertNotNil(matchingCrop)
        if let matchingCrop {
            XCTAssertGreaterThan(matchingCrop.width, 100)
            XCTAssertGreaterThan(matchingCrop.height, 100)
            XCTAssertTrue(CGRect(x: 0, y: 0, width: 1600, height: 900).contains(matchingCrop))
        }
    }
}
