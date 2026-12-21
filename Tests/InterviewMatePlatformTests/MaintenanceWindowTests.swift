import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import InterviewMatePlatform

@MainActor
final class MaintenanceWindowTests: XCTestCase {
    func testMaintenanceWindowControllerPropertiesAndShowHideCloseLifecycle() {
        _ = NSApplication.shared
        let controller = MaintenanceWindowController()
        defer {
            controller.hide()
            controller.window.close()
        }

        let window = controller.window
        XCTAssertEqual(window.sharingType, .readOnly)
        XCTAssertNotEqual(window.sharingType, .none)
        XCTAssertTrue(window.hasShadow)
        XCTAssertFalse(window.isReleasedWhenClosed)
        XCTAssertTrue(window.styleMask.contains(.titled))
        XCTAssertTrue(window.styleMask.contains(.closable))
        XCTAssertTrue(window.styleMask.contains(.miniaturizable))
        XCTAssertTrue(window.styleMask.contains(.resizable))
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertEqual(window.titleVisibility, .hidden)
        XCTAssertLessThanOrEqual(window.minSize.width, MaintenanceWindowController.defaultMinSize.width)
        XCTAssertLessThanOrEqual(window.minSize.height, MaintenanceWindowController.defaultMinSize.height)
        XCTAssertGreaterThan(window.minSize.width, 0)
        XCTAssertGreaterThan(window.minSize.height, 0)

        var closeCount = 0
        controller.onWindowWillClose = {
            closeCount += 1
        }

        controller.setContentView(AnyView(Text("Maintenance Studio")))
        XCTAssertTrue(window.contentView is NSHostingView<AnyView>)
        let firstHostingView = window.contentView
        // Updating content reuses the existing NSHostingView cleanly.
        controller.setContentView(AnyView(Text("Updated Studio")))
        XCTAssertTrue(window.contentView === firstHostingView)

        XCTAssertFalse(controller.isVisible)

        controller.show()
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(NSApp.activationPolicy(), .regular)
        XCTAssertEqual(window.sharingType, .readOnly)

        // hide() transitions to Interview Mode without triggering onWindowWillClose.
        controller.hide()
        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(closeCount, 0)

        // Re-opening after hide() and calling close() triggers onWindowWillClose cleanly.
        controller.show()
        XCTAssertTrue(controller.isVisible)
        controller.close()
        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(closeCount, 1)

        // Re-opening after close() still works because isReleasedWhenClosed == false.
        controller.show()
        XCTAssertTrue(controller.isVisible)
    }

    func testTwoModeTransitionIsolationBetweenMaintenanceAndStealthInterviewMode() async {
        _ = NSApplication.shared
        let guardService = StealthWindowGuard()
        let maintenanceController = MaintenanceWindowController()
        let stealthController = StealthWindowController(windowGuard: guardService)

        defer {
            guardService.stop()
            stealthController.hide()
            stealthController.panel.close()
            maintenanceController.hide()
            maintenanceController.window.close()
        }

        // 1. Maintenance Mode: guard stopped; normal MaintenanceWindow stays `.readOnly` with shadow.
        guardService.stop()
        XCTAssertFalse(guardService.isActive)
        maintenanceController.setContentView(AnyView(Text("Studio")))
        maintenanceController.show()
        XCTAssertTrue(maintenanceController.isVisible)
        XCTAssertEqual(maintenanceController.window.sharingType, .readOnly)
        XCTAssertTrue(maintenanceController.window.hasShadow)

        // Explicit enforceAllWindows() while stopped must NOT corrupt MaintenanceWindow.
        guardService.enforceAllWindows()
        XCTAssertEqual(maintenanceController.window.sharingType, .readOnly)
        XCTAssertTrue(maintenanceController.window.hasShadow)

        // 2. Enter Stealth Interview Mode: hide Maintenance, start StealthWindowGuard, show StealthPanel.
        maintenanceController.hide()
        XCTAssertFalse(maintenanceController.isVisible)

        guardService.start()
        XCTAssertTrue(guardService.isActive)

        stealthController.setContentView(NSView(frame: CGRect(x: 0, y: 0, width: 780, height: 560)))
        stealthController.show()
        XCTAssertTrue(stealthController.isVisible)
        XCTAssertEqual(NSApp.activationPolicy(), .accessory)
        XCTAssertEqual(stealthController.panel.sharingType, .none)
        XCTAssertFalse(stealthController.panel.hasShadow)
        XCTAssertTrue(stealthController.panel.collectionBehavior.contains(.transient))

        // Stealth audit must pass 100% with hidden MaintenanceWindow ignored and StealthPanel compliant.
        let audit = await guardService.runSelfAudit(includeVisualCaptureTest: false)
        XCTAssertTrue(audit.activationPolicyIsAccessory)
        XCTAssertTrue(audit.allWindowsCompliant)
        XCTAssertFalse(audit.windows.contains { $0.windowClass.contains("MaintenanceWindow") })
        let panelSnapshot = audit.windows.first { $0.windowClass.contains("StealthPanel") }
        XCTAssertNotNil(panelSnapshot)
        XCTAssertEqual(panelSnapshot?.nsSharingTypeRaw, NSWindow.SharingType.none.rawValue)
        XCTAssertEqual(panelSnapshot?.isStealthCompliant, true)

        // 3. Exit Interview Mode back to Maintenance Mode cleanly.
        stealthController.hide()
        guardService.stop()
        XCTAssertFalse(guardService.isActive)
        XCTAssertFalse(stealthController.isVisible)

        maintenanceController.show()
        XCTAssertTrue(maintenanceController.isVisible)
        XCTAssertEqual(NSApp.activationPolicy(), .regular)
        XCTAssertEqual(maintenanceController.window.sharingType, .readOnly)
        XCTAssertTrue(maintenanceController.window.hasShadow)
    }

    func testMaintenanceWindowOffScreenRescueMathAndHotUnplugRecovery() {
        let primaryVisible = CGRect(x: 0, y: 0, width: 1512, height: 950)
        let secondaryVisible = CGRect(x: 1512, y: 0, width: 2560, height: 1415)

        // 1. Frame comfortably inside primary display -> accessible, no rescue needed.
        let onPrimary = CGRect(x: 240, y: 120, width: 1020, height: 700)
        XCTAssertTrue(
            MaintenanceWindowController.isFrameAccessible(onPrimary, onVisibleFrames: [primaryVisible])
        )
        XCTAssertNil(
            MaintenanceWindowController.rescuedFrameIfOffScreen(
                currentFrame: onPrimary,
                connectedVisibleFrames: [primaryVisible],
                preferredFallbackVisibleFrame: primaryVisible
            )
        )

        // 2. Frame left on unplugged right external monitor -> rescued & centered onto primary.
        let onUnpluggedRight = CGRect(x: 2100, y: 200, width: 1020, height: 700)
        XCTAssertTrue(
            MaintenanceWindowController.isFrameAccessible(
                onUnpluggedRight,
                onVisibleFrames: [primaryVisible, secondaryVisible]
            )
        )
        XCTAssertFalse(
            MaintenanceWindowController.isFrameAccessible(
                onUnpluggedRight,
                onVisibleFrames: [primaryVisible]
            )
        )
        let rescuedRight = MaintenanceWindowController.rescuedFrameIfOffScreen(
            currentFrame: onUnpluggedRight,
            connectedVisibleFrames: [primaryVisible],
            preferredFallbackVisibleFrame: primaryVisible
        )
        XCTAssertNotNil(rescuedRight)
        if let rescuedRight {
            XCTAssertEqual(rescuedRight.width, 1020, accuracy: 0.5)
            XCTAssertEqual(rescuedRight.height, 700, accuracy: 0.5)
            XCTAssertEqual(rescuedRight.midX, primaryVisible.midX, accuracy: 1.0)
            XCTAssertEqual(rescuedRight.midY, primaryVisible.midY, accuracy: 1.0)
            XCTAssertTrue(primaryVisible.contains(rescuedRight))
        }

        // 3. Frame left on unplugged negative-origin left monitor -> rescued onto active display.
        let onUnpluggedLeft = CGRect(x: -1600, y: 140, width: 1020, height: 700)
        let rescuedLeft = MaintenanceWindowController.rescuedFrameIfOffScreen(
            currentFrame: onUnpluggedLeft,
            connectedVisibleFrames: [primaryVisible],
            preferredFallbackVisibleFrame: primaryVisible
        )
        XCTAssertNotNil(rescuedLeft)
        XCTAssertTrue(primaryVisible.contains(rescuedLeft ?? .zero))

        // 4. Barely peeking by 79x700 (< 80pt threshold) triggers rescue; exact 80x80 overlap stays put.
        let peeking79 = CGRect(x: primaryVisible.maxX - 79, y: 120, width: 1020, height: 700)
        XCTAssertFalse(
            MaintenanceWindowController.isFrameAccessible(peeking79, onVisibleFrames: [primaryVisible])
        )
        XCTAssertNotNil(
            MaintenanceWindowController.rescuedFrameIfOffScreen(
                currentFrame: peeking79,
                connectedVisibleFrames: [primaryVisible],
                preferredFallbackVisibleFrame: primaryVisible
            )
        )

        let peeking80 = CGRect(x: primaryVisible.maxX - 80, y: primaryVisible.maxY - 80, width: 1020, height: 700)
        XCTAssertTrue(
            MaintenanceWindowController.isFrameAccessible(peeking80, onVisibleFrames: [primaryVisible])
        )
        XCTAssertNil(
            MaintenanceWindowController.rescuedFrameIfOffScreen(
                currentFrame: peeking80,
                connectedVisibleFrames: [primaryVisible],
                preferredFallbackVisibleFrame: primaryVisible
            )
        )

        // 5. Oversized window rescued onto compact 760x520 screen clamps size & minSize cleanly.
        let compactVisible = CGRect(x: 0, y: 0, width: 760, height: 520)
        let rescuedCompact = MaintenanceWindowController.rescuedFrameIfOffScreen(
            currentFrame: CGRect(x: 3000, y: 400, width: 1200, height: 800),
            connectedVisibleFrames: [compactVisible],
            preferredFallbackVisibleFrame: compactVisible
        )
        XCTAssertEqual(rescuedCompact, CGRect(x: 0, y: 0, width: 760, height: 520))
        let clampedMin = MaintenanceWindowController.clampedMinSize(
            for: MaintenanceWindowController.defaultMinSize,
            in: compactVisible
        )
        XCTAssertEqual(clampedMin.width, 760)
        XCTAssertEqual(clampedMin.height, 520)

        // 6. Empty connected screen list returns nil (headless CI safety).
        XCTAssertNil(
            MaintenanceWindowController.rescuedFrameIfOffScreen(
                currentFrame: onUnpluggedRight,
                connectedVisibleFrames: [],
                preferredFallbackVisibleFrame: nil
            )
        )
    }

    func testMaintenanceWindowControllerLiveOffScreenShowRescueAndMainActorCloseDelegate() {
        _ = NSApplication.shared
        let controller = MaintenanceWindowController()
        defer {
            controller.hide()
            controller.window.close()
        }

        var delegateCloseFired = 0
        controller.onWindowWillClose = {
            delegateCloseFired += 1
        }

        controller.show()
        controller.hide()

        // Simulate window left on a disconnected monitor far outside any connected screen.
        controller.window.setFrameOrigin(CGPoint(x: 99_999, y: 99_999))
        controller.show()

        let connectedVisibleFrames = NSScreen.screens
            .map(\.visibleFrame)
            .filter { $0.width > 0 && $0.height > 0 }
        if !connectedVisibleFrames.isEmpty {
            XCTAssertTrue(
                MaintenanceWindowController.isFrameAccessible(
                    controller.window.frame,
                    onVisibleFrames: connectedVisibleFrames
                )
            )
        }

        // Verify @MainActor WindowDelegateProxy forwards NSWindow.willCloseNotification directly.
        controller.window.close()
        XCTAssertEqual(delegateCloseFired, 1)
    }
}
