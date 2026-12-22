import AppKit
import CoreGraphics
import Foundation
import ImageIO
import InterviewMateCore
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers
import os

/// Single-shot ScreenCaptureKit capture service using `SCScreenshotManager.captureImage`
/// (never obsolete `CGWindowListCreateImage`). Explicitly excludes the current process
/// so the Stealth HUD can never appear in snapshots sent to Gemini, supports smart
/// multi-display targeting (`ScreenCaptureTargetMode`), mixed-DPI scaling, and caches
/// `SCDisplay` handles keyed by hardware `CGDirectDisplayID`.
public final class ScreenCaptureKitService: ScreenCaptureServiceProtocol, Sendable {
    public struct DisplayBoundsEntry: Sendable, Equatable {
        public let displayID: UInt32
        public let bounds: CGRect
        public let isPrimary: Bool

        public init(displayID: UInt32, bounds: CGRect, isPrimary: Bool) {
            self.displayID = displayID
            self.bounds = bounds
            self.isPrimary = isPrimary
        }
    }

    public struct WindowInfoEntry: Sendable, Equatable {
        public let ownerPID: pid_t
        public let layer: Int
        public let alpha: Double
        public let bounds: CGRect

        public init(ownerPID: pid_t, layer: Int, alpha: Double, bounds: CGRect) {
            self.ownerPID = ownerPID
            self.layer = layer
            self.alpha = alpha
            self.bounds = bounds
        }
    }

    private static let shareableContentCacheTTL: TimeInterval = 10.0
    /// Upper width cap for single-shot Reasoner screen captures (keeps small-font Colab tracebacks,
    /// Google Docs proportional text, and split-pane CoderPad/CodePad code razor-sharp on Retina/4K).
    public static let maxCaptureWidth: Int = 2048

    private struct ShareableCacheState: @unchecked Sendable {
        var displaysByID: [UInt32: SCDisplay] = [:]
        var orderedDisplayIDs: [UInt32] = []
        var ownApplications: [SCRunningApplication] = []
        var fetchedAt: Date?
        var generation: UInt64 = 0

        mutating func invalidate() {
            displaysByID = [:]
            orderedDisplayIDs = []
            ownApplications = []
            fetchedAt = nil
            generation &+= 1
        }
    }

    private struct ObserverBox: @unchecked Sendable {
        let token: NSObjectProtocol
    }

    private struct ScreenEnvironmentSnapshot: Sendable {
        let cursorDisplayID: UInt32?
        let frontmostExternalAppPID: pid_t?
        let scaleFactorsByDisplayID: [UInt32: Double]
    }

    private let cacheLock = OSAllocatedUnfairLock(initialState: ShareableCacheState())
    private let targetModeLock = OSAllocatedUnfairLock(initialState: ScreenCaptureTargetMode.followInterviewApp)
    private let screenObserver: ObserverBox?

    public init() {
        let cacheLockRef = cacheLock
        let token = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: nil
        ) { _ in
            cacheLockRef.withLock { state in
                state.invalidate()
            }
        }
        self.screenObserver = ObserverBox(token: token)
    }

    deinit {
        if let token = screenObserver?.token {
            NotificationCenter.default.removeObserver(token)
        }
    }

    public func setCaptureTargetMode(_ mode: ScreenCaptureTargetMode) {
        targetModeLock.withLock { $0 = mode }
    }

    public var currentCaptureTargetMode: ScreenCaptureTargetMode {
        targetModeLock.withLock { $0 }
    }

    public func invalidateDisplayCache() {
        cacheLock.withLock { state in
            state.invalidate()
        }
    }

    internal var cacheGeneration: UInt64 {
        cacheLock.withLock { $0.generation }
    }

    public func captureActiveDisplayJPEG(maxWidth: Int, quality: Double) async throws -> Data {
        let clampedMaxWidth = min(max(maxWidth, 64), Self.maxCaptureWidth)
        let image = try await captureActiveDisplayCGImage(maxWidth: clampedMaxWidth)
        guard let jpegData = Self.encodeJPEG(image, maxWidth: clampedMaxWidth, quality: quality) else {
            throw PlatformError.screenCaptureFailed("Failed to encode display capture as JPEG.")
        }
        return jpegData
    }

    public func captureDualResolutionJPEG(
        observerMaxWidth: Int,
        observerQuality: Double,
        reasonerMaxWidth: Int,
        reasonerQuality: Double
    ) async throws -> (observerJPEG: Data, reasonerJPEG: Data) {
        let clampedObserverWidth = min(max(observerMaxWidth, 64), Self.maxCaptureWidth)
        let clampedReasonerWidth = min(max(reasonerMaxWidth, 64), Self.maxCaptureWidth)
        let captureWidth = max(clampedObserverWidth, clampedReasonerWidth)

        let image = try await captureActiveDisplayCGImage(maxWidth: captureWidth)

        guard let observerJPEG = Self.encodeJPEG(image, maxWidth: clampedObserverWidth, quality: observerQuality),
              let reasonerJPEG = Self.encodeJPEG(image, maxWidth: clampedReasonerWidth, quality: reasonerQuality)
        else {
            throw PlatformError.screenCaptureFailed("Failed to encode dual-resolution display JPEG.")
        }

        return (observerJPEG: observerJPEG, reasonerJPEG: reasonerJPEG)
    }

    /// Captures the resolved target display as a single-shot `CGImage` via `SCScreenshotManager.captureImage`,
    /// explicitly excluding our own `SCRunningApplication`. Uses `SCDisplay` cache keyed by hardware
    /// `CGDirectDisplayID` and refreshes + retries once on stale display handle errors.
    public func captureActiveDisplayCGImage(maxWidth: Int = ScreenCaptureKitService.maxCaptureWidth) async throws -> CGImage {
        guard CGPreflightScreenCaptureAccess() else {
            throw PlatformError.screenCapturePermissionDenied
        }

        let mode = currentCaptureTargetMode
        let envSnapshot = await MainActor.run {
            Self.captureScreenEnvironmentSnapshot()
        }
        let clampedMaxWidth = min(max(maxWidth, 64), Self.maxCaptureWidth)

        let (initialTargets, initialMayBeStale) = try await resolveCaptureTargets(forceRefresh: false)
        let initialTargetID = resolveTargetDisplayID(
            mode: mode,
            availableDisplayIDs: initialTargets.orderedDisplayIDs,
            envSnapshot: envSnapshot
        )

        do {
            return try await captureImage(
                from: initialTargets,
                targetDisplayID: initialTargetID,
                scaleFactorsByDisplayID: envSnapshot.scaleFactorsByDisplayID,
                maxWidth: clampedMaxWidth
            )
        } catch {
            guard initialMayBeStale else {
                throw error
            }
            // Cached or raced SCDisplay handle may have gone stale after a display change; refresh once.
            invalidateDisplayCache()
            let freshMode = currentCaptureTargetMode
            let freshEnvSnapshot = await MainActor.run {
                Self.captureScreenEnvironmentSnapshot()
            }
            let (freshTargets, _) = try await resolveCaptureTargets(forceRefresh: true)
            let freshTargetID = resolveTargetDisplayID(
                mode: freshMode,
                availableDisplayIDs: freshTargets.orderedDisplayIDs,
                envSnapshot: freshEnvSnapshot
            )
            return try await captureImage(
                from: freshTargets,
                targetDisplayID: freshTargetID,
                scaleFactorsByDisplayID: freshEnvSnapshot.scaleFactorsByDisplayID,
                maxWidth: clampedMaxWidth
            )
        }
    }

    // MARK: - Pure Testable Multi-Display Capture Target Resolution

    /// Deterministically resolves which display ID to capture given the active `ScreenCaptureTargetMode`,
    /// available display bounds (in CoreGraphics top-left display space), and the frontmost external
    /// (non-InterviewMate) application's focused normal-layer window bounds.
    public static func resolveCaptureDisplayID(
        mode: ScreenCaptureTargetMode,
        availableDisplays: [DisplayBoundsEntry],
        frontmostAppWindowBounds: CGRect?,
        cursorDisplayID: UInt32?,
        primaryDisplayID: UInt32
    ) -> UInt32? {
        guard !availableDisplays.isEmpty else { return nil }

        let fallbackPrimary = availableDisplays.first(where: { $0.displayID == primaryDisplayID })?.displayID
            ?? availableDisplays.first(where: \.isPrimary)?.displayID
            ?? availableDisplays.first?.displayID

        switch mode {
        case .primaryDisplay:
            return fallbackPrimary

        case .specific(let requestedID):
            if availableDisplays.contains(where: { $0.displayID == requestedID }) {
                return requestedID
            }
            // Hot-unplug fallback to primary display.
            return fallbackPrimary

        case .followInterviewApp:
            if let windowBounds = frontmostAppWindowBounds {
                // Prefer the display with largest overlap area with the frontmost external app window.
                var bestDisplayID: UInt32?
                var bestArea: CGFloat = 0
                for entry in availableDisplays {
                    let overlap = entry.bounds.intersection(windowBounds)
                    guard !overlap.isNull else { continue }
                    let area = overlap.width * overlap.height
                    if area > bestArea {
                        bestArea = area
                        bestDisplayID = entry.displayID
                    }
                }
                if let bestDisplayID {
                    return bestDisplayID
                }

                // If bounds sit just outside intersection due to edge rounding, match window center.
                let center = CGPoint(x: windowBounds.midX, y: windowBounds.midY)
                if let containing = availableDisplays.first(where: { $0.bounds.contains(center) }) {
                    return containing.displayID
                }
            }

            if let cursorDisplayID,
               availableDisplays.contains(where: { $0.displayID == cursorDisplayID })
            {
                return cursorDisplayID
            }

            return fallbackPrimary
        }
    }

    // MARK: - Internal Display Resolution & Caching

    private func resolveTargetDisplayID(
        mode: ScreenCaptureTargetMode,
        availableDisplayIDs: [UInt32],
        envSnapshot: ScreenEnvironmentSnapshot
    ) -> UInt32? {
        let primaryID = UInt32(CGMainDisplayID())
        let entries: [DisplayBoundsEntry] = availableDisplayIDs.map { id in
            let cgID = CGDirectDisplayID(id)
            return DisplayBoundsEntry(
                displayID: id,
                bounds: CGDisplayBounds(cgID),
                isPrimary: CGDisplayIsMain(cgID) != 0
            )
        }

        let frontWindowBounds: CGRect?
        if case .followInterviewApp = mode, let pid = envSnapshot.frontmostExternalAppPID {
            frontWindowBounds = Self.focusedNormalWindowBounds(forPID: pid)
        } else {
            frontWindowBounds = nil
        }

        return Self.resolveCaptureDisplayID(
            mode: mode,
            availableDisplays: entries,
            frontmostAppWindowBounds: frontWindowBounds,
            cursorDisplayID: envSnapshot.cursorDisplayID,
            primaryDisplayID: primaryID
        )
    }

    private func resolveCaptureTargets(
        forceRefresh: Bool
    ) async throws -> (targets: ShareableCacheState, mayBeStale: Bool) {
        let startGeneration: UInt64
        if !forceRefresh {
            let now = Date()
            let lookup: (cached: ShareableCacheState?, generation: UInt64) = cacheLock.withLock { state in
                if let fetchedAt = state.fetchedAt,
                   !state.displaysByID.isEmpty,
                   now.timeIntervalSince(fetchedAt) < Self.shareableContentCacheTTL
                {
                    return (state, state.generation)
                }
                return (nil, state.generation)
            }
            if let cached = lookup.cached {
                return (cached, true)
            }
            startGeneration = lookup.generation
        } else {
            startGeneration = cacheLock.withLock { $0.generation }
        }

        let content: SCShareableContent
        do {
            // Query `onScreenWindowsOnly: false` so `content.applications` still includes our own
            // `SCRunningApplication` even when the HUD is temporarily hidden via `⌥⇧H`.
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw PlatformError.screenCaptureFailed("Unable to enumerate displays: \(error.localizedDescription)")
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownPID }

        var byID: [UInt32: SCDisplay] = [:]
        var orderedIDs: [UInt32] = []
        byID.reserveCapacity(content.displays.count)
        orderedIDs.reserveCapacity(content.displays.count)
        for display in content.displays {
            let id = UInt32(display.displayID)
            byID[id] = display
            orderedIDs.append(id)
        }

        let updated = ShareableCacheState(
            displaysByID: byID,
            orderedDisplayIDs: orderedIDs,
            ownApplications: ownApps,
            fetchedAt: Date(),
            generation: startGeneration
        )
        let committed: Bool = cacheLock.withLock { state in
            // Guard against a display-change invalidation occurring while SCShareableContent awaited.
            guard state.generation == startGeneration else {
                return false
            }
            state.displaysByID = updated.displaysByID
            state.orderedDisplayIDs = updated.orderedDisplayIDs
            state.ownApplications = updated.ownApplications
            state.fetchedAt = updated.fetchedAt
            return true
        }
        return (updated, !committed)
    }

    private func captureImage(
        from targets: ShareableCacheState,
        targetDisplayID: UInt32?,
        scaleFactorsByDisplayID: [UInt32: Double],
        maxWidth: Int
    ) async throws -> CGImage {
        let selectedDisplay: SCDisplay?
        if let targetDisplayID, let match = targets.displaysByID[targetDisplayID] {
            selectedDisplay = match
        } else if let primaryMatch = targets.displaysByID[UInt32(CGMainDisplayID())] {
            selectedDisplay = primaryMatch
        } else if let firstID = targets.orderedDisplayIDs.first {
            selectedDisplay = targets.displaysByID[firstID]
        } else {
            selectedDisplay = nil
        }

        guard let display = selectedDisplay else {
            throw PlatformError.screenCaptureFailed("No active display found for screen capture.")
        }

        let filter = SCContentFilter(
            display: display,
            excludingApplications: targets.ownApplications,
            exceptingWindows: []
        )

        // Compute native pixel resolution using the target display's actual backingScaleFactor
        // so mixed-DPI Retina 2x + external 1x displays both capture crisply without blurring.
        let backingScale = max(scaleFactorsByDisplayID[UInt32(display.displayID)] ?? 1.0, 1.0)
        let nativePixelWidth = max(Int((Double(display.width) * backingScale).rounded()), 1)
        let nativePixelHeight = max(Int((Double(display.height) * backingScale).rounded()), 1)
        let targetWidth = min(nativePixelWidth, maxWidth)
        let scale = Double(targetWidth) / Double(nativePixelWidth)
        let targetHeight = max(Int((Double(nativePixelHeight) * scale).rounded()), 2)

        let configuration = SCStreamConfiguration()
        configuration.width = targetWidth
        configuration.height = targetHeight
        configuration.showsCursor = false
        configuration.scalesToFit = true
        configuration.capturesAudio = false

        do {
            return try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: configuration
            )
        } catch {
            throw PlatformError.screenCaptureFailed("SCScreenshotManager capture failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Pure Image Scaling, Luma Extraction & JPEG Encoding

    /// Scales a `CGImage` down proportionally if its width exceeds `maxWidth`.
    public static func scaleImage(_ image: CGImage, maxWidth: Int) -> CGImage {
        autoreleasepool {
            let clampedMaxWidth = max(maxWidth, 2)
            guard image.width > clampedMaxWidth, image.width > 0, image.height > 0 else {
                return image
            }

            let scale = Double(clampedMaxWidth) / Double(image.width)
            let targetWidth = clampedMaxWidth
            let targetHeight = max(Int((Double(image.height) * scale).rounded()), 2)

            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            guard let context = CGContext(
                data: nil,
                width: targetWidth,
                height: targetHeight,
                bitsPerComponent: 8,
                bytesPerRow: targetWidth * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                return image
            }

            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
            return context.makeImage() ?? image
        }
    }

    /// Encodes a `CGImage` to JPEG `Data`, downscaling to `maxWidth` if needed.
    public static func encodeJPEG(_ image: CGImage, maxWidth: Int, quality: Double) -> Data? {
        autoreleasepool {
            let scaled = scaleImage(image, maxWidth: maxWidth)
            let clampedQuality = min(max(quality.isFinite ? quality : 0.75, 0.1), 1.0)

            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                output,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) else {
                return nil
            }

            let options: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: clampedQuality,
            ]
            CGImageDestinationAddImage(destination, scaled, options as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                return nil
            }
            return output as Data
        }
    }

    /// Renders a `CGImage` into a compact 64×36 8-bit grayscale luma buffer (`2,304` bytes)
    /// for sub-millisecond perceptual frame-diff gating.
    public static func extractLuma64x36(from image: CGImage) -> [UInt8] {
        autoreleasepool {
            let width = FrameDiffGate.thumbnailWidth
            let height = FrameDiffGate.thumbnailHeight
            var luma = [UInt8](repeating: 0, count: width * height)
            let colorSpace = CGColorSpaceCreateDeviceGray()

            luma.withUnsafeMutableBytes { rawBuffer in
                guard let baseAddress = rawBuffer.baseAddress,
                      let context = CGContext(
                          data: baseAddress,
                          width: width,
                          height: height,
                          bitsPerComponent: 8,
                          bytesPerRow: width,
                          space: colorSpace,
                          bitmapInfo: CGImageAlphaInfo.none.rawValue
                      )
                else {
                    return
                }
                context.interpolationQuality = .low
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            return luma
        }
    }

    // MARK: - AppKit & CGWindow Bounds Inspection

    @MainActor
    private static func captureScreenEnvironmentSnapshot() -> ScreenEnvironmentSnapshot {
        let mouseLocation = NSEvent.mouseLocation
        let screens = NSScreen.screens
        var scales: [UInt32: Double] = [:]
        scales.reserveCapacity(screens.count)

        var cursorDisplayID: UInt32?
        for screen in screens {
            guard let id = screen.hardwareDisplayID else { continue }
            scales[id] = Double(screen.backingScaleFactor)
            if cursorDisplayID == nil && screen.frame.contains(mouseLocation) {
                cursorDisplayID = id
            }
        }
        if cursorDisplayID == nil {
            cursorDisplayID = (NSScreen.main ?? screens.first)?.hardwareDisplayID
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let frontApp = NSWorkspace.shared.frontmostApplication
        let externalPID: pid_t? = (frontApp != nil && frontApp?.processIdentifier != ownPID)
            ? frontApp?.processIdentifier
            : nil

        return ScreenEnvironmentSnapshot(
            cursorDisplayID: cursorDisplayID,
            frontmostExternalAppPID: externalPID,
            scaleFactorsByDisplayID: scales
        )
    }

    /// Selects the focused normal-layer window bounds for `pid` from a front-to-back Z-ordered
    /// window list (`CGWindowListCopyWindowInfo` order).
    ///
    /// Prefers the **first** `layer == 0` window for `pid` with `alpha > 0` and
    /// `width >= 100 && height >= 100` so a focused smaller window beats a background maximized
    /// window of the same app (e.g., focused CoderPad tab on MacBook vs background Google Meet
    /// window on an external 27" monitor). Falls back to the largest visible `>= 50×50` window
    /// with `alpha > 0` only when no window meets `100×100`.
    public static func selectFocusedNormalWindowBounds(
        forPID pid: pid_t,
        from windows: [WindowInfoEntry]
    ) -> CGRect? {
        var fallbackLargestBounds: CGRect?
        var fallbackLargestArea: CGFloat = 0

        for entry in windows {
            guard entry.ownerPID == pid,
                  entry.layer == 0,
                  entry.alpha.isFinite,
                  entry.alpha > 0
            else {
                continue
            }

            let bounds = entry.bounds
            guard bounds.width.isFinite, bounds.height.isFinite else { continue }

            if bounds.width >= 100 && bounds.height >= 100 {
                return bounds
            }

            if bounds.width >= 50 && bounds.height >= 50 {
                let area = bounds.width * bounds.height
                if area > fallbackLargestArea {
                    fallbackLargestArea = area
                    fallbackLargestBounds = bounds
                }
            }
        }
        return fallbackLargestBounds
    }

    private static func focusedNormalWindowBounds(forPID pid: pid_t) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]]
        else {
            return nil
        }

        var entries: [WindowInfoEntry] = []
        entries.reserveCapacity(list.count)
        for raw in list {
            guard let ownerPID = (raw[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  ownerPID == pid,
                  let layer = (raw[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let boundsRaw = raw[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsRaw)
            else {
                continue
            }
            let alpha = (raw[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            entries.append(
                WindowInfoEntry(
                    ownerPID: ownerPID,
                    layer: layer,
                    alpha: alpha,
                    bounds: bounds
                )
            )
        }
        return selectFocusedNormalWindowBounds(forPID: pid, from: entries)
    }
}

internal extension NSScreen {
    var hardwareDisplayID: UInt32? {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return number.uint32Value
    }
}
