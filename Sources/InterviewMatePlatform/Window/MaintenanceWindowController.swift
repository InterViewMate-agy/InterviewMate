import AppKit
import Foundation
import QuartzCore
import SwiftUI

/// Standard visible macOS window used exclusively in **Maintenance Mode**
/// (API key, model fallback chain, presets, context document library, prep & review).
/// Intentionally NOT stealth (`sharingType == .readOnly`, native window chrome & shadow)
/// and completely hidden before entering Stealth Interview Mode.
@MainActor
public final class MaintenanceWindow: NSWindow {
    public init(contentRect: CGRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )

        self.title = "InterviewMate Studio"
        self.titlebarAppearsTransparent = true
        self.titleVisibility = .hidden
        self.appearance = NSAppearance(named: .darkAqua)
        self.backgroundColor = NSColor(calibratedRed: 0.047, green: 0.055, blue: 0.075, alpha: 1.0)
        self.sharingType = .readOnly
        self.hasShadow = true
        self.isReleasedWhenClosed = false
        self.isMovableByWindowBackground = false
        self.tabbingMode = .disallowed
        self.animationBehavior = .none
    }

    public override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        CATransaction.flush()
    }
}

/// Manages the standard visible macOS Studio window for Maintenance Mode.
/// Switches activation policy to `.regular` when shown so the app behaves like a
/// comfortable standard macOS window during prep and configuration, and cleanly
/// hides when entering Stealth Interview Mode.
@MainActor
public final class MaintenanceWindowController: MaintenanceWindowControlling {
    public static let defaultSize = CGSize(width: 1020, height: 700)
    public static let defaultMinSize = NSSize(width: 860, height: 580)

    @MainActor
    private final class WindowDelegateProxy: NSObject, NSWindowDelegate {
        var onWillClose: (@MainActor () -> Void)?

        func windowWillClose(_ notification: Notification) {
            onWillClose?()
        }
    }

    public let window: MaintenanceWindow
    public var onWindowWillClose: (@MainActor () -> Void)? {
        didSet {
            delegateProxy.onWillClose = onWindowWillClose
        }
    }

    private let delegateProxy = WindowDelegateProxy()
    private var hostingView: NSHostingView<AnyView>?
    private var hasPositionedOnce: Bool = false

    public var isVisible: Bool {
        window.isVisible
    }

    public init(initialSize: CGSize = MaintenanceWindowController.defaultSize) {
        let initialRect = Self.centeredFrame(for: initialSize)
        self.window = MaintenanceWindow(contentRect: initialRect)
        self.window.minSize = Self.clampedMinSize(for: Self.defaultMinSize)
        self.window.delegate = delegateProxy
    }

    public func setContentView(_ view: AnyView) {
        if let existing = hostingView {
            existing.rootView = view
        } else {
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size)
            hosting.autoresizingMask = [.width, .height]
            window.contentView = hosting
            hostingView = hosting
        }
    }

    public func show() {
        // Restore standard non-stealth Maintenance Mode window attributes.
        if window.sharingType != .readOnly {
            window.sharingType = .readOnly
        }
        if !window.hasShadow {
            window.hasShadow = true
        }
        if window.collectionBehavior.contains(.transient) {
            var behavior = window.collectionBehavior
            behavior.remove(.transient)
            window.collectionBehavior = behavior
        }

        if let app = NSApp, app.activationPolicy() != .regular {
            app.setActivationPolicy(.regular)
        }

        if !hasPositionedOnce {
            let targetVisible = Self.activeScreenForCursor()?.visibleFrame
            let centered = Self.centeredFrame(for: window.frame.size, in: targetVisible)
            window.minSize = Self.clampedMinSize(for: Self.defaultMinSize, in: targetVisible)
            window.setFrame(centered, display: false)
            hasPositionedOnce = true
        } else {
            let connectedVisibleFrames = NSScreen.screens
                .map(\.visibleFrame)
                .filter { $0.width > 0 && $0.height > 0 }
            let fallbackScreen = Self.activeScreenForCursor()
            if let rescued = Self.rescuedFrameIfOffScreen(
                currentFrame: window.frame,
                connectedVisibleFrames: connectedVisibleFrames,
                preferredFallbackVisibleFrame: fallbackScreen?.visibleFrame
            ) {
                window.minSize = Self.clampedMinSize(for: Self.defaultMinSize, in: fallbackScreen?.visibleFrame)
                window.setFrame(rescued, display: false)
            } else {
                let hostVisible = (window.screen ?? fallbackScreen)?.visibleFrame
                window.minSize = Self.clampedMinSize(for: Self.defaultMinSize, in: hostVisible)
            }
        }

        window.makeKeyAndOrderFront(nil)
        NSApp?.activate(ignoringOtherApps: true)
    }

    /// Hides the Maintenance window cleanly (used when transitioning into Stealth Interview Mode)
    /// without invoking `onWindowWillClose`.
    public func hide() {
        window.orderOut(nil)
    }

    /// Closes/orders out the Maintenance window without destroying the controller so re-opening
    /// works cleanly, notifying `onWindowWillClose` if the window was visible.
    public func close() {
        let wasVisible = window.isVisible
        window.orderOut(nil)
        if wasVisible {
            onWindowWillClose?()
        }
    }

    // MARK: - Frame Geometry Helpers

    /// Returns `true` when `frame` overlaps at least one connected screen's `visibleFrame`
    /// by at least `minimumOverlap` (default 80×80 pt) in both width and height.
    public static func isFrameAccessible(
        _ frame: CGRect,
        onVisibleFrames visibleFrames: [CGRect],
        minimumOverlap: CGSize = CGSize(width: 80, height: 80)
    ) -> Bool {
        let requiredWidth = min(max(minimumOverlap.width, 1), max(frame.width, 1))
        let requiredHeight = min(max(minimumOverlap.height, 1), max(frame.height, 1))
        return visibleFrames.contains { visible in
            guard visible.width > 0, visible.height > 0 else { return false }
            let overlap = visible.intersection(frame)
            guard !overlap.isNull else { return false }
            return overlap.width >= requiredWidth && overlap.height >= requiredHeight
        }
    }

    /// Computes a centered rescue frame when `currentFrame` no longer overlaps any connected
    /// screen's `visibleFrame` by at least `minimumOverlap` (e.g., after an external monitor
    /// was hot-unplugged). Returns `nil` when `currentFrame` is already accessible or when
    /// no connected displays are reported.
    public static func rescuedFrameIfOffScreen(
        currentFrame: CGRect,
        connectedVisibleFrames: [CGRect],
        preferredFallbackVisibleFrame: CGRect?,
        minimumOverlap: CGSize = CGSize(width: 80, height: 80)
    ) -> CGRect? {
        guard !connectedVisibleFrames.isEmpty else { return nil }
        if isFrameAccessible(
            currentFrame,
            onVisibleFrames: connectedVisibleFrames,
            minimumOverlap: minimumOverlap
        ) {
            return nil
        }
        let fallbackVisible = preferredFallbackVisibleFrame ?? connectedVisibleFrames.first
        return centeredFrame(for: currentFrame.size, in: fallbackVisible)
    }

    public static func clampedMinSize(for preferred: NSSize, in visibleFrame: CGRect?) -> NSSize {
        guard let visible = visibleFrame,
              visible.width > 0, visible.height > 0
        else {
            return preferred
        }
        return NSSize(
            width: min(preferred.width, visible.width),
            height: min(preferred.height, visible.height)
        )
    }

    public static func centeredFrame(for size: CGSize, in visibleFrame: CGRect?) -> CGRect {
        guard let visible = visibleFrame,
              visible.width > 0, visible.height > 0
        else {
            return CGRect(x: 140, y: 120, width: size.width, height: size.height)
        }
        let width = min(size.width, visible.width)
        let height = min(size.height, visible.height)
        let x = visible.midX - (width / 2.0)
        let y = visible.midY - (height / 2.0)
        return CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
    }

    private static func activeScreenForCursor() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        if let hovered = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) {
            return hovered
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private static func clampedMinSize(for preferred: NSSize) -> NSSize {
        clampedMinSize(for: preferred, in: activeScreenForCursor()?.visibleFrame)
    }

    private static func centeredFrame(for size: CGSize) -> CGRect {
        centeredFrame(for: size, in: activeScreenForCursor()?.visibleFrame)
    }
}
