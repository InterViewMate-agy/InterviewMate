import AppKit
import Foundation

/// Lightweight `@MainActor` tracking container hosted as `StealthPanel`'s root `contentView`.
/// Uses AppKit `NSTrackingArea` with `.activeAlways` + `.inVisibleRect` so hover-to-wake works
/// natively on a borderless non-activating `NSPanel` with **zero Accessibility permission**.
@MainActor
public final class StealthHoverTrackingView: NSView {
    public var onHoverChanged: (@MainActor (Bool) -> Void)?
    public private(set) var isHovered: Bool = false
    public private(set) weak var hostedContentView: NSView?
    internal private(set) var enteredViaMouseEvent: Bool = false
    internal var mouseLocationProvider: @MainActor () -> NSPoint = { NSEvent.mouseLocation }

    /// When `true` (e.g., while `ignoresMouseEvents == true`), mouse-enter events are suppressed
    /// and any active hover state is immediately cleared to `false`.
    public var suppressesHoverEvents: Bool = false {
        didSet {
            if suppressesHoverEvents {
                resetHoverStateIfNeeded()
            }
        }
    }

    private var hoverTrackingArea: NSTrackingArea?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        self.wantsLayer = true
        self.autoresizingMask = [.width, .height]
        updateTrackingAreas()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported for StealthHoverTrackingView")
    }

    public override var isOpaque: Bool {
        false
    }

    public func setHostedView(_ view: NSView) {
        if hostedContentView === view {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            return
        }
        hostedContentView?.removeFromSuperview()
        view.wantsLayer = true
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
        hostedContentView = view
    }

    public override func layout() {
        super.layout()
        if let hosted = hostedContentView, hosted.frame != bounds {
            hosted.frame = bounds
        }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }

        let canTrack = (window != nil)
            && (window?.isVisible == true)
            && !suppressesHoverEvents
            && (window?.ignoresMouseEvents == false)

        let pointerInside = canTrack ? isPointerCurrentlyInsideVisibleRect() : false
        if enteredViaMouseEvent && isHovered && !pointerInside {
            resetHoverStateIfNeeded()
        }

        var options: NSTrackingArea.Options = [
            .mouseEnteredAndExited,
            .activeAlways,
            .inVisibleRect,
        ]
        if canTrack && (isHovered || pointerInside) {
            // Preserve AppKit's inside state across 60fps morph resizes so `mouseExited` is always delivered.
            options.insert(.assumeInside)
        }

        let area = NSTrackingArea(
            rect: .zero,
            options: options,
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    public override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        handleMouseEnteredEvent()
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        enteredViaMouseEvent = false
        updateHoverState(false)
    }

    /// Processes a real pointer-entered event (also exposed internally for deterministic unit tests).
    internal func handleMouseEnteredEvent() {
        guard !suppressesHoverEvents,
              let window,
              window.isVisible,
              !window.ignoresMouseEvents
        else {
            resetHoverStateIfNeeded()
            return
        }
        enteredViaMouseEvent = true
        updateHoverState(true)
    }

    /// Programmatically updates hover state (used internally by mouse events and in unit tests).
    public func updateHoverState(_ hovered: Bool) {
        let effective = suppressesHoverEvents ? false : hovered
        if !effective {
            enteredViaMouseEvent = false
        }
        guard effective != isHovered else { return }
        isHovered = effective
        onHoverChanged?(effective)
    }

    /// Immediately clears hover state to `false` if currently hovered.
    public func resetHoverStateIfNeeded() {
        enteredViaMouseEvent = false
        guard isHovered else { return }
        isHovered = false
        onHoverChanged?(false)
    }

    private func isPointerCurrentlyInsideVisibleRect() -> Bool {
        guard let window,
              window.isVisible,
              !suppressesHoverEvents,
              !window.ignoresMouseEvents
        else {
            return false
        }
        let screenPoint = mouseLocationProvider()
        let windowPoint = window.convertPoint(fromScreen: screenPoint)
        let localPoint = convert(windowPoint, from: nil)
        return visibleRect.contains(localPoint)
    }
}

/// Floating, borderless, non-activating panel hardened against macOS screen capture,
/// screen-sharing (Zoom, Google Meet, Microsoft Teams, Slack, Discord, OBS,
/// ScreenCaptureKit, and macOS screenshots), Mission Control / Exposé thumbnails,
/// and WindowServer shadow backing layers.
@MainActor
public final class StealthPanel: NSPanel {
    public static let stealthCollectionBehavior: NSWindow.CollectionBehavior = [
        .canJoinAllSpaces,
        .fullScreenAuxiliary,
        .transient,
        .ignoresCycle,
        .canJoinAllApplications,
    ]

    /// Controls whether the panel can temporarily become the key window for text input.
    /// Defaults to `false` so the HUD never steals focus passively during an interview.
    public var allowsKeyInput: Bool = false

    /// Root hover-tracking container view hosting the HUD content (`NSHostingView` / `NSVisualEffectView`).
    public let hoverTrackingView: StealthHoverTrackingView

    /// Fires when the cursor enters (`true`) or leaves (`false`) the panel bounds.
    /// Automatically suppressed and reset to `false` when `ignoresMouseEvents == true` or `orderOut` hides the panel.
    public var onHoverChanged: (@MainActor (Bool) -> Void)? {
        get { hoverTrackingView.onHoverChanged }
        set { hoverTrackingView.onHoverChanged = newValue }
    }

    public var isHovered: Bool {
        hoverTrackingView.isHovered
    }

    public var hostedContentView: NSView? {
        hoverTrackingView.hostedContentView
    }

    private var desiredLevel: StealthPanelLevel

    public init(
        contentRect: CGRect,
        level: StealthPanelLevel = .floating
    ) {
        self.desiredLevel = level
        self.hoverTrackingView = StealthHoverTrackingView(
            frame: NSRect(origin: .zero, size: contentRect.size)
        )
        // `defer: true` ensures AppKit does NOT materialize a WindowServer CGSWindow
        // until after `sharingType = .none`, `.transient`, and `hasShadow = false` are applied.
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )

        self.minSize = NSSize(width: 196, height: 34)
        self.maxSize = NSSize(width: 1400, height: 1100)
        self.isMovableByWindowBackground = true
        self.isReleasedWhenClosed = false
        self.titleVisibility = .hidden
        self.titlebarAppearsTransparent = true
        self.animationBehavior = .none
        super.contentView = self.hoverTrackingView

        enforceStealthAttributes()
    }

    /// Installs `view` inside `hoverTrackingView` so hover tracking stays active across all
    /// panel morphs and surface styles (including `NSVisualEffectView` `.hudWindow`).
    public func setHostedContentView(_ view: NSView) {
        if super.contentView !== hoverTrackingView {
            hoverTrackingView.frame = NSRect(origin: .zero, size: frame.size)
            super.contentView = hoverTrackingView
        }
        hoverTrackingView.setHostedView(view)
        enforceStealthAttributes()
    }

    public func resetHoverState() {
        hoverTrackingView.resetHoverStateIfNeeded()
    }

    /// Hard-lock `sharingType` to `.none` (`NSWindowSharingNone = 0`) so no caller
    /// or AppKit lifecycle transition can accidentally expose this panel to screen capture.
    public override var sharingType: NSWindow.SharingType {
        get { super.sharingType }
        set {
            if super.sharingType != .none {
                super.sharingType = .none
            }
        }
    }

    /// Suppress and clear hover state whenever click-through (`ignoresMouseEvents`) is active.
    public override var ignoresMouseEvents: Bool {
        get { super.ignoresMouseEvents }
        set {
            super.ignoresMouseEvents = newValue
            hoverTrackingView.suppressesHoverEvents = newValue
        }
    }

    /// Immediately clear hover state whenever the panel is hidden/ordered out.
    public override func orderOut(_ sender: Any?) {
        hoverTrackingView.resetHoverStateIfNeeded()
        super.orderOut(sender)
    }

    /// Never become the main window so the active interview/IDE window retains focus.
    public override var canBecomeMain: Bool {
        false
    }

    /// Only accept key-window status when explicitly enabled for inline text editing.
    public override var canBecomeKey: Bool {
        allowsKeyInput
    }

    public static func windowLevel(for panelLevel: StealthPanelLevel) -> NSWindow.Level {
        switch panelLevel {
        case .floating:
            return .floating
        case .statusBar:
            return .statusBar
        }
    }

    public func applyPanelLevel(_ panelLevel: StealthPanelLevel) {
        desiredLevel = panelLevel
        // Note: setting `isFloatingPanel = true` in AppKit resets `level` to `.floating`,
        // so always assign `level` AFTER `isFloatingPanel`.
        if !self.isFloatingPanel {
            self.isFloatingPanel = true
        }
        let targetLevel = Self.windowLevel(for: panelLevel)
        if self.level != targetLevel {
            self.level = targetLevel
        }
    }

    /// Re-applies all critical stealth, Mission Control invisibility (`.transient`),
    /// shadow elimination (`hasShadow = false`), and fullscreen overlay flags while
    /// preserving `desiredLevel`. Every write is conditional on actual drift so steady-state
    /// enforcement incurs zero WindowServer IPC.
    /// Returns `true` if any attribute drifted and required repair.
    @discardableResult
    public func enforceStealthAttributes() -> Bool {
        var didRepair = false

        if super.sharingType != .none {
            super.sharingType = .none
            didRepair = true
        }
        // CRITICAL: Never combine `.transient` with `.stationary` or `.managed`
        // (AppKit asserts mutual exclusivity). `.transient` hides the panel from
        // Mission Control and Exposé while staying above fullscreen spaces.
        if self.collectionBehavior != Self.stealthCollectionBehavior {
            self.collectionBehavior = Self.stealthCollectionBehavior
            didRepair = true
        }
        if !self.isFloatingPanel {
            self.isFloatingPanel = true
            didRepair = true
        }
        let targetLevel = Self.windowLevel(for: desiredLevel)
        if self.level != targetLevel {
            self.level = targetLevel
            didRepair = true
        }
        if self.hidesOnDeactivate {
            self.hidesOnDeactivate = false
            didRepair = true
        }
        if self.isOpaque {
            self.isOpaque = false
            didRepair = true
        }
        if self.backgroundColor != .clear {
            self.backgroundColor = .clear
            didRepair = true
        }
        if self.hasShadow {
            self.hasShadow = false
            didRepair = true
        }

        return didRepair
    }
}
