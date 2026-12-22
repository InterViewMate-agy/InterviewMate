import AppKit
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit
import os

/// Defense-in-depth window monitor that forces `sharingType = .none` on every `NSWindow`
/// owned by the process and provides live WindowServer + optional visual self-auditing.
@MainActor
public final class StealthWindowGuard: StealthWindowGuarding {
    private final class ObserverBag: @unchecked Sendable {
        struct State: @unchecked Sendable {
            var windowsKVO: NSKeyValueObservation?
            var notificationTokens: [NSObjectProtocol] = []
            var isRunning: Bool = false
        }

        let lock = OSAllocatedUnfairLock(initialState: State())

        func store(_ nextState: State) {
            lock.withLock { state in
                state = nextState
            }
        }

        func invalidateAll() {
            let snapshot: State = lock.withLock { state in
                let prev = state
                state = State()
                return prev
            }
            for token in snapshot.notificationTokens {
                NotificationCenter.default.removeObserver(token)
            }
            if let kvo = snapshot.windowsKVO {
                if Thread.isMainThread {
                    kvo.invalidate()
                } else {
                    // NSApp KVO teardown must run on the main thread if deinit occurs off-main.
                    DispatchQueue.main.async {
                        snapshot.windowsKVO?.invalidate()
                    }
                }
            }
        }
    }

    private let observerBag = ObserverBag()

    /// Indicates whether the stealth guard is actively monitoring and hardening windows
    /// (active strictly in Interview Mode; stopped in Maintenance Mode).
    public var isActive: Bool {
        observerBag.lock.withLock { $0.isRunning }
    }

    public init() {}

    deinit {
        observerBag.invalidateAll()
    }

    public func start() {
        let alreadyRunning = observerBag.lock.withLock { $0.isRunning }
        guard !alreadyRunning else {
            enforceAllWindows()
            return
        }

        let app = NSApplication.shared

        let kvo = app.observe(\.windows, options: [.initial, .new]) { [weak self] _, _ in
            guard let self else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    guard self.isActive else { return }
                    self.enforceAllWindows()
                }
            } else {
                Task { @MainActor [weak self] in
                    guard let self, self.isActive else { return }
                    self.enforceAllWindows()
                }
            }
        }

        let observedNotifications: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didExposeNotification,
            NSWindow.willBeginSheetNotification,
        ]

        let center = NotificationCenter.default
        var tokens: [NSObjectProtocol] = []
        tokens.reserveCapacity(observedNotifications.count)

        for name in observedNotifications {
            // `queue: nil` executes synchronously on the posting (main) thread so windows
            // are hardened before WindowServer composites them, with zero 60–120 Hz didUpdate storms.
            let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] notification in
                if Thread.isMainThread {
                    let notifiedWindow = notification.object as? NSWindow
                    MainActor.assumeIsolated {
                        guard let self, self.isActive else { return }
                        if let window = notifiedWindow, self.shouldHarden(window) {
                            Self.harden(window)
                        }
                        self.enforceAllWindows(excluding: notifiedWindow)
                    }
                } else {
                    Task { @MainActor [weak self] in
                        guard let self, self.isActive else { return }
                        self.enforceAllWindows()
                    }
                }
            }
            tokens.append(token)
        }

        observerBag.store(
            ObserverBag.State(
                windowsKVO: kvo,
                notificationTokens: tokens,
                isRunning: true
            )
        )
        enforceAllWindows()
    }

    public func stop() {
        observerBag.invalidateAll()
    }

    public func enforceAllWindows() {
        enforceAllWindows(excluding: nil)
    }

    private func enforceAllWindows(excluding excludedWindow: NSWindow?) {
        guard let app = NSApp else { return }
        for window in app.windows where window !== excludedWindow {
            guard shouldHarden(window) else { continue }
            Self.harden(window)
        }
    }

    /// Never mutates a `MaintenanceWindow` while the guard is stopped (Maintenance Mode)
    /// or while the Maintenance window is hidden/off-screen.
    private func shouldHarden(_ window: NSWindow) -> Bool {
        if window is MaintenanceWindow {
            return isActive && window.isVisible
        }
        return true
    }

    public func runSelfAudit(includeVisualCaptureTest: Bool) async -> StealthAuditReport {
        let pid = ProcessInfo.processInfo.processIdentifier
        let activationPolicyIsAccessory = (NSApp?.activationPolicy() == .accessory)
        let lsUIElementEnabled = Self.isLSUIElementEnabled(in: Bundle.main)

        var notes: [String] = []
        if !activationPolicyIsAccessory {
            notes.append("NSApp activationPolicy is not .accessory.")
        }
        if !lsUIElementEnabled {
            notes.append("Bundle Info.plist does not enable LSUIElement (expected in unit test host or non-bundled runs).")
        }

        let cgInfoList = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        var cgByWindowNumber: [Int: [String: Any]] = [:]
        for entry in cgInfoList {
            guard let ownerPIDNumber = entry[kCGWindowOwnerPID as String] as? NSNumber,
                  ownerPIDNumber.int32Value == pid,
                  let number = (entry[kCGWindowNumber as String] as? NSNumber)?.intValue
            else {
                continue
            }
            cgByWindowNumber[number] = entry
        }

        var snapshots: [WindowStealthSnapshot] = []
        var seenWindowNumbers = Set<Int>()
        let appWindows = NSApp?.windows ?? []
        var auditedNonStatusWindows = 0
        var allTransientHidden = true
        var allShadowFree = true

        for (index, window) in appWindows.enumerated() {
            let windowNumber = window.windowNumber
            let snapshotID = windowNumber > 0 ? windowNumber : -(index + 1)
            let cgEntry = windowNumber > 0 ? cgByWindowNumber[windowNumber] : nil
            let isOnScreen = (cgEntry != nil) || window.isVisible

            // Hidden/closed Maintenance Mode windows are intentionally off-screen during Interview Mode
            // and excluded from active stealth compliance auditing.
            if window is MaintenanceWindow && !isOnScreen {
                continue
            }

            if windowNumber > 0 {
                seenWindowNumbers.insert(windowNumber)
            }

            let cgSharingState = (cgEntry?[kCGWindowSharingState as String] as? NSNumber)?.intValue
            let cgLayer = (cgEntry?[kCGWindowLayer as String] as? NSNumber)?.intValue
            let nsSharingRaw = window.sharingType.rawValue
            let windowClass = String(describing: type(of: window))

            let nsCompliant = (window.sharingType == .none)
            let cgCompliant = (cgSharingState == nil) || (cgSharingState == Int(CGWindowSharingType.none.rawValue))
            let isCompliant = nsCompliant && cgCompliant

            if !Self.isSystemStatusBarWindow(window) {
                auditedNonStatusWindows += 1
                let hasTransient = window.collectionBehavior.contains(.transient)
                    && !window.collectionBehavior.contains(.stationary)
                    && !window.collectionBehavior.contains(.managed)
                if !hasTransient {
                    allTransientHidden = false
                    notes.append(
                        "Window '\(window.title)' (\(windowClass), #\(snapshotID)) is not hidden from Mission Control (.transient missing or .stationary/.managed set)."
                    )
                }
                if window.hasShadow {
                    allShadowFree = false
                    notes.append(
                        "Window '\(window.title)' (\(windowClass), #\(snapshotID)) still has WindowServer shadow enabled (hasShadow == true)."
                    )
                }
            }

            if !isCompliant {
                notes.append(
                    "Non-compliant NSWindow '\(window.title)' (\(windowClass), #\(snapshotID)): nsSharingType=\(nsSharingRaw), cgSharingState=\(cgSharingState.map(String.init) ?? "nil")."
                )
            }

            snapshots.append(
                WindowStealthSnapshot(
                    id: snapshotID,
                    title: window.title,
                    windowClass: windowClass,
                    nsSharingTypeRaw: nsSharingRaw,
                    cgSharingState: cgSharingState,
                    layer: cgLayer,
                    isOnScreen: isOnScreen,
                    isStealthCompliant: isCompliant
                )
            )
        }

        if auditedNonStatusWindows > 0 {
            if allTransientHidden {
                notes.append("Mission Control hidden (.transient).")
            }
            if allShadowFree {
                notes.append("No WindowServer shadow (hasShadow == false).")
            }
        }

        // Also inspect any remaining own-PID on-screen WindowServer windows not present in NSApp.windows.
        for (windowNumber, cgEntry) in cgByWindowNumber.sorted(by: { $0.key < $1.key }) {
            guard !seenWindowNumbers.contains(windowNumber) else { continue }
            let cgSharingState = (cgEntry[kCGWindowSharingState as String] as? NSNumber)?.intValue
            let cgLayer = (cgEntry[kCGWindowLayer as String] as? NSNumber)?.intValue
            let cgName = (cgEntry[kCGWindowName as String] as? String) ?? ""
            let isCompliant = (cgSharingState == Int(CGWindowSharingType.none.rawValue))

            if !isCompliant {
                notes.append(
                    "Non-compliant unmanaged WindowServer window #\(windowNumber) (layer \(cgLayer.map(String.init) ?? "?")): cgSharingState=\(cgSharingState.map(String.init) ?? "nil")."
                )
            }

            snapshots.append(
                WindowStealthSnapshot(
                    id: windowNumber,
                    title: cgName,
                    windowClass: "CGWindow",
                    nsSharingTypeRaw: UInt(cgSharingState ?? 1),
                    cgSharingState: cgSharingState,
                    layer: cgLayer,
                    isOnScreen: true,
                    isStealthCompliant: isCompliant
                )
            )
        }

        if snapshots.isEmpty {
            notes.append("No application windows are currently open.")
        }

        let allCompliant = snapshots.allSatisfy(\.isStealthCompliant)

        var visualCapturePassed: Bool? = nil
        if includeVisualCaptureTest {
            let (passed, visualNotes) = await runVisualCaptureSelfTest(
                appWindows: appWindows,
                ownPID: pid,
                allMetadataCompliant: allCompliant
            )
            visualCapturePassed = passed
            notes.append(contentsOf: visualNotes)
        }

        return StealthAuditReport(
            timestamp: Date(),
            activationPolicyIsAccessory: activationPolicyIsAccessory,
            lsUIElementEnabled: lsUIElementEnabled,
            windows: snapshots,
            allWindowsCompliant: allCompliant,
            visualCapturePassed: visualCapturePassed,
            notes: notes
        )
    }

    // MARK: - Helpers

    private static func harden(_ window: NSWindow) {
        if let stealthPanel = window as? StealthPanel {
            stealthPanel.enforceStealthAttributes()
        } else {
            if window.sharingType != .none {
                window.sharingType = .none
            }
            if !isSystemStatusBarWindow(window) {
                if window.hasShadow {
                    window.hasShadow = false
                }
                if !window.collectionBehavior.contains(.transient)
                    || window.collectionBehavior.contains(.stationary)
                    || window.collectionBehavior.contains(.managed)
                {
                    var behavior = window.collectionBehavior
                    behavior.remove(.stationary)
                    behavior.remove(.managed)
                    behavior.insert(.transient)
                    window.collectionBehavior = behavior
                }
            }
        }

        if let sheet = window.attachedSheet, sheet.sharingType != .none {
            sheet.sharingType = .none
            if sheet.hasShadow {
                sheet.hasShadow = false
            }
        }
    }

    private static func isSystemStatusBarWindow(_ window: NSWindow) -> Bool {
        String(describing: type(of: window)).contains("StatusBar")
    }

    private static func isLSUIElementEnabled(in bundle: Bundle) -> Bool {
        guard let rawValue = bundle.object(forInfoDictionaryKey: "LSUIElement") else {
            return false
        }
        if let boolValue = rawValue as? Bool {
            return boolValue
        }
        if let numberValue = rawValue as? NSNumber {
            return numberValue.boolValue
        }
        if let stringValue = rawValue as? String {
            let normalized = stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return normalized == "1" || normalized == "true" || normalized == "yes"
        }
        return false
    }

    /// Runs a single-shot `SCScreenshotManager.captureImage` WITHOUT excluding our own app
    /// and compares the HUD panel's screen region against a reference capture that explicitly
    /// excludes our app. When WindowServer hides `sharingType == .none` windows, both images
    /// match inside the panel's bounds.
    private func runVisualCaptureSelfTest(
        appWindows: [NSWindow],
        ownPID: pid_t,
        allMetadataCompliant: Bool
    ) async -> (passed: Bool?, notes: [String]) {
        guard CGPreflightScreenCaptureAccess() else {
            return (nil, ["Visual capture self-test skipped: Screen Recording permission is not granted."])
        }

        let visiblePanel = appWindows.first { ($0 is StealthPanel) && $0.isVisible && $0.alphaValue > 0.05 }
            ?? appWindows.first {
                !($0 is MaintenanceWindow)
                    && !Self.isSystemStatusBarWindow($0)
                    && $0.isVisible
                    && $0.alphaValue > 0.05
            }

        let targetFrame = visiblePanel?.frame
        let panelScreen: NSScreen? = if let panel = visiblePanel {
            panel.screen ?? NSScreen.screens.max(by: { lhs, rhs in
                let l = lhs.frame.intersection(panel.frame)
                let r = rhs.frame.intersection(panel.frame)
                return (l.isNull ? 0 : l.width * l.height) < (r.isNull ? 0 : r.width * r.height)
            })
        } else {
            NSScreen.main ?? NSScreen.screens.first
        }

        let targetDisplayID: CGDirectDisplayID? = panelScreen?.hardwareDisplayID.map { CGDirectDisplayID($0) }
            ?? NSScreen.main?.hardwareDisplayID.map { CGDirectDisplayID($0) }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = Self.selectDisplay(from: content.displays, preferredID: targetDisplayID) else {
                return (nil, ["Visual capture self-test skipped: no active display reported by ScreenCaptureKit."])
            }

            let capturedScreen = NSScreen.screens.first { $0.hardwareDisplayID == UInt32(display.displayID) }
            let targetScale = max(Double(capturedScreen?.backingScaleFactor ?? 1.0), 1.0)

            let config = SCStreamConfiguration()
            let nativeWidth = max(Int((Double(display.width) * targetScale).rounded()), 2)
            let nativeHeight = max(Int((Double(display.height) * targetScale).rounded()), 2)
            let captureWidth = min(nativeWidth, 1600)
            let scale = Double(captureWidth) / Double(nativeWidth)
            let captureHeight = max(Int((Double(nativeHeight) * scale).rounded()), 2)
            config.width = captureWidth
            config.height = captureHeight
            config.showsCursor = false
            config.scalesToFit = true
            config.capturesAudio = false

            // 1. Capture WITHOUT excluding own app (exactly what screen-sharing sees).
            let unexcludedFilter = SCContentFilter(display: display, excludingWindows: [])
            let unexcludedImage = try await SCScreenshotManager.captureImage(
                contentFilter: unexcludedFilter,
                configuration: config
            )

            // 2. Capture WITH own app explicitly excluded (ground truth background).
            let ownApps = content.applications.filter { $0.processID == ownPID }
            let excludedFilter = SCContentFilter(
                display: display,
                excludingApplications: ownApps,
                exceptingWindows: []
            )
            let excludedImage = try await SCScreenshotManager.captureImage(
                contentFilter: excludedFilter,
                configuration: config
            )

            guard let panelFrame = targetFrame else {
                let note = "Visual capture succeeded on display #\(display.displayID) (no visible HUD panel overlapped captured display; metadata compliant=\(allMetadataCompliant))."
                return (allMetadataCompliant, [note])
            }

            guard let capturedScreenFrame = capturedScreen?.frame,
                  let cropRect = Self.imageCropRect(
                      forWindowFrame: panelFrame,
                      onScreenFrame: capturedScreenFrame,
                      imageWidth: unexcludedImage.width,
                      imageHeight: unexcludedImage.height
                  ),
                  let unexcludedCrop = unexcludedImage.cropping(to: cropRect),
                  let excludedCrop = excludedImage.cropping(to: cropRect)
            else {
                let note = "Visual capture self-test inconclusive on display #\(display.displayID): visible HUD panel did not overlap captured display."
                return (nil, [note])
            }

            let mad = Self.meanAbsoluteRGBDifference(unexcludedCrop, excludedCrop)
            let passed = allMetadataCompliant && mad < 0.045
            let formattedMAD = String(format: "%.4f", mad)
            if passed {
                return (
                    true,
                    ["Visual capture self-test PASSED on display #\(display.displayID): unexcluded vs excluded HUD region MAD=\(formattedMAD) (WindowServer omitted HUD pixels)."]
                )
            } else {
                return (
                    false,
                    ["Visual capture self-test FAILED on display #\(display.displayID): unexcluded vs excluded HUD region MAD=\(formattedMAD) (possible HUD pixel leak or rapid desktop motion)."]
                )
            }
        } catch {
            return (nil, ["Visual capture self-test failed to run: \(error.localizedDescription)"])
        }
    }

    private static func selectDisplay(
        from displays: [SCDisplay],
        preferredID: CGDirectDisplayID?
    ) -> SCDisplay? {
        if let preferredID, let match = displays.first(where: { $0.displayID == preferredID }) {
            return match
        }
        return displays.first
    }

    internal static func imageCropRect(
        forWindowFrame windowFrame: CGRect,
        onScreenFrame screenFrame: CGRect,
        imageWidth: Int,
        imageHeight: Int
    ) -> CGRect? {
        guard screenFrame.width > 0, screenFrame.height > 0, imageWidth > 0, imageHeight > 0 else {
            return nil
        }
        let intersection = windowFrame.intersection(screenFrame)
        guard !intersection.isNull, intersection.width >= 4, intersection.height >= 4 else {
            return nil
        }

        let normX = (intersection.minX - screenFrame.minX) / screenFrame.width
        // Flip Y from AppKit bottom-left origin to CGImage top-left origin.
        let normTop = (screenFrame.maxY - intersection.maxY) / screenFrame.height
        let normW = intersection.width / screenFrame.width
        let normH = intersection.height / screenFrame.height

        let rect = CGRect(
            x: floor(normX * Double(imageWidth)),
            y: floor(normTop * Double(imageHeight)),
            width: floor(normW * Double(imageWidth)),
            height: floor(normH * Double(imageHeight))
        ).intersection(CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight))

        return (rect.width >= 2 && rect.height >= 2) ? rect : nil
    }

    private static func meanAbsoluteRGBDifference(_ lhs: CGImage, _ rhs: CGImage) -> Double {
        let sampleW = 64
        let sampleH = 64
        guard let a = renderRGBABytes(lhs, width: sampleW, height: sampleH),
              let b = renderRGBABytes(rhs, width: sampleW, height: sampleH),
              a.count == b.count,
              !a.isEmpty
        else {
            return 1.0
        }

        var sumDiff: UInt64 = 0
        var channelCount: UInt64 = 0
        var i = 0
        while i + 3 < a.count {
            sumDiff += UInt64(abs(Int(a[i]) - Int(b[i])))
            sumDiff += UInt64(abs(Int(a[i + 1]) - Int(b[i + 1])))
            sumDiff += UInt64(abs(Int(a[i + 2]) - Int(b[i + 2])))
            channelCount += 3
            i += 4
        }
        guard channelCount > 0 else { return 0 }
        return Double(sumDiff) / (Double(channelCount) * 255.0)
    }

    private static func renderRGBABytes(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let drawn: Bool = bytes.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  )
            else {
                return false
            }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? bytes : nil
    }
}
