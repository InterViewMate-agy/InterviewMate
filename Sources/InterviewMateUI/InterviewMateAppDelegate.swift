import AppKit
import Foundation
import InterviewMateCore
import InterviewMatePlatform
import SwiftUI

/// Shared `@MainActor` dispatch table mapping all 19 Carbon global hotkeys to `InterviewSessionViewModel`
/// actions. Used identically by both `InterviewMateAppDelegate` and `InteractiveE2EHarness`.
@MainActor
public enum InterviewHotKeyDispatcher {
    public static func handle(_ action: GlobalHotKeyAction, viewModel: InterviewSessionViewModel) {
        guard viewModel.operatingMode == .interview else { return }
        switch action {
        case .toggleHUD:
            viewModel.toggleHUDVisibility()
        case .answerNow:
            viewModel.showHUD()
            Task { @MainActor in
                await viewModel.answerNow()
            }
        case .captureScreen:
            viewModel.showHUD()
            Task { @MainActor in
                await viewModel.captureScreenAndSolve()
            }
        case .toggleListening:
            Task { @MainActor in
                await viewModel.toggleListening()
            }
        case .toggleClickThrough:
            viewModel.toggleClickThrough()
        case .clearAnswer:
            viewModel.clearCurrentAnswer()
        case .moveLeft:
            viewModel.nudgeHUD(dx: -48, dy: 0)
        case .moveRight:
            viewModel.nudgeHUD(dx: 48, dy: 0)
        case .moveUp:
            viewModel.nudgeHUD(dx: 0, dy: 48)
        case .moveDown:
            viewModel.nudgeHUD(dx: 0, dy: -48)
        case .snapPosition:
            viewModel.cycleHUDAnchor()
        case .scrollAnswerUp:
            viewModel.scrollAnswer(direction: .up)
        case .scrollAnswerDown:
            viewModel.scrollAnswer(direction: .down)
        case .askRecentAudio:
            viewModel.showHUD()
            Task { @MainActor in
                await viewModel.askFromRecentAudio()
            }
        case .toggleCompactBar:
            viewModel.showHUD()
            viewModel.toggleAmbientExpandCollapse()
        case .stageScreenshot:
            Task { @MainActor in
                await viewModel.stageScreenshot()
            }
        case .debugScreen:
            viewModel.showHUD()
            Task { @MainActor in
                await viewModel.debugCurrentAnswerWithScreen()
            }
        case .moveNextDisplay:
            viewModel.moveHUDToNextDisplay()
        case .toggleWhisper:
            viewModel.toggleWhisperRibbon()
        }
    }
}

/// Pure AppKit application delegate orchestrating strictly separated operating modes:
/// - **Maintenance Mode** (`.regular` normal macOS Studio window for API, Gemini 4+ models/fallback, docs, prep, review)
/// - **Interview Mode** (`.accessory` zero-footprint locked `StealthPanel` + `StealthWindowGuard` + 19 Carbon hotkeys)
/// - Automated QA modes: `--stealth-self-check`, `--render-preview`, and `--e2e-interactive-check`
@MainActor
public final class InterviewMateAppDelegate: NSObject, NSApplicationDelegate {
    private let launchMode: LaunchMode

    private var coreServices: CoreServiceBundle?
    private var platformServices: PlatformServiceBundle?
    private var viewModel: InterviewSessionViewModel?
    private var hostingView: NSHostingView<AnyView>?
    private var resignKeyObserver: NSObjectProtocol?
    private var escapeKeyMonitor: Any?
    private var isHUDMounted = false
    private var isShuttingDown = false
    private var hasRepliedToTerminate = false

    public init(launchMode: LaunchMode) {
        self.launchMode = launchMode
        super.init()
    }

    // MARK: - NSApplicationDelegate

    public func applicationDidFinishLaunching(_ notification: Notification) {
        switch launchMode {
        case .renderPreview(let outputPath, let preset):
            NSApp.setActivationPolicy(.accessory)
            runRenderPreviewAndExit(outputPath: outputPath, preset: preset)

        case .stealthSelfCheck(let holdSeconds, let surface):
            NSApp.setActivationPolicy(.accessory)
            runStealthSelfCheckAndExit(holdSeconds: holdSeconds, surface: surface)

        case .e2eInteractiveCheck:
            installStandardApplicationMainMenu()
            Task { @MainActor in
                await InteractiveE2EHarness.runAndExit()
            }

        case .normal:
            launchNormalMaintenanceSession()

        case .invalidArguments(let message):
            fputs("Error: \(message)\n", stderr)
            fflush(stderr)
            exit(1)
        }
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        teardownWindowObservers()
        guard let vm = viewModel, !vm.isPreviewMode else {
            platformServices?.hotKeys.unregisterAll()
            platformServices?.windowGuard.stop()
            return .terminateNow
        }
        guard !isShuttingDown else {
            return .terminateLater
        }
        isShuttingDown = true
        hasRepliedToTerminate = false
        platformServices?.hotKeys.unregisterAll()

        let finishTermination: @MainActor () -> Void = { [weak self] in
            guard let self, !self.hasRepliedToTerminate else { return }
            self.hasRepliedToTerminate = true
            self.platformServices?.windowGuard.stop()
            NSApp.reply(toApplicationShouldTerminate: true)
        }

        Task { @MainActor in
            await vm.shutdown()
            finishTermination()
        }

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1500))
            finishTermination()
        }

        return .terminateLater
    }

    public func applicationWillTerminate(_ notification: Notification) {
        teardownWindowObservers()
        platformServices?.hotKeys.unregisterAll()
        platformServices?.windowGuard.stop()
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep alive during Interview Mode where MaintenanceWindow is hidden and HUD may be toggled via ⌥⇧H
        viewModel?.operatingMode == .maintenance
    }

    // MARK: - Normal Launch (Starts in Visible Maintenance Studio Mode)

    private func launchNormalMaintenanceSession() {
        installStandardApplicationMainMenu()

        let core = CoreServiceFactory.makeDefault()
        let platform = PlatformServiceFactory.makeDefault()
        self.coreServices = core
        self.platformServices = platform

        let vm = InterviewSessionViewModel(core: core, platform: platform)
        self.viewModel = vm

        // Wire Interview Mode handoff hooks (Stealth HUD & 19 Carbon hotkeys activate ONLY in Interview Mode)
        vm.onMountInterviewHUD = { [weak self, weak vm] in
            guard let self, let vm, let platform = self.platformServices else { return }
            if !self.isHUDMounted {
                self.mountHUD(viewModel: vm, into: platform)
                self.installWindowFocusAndEscapeMonitors(viewModel: vm)
            }
        }
        vm.onRegisterInterviewHotKeys = { [weak self, weak vm] in
            guard let self, let vm, let platform = self.platformServices else { return }
            self.registerGlobalHotKeys(platform: platform, viewModel: vm)
        }
        vm.onUnregisterInterviewHotKeys = { [weak self] in
            self?.platformServices?.hotKeys.unregisterAll()
        }

        // Mount & show Maintenance Studio window (normal macOS app window — NO stealth panel yet!)
        platform.maintenanceWindow.setContentView(AnyView(MaintenanceStudioView(viewModel: vm)))
        platform.maintenanceWindow.onWindowWillClose = { [weak vm] in
            if vm?.operatingMode == .maintenance {
                NSApp.terminate(nil)
            }
        }
        platform.maintenanceWindow.show()

        Task { @MainActor in
            await vm.onAppReady()
        }
    }

    /// Installs a minimal standard macOS App/Edit/Window main menu so Cmd+V/C/X/A/Z/Q/W
    /// work in Maintenance Studio and Interview Quick Ask. Zero NSStatusItem footprint;
    /// automatically hidden in `.accessory` Interview Mode.
    private func installStandardApplicationMainMenu() {
        let mainMenu = NSMenu()

        // App Menu (Quit ⌘Q)
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "InterviewMate")
        appMenu.addItem(
            withTitle: "Quit InterviewMate",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Edit Menu (Undo/Redo/Cut/Copy/Paste/Select All via first responder chain)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Window Menu (Close ⌘W)
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func mountHUD(viewModel: InterviewSessionViewModel, into platform: PlatformServiceBundle) {
        let rootView = StealthHUDView(viewModel: viewModel)
            .frame(
                minWidth: 200,
                idealWidth: HUDTheme.defaultHUDSize.width,
                maxWidth: .infinity,
                minHeight: 32,
                idealHeight: HUDTheme.defaultHUDSize.height,
                maxHeight: .infinity
            )

        let host = NSHostingView(rootView: AnyView(rootView))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: HUDTheme.defaultHUDSize)
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        self.hostingView = host
        self.isHUDMounted = true

        platform.windowController.setContentView(host)
        platform.windowController.setOpacity(viewModel.settings.hudOpacity)
        platform.windowController.setPanelLevel(viewModel.panelLevel)
        platform.windowController.setAllowsKeyInput(false)
    }

    // MARK: - Window Focus Release & Escape Dismissal Monitors

    private func installWindowFocusAndEscapeMonitors(viewModel: InterviewSessionViewModel) {
        teardownWindowObservers()

        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self, weak viewModel] notification in
            guard let resignedWindow = notification.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                guard let self,
                      let panelWindow = self.hostingView?.window,
                      resignedWindow === panelWindow else {
                    return
                }
                viewModel?.handleWindowDidResignKey()
            }
        }

        escapeKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak viewModel] event in
            guard event.keyCode == 53 else { return event }
            let handled: Bool = MainActor.assumeIsolated {
                guard let self,
                      let panelWindow = self.hostingView?.window,
                      panelWindow.isKeyWindow,
                      let viewModel else {
                    return false
                }
                if viewModel.handleEscapeKey() {
                    panelWindow.makeFirstResponder(nil)
                    return true
                }
                return false
            }
            return handled ? nil : event
        }
    }

    private func teardownWindowObservers() {
        if let observer = resignKeyObserver {
            NotificationCenter.default.removeObserver(observer)
            resignKeyObserver = nil
        }
        if let monitor = escapeKeyMonitor {
            NSEvent.removeMonitor(monitor)
            escapeKeyMonitor = nil
        }
    }

    // MARK: - Global Carbon Hotkeys (19 Shortcuts Active in Locked Interview Mode)

    private func registerGlobalHotKeys(
        platform: PlatformServiceBundle,
        viewModel: InterviewSessionViewModel
    ) {
        do {
            try platform.hotKeys.registerDefaults { [weak viewModel] action in
                guard let viewModel else { return }
                InterviewHotKeyDispatcher.handle(action, viewModel: viewModel)
            }
        } catch {
            viewModel.statusBanner = HUDStatusBanner(
                kind: .warning,
                message: "Global hotkeys could not register: \(error.localizedDescription)"
            )
        }
    }

    // MARK: - QA Flag 1: `--stealth-self-check [--hold-seconds N] [--surface matte|frosted]`

    private func runStealthSelfCheckAndExit(holdSeconds: Double, surface: AmbientSurfaceStyle) {
        let core = CoreServiceFactory.makeDefault()
        let platform = PlatformServiceFactory.makeDefault()
        self.coreServices = core
        self.platformServices = platform

        platform.maintenanceWindow.hide()
        NSApp.setActivationPolicy(.accessory)
        platform.windowGuard.start()

        let vm = InterviewSessionViewModel.makePreviewSample(
            operatingMode: .interview,
            preset: .leetcode,
            ambientStage: .expanded,
            surfaceStyle: surface,
            core: core,
            platform: platform
        )
        vm.usesLiveVisualEffectBackdrop = true
        self.viewModel = vm
        mountHUD(viewModel: vm, into: platform)
        platform.windowController.show()
        platform.windowGuard.enforceAllWindows()

        Task { @MainActor in
            let safeWait = min(300.0, max(0.35, holdSeconds.isFinite ? holdSeconds : 0.35))
            try? await Task.sleep(for: .seconds(safeWait))

            platform.windowGuard.enforceAllWindows()
            let report = await platform.windowGuard.runSelfAudit(includeVisualCaptureTest: false)
            let jsonOutput = StealthAuditCLIJSON(report: report, pid: ProcessInfo.processInfo.processIdentifier)

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601

            if let data = try? encoder.encode(jsonOutput),
               let text = String(data: data, encoding: .utf8) {
                print(text)
                fflush(stdout)
            } else {
                fputs("{\"error\":\"Failed to encode StealthAuditReport\"}\n", stderr)
                fflush(stderr)
            }

            platform.windowGuard.stop()
            exit(report.allWindowsCompliant ? 0 : 1)
        }
    }

    // MARK: - QA Flag 2: `--render-preview <output_png_path> [--drawer ...]`

    private func runRenderPreviewAndExit(outputPath: String, preset: PreviewPreset) {
        let trimmedPath = outputPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            fputs("Error: --render-preview output path must not be empty.\n", stderr)
            fflush(stderr)
            exit(1)
        }

        let targetSize: CGSize
        let previewContent: AnyView

        switch preset {
        case .maintenanceLaunch:
            targetSize = CGSize(width: 1020, height: 680)
            let sampleVM = InterviewSessionViewModel.makePreviewSample(
                operatingMode: .maintenance,
                maintenanceTab: .launch,
                preset: .leetcode
            )
            previewContent = AnyView(MaintenanceStudioView(viewModel: sampleVM))

        case .maintenanceModels, .models:
            targetSize = CGSize(width: 1020, height: 680)
            let sampleVM = InterviewSessionViewModel.makePreviewSample(
                operatingMode: .maintenance,
                maintenanceTab: .models,
                preset: .leetcode
            )
            previewContent = AnyView(MaintenanceStudioView(viewModel: sampleVM))

        case .maintenanceContext, .context, .memoryGlobal:
            targetSize = CGSize(width: 1020, height: 680)
            let sampleVM = InterviewSessionViewModel.makePreviewSample(
                operatingMode: .maintenance,
                maintenanceTab: .context,
                preset: .researchDeepDive
            )
            previewContent = AnyView(MaintenanceStudioView(viewModel: sampleVM))

        case .maintenancePrep, .memory, .memoryPrep, .memoryLive, .memoryReview:
            targetSize = CGSize(width: 1020, height: 680)
            let sampleVM = InterviewSessionViewModel.makePreviewSample(
                memoryTab: preset == .memoryReview ? .review : .prep,
                operatingMode: .maintenance,
                maintenanceTab: .prepReview,
                preset: .systemDesign
            )
            previewContent = AnyView(MaintenanceStudioView(viewModel: sampleVM))

        case .maintenanceSettings, .settings, .stealth:
            targetSize = CGSize(width: 1020, height: 680)
            let sampleVM = InterviewSessionViewModel.makePreviewSample(
                operatingMode: .maintenance,
                maintenanceTab: .settings,
                preset: .leetcode
            )
            previewContent = AnyView(MaintenanceStudioView(viewModel: sampleVM))

        case .none:
            targetSize = HUDTheme.defaultHUDSize
            let sampleVM = InterviewSessionViewModel.makePreviewSample(
                operatingMode: .interview,
                preset: .leetcode
            )
            previewContent = AnyView(StealthHUDView(viewModel: sampleVM))

        case .interviewSysDesign:
            targetSize = HUDTheme.defaultHUDSize
            let sampleVM = InterviewSessionViewModel.makePreviewSample(
                operatingMode: .interview,
                preset: .systemDesign
            )
            previewContent = AnyView(StealthHUDView(viewModel: sampleVM))

        case .interviewExitGuard:
            targetSize = HUDTheme.defaultHUDSize
            let sampleVM = InterviewSessionViewModel.makePreviewSample(
                operatingMode: .interview,
                preset: .leetcode,
                showExitGuard: true
            )
            previewContent = AnyView(StealthHUDView(viewModel: sampleVM))

        case .compact:
            targetSize = CGSize(width: 560, height: 44)
            let sampleVM = InterviewSessionViewModel.makePreviewSample(
                compactPillMode: true,
                operatingMode: .interview,
                preset: .leetcode
            )
            previewContent = AnyView(StealthHUDView(viewModel: sampleVM))

        case .diff:
            targetSize = CGSize(width: 920, height: 580)
            let sampleVM = InterviewSessionViewModel.makePreviewSample(
                showCodeDiff: true,
                operatingMode: .interview,
                preset: .leetcode
            )
            previewContent = AnyView(StealthHUDView(viewModel: sampleVM))

        case .ambientDormant:
            targetSize = CGSize(width: 236, height: 36)
            let sampleVM = InterviewSessionViewModel.makePreviewSample(
                operatingMode: .interview,
                preset: .leetcode,
                ambientStage: .dormant,
                surfaceStyle: .matteObsidian
            )
            previewContent = AnyView(StealthHUDView(viewModel: sampleVM))

        case .ambientWhisper:
            targetSize = CGSize(width: 560, height: 104)
            let sampleVM = InterviewSessionViewModel.makePreviewSample(
                operatingMode: .interview,
                preset: .leetcode,
                ambientStage: .whisper,
                surfaceStyle: .matteObsidian
            )
            previewContent = AnyView(StealthHUDView(viewModel: sampleVM))

        case .ambientWhisperFrosted:
            targetSize = CGSize(width: 560, height: 104)
            let sampleVM = InterviewSessionViewModel.makePreviewSample(
                operatingMode: .interview,
                preset: .systemDesign,
                ambientStage: .whisper,
                surfaceStyle: .frostedGlass,
                sampleWhisper: AmbientWhisper(
                    headline: "Lead with local burst leases + 50ms async gossip to shield hot Redis keys.",
                    detail: "Cite Payment Ledger: 2.4M RPS · 82% lower Redis CPU · bounded burst drift",
                    category: .metricRecall,
                    ttlSeconds: 12.0,
                    isFromTier2Stream: false
                )
            )
            previewContent = AnyView(StealthHUDView(viewModel: sampleVM))

        case .ambientExpandedFrosted:
            targetSize = HUDTheme.defaultHUDSize
            let sampleVM = InterviewSessionViewModel.makePreviewSample(
                operatingMode: .interview,
                preset: .leetcode,
                ambientStage: .expanded,
                surfaceStyle: .frostedGlass
            )
            previewContent = AnyView(StealthHUDView(viewModel: sampleVM))
        }

        let previewView = previewContent
            .frame(width: targetSize.width, height: targetSize.height)
            .padding(0)

        let renderer = ImageRenderer(content: previewView)
        renderer.scale = 2.0
        renderer.proposedSize = ProposedViewSize(targetSize)

        guard let cgImage = renderer.cgImage else {
            fputs("Error: ImageRenderer failed to produce CGImage for preview.\n", stderr)
            fflush(stderr)
            exit(1)
        }

        let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
        bitmapRep.size = targetSize

        guard let pngData = bitmapRep.representation(using: .png, properties: [:]) else {
            fputs("Error: Failed to encode PNG data from NSBitmapImageRep.\n", stderr)
            fflush(stderr)
            exit(1)
        }

        let url = URL(fileURLWithPath: trimmedPath)
        do {
            let parentDir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
            try pngData.write(to: url, options: .atomic)
            print("Rendered InterviewMate preview (\(cgImage.width)x\(cgImage.height), preset=\(preset.rawValue)) -> \(url.path)")
            fflush(stdout)
            exit(0)
        } catch {
            fputs("Error writing preview PNG to \(trimmedPath): \(error.localizedDescription)\n", stderr)
            fflush(stderr)
            exit(1)
        }
    }
}

// MARK: - Codable CLI Output DTO for `--stealth-self-check`

private struct StealthAuditCLIJSON: Encodable {
    struct WindowEntry: Encodable {
        let id: Int
        let title: String
        let windowClass: String
        let nsSharingTypeRaw: UInt
        let cgSharingState: Int?
        let layer: Int?
        let isOnScreen: Bool
        let isStealthCompliant: Bool
    }

    let pid: Int32
    let timestamp: Date
    let activationPolicyIsAccessory: Bool
    let lsUIElementEnabled: Bool
    let allWindowsCompliant: Bool
    let visualCapturePassed: Bool?
    let windowCount: Int
    let windows: [WindowEntry]
    let notes: [String]

    init(report: StealthAuditReport, pid: Int32) {
        self.pid = pid
        self.timestamp = report.timestamp
        self.activationPolicyIsAccessory = report.activationPolicyIsAccessory
        self.lsUIElementEnabled = report.lsUIElementEnabled
        self.allWindowsCompliant = report.allWindowsCompliant
        self.visualCapturePassed = report.visualCapturePassed
        self.windowCount = report.windows.count
        self.windows = report.windows.map {
            WindowEntry(
                id: $0.id,
                title: $0.title,
                windowClass: $0.windowClass,
                nsSharingTypeRaw: $0.nsSharingTypeRaw,
                cgSharingState: $0.cgSharingState,
                layer: $0.layer,
                isOnScreen: $0.isOnScreen,
                isStealthCompliant: $0.isStealthCompliant
            )
        }
        self.notes = report.notes
    }
}
