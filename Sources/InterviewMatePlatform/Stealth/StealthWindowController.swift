import AppKit
import CoreGraphics
import Foundation
import InterviewMateCore
import os

/// Manages the single screen-share-invisible `StealthPanel`, hosting view, zero-Accessibility
/// hover-to-wake, smooth top-center eye-line morphing (`ambientDormant`, `ambientWhisper`,
/// `compactPill`, `standardHUD`, `wideDiff`), animated ghost-dim opacity, monitor-disconnect
/// re-clamping, fullscreen non-activating visibility, click-through state, key-input mode,
/// and instant 0ms panic-hide.
@MainActor
public final class StealthWindowController: StealthWindowControlling {
    public static let ambientDormantSize = CGSize(width: 236, height: 36)
    public static let ambientWhisperSize = CGSize(width: 560, height: 104)
    public static let compactPillSize = CGSize(width: 560, height: 48)
    public static let defaultStandardSize = CGSize(width: 780, height: 560)
    public static let wideDiffSize = CGSize(width: 1040, height: 620)
    public static let defaultScreenMargin: CGFloat = 20
    public static let topCenterTopInset: CGFloat = 8
    public static let defaultMorphAnimationDuration: TimeInterval = 0.20

    private final class ScreenObserverBox: @unchecked Sendable {
        struct State: @unchecked Sendable {
            var token: NSObjectProtocol?
        }

        let lock = OSAllocatedUnfairLock(initialState: State())

        func store(_ token: NSObjectProtocol) {
            let next = State(token: token)
            lock.withLock { $0 = next }
        }

        func remove() {
            let token: State = lock.withLock { state in
                let old = state
                state = State()
                return old
            }
            if let observer = token.token {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }

    private final class AnimationTaskBox: Sendable {
        struct State: Sendable {
            var frameTask: Task<Void, Never>?
            var opacityTask: Task<Void, Never>?
        }

        let lock = OSAllocatedUnfairLock(initialState: State())

        func replaceFrameTask(_ task: Task<Void, Never>?) {
            let previous = lock.withLock { state -> Task<Void, Never>? in
                let old = state.frameTask
                state.frameTask = task
                return old
            }
            previous?.cancel()
        }

        func replaceOpacityTask(_ task: Task<Void, Never>?) {
            let previous = lock.withLock { state -> Task<Void, Never>? in
                let old = state.opacityTask
                state.opacityTask = task
                return old
            }
            previous?.cancel()
        }

        func cancelAll() {
            let previous = lock.withLock { state -> State in
                let old = state
                state = State()
                return old
            }
            previous.frameTask?.cancel()
            previous.opacityTask?.cancel()
        }
    }

    public let panel: StealthPanel
    public private(set) var layoutPreset: StealthLayoutPreset = .standardHUD
    public private(set) var currentAnchor: StealthAnchorPreset = .topCenter

    public var currentAnchorPreset: StealthAnchorPreset {
        currentAnchor
    }

    public var onHoverChanged: (@MainActor (Bool) -> Void)? {
        didSet {
            panel.onHoverChanged = onHoverChanged
        }
    }

    public var isHovered: Bool {
        panel.isHovered
    }

    private weak var windowGuard: (any StealthWindowGuarding)?
    private var currentLevel: StealthPanelLevel
    private var lastStandardSize: CGSize
    private var pendingFrameTarget: (frame: CGRect, minSize: NSSize)?
    private var frameAnimationGeneration: UInt64 = 0
    private let screenObserverBox = ScreenObserverBox()
    private let animationTaskBox = AnimationTaskBox()

    internal var currentLastStandardSize: CGSize {
        lastStandardSize
    }

    public var isVisible: Bool {
        panel.isVisible
    }

    public var isClickThrough: Bool {
        panel.ignoresMouseEvents
    }

    public var panelOpacity: Double {
        Double(panel.alphaValue)
    }

    public var allowsKeyInput: Bool {
        panel.allowsKeyInput
    }

    public var panelFrame: CGRect {
        panel.frame
    }

    public var currentDisplayID: UInt32? {
        activeScreen()?.hardwareDisplayID
    }

    public init(
        initialSize: CGSize = StealthWindowController.defaultStandardSize,
        defaultOpacity: Double = 0.88,
        level: StealthPanelLevel = .floating,
        windowGuard: (any StealthWindowGuarding)? = nil
    ) {
        self.windowGuard = windowGuard
        self.currentLevel = level
        self.lastStandardSize = initialSize

        let initialRect = Self.defaultInitialFrame(size: initialSize, anchor: .topCenter)
        self.panel = StealthPanel(contentRect: initialRect, level: level)
        self.panel.alphaValue = CGFloat(Self.clampOpacity(defaultOpacity))
        let standardMin = Self.baseMinSize(for: .standardHUD)
        let initMin = NSSize(
            width: min(standardMin.width, initialSize.width),
            height: min(standardMin.height, initialSize.height)
        )
        if let visible = Self.preferredScreen()?.visibleFrame {
            self.panel.minSize = Self.clampedMinSize(initMin, in: visible)
        } else {
            self.panel.minSize = initMin
        }
        self.panel.enforceStealthAttributes()

        let token = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleScreenParametersChanged()
            }
        }
        self.screenObserverBox.store(token)
    }

    deinit {
        animationTaskBox.cancelAll()
        screenObserverBox.remove()
    }

    public func setContentView(_ view: NSView) {
        view.wantsLayer = true
        panel.setHostedContentView(view)
        panel.enforceStealthAttributes()
        windowGuard?.enforceAllWindows()
    }

    public func show() {
        if let app = NSApp, app.activationPolicy() != .accessory {
            app.setActivationPolicy(.accessory)
        }
        panel.enforceStealthAttributes()
        panel.applyPanelLevel(currentLevel)
        ensureFrameVisibleOnAnyScreen()
        windowGuard?.enforceAllWindows()

        if panel.allowsKeyInput {
            panel.orderFrontRegardless()
            panel.makeKey()
        } else {
            // Non-activating display so the HUD appears above fullscreen apps without stealing focus.
            panel.orderFrontRegardless()
        }
    }

    /// Clean 0ms panic-hide: immediately cancels any in-flight animations, resets hover state,
    /// drops key input, resigns key window status, orders out FIRST (0ms visually), and then
    /// settles any interrupted morph target off-screen so `minSize`/frame stay consistent.
    public func hide() {
        frameAnimationGeneration &+= 1
        animationTaskBox.cancelAll()
        panel.resetHoverState()
        panel.allowsKeyInput = false
        if panel.isKeyWindow {
            panel.resignKey()
        }
        panel.orderOut(nil)
        settlePendingFrameTargetIfNeeded(display: false)
    }

    public func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    public func setClickThrough(_ enabled: Bool) {
        panel.ignoresMouseEvents = enabled
        if enabled {
            panel.allowsKeyInput = false
            if panel.isKeyWindow {
                panel.resignKey()
            }
        }
    }

    public func setOpacity(_ opacity: Double) {
        setOpacity(opacity, animated: false, duration: 0)
    }

    public func setOpacity(_ opacity: Double, animated: Bool, duration: TimeInterval) {
        let clamped = Self.clampOpacity(opacity)
        panel.enforceStealthAttributes()

        let startAlpha = Double(panel.alphaValue)
        let effectiveDuration = duration.isFinite ? min(max(duration, 0), 2.0) : Self.defaultMorphAnimationDuration
        guard shouldAnimate(animated),
              effectiveDuration > 0,
              abs(startAlpha - clamped) > 0.0005
        else {
            animationTaskBox.replaceOpacityTask(nil)
            panel.alphaValue = CGFloat(clamped)
            panel.enforceStealthAttributes()
            return
        }

        let startTime = ProcessInfo.processInfo.systemUptime
        let frameIntervalNanos: UInt64 = 16_000_000
        let task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.panel.isVisible else { return }
                let elapsed = ProcessInfo.processInfo.systemUptime - startTime
                let progress = min(max(elapsed / effectiveDuration, 0.0), 1.0)

                if progress >= 1.0 {
                    self.panel.alphaValue = CGFloat(clamped)
                    _ = self.panel.enforceStealthAttributes()
                    return
                }

                let eased = Self.cubicEaseOut(progress)
                let nextAlpha = startAlpha + ((clamped - startAlpha) * eased)
                self.panel.alphaValue = CGFloat(nextAlpha)

                do {
                    try await Task.sleep(nanoseconds: frameIntervalNanos)
                } catch {
                    return
                }
            }
        }
        animationTaskBox.replaceOpacityTask(task)
    }

    public func setAllowsKeyInput(_ allowed: Bool) {
        if allowed && panel.ignoresMouseEvents {
            panel.ignoresMouseEvents = false
        }
        panel.allowsKeyInput = allowed
        if allowed {
            if panel.isVisible {
                panel.orderFrontRegardless()
                panel.makeKey()
            }
        } else if panel.isKeyWindow {
            panel.resignKey()
        }
    }

    public func setPanelLevel(_ level: StealthPanelLevel) {
        currentLevel = level
        panel.applyPanelLevel(level)
        panel.enforceStealthAttributes()
    }

    public func moveBy(dx: CGFloat, dy: CGFloat) {
        frameAnimationGeneration &+= 1
        animationTaskBox.replaceFrameTask(nil)
        settlePendingFrameTargetIfNeeded(display: false)
        let updatedOrigin = CGPoint(
            x: panel.frame.origin.x + dx,
            y: panel.frame.origin.y + dy
        )
        panel.setFrameOrigin(updatedOrigin)
    }

    /// Keyboard-driven nudge (works even during click-through mode), clamped strictly
    /// inside the active screen's `visibleFrame` — also shrinking frame if display narrowed.
    public func nudge(dx: CGFloat, dy: CGFloat) {
        frameAnimationGeneration &+= 1
        animationTaskBox.replaceFrameTask(nil)
        settlePendingFrameTargetIfNeeded(display: false)
        let candidate = panel.frame.offsetBy(dx: dx, dy: dy)
        if let visible = activeVisibleFrame() {
            let clamped = Self.clampedFrame(candidate, in: visible)
            if clamped.size != panel.frame.size {
                panel.minSize = Self.clampedMinSize(Self.baseMinSize(for: layoutPreset), in: visible)
                panel.setFrame(clamped, display: panel.isVisible, animate: false)
            } else {
                panel.setFrameOrigin(clamped.origin)
            }
        } else {
            panel.setFrameOrigin(candidate.origin)
        }
    }

    /// Cycles HUD snap position through `.topCenter -> .topRight -> .topLeft -> .bottomRight -> .center`
    /// cleanly inside `NSScreen.visibleFrame`.
    @discardableResult
    public func cycleAnchorPreset() -> StealthAnchorPreset {
        let nextAnchor: StealthAnchorPreset
        switch currentAnchor {
        case .topCenter:
            nextAnchor = .topRight
        case .topRight:
            nextAnchor = .topLeft
        case .topLeft:
            nextAnchor = .bottomRight
        case .bottomRight:
            nextAnchor = .center
        case .center:
            nextAnchor = .topCenter
        }
        setAnchorPreset(nextAnchor, animated: false)
        return nextAnchor
    }

    /// Snaps the panel to `preset` inside the active screen's `visibleFrame`, with optional
    /// Reduce-Motion-aware smooth `0.20s` ease-out animation.
    public func setAnchorPreset(_ preset: StealthAnchorPreset, animated: Bool) {
        currentAnchor = preset

        if let visible = activeVisibleFrame() {
            let targetMin = Self.clampedMinSize(Self.baseMinSize(for: layoutPreset), in: visible)
            // Mid-morph, `panel.frame` is an interpolated intermediate size; snap using the
            // in-flight target size so the layout preset's final dimensions are preserved.
            let referenceSize = pendingFrameTarget?.frame.size ?? panel.frame.size
            let snapped = Self.anchoredFrame(
                for: preset,
                size: referenceSize,
                in: visible,
                margin: Self.defaultScreenMargin
            )
            applyFrame(snapped, targetMinSize: targetMin, animated: animated)
        } else {
            panel.enforceStealthAttributes()
        }
    }

    /// Switches between `.ambientDormant`, `.ambientWhisper`, `.compactPill`, `.standardHUD`,
    /// and `.wideDiff` instantaneously (no animation).
    public func setLayoutPreset(_ preset: StealthLayoutPreset) {
        setLayoutPreset(preset, animated: false)
    }

    /// Switches between `.ambientDormant` (`236×36`), `.ambientWhisper` (`560×104`),
    /// `.compactPill` (`560×48`), `.standardHUD` (`780×560`, restoring last standard size),
    /// and `.wideDiff` (`1040×620`), clamping `panel.minSize` to narrow displays before resizing,
    /// keeping `midX` and `maxY` pinned for top-center / ambient morphs, and animating smoothly
    /// when `animated == true` (honoring Reduce Motion).
    public func setLayoutPreset(_ preset: StealthLayoutPreset, animated: Bool) {
        let previousPreset = layoutPreset
        // Only capture `lastStandardSize` when steady (no mid-morph animation in flight)
        // so rapid double-tapping `⌥⇧Z` never corrupts the saved expanded HUD dimensions.
        if previousPreset == .standardHUD && preset != .standardHUD && pendingFrameTarget == nil {
            let currentSize = panel.frame.size
            if currentSize.width >= 380 && currentSize.height >= 280 {
                lastStandardSize = currentSize
            }
        }

        let presetMin = Self.baseMinSize(for: preset)
        let targetSize = targetSize(for: preset)

        let visible = activeVisibleFrame()
        let targetMinSize: NSSize
        if let visible {
            targetMinSize = Self.clampedMinSize(presetMin, in: visible)
        } else {
            targetMinSize = presetMin
        }

        let referenceFrame = pendingFrameTarget?.frame ?? panel.frame
        let finalFrame = Self.morphedFrame(
            from: referenceFrame,
            targetSize: targetSize,
            anchor: currentAnchor,
            in: visible
        )

        layoutPreset = preset
        applyFrame(finalFrame, targetMinSize: targetMinSize, animated: animated)
    }

    public func availableDisplays() -> [DisplayDescriptor] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.hardwareDisplayID else { return nil }
            let cgID = CGDirectDisplayID(id)
            return DisplayDescriptor(
                id: id,
                name: Self.displayName(for: screen, displayID: id),
                width: Int(screen.frame.width.rounded()),
                height: Int(screen.frame.height.rounded()),
                scaleFactor: Double(screen.backingScaleFactor),
                isPrimary: CGDisplayIsMain(cgID) != 0,
                isBuiltIn: CGDisplayIsBuiltin(cgID) != 0
            )
        }
    }

    @discardableResult
    public func moveToNextDisplay() -> DisplayDescriptor? {
        let screenPairs: [(screen: NSScreen, descriptor: DisplayDescriptor)] = NSScreen.screens.compactMap { screen in
            guard let id = screen.hardwareDisplayID else { return nil }
            let cgID = CGDirectDisplayID(id)
            let descriptor = DisplayDescriptor(
                id: id,
                name: Self.displayName(for: screen, displayID: id),
                width: Int(screen.frame.width.rounded()),
                height: Int(screen.frame.height.rounded()),
                scaleFactor: Double(screen.backingScaleFactor),
                isPrimary: CGDisplayIsMain(cgID) != 0,
                isBuiltIn: CGDisplayIsBuiltin(cgID) != 0
            )
            return (screen, descriptor)
        }

        let descriptors = screenPairs.map(\.descriptor)
        guard let nextIndex = Self.nextDisplayIndex(currentDisplayID: currentDisplayID, in: descriptors),
              nextIndex < screenPairs.count
        else {
            return nil
        }

        let target = screenPairs[nextIndex]
        movePanel(to: target.screen)
        return target.descriptor
    }

    public func moveToDisplay(mode: DisplaySelectionMode) {
        let screens = NSScreen.screens
        let descriptors = availableDisplays()
        guard !screens.isEmpty, !descriptors.isEmpty else { return }

        let activeDisplayID = Self.activeWorkingDisplayID()
        let primaryDisplayID = UInt32(CGMainDisplayID())
        guard let targetID = Self.resolveTargetDisplayID(
            mode: mode,
            availableDisplays: descriptors,
            activeDisplayID: activeDisplayID,
            primaryDisplayID: primaryDisplayID
        ) else {
            return
        }

        if let targetScreen = screens.first(where: { $0.hardwareDisplayID == targetID }) {
            movePanel(to: targetScreen)
        } else if let fallbackScreen = screens.first {
            movePanel(to: fallbackScreen)
        }
    }

    private func movePanel(to screen: NSScreen) {
        frameAnimationGeneration &+= 1
        animationTaskBox.replaceFrameTask(nil)
        pendingFrameTarget = nil
        let visible = screen.visibleFrame
        let presetMin = Self.baseMinSize(for: layoutPreset)
        panel.minSize = Self.clampedMinSize(presetMin, in: visible)

        let targetSize: CGSize
        switch layoutPreset {
        case .ambientDormant:
            targetSize = Self.ambientDormantSize
        case .ambientWhisper:
            targetSize = Self.ambientWhisperSize
        case .compactPill:
            targetSize = Self.compactPillSize
        case .standardHUD:
            targetSize = lastStandardSize
        case .wideDiff:
            targetSize = Self.wideDiffSize
        }

        let frame = Self.anchoredFrame(
            for: currentAnchor,
            size: targetSize,
            in: visible,
            margin: Self.defaultScreenMargin
        )
        panel.setFrame(frame, display: panel.isVisible, animate: false)
        panel.enforceStealthAttributes()
    }

    // MARK: - Pure Frame & Multi-Display Geometry (Testable)

    /// Deterministically computes the next display index (wrapping around) for `⌥⇧M`.
    public static func nextDisplayIndex(
        currentDisplayID: UInt32?,
        in displays: [DisplayDescriptor]
    ) -> Int? {
        guard !displays.isEmpty else { return nil }
        guard let currentDisplayID,
              let idx = displays.firstIndex(where: { $0.id == currentDisplayID })
        else {
            return 0
        }
        return (idx + 1) % displays.count
    }

    /// Deterministically resolves the target display ID for `DisplaySelectionMode`,
    /// handling hot-unplug fallback cleanly when a pinned `.specific` display is gone.
    public static func resolveTargetDisplayID(
        mode: DisplaySelectionMode,
        availableDisplays: [DisplayDescriptor],
        activeDisplayID: UInt32?,
        primaryDisplayID: UInt32?
    ) -> UInt32? {
        guard !availableDisplays.isEmpty else { return nil }

        let fallbackPrimary = availableDisplays.first(where: \.isPrimary)?.id
            ?? (primaryDisplayID.flatMap { id in availableDisplays.contains(where: { $0.id == id }) ? id : nil })
            ?? availableDisplays.first?.id

        switch mode {
        case .followActive:
            if let activeDisplayID, availableDisplays.contains(where: { $0.id == activeDisplayID }) {
                return activeDisplayID
            }
            return fallbackPrimary
        case .primaryDisplay:
            return fallbackPrimary
        case .specific(let requestedID):
            if availableDisplays.contains(where: { $0.id == requestedID }) {
                return requestedID
            }
            // Hot-unplug rescue: cleanly fall back to primary display.
            return fallbackPrimary
        }
    }

    public static func baseMinSize(for preset: StealthLayoutPreset) -> NSSize {
        switch preset {
        case .ambientDormant:
            return NSSize(width: 196, height: 34)
        case .ambientWhisper:
            return NSSize(width: 360, height: 74)
        case .compactPill:
            return NSSize(width: 420, height: 44)
        case .standardHUD:
            return NSSize(width: 560, height: 380)
        case .wideDiff:
            return NSSize(width: 680, height: 340)
        }
    }

    /// Computes the morphed frame when transitioning from `currentFrame` to `targetSize` while
    /// keeping horizontal center (`midX`) and top edge (`maxY`) pinned directly below the webcam,
    /// restoring the clean `8pt` top inset after collapsing from a vertically clamped tall preset
    /// on short screens, and clamping strictly inside `visibleFrame`.
    public static func topCenterMorphFrame(
        from currentFrame: CGRect,
        targetSize: CGSize,
        in visibleFrame: CGRect?,
        respectTopInset: Bool = true
    ) -> CGRect {
        let proposedWidth: CGFloat
        let proposedHeight: CGFloat
        if let visibleFrame, visibleFrame.width > 0, visibleFrame.height > 0 {
            proposedWidth = min(targetSize.width, visibleFrame.width)
            proposedHeight = min(targetSize.height, visibleFrame.height)
        } else {
            proposedWidth = targetSize.width
            proposedHeight = targetSize.height
        }

        var anchoredMaxY = currentFrame.maxY
        if respectTopInset,
           let visibleFrame,
           visibleFrame.width > 0,
           visibleFrame.height > 0
        {
            let preferredMaxY = visibleFrame.maxY - Self.topCenterTopInset
            if anchoredMaxY > preferredMaxY && (preferredMaxY - proposedHeight) >= visibleFrame.minY {
                anchoredMaxY = preferredMaxY
            }
        }

        let proposed = CGRect(
            x: (currentFrame.midX - (proposedWidth / 2.0)).rounded(),
            y: (anchoredMaxY - proposedHeight).rounded(),
            width: proposedWidth,
            height: proposedHeight
        )

        guard let visibleFrame, visibleFrame.width > 0, visibleFrame.height > 0 else {
            return proposed
        }
        return clampedFrame(proposed, in: visibleFrame)
    }

    /// Deterministically computes the morphed frame for any `StealthAnchorPreset`:
    /// - `.topCenter` / `.center`: keeps `midX` and `maxY` pinned (preserving `8pt` top inset for `.topCenter`).
    /// - `.topLeft`: preserves `minX` and `maxY`.
    /// - `.topRight` / `.bottomRight`: preserves `maxX` and `maxY`.
    public static func morphedFrame(
        from currentFrame: CGRect,
        targetSize: CGSize,
        anchor: StealthAnchorPreset,
        in visibleFrame: CGRect?
    ) -> CGRect {
        let useTopCenterMorph = (anchor == .topCenter || anchor == .center)
        if useTopCenterMorph {
            return topCenterMorphFrame(
                from: currentFrame,
                targetSize: targetSize,
                in: visibleFrame,
                respectTopInset: anchor == .topCenter
            )
        }

        let proposedWidth: CGFloat
        let proposedHeight: CGFloat
        if let visibleFrame, visibleFrame.width > 0, visibleFrame.height > 0 {
            proposedWidth = min(targetSize.width, visibleFrame.width)
            proposedHeight = min(targetSize.height, visibleFrame.height)
        } else {
            proposedWidth = targetSize.width
            proposedHeight = targetSize.height
        }

        let proposedOriginX: CGFloat
        switch anchor {
        case .topRight, .bottomRight:
            proposedOriginX = (currentFrame.maxX - proposedWidth).rounded()
        case .topLeft:
            proposedOriginX = currentFrame.minX.rounded()
        case .topCenter, .center:
            proposedOriginX = (currentFrame.midX - (proposedWidth / 2.0)).rounded()
        }

        let proposedOriginY = (currentFrame.maxY - proposedHeight).rounded()
        let proposedFrame = CGRect(
            x: proposedOriginX,
            y: proposedOriginY,
            width: proposedWidth,
            height: proposedHeight
        )
        guard let visibleFrame, visibleFrame.width > 0, visibleFrame.height > 0 else {
            return proposedFrame
        }
        return clampedFrame(proposedFrame, in: visibleFrame)
    }

    /// Clamps a layout preset's `minSize` so narrow/small displays never cause AppKit
    /// to reject a clamped `setFrame` resize.
    public static func clampedMinSize(_ presetMin: NSSize, in visibleFrame: CGRect) -> NSSize {
        guard visibleFrame.width > 0, visibleFrame.height > 0 else {
            return presetMin
        }
        return NSSize(
            width: min(presetMin.width, visibleFrame.width),
            height: min(presetMin.height, visibleFrame.height)
        )
    }

    public static func clampedFrame(_ frame: CGRect, in visibleFrame: CGRect) -> CGRect {
        guard visibleFrame.width > 0, visibleFrame.height > 0 else {
            return frame
        }

        let clampedWidth = min(frame.width, visibleFrame.width)
        let clampedHeight = min(frame.height, visibleFrame.height)

        let minX = visibleFrame.minX
        let maxX = max(minX, visibleFrame.maxX - clampedWidth)
        let minY = visibleFrame.minY
        let maxY = max(minY, visibleFrame.maxY - clampedHeight)

        let clampedX = min(max(frame.origin.x, minX), maxX)
        let clampedY = min(max(frame.origin.y, minY), maxY)

        return CGRect(x: clampedX, y: clampedY, width: clampedWidth, height: clampedHeight)
    }

    public static func anchoredFrame(
        for anchor: StealthAnchorPreset,
        size: CGSize,
        in visibleFrame: CGRect,
        margin: CGFloat = StealthWindowController.defaultScreenMargin
    ) -> CGRect {
        guard visibleFrame.width > 0, visibleFrame.height > 0 else {
            return CGRect(origin: CGPoint(x: margin, y: margin), size: size)
        }

        let horizontalInset: CGFloat = (anchor == .topCenter) ? min(margin, Self.topCenterTopInset) : margin
        let verticalInset: CGFloat = (anchor == .topCenter) ? Self.topCenterTopInset : margin
        let maxUsableWidth = min(visibleFrame.width, max(120, visibleFrame.width - horizontalInset * 2))
        let maxUsableHeight = min(visibleFrame.height, max(34, visibleFrame.height - verticalInset * 2))
        let width = min(size.width, maxUsableWidth)
        let height = min(size.height, maxUsableHeight)

        let origin: CGPoint
        switch anchor {
        case .topCenter:
            origin = CGPoint(
                x: (visibleFrame.midX - (width / 2.0)).rounded(),
                y: (visibleFrame.maxY - height - Self.topCenterTopInset).rounded()
            )
        case .topRight:
            origin = CGPoint(
                x: visibleFrame.maxX - width - margin,
                y: visibleFrame.maxY - height - margin
            )
        case .topLeft:
            origin = CGPoint(
                x: visibleFrame.minX + margin,
                y: visibleFrame.maxY - height - margin
            )
        case .bottomRight:
            origin = CGPoint(
                x: visibleFrame.maxX - width - margin,
                y: visibleFrame.minY + margin
            )
        case .center:
            origin = CGPoint(
                x: visibleFrame.midX - (width / 2.0),
                y: visibleFrame.midY - (height / 2.0)
            )
        }

        return clampedFrame(CGRect(origin: origin, size: CGSize(width: width, height: height)), in: visibleFrame)
    }

    // MARK: - Positioning, Animation & Monitor-Disconnect Helpers

    private func targetSize(for preset: StealthLayoutPreset) -> CGSize {
        switch preset {
        case .ambientDormant:
            return Self.ambientDormantSize
        case .ambientWhisper:
            return Self.ambientWhisperSize
        case .compactPill:
            return Self.compactPillSize
        case .standardHUD:
            return lastStandardSize
        case .wideDiff:
            return Self.wideDiffSize
        }
    }

    private func shouldAnimate(_ requested: Bool) -> Bool {
        requested && panel.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func settlePendingFrameTargetIfNeeded(display: Bool) {
        guard let target = pendingFrameTarget else { return }
        pendingFrameTarget = nil
        panel.minSize = target.minSize
        panel.setFrame(target.frame, display: display, animate: false)
        panel.enforceStealthAttributes()
    }

    private func applyFrame(
        _ finalFrame: CGRect,
        targetMinSize: NSSize,
        animated: Bool
    ) {
        panel.enforceStealthAttributes()
        frameAnimationGeneration &+= 1
        let generation = frameAnimationGeneration

        let startFrame = panel.frame
        let isEffectivelyUnchanged =
            abs(startFrame.origin.x - finalFrame.origin.x) < 0.5 &&
            abs(startFrame.origin.y - finalFrame.origin.y) < 0.5 &&
            abs(startFrame.width - finalFrame.width) < 0.5 &&
            abs(startFrame.height - finalFrame.height) < 0.5

        guard shouldAnimate(animated), !isEffectivelyUnchanged else {
            animationTaskBox.replaceFrameTask(nil)
            pendingFrameTarget = nil
            panel.minSize = targetMinSize
            panel.setFrame(finalFrame, display: panel.isVisible, animate: false)
            panel.enforceStealthAttributes()
            return
        }

        pendingFrameTarget = (frame: finalFrame, minSize: targetMinSize)

        // Allow smooth interpolation when expanding from a smaller preset (e.g., 236x36 -> 780x560)
        // by temporarily permitting minSize down to `startFrame`, restoring exact `targetMinSize` on finish.
        panel.minSize = NSSize(
            width: min(startFrame.width, targetMinSize.width),
            height: min(startFrame.height, targetMinSize.height)
        )

        let duration = Self.defaultMorphAnimationDuration
        let startTime = ProcessInfo.processInfo.systemUptime
        let frameIntervalNanos: UInt64 = 16_000_000
        let task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.frameAnimationGeneration == generation else { return }
                if !self.panel.isVisible {
                    self.settlePendingFrameTargetIfNeeded(display: false)
                    return
                }

                let elapsed = ProcessInfo.processInfo.systemUptime - startTime
                let progress = min(max(elapsed / duration, 0.0), 1.0)

                if progress >= 1.0 {
                    self.pendingFrameTarget = nil
                    self.panel.minSize = targetMinSize
                    self.panel.setFrame(finalFrame, display: true, animate: false)
                    _ = self.panel.enforceStealthAttributes()
                    return
                }

                let eased = Self.cubicEaseOut(progress)
                let lerped = Self.interpolatedRect(from: startFrame, to: finalFrame, progress: eased)
                self.panel.setFrame(lerped, display: true, animate: false)

                do {
                    try await Task.sleep(nanoseconds: frameIntervalNanos)
                } catch {
                    return
                }
            }
        }
        animationTaskBox.replaceFrameTask(task)
    }

    private static func cubicEaseOut(_ t: Double) -> Double {
        let clamped = min(max(t, 0.0), 1.0)
        let inv = 1.0 - clamped
        return 1.0 - (inv * inv * inv)
    }

    private static func interpolatedRect(from start: CGRect, to end: CGRect, progress: Double) -> CGRect {
        let p = CGFloat(progress)
        return CGRect(
            x: start.origin.x + ((end.origin.x - start.origin.x) * p),
            y: start.origin.y + ((end.origin.y - start.origin.y) * p),
            width: start.width + ((end.width - start.width) * p),
            height: start.height + ((end.height - start.height) * p)
        )
    }

    internal func handleScreenParametersChanged() {
        guard panel.isVisible else { return }
        frameAnimationGeneration &+= 1
        animationTaskBox.replaceFrameTask(nil)
        // Snap any interrupted morph to its target frame + minSize before re-clamping so the
        // panel never freezes at an interpolated mid-morph size with a relaxed minSize.
        settlePendingFrameTargetIfNeeded(display: true)
        ensureFrameVisibleOnAnyScreen()
        if let visible = activeVisibleFrame() {
            panel.minSize = Self.clampedMinSize(Self.baseMinSize(for: layoutPreset), in: visible)
            let clamped = Self.clampedFrame(panel.frame, in: visible)
            if clamped != panel.frame {
                panel.setFrame(clamped, display: true, animate: false)
            }
        }
    }

    private static func clampOpacity(_ opacity: Double) -> Double {
        let safe = opacity.isFinite ? opacity : 0.88
        return min(max(safe, 0.2), 1.0)
    }

    private static func defaultInitialFrame(size: CGSize, anchor: StealthAnchorPreset) -> CGRect {
        guard let visible = preferredScreen()?.visibleFrame else {
            return CGRect(x: 120, y: 120, width: size.width, height: size.height)
        }
        return anchoredFrame(for: anchor, size: size, in: visible, margin: defaultScreenMargin)
    }

    private func activeScreen() -> NSScreen? {
        if let panelScreen = panel.screen {
            return panelScreen
        }
        if let overlapping = NSScreen.screens.max(by: { lhs, rhs in
            let lArea = lhs.frame.intersection(panel.frame)
            let rArea = rhs.frame.intersection(panel.frame)
            let lSize = lArea.isNull ? 0 : (lArea.width * lArea.height)
            let rSize = rArea.isNull ? 0 : (rArea.width * rArea.height)
            return lSize < rSize
        }), !overlapping.frame.intersection(panel.frame).isNull {
            return overlapping
        }
        return Self.preferredScreen()
    }

    private func activeVisibleFrame() -> CGRect? {
        activeScreen()?.visibleFrame
    }

    private static func displayName(for screen: NSScreen, displayID: UInt32) -> String {
        let trimmed = screen.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Display \(displayID)" : trimmed
    }

    private static func activeWorkingDisplayID() -> UInt32? {
        if let hovered = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }),
           let id = hovered.hardwareDisplayID
        {
            return id
        }
        return (NSScreen.main ?? NSScreen.screens.first)?.hardwareDisplayID
    }

    private static func preferredScreen() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        if let hovered = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) {
            return hovered
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func ensureFrameVisibleOnAnyScreen() {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        let currentFrame = panel.frame
        let requiredWidth = min(CGFloat(60), max(currentFrame.width, 1))
        let requiredHeight = min(CGFloat(40), max(currentFrame.height, 1))
        let isPartiallyVisible = screens.contains { screen in
            let overlap = screen.visibleFrame.intersection(currentFrame)
            return !overlap.isNull && overlap.width >= requiredWidth && overlap.height >= requiredHeight
        }
        guard !isPartiallyVisible else { return }

        if let visible = Self.preferredScreen()?.visibleFrame {
            panel.minSize = Self.clampedMinSize(Self.baseMinSize(for: layoutPreset), in: visible)
            let repositioned = Self.anchoredFrame(for: currentAnchor, size: currentFrame.size, in: visible)
            panel.setFrame(repositioned, display: panel.isVisible, animate: false)
        }
    }
}
