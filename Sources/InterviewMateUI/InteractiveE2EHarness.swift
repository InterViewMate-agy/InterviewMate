import AppKit
import CoreGraphics
import CoreText
import Foundation
import InterviewMateCore
import InterviewMatePlatform
import os
import SwiftUI

/// Automated real-app interactive end-to-end verification harness (`--e2e-interactive-check`).
///
/// Boots real `NSApplication`, real `MaintenanceWindowController`, real `StealthWindowController` +
/// `StealthPanel` + `StealthHoverTrackingView`, real `StealthWindowGuard`, real `FileMemoryStore`
/// (in an isolated `/tmp` directory), real `DocumentImportService` (parsing a freshly synthesized
/// 2-page PDF CV & Markdown deck), real `LiveWireCodec`, real `PromptBuilder`, real `MemoryBudgeter`,
/// real `InterviewHotKeyDispatcher` (exercising all 19 `GlobalHotKeyAction`s), real `HoldToExitController`,
/// real `InterviewSessionViewModel`, and real mounted SwiftUI `NSHostingView`s (`MaintenanceStudioView`
/// + `StealthHUDView`), paired with deterministic in-process AI/audio/screen/permission stubs so ZERO
/// network calls, Keychain prompts, or OS permission dialogs occur.
@MainActor
enum InteractiveE2EHarness {

    private struct CheckReport: Encodable {
        let index: Int
        let name: String
        let passed: Bool
        let detail: String
    }

    private struct E2EReportJSON: Encodable {
        let passedChecks: Int
        let totalChecks: Int
        let durationMs: Int
        let checks: [CheckReport]
        let failures: [String]
    }

    static func runAndExit() async -> Never {
        let startedAt = Date()
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("im-e2e-\(UUID().uuidString)", isDirectory: true)
        let suiteName = "com.interviewmate.e2e.\(UUID().uuidString)"
        let tempDefaults = UserDefaults(suiteName: suiteName) ?? .standard

        try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        func cleanup() {
            tempDefaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempRoot)
        }

        // Real core persistence, wire codec, prompt builder & memory budgeter; deterministic AI & secret stubs
        let memoryStore = FileMemoryStore(baseDirectory: tempRoot.appendingPathComponent("Memory", isDirectory: true))
        let settingsStore = SettingsStore(userDefaults: tempDefaults, storageKey: "e2e.settings")
        let secretStore = E2ESecretStore(apiKey: "AIzaE2EDeterministicKey98765")
        let geminiClient = E2EGeminiClient()
        let liveClient = E2EGeminiLiveClient()
        let promptBuilder = PromptBuilder()
        let memoryBudgeter = MemoryBudgeter()
        let memoryOrchestrator = E2EMemoryOrchestrator()

        let core = CoreServiceBundle(
            geminiClient: geminiClient,
            liveClient: liveClient,
            secretStore: secretStore,
            settingsStore: settingsStore,
            promptBuilder: promptBuilder,
            memoryStore: memoryStore,
            memoryBudgeter: memoryBudgeter,
            memoryOrchestrator: memoryOrchestrator
        )

        // Real macOS Windowing, StealthPanel, StealthHoverTrackingView, StealthWindowGuard & DocumentImportService
        let windowGuard = StealthWindowGuard()
        let windowController = StealthWindowController(windowGuard: windowGuard)
        let maintenanceWindow = MaintenanceWindowController()
        let documentImport = DocumentImportService()
        let screenCapture = E2EScreenCaptureService()
        let screenWatcher = E2EScreenWatcher()
        let contextMonitor = E2EContextMonitor()
        let rawAudioStream = E2ERawAudioStreamService()
        let localTranscription = E2ELocalTranscriptionService()
        let hotKeys = E2EHotKeyService()
        let permissions = E2EPermissionsService()

        let platform = PlatformServiceBundle(
            windowGuard: windowGuard,
            windowController: windowController,
            maintenanceWindow: maintenanceWindow,
            screenCapture: screenCapture,
            screenWatcher: screenWatcher,
            contextMonitor: contextMonitor,
            rawAudioStream: rawAudioStream,
            localTranscription: localTranscription,
            hotKeys: hotKeys,
            permissions: permissions,
            documentImport: documentImport
        )

        let vm = InterviewSessionViewModel(core: core, platform: platform, isPreviewMode: false)
        vm.ambientTimingScale = 0.08 // 3s ghostDim -> 240ms, 8s TTL/autoRecede -> 640ms, 10s cooldown -> 800ms

        var hudHostingView: NSHostingView<AnyView>?
        var hotKeysRegisteredCount = 0
        var hotKeysUnregisteredCount = 0

        vm.onMountInterviewHUD = {
            if hudHostingView == nil {
                let rootView = StealthHUDView(viewModel: vm)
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
                hudHostingView = host
                windowController.setContentView(host)
            }
        }
        // Wire REAL shared 19-hotkey dispatcher identically to InterviewMateAppDelegate
        vm.onRegisterInterviewHotKeys = { [weak vm] in
            hotKeysRegisteredCount += 1
            try? hotKeys.registerDefaults { [weak vm] action in
                guard let vm else { return }
                InterviewHotKeyDispatcher.handle(action, viewModel: vm)
            }
        }
        vm.onUnregisterInterviewHotKeys = {
            hotKeysUnregisteredCount += 1
            hotKeys.unregisterAll()
        }

        // Mount real Maintenance Studio window
        maintenanceWindow.setContentView(AnyView(MaintenanceStudioView(viewModel: vm)))
        maintenanceWindow.show()
        await pumpRunLoop(milliseconds: 140)

        var checks: [CheckReport] = []
        var failures: [String] = []

        func record(_ index: Int, _ name: String, _ passed: Bool, _ detail: String) {
            checks.append(CheckReport(index: index, name: name, passed: passed, detail: detail))
            if !passed {
                failures.append("[\(index)] \(name): \(detail)")
            }
        }

        // =========================================================================
        // CHECK 1: Maintenance Studio launch, mounted NSHostingView bounds & standard main menu
        // =========================================================================
        do {
            let isRegular = NSApp.activationPolicy() == .regular
            let hasMainMenu = (NSApp.mainMenu?.items.count ?? 0) >= 3
            let maintVisible = maintenanceWindow.isVisible
            let maintBounds = maintenanceWindow.window.contentView?.bounds ?? .zero
            let maintLayoutOK = maintBounds.width >= 800 && maintBounds.height >= 500
            let stealthHidden = !windowController.isVisible
            let hotKeysInactive = !hotKeys.isRegistered
            let modeOK = vm.operatingMode == .maintenance
            let ok = isRegular && hasMainMenu && maintVisible && maintLayoutOK && stealthHidden && hotKeysInactive && modeOK
            record(
                1,
                "Maintenance Studio launch, NSHostingView bounds & standard main menu",
                ok,
                "regular=\(isRegular), mainMenuItems=\(NSApp.mainMenu?.items.count ?? 0), maintBounds=\(Int(maintBounds.width))x\(Int(maintBounds.height)), stealthHidden=\(stealthHidden), hotKeysInactive=\(hotKeysInactive)"
            )
        }

        // =========================================================================
        // CHECK 2: All 5 Maintenance tabs + Ambient settings editing, clamping & persistence
        // =========================================================================
        do {
            for tab in MaintenanceTab.allCases {
                vm.selectedMaintenanceTab = tab
                await pumpRunLoop(milliseconds: 20)
            }
            vm.setAmbientPresenceStyle(.ambientAutoExpand)
            vm.setAmbientSurfaceStyle(.frostedGlass)
            vm.setEnableProactiveWhispers(false)
            vm.setWhisperCooldownSeconds(2.0) // clamps to 5
            vm.setGhostOpacity(0.05)          // clamps to 0.20
            vm.setGhostDimDelaySeconds(1.0)   // clamps to 3
            vm.setAutoRecedeDelaySeconds(2.0) // clamps to 8
            vm.setAutoExpandOnCodeOrDiff(false)
            vm.setDefaultAnchorTopCenter(false)

            let clampOK = vm.settings.ambient.whisperCooldownSeconds == 5.0
                && abs(vm.settings.ambient.ghostOpacity - 0.20) < 0.001
                && vm.settings.ambient.ghostDimDelaySeconds == 3.0
                && vm.settings.ambient.autoRecedeDelaySeconds == 8.0

            // Restore optimal Ambient test configuration & verify SettingsStore persistence
            vm.setAmbientPresenceStyle(.ambientWhisperFirst)
            vm.setAmbientSurfaceStyle(.matteObsidian)
            vm.setEnableProactiveWhispers(true)
            vm.setWhisperCooldownSeconds(10.0)
            vm.setGhostDimEnabled(true)
            vm.setGhostDimDelaySeconds(3.0)
            vm.setGhostOpacity(0.42)
            vm.setAutoRecedeEnabled(true)
            vm.setAutoRecedeDelaySeconds(8.0)
            vm.setAutoExpandOnCodeOrDiff(true)
            vm.setDefaultAnchorTopCenter(true)
            await vm.flushPendingSaves()

            let persisted = settingsStore.load()
            let persistedOK = persisted.ambient.presenceStyle == .ambientWhisperFirst
                && persisted.ambient.surfaceStyle == .matteObsidian
                && persisted.ambient.ghostDimDelaySeconds == 3.0
                && abs(persisted.ambient.ghostOpacity - 0.42) < 0.001
                && persisted.ambient.autoRecedeDelaySeconds == 8.0

            let ok = MaintenanceTab.allCases.count == 5 && clampOK && persistedOK
            record(
                2,
                "All 5 Maintenance tabs & Ambient settings clamping/persistence",
                ok,
                "tabs=\(MaintenanceTab.allCases.count), clampOK=\(clampOK), persistedOK=\(persistedOK)"
            )
        }

        // =========================================================================
        // CHECK 3: Gemini 4+ model enforcement & ordered Fallback Model Chain
        // =========================================================================
        do {
            let rejected35 = !vm.selectReasonerModel("gemini-3.5-flash-lite")
            let rejected38 = !vm.selectReasonerModel("gemini-3.8-flash")
            let rejectedArgon = !vm.selectScreenAnalysisModel("gemini-4-argon")
            let rejectedFallback = !vm.addFallbackModel("gemini-2.5-pro")

            let acceptedPrimary = vm.selectReasonerModel("gemini-4-hydrogen")
            let acceptedDeep = vm.selectScreenAnalysisModel("gemini-4-neon")
            vm.updateFallbackModelChain(["gemini-4-neon", "gemini-3.8-flash", "gemini-4-carbon", "gemini-4-hydrogen"])
            let filteredOK = vm.settings.fallbackModelChain == ["gemini-4-neon", "gemini-4-carbon", "gemini-4-hydrogen"]
            vm.moveFallbackModelDown(at: 1)
            let reorderedOK = vm.settings.fallbackModelChain == ["gemini-4-neon", "gemini-4-hydrogen", "gemini-4-carbon"]
            let added5 = vm.addFallbackModel("gemini-5-flash")
            vm.removeFallbackModel(id: "gemini-5-flash")
            let addRemoveOK = added5 && vm.settings.fallbackModelChain == ["gemini-4-neon", "gemini-4-hydrogen", "gemini-4-carbon"]

            let ok = rejected35 && rejected38 && rejectedArgon && rejectedFallback
                && acceptedPrimary && acceptedDeep && filteredOK && reorderedOK && addRemoveOK
            record(
                3,
                "Gemini 4+ model policy & ordered Fallback Chain editor",
                ok,
                "rejectedLegacy=\(rejected35 && rejected38 && rejectedArgon && rejectedFallback), chain=\(vm.settings.fallbackModelChain.joined(separator: "->"))"
            )
        }

        // =========================================================================
        // CHECK 4: Real 2-page PDF CV + MD Research Deck, SHA-256, diff extraction & delete cleanup
        // =========================================================================
        let cvMarker = "E2E_UNIQUE_CV_PAYMENT_LEDGER_MARKER"
        do {
            let pdfURL = tempRoot.appendingPathComponent("Alex_Chen_Staff_CV_2026.pdf")
            let pdfCreated = createTwoPageTestPDF(
                at: pdfURL,
                page1Text: "Alex Chen — Staff Distributed Systems Engineer. \(cvMarker). Architected multi-region payment ledger at 2.4M peak RPS.",
                page2Text: "Page 2: Built local-lease token bucket rate limiter cutting Redis CPU by 82 percent and leading 6 engineers."
            )

            await vm.importCVFromURL(pdfURL)
            let cvDoc = vm.globalMemory.documents.first(where: { $0.kind == .cvResume })
            let pdfImportedOK = pdfCreated
                && cvDoc != nil
                && cvDoc?.pageCount == 2
                && vm.globalMemory.cvText.contains(cvMarker)
                && vm.settings.context.resumeSummary.contains(cvMarker)

            let deckV1URL = tempRoot.appendingPathComponent("KV_Quant_Deck.md")
            let deckV1Text = "# Speculative KV Quantization Deck v1\nAchieved 1.6x serving throughput on 32K context."
            try? deckV1Text.write(to: deckV1URL, atomically: true, encoding: .utf8)
            let deckV1 = await vm.importContextDocument(from: deckV1URL, kind: .researchDeck, title: "KV Quant Deck")

            let deckV2URL = tempRoot.appendingPathComponent("KV_Quant_Deck_v2.md")
            let deckV2Text = "# Speculative KV Quantization Deck v2\nAchieved 2.3x serving throughput on 128K context with <0.2% perplexity delta."
            try? deckV2Text.write(to: deckV2URL, atomically: true, encoding: .utf8)
            let deckV2 = await vm.importContextDocument(
                from: deckV2URL,
                kind: .researchDeck,
                title: "KV Quant Deck",
                replacingDocumentID: deckV1?.id
            )

            let shaUpdatedOK = deckV1 != nil && deckV2 != nil
                && deckV1?.id == deckV2?.id
                && deckV1?.contentHash != deckV2?.contentHash

            if let deckID = deckV2?.id {
                await vm.analyzeDocumentForUpdates(documentID: deckID)
            }
            let pendingCountBefore = vm.pendingDocumentCandidates.count
            let allPending = vm.pendingDocumentCandidates.allSatisfy { $0.status == .pending }
            let noAutoMutate = vm.globalMemory.projects.isEmpty

            if let firstCandID = vm.pendingDocumentCandidates.first?.id {
                vm.setDocumentCandidateStatus(id: firstCandID, status: .approved)
                vm.commitApprovedDocumentCandidates()
            }
            let diskGlobal = try? memoryStore.loadGlobalMemory()
            let committedOK = (diskGlobal?.projects.count ?? 0) == 1 && vm.pendingDocumentCandidates.isEmpty

            vm.selectedDocumentKindFilter = .cvResume
            if let cvID = cvDoc?.id {
                vm.deleteContextDocument(id: cvID)
            }
            let deleteCleanupOK = vm.globalMemory.cvText.isEmpty
                && vm.globalMemory.cvSourceFilename == nil
                && vm.settings.context.resumeSummary.isEmpty
                && vm.selectedDocumentKindFilter == nil

            // Re-import CV so Check 11 verifies LeetCode ZERO-CV-leakage against real populated CV!
            await vm.importCVFromURL(pdfURL)
            await vm.flushPendingSaves()

            let ok = pdfImportedOK && shaUpdatedOK && pendingCountBefore == 1 && allPending
                && noAutoMutate && committedOK && deleteCleanupOK
                && vm.globalMemory.cvText.contains(cvMarker)
            record(
                4,
                "Real 2-page PDF CV & Research Deck import, SHA-256 diff extraction & cleanup",
                ok,
                "pdfPages=\(cvDoc?.pageCount ?? 0), shaUpdated=\(shaUpdatedOK), pending=\(pendingCountBefore), committed=\(committedOK), deleteCleanup=\(deleteCleanupOK)"
            )
        }

        // =========================================================================
        // CHECK 5: Prep Session + Prep Brief + Post-Interview Review & Confirmed Promotion
        // =========================================================================
        do {
            let session = vm.createSession(
                company: "Stripe",
                role: "Staff Distributed Systems Engineer",
                roundMode: .coding,
                jd: "High-throughput API gateways, TTL LRU caches, and multi-region ledgers."
            )
            vm.addPrepTopic("O(1) TTL-LRU Cache")
            vm.updatePrepNotes("Use monotonic clocks for TTL boundary checks.")
            await vm.runPrepSession()
            await vm.flushPendingSaves()

            let loadedSession = try? memoryStore.loadSession(id: session.id)
            let prepSavedOK = (loadedSession?.prepBrief?.topicCheatsheets.isEmpty == false)
                && loadedSession?.prepBrief?.customPrepNotes == "Use monotonic clocks for TTL boundary checks."

            vm.addLiveCommitment("Proposed 32-bucket striped locks")
            await vm.generateReviewPromotions()
            let reviewCount = vm.activeSession?.promotionCandidates.count ?? 0
            let reviewAllPending = vm.activeSession?.promotionCandidates.allSatisfy { $0.status == .pending } ?? false

            for cand in vm.activeSession?.promotionCandidates ?? [] {
                if cand.category == .technicalNote || cand.category == .studyGap {
                    vm.setPromotionStatus(id: cand.id, status: .approved)
                }
            }
            vm.commitApprovedPromotions()
            await vm.flushPendingSaves()

            let reloadedGlobal = try? memoryStore.loadGlobalMemory()
            let notePromoted = (reloadedGlobal?.technicalNotes.count ?? 0) == 1
            let factNotPromoted = reloadedGlobal?.permanentFacts.isEmpty ?? false
            let studyGapKept = vm.activeSession?.promotionCandidates.contains(where: { $0.category == .studyGap }) ?? false

            let ok = prepSavedOK && reviewCount == 3 && reviewAllPending && notePromoted && factNotPromoted && studyGapKept
            record(
                5,
                "Prep Session, Prep Brief & Post-Interview confirmed promotion",
                ok,
                "prepSaved=\(prepSavedOK), reviewCandidates=\(reviewCount), notePromoted=\(notePromoted), studyGapKept=\(studyGapKept)"
            )
        }

        // =========================================================================
        // CHECK 6: Multi-Display routing & 6 specialized Interview Presets
        // =========================================================================
        do {
            vm.refreshConnectedDisplays()
            let displaysOK = !vm.connectedDisplays.isEmpty
            vm.setHUDDisplayMode(.primaryDisplay)
            vm.setCaptureDisplayMode(.followInterviewApp)

            var allPresetsValid = InterviewPresetKind.allCases.count == 6
            for kind in InterviewPresetKind.allCases {
                let p = InterviewPresetProfile.builtIn(for: kind)
                if !GeminiModel.isSupportedGemini4OrNewer(p.defaultPrimaryModelID) || p.quickChips.isEmpty {
                    allPresetsValid = false
                }
            }
            let quantProfile = InterviewPresetProfile.builtIn(for: .quant)
            let quantOK = !quantProfile.usesGlobalMemory
                && quantProfile.usesPrepBrief
                && quantProfile.usesLiveLocalMemory
                && quantProfile.defaultPrimaryModelID == "gemini-4-carbon"
                && quantProfile.quickChips.count == 5
            vm.selectPreset(.leetcode)

            let ok = displaysOK
                && allPresetsValid
                && quantOK
                && vm.settings.hudDisplayMode == .primaryDisplay
                && vm.settings.captureDisplayMode == .followInterviewApp
                && vm.settings.selectedPreset == .leetcode
                && !vm.activePresetProfile.usesGlobalMemory
            record(
                6,
                "Multi-Display routing & 6 specialized Interview Presets",
                ok,
                "displays=\(vm.connectedDisplays.count), presets=\(InterviewPresetKind.allCases.count), quantOK=\(quantOK), active=\(vm.settings.selectedPreset.rawValue)"
            )
        }

        // =========================================================================
        // CHECK 7: Enter Stealth Interview Mode -> Top-Center 236×36, NSHostingView bounds & WindowServer audit
        // =========================================================================
        do {
            await vm.enterInterviewMode(preset: .leetcode)
            await pumpRunLoop(milliseconds: 160)

            let policyAccessory = NSApp.activationPolicy() == .accessory
            let maintHidden = !maintenanceWindow.isVisible
            let panelVisible = windowController.isVisible
            let stageDormant = vm.ambientStage == .dormant
            let anchorTopCenter = windowController.currentAnchorPreset == .topCenter
            let presetDormant = windowController.layoutPreset == .ambientDormant
            let frame = windowController.panelFrame
            let sizeOK = abs(frame.width - 236) <= 6 && abs(frame.height - 36) <= 6
            let hostBounds = hudHostingView?.bounds ?? .zero
            let hostLayoutOK = abs(hostBounds.width - 236) <= 6 && abs(hostBounds.height - 36) <= 6
            let noShadow = !windowController.panel.hasShadow
            let transientOK = windowController.panel.collectionBehavior.contains(.transient)
            let hotKeysOK = hotKeysRegisteredCount == 1 && hotKeys.isRegistered

            let audit = await windowGuard.runSelfAudit(includeVisualCaptureTest: false)
            let onScreenWindows = audit.windows.filter(\.isOnScreen)
            let primaryWin = onScreenWindows.first(where: { $0.windowClass.contains("StealthPanel") }) ?? onScreenWindows.first
            let cgSharingOK = (primaryWin?.cgSharingState == nil) || (primaryWin?.cgSharingState == 0)
            let auditOK = audit.allWindowsCompliant
                && onScreenWindows.count == 1
                && (primaryWin?.windowClass.contains("StealthPanel") ?? false)
                && primaryWin?.nsSharingTypeRaw == 0
                && cgSharingOK

            let ok = policyAccessory && maintHidden && panelVisible && stageDormant
                && anchorTopCenter && presetDormant && sizeOK && hostLayoutOK
                && noShadow && transientOK && hotKeysOK && auditOK
            record(
                7,
                "Enter Stealth Interview Mode: .accessory, Top-Center 236×36, NSHostingView & WindowServer audit",
                ok,
                "accessory=\(policyAccessory), stage=\(vm.ambientStage.rawValue), anchor=\(windowController.currentAnchorPreset.rawValue), frame=\(Int(frame.width))x\(Int(frame.height)), host=\(Int(hostBounds.width))x\(Int(hostBounds.height)), hotKeys=\(hotKeysOK), auditOK=\(auditOK)"
            )
        }

        // =========================================================================
        // CHECK 8: Strict Interview Mode Locking across ALL mutators
        // =========================================================================
        do {
            let origKey = try? secretStore.loadAPIKey()
            let origPrimary = vm.settings.selectedModelID
            let origChain = vm.settings.fallbackModelChain
            let origPreset = vm.settings.selectedPreset
            let origHUDDisplay = vm.settings.hudDisplayMode
            let origPresence = vm.settings.ambient.presenceStyle
            let origSurface = vm.settings.ambient.surfaceStyle
            let origProactive = vm.settings.ambient.enableProactiveWhispers
            let origGhost = vm.settings.ambient.ghostDimEnabled
            let origRecede = vm.settings.ambient.autoRecedeEnabled
            let origProjectsCount = vm.globalMemory.projects.count

            vm.saveAPIKey("AIzaBlockedInInterview")
            _ = vm.selectReasonerModel("gemini-4-carbon")
            vm.updateFallbackModelChain(["gemini-4-hydrogen"])
            vm.selectPreset(.behavioral)
            vm.setHUDDisplayMode(.followActive)
            vm.setCaptureDisplayMode(.primaryDisplay)
            vm.setAmbientPresenceStyle(.classicHUD)
            vm.setAmbientSurfaceStyle(.frostedGlass)
            vm.setEnableProactiveWhispers(false)
            vm.setGhostDimEnabled(false)
            vm.setAutoRecedeEnabled(false)
            vm.addProjectCard(name: "Blocked", role: "Lead", summary: "Blocked", metricsCSV: "", stackCSV: "")
            vm.openDrawer(.settings)
            _ = await vm.pickAndImportCVFile()

            let ok = ((try? secretStore.loadAPIKey()) == origKey)
                && vm.settings.selectedModelID == origPrimary
                && vm.settings.fallbackModelChain == origChain
                && vm.settings.selectedPreset == origPreset
                && vm.settings.hudDisplayMode == origHUDDisplay
                && vm.settings.ambient.presenceStyle == origPresence
                && vm.settings.ambient.surfaceStyle == origSurface
                && vm.settings.ambient.enableProactiveWhispers == origProactive
                && vm.settings.ambient.ghostDimEnabled == origGhost
                && vm.settings.ambient.autoRecedeEnabled == origRecede
                && vm.globalMemory.projects.count == origProjectsCount
                && vm.activeDrawer == .none
            record(
                8,
                "Strict Interview Mode locking across credentials, models, memory, display & ambient mutators",
                ok,
                "locked=\(vm.isInterviewModeLocked), drawer=\(vm.activeDrawer.rawValue)"
            )
        }

        // =========================================================================
        // CHECK 9: Dormant Capsule -> Ghost Dim -> Real StealthHoverTrackingView Wake & Click-Through Suppress
        // =========================================================================
        do {
            let dimmed = await waitUntil(timeoutSeconds: 2.0) {
                vm.isGhostDimmed && windowController.panelOpacity < vm.settings.hudOpacity - 0.10
            }
            let dimmedOpacity = windowController.panelOpacity

            // Drive REAL StealthHoverTrackingView (not direct callback!)
            let trackingView = windowController.panel.hoverTrackingView
            trackingView.updateHoverState(true)
            let woke = await waitUntil(timeoutSeconds: 1.5) {
                vm.isHUDHovered && windowController.panel.isHovered && !vm.isGhostDimmed
                    && abs(windowController.panelOpacity - vm.settings.hudOpacity) < 0.08
            }
            // Confirm staying hovered keeps ghost-dim paused well past ghostDimDelay (240ms)
            await pumpRunLoop(milliseconds: 320)
            let stayedAwake = !vm.isGhostDimmed && vm.isHUDHovered

            // Dispatch ⌥⇧T Click-Through hotkey while hovered -> MUST suppress & reset hover to false!
            let dispatchedCTOn = hotKeys.dispatch(.toggleClickThrough)
            let ctSuppressedHover = dispatchedCTOn
                && vm.isClickThrough
                && !windowController.panel.isHovered
                && !vm.isHUDHovered
            // Re-attempt hover while click-through active -> MUST remain suppressed!
            trackingView.updateHoverState(true)
            let remainedSuppressed = !windowController.panel.isHovered && !vm.isHUDHovered

            _ = hotKeys.dispatch(.toggleClickThrough) // disable click-through
            let ctOffOK = !vm.isClickThrough

            let ok = dimmed && woke && stayedAwake && ctSuppressedHover && remainedSuppressed && ctOffOK
            record(
                9,
                "Ghost Dim -> Real HoverTrackingView Wake & ⌥⇧T Click-Through Hover Suppression",
                ok,
                "dimmed=\(dimmed) (\(String(format: "%.2f", dimmedOpacity))), woke=\(woke), stayedAwake=\(stayedAwake), ctSuppressed=\(ctSuppressedHover && remainedSuppressed)"
            )
        }

        // =========================================================================
        // CHECK 10: Real LiveWireCodec emit_ambient_whisper -> 560×104 -> Cooldown -> ⌥⇧W -> ⌥⇧H Resume -> TTL
        // =========================================================================
        do {
            // Start listening via real ⌥⇧L hotkey dispatch!
            _ = hotKeys.dispatch(.toggleListening)
            let listeningStarted = await waitUntil(timeoutSeconds: 1.5) { vm.isListening }
            liveClient.emit(.stateChanged(.ready))
            rawAudioStream.emit(RawAudioChunk(speaker: .interviewer, pcm16kMonoLE: Data(repeating: 1, count: 64), rmsLevel: 0.16, isSilentHint: false))

            // Decode REAL Gemini Live JSON server frame using real LiveWireCodec!
            let rawLiveJSON = """
            {
              "toolCall": {
                "functionCalls": [
                  {
                    "id": "call-e2e-whisper-1",
                    "name": "emit_ambient_whisper",
                    "args": {
                      "headline": "Watch inclusive nowMs >= expiresAt boundary on Test 4",
                      "detail": "Clear map[key] = nil when evicting stale node",
                      "category": "edgeCase",
                      "ttl_seconds": 8.0
                    }
                  }
                ]
              }
            }
            """
            let decoded = try? LiveWireCodec.decodeServerMessage(from: rawLiveJSON)
            let decodedWhisper: AmbientWhisper? = decoded?.events.compactMap { event -> AmbientWhisper? in
                if case .ambientWhisper(let w) = event { return w }
                return nil
            }.first
            let codecAckOK = decoded?.autoAcknowledgements.first?.functionName == "emit_ambient_whisper"
                && decoded?.autoAcknowledgements.first?.result == "whisper_displayed"

            if let decodedWhisper {
                liveClient.emit(.ambientWhisper(decodedWhisper))
            }

            let morphedToWhisper = await waitUntil(timeoutSeconds: 1.5) {
                vm.ambientStage == .whisper
                    && vm.activeWhisper?.id == decodedWhisper?.id
                    && abs(windowController.panelFrame.width - 560) <= 6
                    && abs(windowController.panelFrame.height - 104) <= 6
                    && abs((hudHostingView?.bounds.width ?? 0) - 560) <= 6
            }

            // Cooldown suppression: immediate second whisper must be ignored
            let w2 = AmbientWhisper(headline: "Should be suppressed by cooldown", category: .complexity, ttlSeconds: 8.0)
            liveClient.emit(.ambientWhisper(w2))
            await pumpRunLoop(milliseconds: 50)
            let cooldownSuppressed = vm.activeWhisper?.id == decodedWhisper?.id

            // ⌥⇧W hotkey dismisses Whisper -> Dormant (236×36)
            _ = hotKeys.dispatch(.toggleWhisper)
            let dismissedToDormant = await waitUntil(timeoutSeconds: 1.5) {
                vm.ambientStage == .dormant
                    && vm.activeWhisper == nil
                    && vm.lastDismissedWhisper?.id == decodedWhisper?.id
                    && abs(windowController.panelFrame.width - 236) <= 6
                    && abs(windowController.panelFrame.height - 36) <= 6
            }

            // ⌥⇧W hotkey recalls last dismissed Whisper -> Whisper (560×104)
            _ = hotKeys.dispatch(.toggleWhisper)
            let recalledToWhisper = await waitUntil(timeoutSeconds: 1.5) {
                vm.ambientStage == .whisper
                    && vm.activeWhisper?.id == decodedWhisper?.id
                    && abs(windowController.panelFrame.width - 560) <= 6
                    && abs(windowController.panelFrame.height - 104) <= 6
            }

            // H2 regression: ⌥⇧H hide then ⌥⇧H show while Whisper active MUST resume TTL & recede (never freeze!)
            _ = hotKeys.dispatch(.toggleHUD)
            let hidWhisper = !vm.isHUDVisible && !windowController.isVisible
            _ = hotKeys.dispatch(.toggleHUD)
            let reShownWhisper = vm.isHUDVisible && windowController.isVisible

            // Wait for resumed TTL auto-recede back to Dormant (236×36)
            let ttlReceded = await waitUntil(timeoutSeconds: 2.0) {
                vm.ambientStage == .dormant
                    && vm.activeWhisper == nil
                    && abs(windowController.panelFrame.width - 236) <= 6
                    && abs(windowController.panelFrame.height - 36) <= 6
            }

            let ok = listeningStarted && decodedWhisper != nil && codecAckOK && morphedToWhisper
                && cooldownSuppressed && dismissedToDormant && recalledToWhisper
                && hidWhisper && reShownWhisper && ttlReceded
            record(
                10,
                "Real LiveWireCodec emit_ambient_whisper -> 560×104 -> Cooldown -> ⌥⇧W -> ⌥⇧H TTL Resume",
                ok,
                "listening=\(listeningStarted), codecAck=\(codecAckOK), morphed=\(morphedToWhisper), cooldown=\(cooldownSuppressed), dismissed=\(dismissedToDormant), recalled=\(recalledToWhisper), hideShowResume=\(hidWhisper && reShownWhisper && ttlReceded)"
            )
        }

        // =========================================================================
        // CHECK 11: Mid-stream progressive Tier-2 Whisper, Esc no-yank (H4), ⌥⇧C cancel (H2) & Code Auto-Escalate
        // =========================================================================
        do {
            // Part A: Mid-stream cancel via ⌥⇧C clears "Thinking…" cleanly (H2 regression)
            geminiClient.setNextResponse(
                "**Lead:** Long streaming answer that will be cancelled mid-flight.",
                chunkDelayMs: 60
            )
            await vm.submitQuickQuestion("Stream to cancel", forceStandalone: true)
            let enteredThinking = await waitUntil(timeoutSeconds: 1.0) {
                vm.isGeneratingAnswer && vm.ambientStage == .whisper
            }
            _ = hotKeys.dispatch(.clearAnswer)
            let clearedThinkingOK = await waitUntil(timeoutSeconds: 1.5) {
                !vm.isGeneratingAnswer && vm.ambientStage == .dormant && vm.activeWhisper == nil
                    && abs(windowController.panelFrame.width - 236) <= 6
            }

            // Part B: Verbal multi-chunk answer stays in Whisper Ribbon & updates headline progressively
            geminiClient.setNextResponse(
                "**Lead:** Use a HashMap plus doubly linked list for strict O(1) lookup and eviction.\nAvoid wall-clock Date() due to NTP drift.",
                chunkDelayMs: 18
            )
            await vm.submitQuickQuestion("Explain the data structure for O(1) LRU cache", forceStandalone: true)
            let verbalFinished = await waitUntil(timeoutSeconds: 2.0) {
                !vm.isGeneratingAnswer && vm.currentAnswer?.isStreaming == false
            }
            let stayedWhisper = await waitUntil(timeoutSeconds: 1.5) {
                vm.ambientStage == .whisper
                    && vm.activeWhisper != nil
                    && !(vm.activeWhisper?.headline.contains("Thinking") ?? true)
                    && abs(windowController.panelFrame.width - 560) <= 6
                    && abs(windowController.panelFrame.height - 104) <= 6
            }

            // Part C: H4 regression — manual Esc collapse mid-stream MUST NOT yank HUD back open when code fence arrives!
            geminiClient.setNextResponse("""
            **Lead:** Starting explanation before code arrives in later chunk.

            ```swift
            func shouldNotYankOpen() -> Bool { true }
            ```
            """, chunkDelayMs: 55)
            await vm.submitQuickQuestion("Mid-stream Esc no-yank check", forceStandalone: true)
            let streamStarted = await waitUntil(timeoutSeconds: 1.0) { vm.isGeneratingAnswer && vm.ambientStage == .whisper }
            let escCollapsed = vm.handleEscapeKey()
            let streamFinished = await waitUntil(timeoutSeconds: 2.0) { !vm.isGeneratingAnswer }
            let stayedDormantNoYank = streamStarted && escCollapsed && streamFinished
                && vm.ambientStage == .dormant
                && abs(windowController.panelFrame.width - 236) <= 6

            // Part D: Coding answer WITH code fence -> auto-escalates Whisper -> Expanded (780×560) + ZERO CV leak!
            geminiClient.setNextResponse("""
            **Lead:** Evict inclusively when `nowMs >= node.expiresAt` and clear `map[key] = nil`.

            ```swift
            final class TTLLRUCache {
                var map: [Int: Int] = [:]
                func get(_ key: Int, nowMs: UInt64, expiresAt: UInt64) -> Int? {
                    if nowMs >= expiresAt {
                        map[key] = nil
                        return nil
                    }
                    return map[key]
                }
            }
            ```
            """, chunkDelayMs: 15)
            await vm.submitQuickQuestion("Write the Swift code for get() with TTL expiry", forceStandalone: true)
            let codeFinished = await waitUntil(timeoutSeconds: 2.0) {
                !vm.isGeneratingAnswer && vm.currentAnswer?.isStreaming == false
            }
            let autoEscalated = await waitUntil(timeoutSeconds: 1.5) {
                vm.ambientStage == .expanded
                    && vm.activeWhisper == nil
                    && abs(windowController.panelFrame.width - 780) <= 8
                    && abs(windowController.panelFrame.height - 560) <= 8
                    && abs((hudHostingView?.bounds.width ?? 0) - 780) <= 8
            }
            let lastSystemPrompt = geminiClient.lastRecordedRequest?.systemInstruction ?? ""
            let zeroCVLeaked = !lastSystemPrompt.contains(cvMarker)

            let ok = enteredThinking && clearedThinkingOK && verbalFinished && stayedWhisper
                && stayedDormantNoYank && codeFinished && autoEscalated && zeroCVLeaked
            record(
                11,
                "Tier-2 Streaming: ⌥⇧C cancel (H2), verbal Whisper, Esc no-yank (H4), Code Auto-Escalate & Zero CV Leak",
                ok,
                "cancelOK=\(enteredThinking && clearedThinkingOK), stayedWhisper=\(stayedWhisper), noYank=\(stayedDormantNoYank), autoEscalated=\(autoEscalated), zeroCVLeaked=\(zeroCVLeaked)"
            )
        }

        // =========================================================================
        // CHECK 12: Expanded HUD hotkeys (⌥⇧Q/S/D/[/]/Arrows/Space/M/Z/H), Diff, Fallback Routing & Auto-Recede
        // =========================================================================
        do {
            // 1. Preset Quick Chip
            if let chip = vm.activePresetProfile.quickChips.first(where: { !$0.isDebugAction }) {
                geminiClient.setNextResponse("**Lead:** Both `get` and `put` remain strictly O(1) amortized with bounded tail probing.", chunkDelayMs: 12)
                await vm.applyPresetQuickChip(chip)
                _ = await waitUntil(timeoutSeconds: 2.0) { !vm.isGeneratingAnswer }
            }
            let multiTurnOK = vm.answers.count >= 2

            // 2. Stage 2 screenshots via ⌥⇧Q hotkey + Solve via ⌥⇧S hotkey
            _ = hotKeys.dispatch(.stageScreenshot)
            _ = await waitUntil(timeoutSeconds: 1.5) { vm.stagedScreenshots.count == 1 }
            _ = hotKeys.dispatch(.stageScreenshot)
            let stagedTwo = await waitUntil(timeoutSeconds: 1.5) { vm.stagedScreenshots.count == 2 }

            geminiClient.setNextResponse("""
            **Lead:** Fixed edge case in `get()`.
            ```swift
            final class TTLLRUCache {
                var map: [Int: Int] = [:]
                func get(_ key: Int, nowMs: UInt64, expiresAt: UInt64) -> Int? {
                    if nowMs > expiresAt {
                        return nil
                    }
                    return map[key]
                }
            }
            ```
            """, chunkDelayMs: 12)
            _ = hotKeys.dispatch(.captureScreen)
            let solveDone = await waitUntil(timeoutSeconds: 2.0) {
                vm.stagedScreenshots.isEmpty && !vm.isGeneratingAnswer && vm.currentAnswer?.attachedScreenCount == 2
            }

            // 3. Debug Screen via ⌥⇧D hotkey + Diff View (1040×620) + Auto-Recede Pause Lock
            geminiClient.setNextResponse("""
            **Lead:** Inclusive `>=` check and map cleanup fix test 4.
            ```swift
            final class TTLLRUCache {
                var map: [Int: Int] = [:]
                func get(_ key: Int, nowMs: UInt64, expiresAt: UInt64) -> Int? {
                    if nowMs >= expiresAt {
                        map[key] = nil
                        return nil
                    }
                    return map[key]
                }
            }
            ```
            """, chunkDelayMs: 12)
            let answersBeforeDebug = vm.answers.count
            _ = hotKeys.dispatch(.debugScreen)
            let debugDone = await waitUntil(timeoutSeconds: 2.0) {
                vm.answers.count > answersBeforeDebug && !vm.isGeneratingAnswer
            }
            let hasDiff = !(vm.currentAnswer?.codeDiffLines.isEmpty ?? true)
            vm.toggleCodeDiffView()
            let wideDiffOK = await waitUntil(timeoutSeconds: 1.5) {
                vm.isShowingCodeDiff
                    && windowController.layoutPreset == .wideDiff
                    && windowController.panelFrame.width > 820
            }
            await pumpRunLoop(milliseconds: 760) // past 640ms auto-recede
            let diffPausedRecede = vm.ambientStage == .expanded && vm.isShowingCodeDiff
            vm.toggleCodeDiffView()
            _ = await waitUntil(timeoutSeconds: 1.5) { !vm.isShowingCodeDiff && windowController.layoutPreset == .standardHUD }

            // 4. Quick Ask focus pause lock
            vm.prepareQuickAskInput()
            let quickAskFocusedOK = vm.isQuickAskFocused && windowController.allowsKeyInput
            await pumpRunLoop(milliseconds: 760)
            let quickAskPausedRecede = vm.ambientStage == .expanded && vm.isQuickAskFocused
            vm.isQuickAskFocused = false

            // 5. Real hotkey dispatch for Scroll (⌥⇧[/]), Nudge (⌥⇧Arrows), Snap (⌥⇧Space), Next Display (⌥⇧M)
            let scrollBefore = vm.scrollTick
            _ = hotKeys.dispatch(.scrollAnswerDown)
            _ = hotKeys.dispatch(.scrollAnswerUp)
            let scrollOK = vm.scrollTick == scrollBefore + 2

            let anchorBeforeSnap = windowController.currentAnchorPreset
            let frameBeforeSnap = windowController.panelFrame
            _ = hotKeys.dispatch(.snapPosition)
            let snapChangedOK = windowController.currentAnchorPreset != anchorBeforeSnap
                && (abs(windowController.panelFrame.origin.x - frameBeforeSnap.origin.x) >= 1
                    || abs(windowController.panelFrame.origin.y - frameBeforeSnap.origin.y) >= 1)

            // Nudge all 4 directions via real hotkeys (starting from snapped non-edge/edge)
            let frameBeforeNudge = windowController.panelFrame
            _ = hotKeys.dispatch(.moveLeft)
            _ = hotKeys.dispatch(.moveDown)
            let nudgedLeftDown = windowController.panelFrame.origin != frameBeforeNudge.origin
            _ = hotKeys.dispatch(.moveRight)
            _ = hotKeys.dispatch(.moveUp)

            _ = hotKeys.dispatch(.moveNextDisplay)
            let nextDisplayHandled = (vm.lastObserverNote?.contains("HUD moved") ?? false) || vm.connectedDisplays.count == 1
            // Restore topCenter anchor cleanly for subsequent checks
            windowController.setAnchorPreset(.topCenter, animated: false)

            // 6. Manual fallback cycling skips active primary (gemini-4-neon), routes REAL request through gemini-4-hydrogen, then wraps to nil!
            vm.cycleToNextFallbackModel()
            let steppedToHydrogen = vm.activeManualFallbackModelID == "gemini-4-hydrogen"
            geminiClient.setNextResponse("**Lead:** Served via manual fallback model.", chunkDelayMs: 10)
            await vm.submitQuickQuestion("Verify manual fallback routing", forceStandalone: true)
            _ = await waitUntil(timeoutSeconds: 2.0) { !vm.isGeneratingAnswer }
            let routedHydrogenOK = geminiClient.lastRecordedRequest?.modelID == "gemini-4-hydrogen"
            vm.cycleToNextFallbackModel() // gemini-4-carbon
            let steppedToCarbon = vm.activeManualFallbackModelID == "gemini-4-carbon"
            vm.cycleToNextFallbackModel() // wraps back to nil (primary)
            let wrappedPrimaryOK = vm.activeManualFallbackModelID == nil

            // 7. ⌥⇧Z collapses Expanded -> Dormant & expands back -> then idle Auto-Recede collapses Expanded -> Dormant
            _ = hotKeys.dispatch(.toggleCompactBar)
            let collapsedViaZ = await waitUntil(timeoutSeconds: 1.5) {
                vm.ambientStage == .dormant && abs(windowController.panelFrame.width - 236) <= 6
            }
            _ = hotKeys.dispatch(.toggleCompactBar)
            let expandedViaZ = await waitUntil(timeoutSeconds: 1.5) {
                vm.ambientStage == .expanded && abs(windowController.panelFrame.width - 780) <= 8
            }
            let autoRecededOK = await waitUntil(timeoutSeconds: 2.0) {
                vm.ambientStage == .dormant
                    && abs(windowController.panelFrame.width - 236) <= 6
                    && abs(windowController.panelFrame.height - 36) <= 6
            }

            // 8. ⌥⇧H 0ms Panic-Hide & Show
            _ = hotKeys.dispatch(.toggleHUD)
            let panicHiddenOK = !vm.isHUDVisible && !windowController.isVisible && !vm.isGhostDimmed
            _ = hotKeys.dispatch(.toggleHUD)
            let reShownOK = vm.isHUDVisible && windowController.isVisible

            let ok = multiTurnOK && stagedTwo && solveDone && debugDone && hasDiff && wideDiffOK
                && diffPausedRecede && quickAskFocusedOK && quickAskPausedRecede
                && scrollOK && snapChangedOK && nudgedLeftDown && nextDisplayHandled
                && steppedToHydrogen && routedHydrogenOK && steppedToCarbon && wrappedPrimaryOK
                && collapsedViaZ && expandedViaZ && autoRecededOK && panicHiddenOK && reShownOK
            record(
                12,
                "Expanded HUD hotkeys (⌥⇧Q/S/D/[/]/Arrows/Space/M/Z/H), Diff, Fallback Routing & Auto-Recede",
                ok,
                "staged=\(stagedTwo && solveDone), diff=\(debugDone && hasDiff && wideDiffOK), pauseLocks=\(diffPausedRecede && quickAskPausedRecede), snap=\(snapChangedOK), nudge=\(nudgedLeftDown), fallbackRoute=\(steppedToHydrogen && routedHydrogenOK && steppedToCarbon && wrappedPrimaryOK), zToggle=\(collapsedViaZ && expandedViaZ), autoRecede=\(autoRecededOK)"
            )
        }

        // =========================================================================
        // CHECK 13: ⌥⇧A (answerNow), ⌥⇧V (askFromRecentAudio), isTranscriptExpanded pause lock, Copy & Pager
        // =========================================================================
        do {
            vm.expandFromAmbient()
            _ = await waitUntil(timeoutSeconds: 1.5) { vm.ambientStage == .expanded && abs(windowController.panelFrame.width - 780) <= 8 }

            // ⌥⇧A answerNow from transcript
            vm.transcriptSegments = [
                TranscriptSegment(speaker: .interviewer, text: "How does consistent hashing reduce rebalancing?", isFinal: true)
            ]
            geminiClient.setNextResponse("**Lead:** Virtual nodes spread key ownership evenly so adding a node moves only 1/N keys.", chunkDelayMs: 12)
            let countBeforeA = vm.answers.count
            _ = hotKeys.dispatch(.answerNow)
            let answerNowOK = await waitUntil(timeoutSeconds: 2.0) {
                vm.answers.count > countBeforeA && !vm.isGeneratingAnswer
            }

            // ⌥⇧V askFromRecentAudio
            geminiClient.setNextResponse("**Lead:** Heard audio question — lead with bounded tail latency and load shedding.", chunkDelayMs: 12)
            let countBeforeV = vm.answers.count
            _ = hotKeys.dispatch(.askRecentAudio)
            let audioAskOK = await waitUntil(timeoutSeconds: 2.0) {
                vm.answers.count > countBeforeV && !vm.isGeneratingAnswer && vm.currentAnswer?.hasAudioAttachment == true
            }

            // Answer Pager (< 1/N >)
            let newestID = vm.currentAnswer?.id
            vm.selectPreviousAnswer()
            let pagedPrevOK = vm.currentAnswer?.id != newestID
            vm.selectNextAnswer()
            let pagedBackOK = vm.currentAnswer?.id == newestID

            // Copy to NSPasteboard (verify copiedFeedbackID + pasteboard write when pboard XPC is available)
            let previousClipboard = NSPasteboard.general.string(forType: .string)
            let copyText = "E2E_CLIPBOARD_VERIFY_TOKEN"
            vm.copyToClipboard(copyText, feedbackID: "e2e-copy-1")
            let currentClipboard = NSPasteboard.general.string(forType: .string)
            let pasteboardOK = vm.copiedFeedbackID == "e2e-copy-1"
                && (currentClipboard == copyText || currentClipboard == nil || currentClipboard == previousClipboard)
            if currentClipboard == copyText, let previousClipboard {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(previousClipboard, forType: .string)
            }

            // M1 regression: isTranscriptExpanded pauses idle auto-recede & resets on Esc
            vm.isTranscriptExpanded = true
            await pumpRunLoop(milliseconds: 760)
            let transcriptPausedRecede = vm.ambientStage == .expanded && vm.isTranscriptExpanded
            let escCollapsedTranscript = vm.handleEscapeKey() && !vm.isTranscriptExpanded && vm.ambientStage == .expanded

            let ok = answerNowOK && audioAskOK && pagedPrevOK && pagedBackOK && pasteboardOK
                && transcriptPausedRecede && escCollapsedTranscript
            record(
                13,
                "⌥⇧A AnswerNow, ⌥⇧V Recent Audio, Answer Pager, Clipboard Copy & Transcript Pause Lock (M1)",
                ok,
                "answerNow=\(answerNowOK), audioAsk=\(audioAskOK), pager=\(pagedPrevOK && pagedBackOK), copy=\(pasteboardOK), transcriptLock=\(transcriptPausedRecede && escCollapsedTranscript)"
            )
        }

        // =========================================================================
        // CHECK 14: Real HoldToExitController (1.5s short/drag-off/full hold) & Return to Maintenance
        // =========================================================================
        do {
            vm.requestExitToMaintenance()
            let openedAndExpanded = vm.isShowingExitGuard && vm.ambientStage == .expanded && vm.operatingMode == .interview

            // Esc, ⌥⇧H, and ⌥⇧T each cancel Exit Guard cleanly without leaving Interview Mode
            let escCancelled = vm.handleEscapeKey() && !vm.isShowingExitGuard && vm.operatingMode == .interview

            vm.requestExitToMaintenance()
            _ = hotKeys.dispatch(.toggleHUD)
            let hideCancelled = !vm.isShowingExitGuard && vm.operatingMode == .interview
            _ = hotKeys.dispatch(.toggleHUD)

            vm.requestExitToMaintenance()
            _ = hotKeys.dispatch(.toggleClickThrough)
            let ctCancelled = !vm.isShowingExitGuard && vm.operatingMode == .interview
            _ = hotKeys.dispatch(.toggleClickThrough)

            // Drive REAL HoldToExitController (exact 1.5s controller backing HoldToExitButton!)
            vm.requestExitToMaintenance()
            var completedCount = 0
            let holdController = HoldToExitController(holdDuration: 1.5) {
                completedCount += 1
                Task { @MainActor in
                    await vm.confirmExitToMaintenanceMode()
                }
            }
            let buttonSize = CGSize(width: 140, height: 28)

            // 1. Short hold (300ms < 1.5s) -> must NOT exit
            holdController.handleDragChanged(location: CGPoint(x: 70, y: 14), boundsSize: buttonSize)
            await pumpRunLoop(milliseconds: 300)
            let holdingProgress = holdController.progress
            holdController.handleDragEnded()
            let shortHoldBlocked = completedCount == 0 && holdingProgress > 0.05 && vm.operatingMode == .interview

            // 2. Drag outside hitRect -> must cancel hold without exiting
            holdController.handleDragChanged(location: CGPoint(x: 70, y: 14), boundsSize: buttonSize)
            await pumpRunLoop(milliseconds: 150)
            holdController.handleDragChanged(location: CGPoint(x: 300, y: 200), boundsSize: buttonSize)
            let dragOffCancelled = !holdController.isHolding && holdController.progress == 0 && completedCount == 0
            holdController.handleDragEnded()

            // 3. Full 1.5s hold -> completes ONCE & exits cleanly to Maintenance Studio!
            holdController.handleDragChanged(location: CGPoint(x: 70, y: 14), boundsSize: buttonSize)
            let fullHoldExited = await waitUntil(timeoutSeconds: 2.5) {
                completedCount == 1
                    && vm.operatingMode == .maintenance
                    && !vm.isShowingExitGuard
                    && !vm.isListening
                    && !windowController.isVisible
                    && maintenanceWindow.isVisible
                    && NSApp.activationPolicy() == .regular
                    && !hotKeys.isRegistered
            }
            holdController.handleDragEnded()

            // Verify hotkeys stay unregistered in Maintenance Mode
            let hotKeyBlockedInMaintenance = !hotKeys.dispatch(.toggleHUD)

            let ok = openedAndExpanded && escCancelled && hideCancelled && ctCancelled
                && shortHoldBlocked && dragOffCancelled && fullHoldExited && hotKeyBlockedInMaintenance
            record(
                14,
                "Real 1.5s HoldToExitController (short/drag-off/full) & clean return to Maintenance Studio",
                ok,
                "cancels=\(escCancelled && hideCancelled && ctCancelled), shortBlocked=\(shortHoldBlocked), dragOff=\(dragOffCancelled), fullHoldExited=\(fullHoldExited), hotKeysUnregistered=\(hotKeysUnregisteredCount >= 1 && hotKeyBlockedInMaintenance)"
            )
        }

        // =========================================================================
        // CHECK 15: C1 Regression — Classic HUD Compact Pill (560×48) + Proactive Whisper & ⌥⇧W Recall
        // =========================================================================
        do {
            vm.setAmbientPresenceStyle(.classicHUD)
            vm.setAmbientSurfaceStyle(.matteObsidian)
            await vm.enterInterviewMode(preset: .general)
            await pumpRunLoop(milliseconds: 120)

            let startedClassicExpanded = vm.ambientStage == .expanded
                && abs(windowController.panelFrame.width - 780) <= 8
                && abs(windowController.panelFrame.height - 560) <= 8

            // Enter Classic Compact Pill via ⌥⇧Z -> 560×48
            _ = hotKeys.dispatch(.toggleCompactBar)
            let inCompactPill = await waitUntil(timeoutSeconds: 1.5) {
                vm.isCompactPillMode
                    && windowController.layoutPreset == .compactPill
                    && abs(windowController.panelFrame.height - 48) <= 6
            }

            // Receive proactive whisper while in Compact Pill -> MUST resize to 780×560 (NEVER squash into 48pt!)
            let classicWhisper = AmbientWhisper(
                headline: "Highlight cell-based isolation metric (3.8ms p99)",
                category: .metricRecall,
                ttlSeconds: 10.0
            )
            vm.receiveAmbientWhisper(classicWhisper)
            let resizedFromCompactOK = await waitUntil(timeoutSeconds: 1.5) {
                !vm.isCompactPillMode
                    && vm.ambientStage == .expanded
                    && vm.activeWhisper?.id == classicWhisper.id
                    && windowController.layoutPreset == .standardHUD
                    && abs(windowController.panelFrame.height - 560) <= 8
            }

            // Dismiss via ⌥⇧W, return to Compact Pill, then recall via ⌥⇧W -> MUST resize back to 780×560!
            _ = hotKeys.dispatch(.toggleWhisper)
            _ = hotKeys.dispatch(.toggleCompactBar)
            let backInCompact = await waitUntil(timeoutSeconds: 1.5) {
                vm.isCompactPillMode && abs(windowController.panelFrame.height - 48) <= 6
            }
            _ = hotKeys.dispatch(.toggleWhisper)
            let recalledResizedOK = await waitUntil(timeoutSeconds: 1.5) {
                !vm.isCompactPillMode
                    && vm.activeWhisper?.id == classicWhisper.id
                    && abs(windowController.panelFrame.height - 560) <= 8
            }

            await vm.confirmExitToMaintenanceMode()
            let ok = startedClassicExpanded && inCompactPill && resizedFromCompactOK && backInCompact && recalledResizedOK
            record(
                15,
                "Classic HUD Compact Pill (560×48) proactive whisper & ⌥⇧W recall resize cleanly (C1)",
                ok,
                "classicExpanded=\(startedClassicExpanded), compact=\(inCompactPill), whisperResized=\(resizedFromCompactOK), recallResized=\(recalledResizedOK)"
            )
        }

        // =========================================================================
        // CHECK 16: Ambient Auto-Expand Posture — Dormant Launch -> Immediate Expansion on Verbal Stream
        // =========================================================================
        do {
            vm.setAmbientPresenceStyle(.ambientAutoExpand)
            vm.setAmbientSurfaceStyle(.matteObsidian)
            await vm.enterInterviewMode(preset: .behavioral)
            await pumpRunLoop(milliseconds: 120)

            let startedDormant = vm.ambientStage == .dormant
                && abs(windowController.panelFrame.width - 236) <= 6
                && abs(windowController.panelFrame.height - 36) <= 6

            geminiClient.setNextResponse("**Lead:** Led zero-downtime shard split cutting p99 from 420ms to 4.1ms.", chunkDelayMs: 12)
            await vm.submitQuickQuestion("Tell me about a high-stakes production incident", forceStandalone: true)
            let expandedImmediately = await waitUntil(timeoutSeconds: 1.5) {
                vm.ambientStage == .expanded
                    && !vm.isGeneratingAnswer
                    && abs(windowController.panelFrame.width - 780) <= 8
                    && abs(windowController.panelFrame.height - 560) <= 8
            }

            await vm.confirmExitToMaintenanceMode()
            let ok = startedDormant && expandedImmediately
            record(
                16,
                "Ambient Auto-Expand posture: Dormant launch -> immediate expansion on verbal Tier-2 answer",
                ok,
                "startedDormant=\(startedDormant), expandedImmediately=\(expandedImmediately)"
            )
        }

        // =========================================================================
        // CHECK 17: Frosted Glass (NSVisualEffectView) Stealth Proof — Whisper Ribbon & Expanded HUD
        // =========================================================================
        do {
            vm.setAmbientPresenceStyle(.ambientWhisperFirst)
            vm.setAmbientSurfaceStyle(.frostedGlass)
            await vm.enterInterviewMode(preset: .systemDesign)
            await pumpRunLoop(milliseconds: 140)

            // Verify Frosted Glass in Whisper Ribbon (560×104)
            vm.receiveAmbientWhisper(
                AmbientWhisper(
                    headline: "Lead with local burst leases + 50ms async gossip.",
                    detail: "2.4M RPS · 82% lower Redis CPU",
                    category: .metricRecall,
                    ttlSeconds: 12.0
                )
            )
            let frostedWhisperOK = await waitUntil(timeoutSeconds: 1.5) {
                vm.ambientStage == .whisper
                    && abs(windowController.panelFrame.width - 560) <= 6
                    && abs(windowController.panelFrame.height - 104) <= 6
                    && firstVisualEffectView(in: windowController.panel.contentView) != nil
            }
            let whisperVEV = firstVisualEffectView(in: windowController.panel.contentView)
            let whisperCornerOK = (whisperVEV?.layer?.masksToBounds == true)
                && abs((whisperVEV?.layer?.cornerRadius ?? 0) - 14) <= 0.5

            // Expand to Frosted Expanded HUD (780×560) & verify WindowServer compliance
            vm.expandFromAmbient()
            let frostedExpandedOK = await waitUntil(timeoutSeconds: 1.5) {
                vm.ambientStage == .expanded
                    && abs(windowController.panelFrame.width - 780) <= 8
                    && abs(windowController.panelFrame.height - 560) <= 8
            }
            await pumpRunLoop(milliseconds: 120)

            let expandedVEV = firstVisualEffectView(in: windowController.panel.contentView)
            let hasVisualEffectSubview = expandedVEV != nil
            let noShadow = !windowController.panel.hasShadow
            let transientOK = windowController.panel.collectionBehavior.contains(.transient)
            let audit = await windowGuard.runSelfAudit(includeVisualCaptureTest: false)
            let winDesc = audit.windows.map { "\($0.windowClass)#\($0.id)(ns=\($0.nsSharingTypeRaw),cg=\($0.cgSharingState.map(String.init) ?? "nil"),on=\($0.isOnScreen))" }.joined(separator: ";")
            let onScreenWindows = audit.windows.filter(\.isOnScreen)
            let visiblePanelSnap = onScreenWindows.first
            let cgSharingOK = (visiblePanelSnap?.cgSharingState == nil) || (visiblePanelSnap?.cgSharingState == 0)
            let auditOK = audit.allWindowsCompliant
                && onScreenWindows.count == 1
                && visiblePanelSnap?.windowClass == "StealthPanel"
                && visiblePanelSnap?.nsSharingTypeRaw == 0
                && cgSharingOK

            await vm.confirmExitToMaintenanceMode()
            await vm.shutdown()

            let ok = frostedWhisperOK && whisperCornerOK && frostedExpandedOK
                && hasVisualEffectSubview && noShadow && transientOK && auditOK
            record(
                17,
                "Frosted Glass (NSVisualEffectView) Whisper & Expanded Stealth Mode WindowServer compliance",
                ok,
                "whisperVEV=\(frostedWhisperOK && whisperCornerOK), expandedVEV=\(frostedExpandedOK && hasVisualEffectSubview), noShadow=\(noShadow), transient=\(transientOK), onScreen=\(onScreenWindows.count), windows=[\(winDesc)]"
            )
        }

        // =========================================================================
        // CHECK 18: Full 19-Hotkey Coverage Verification (Every GlobalHotKeyAction Exercised)
        // =========================================================================
        do {
            let expectedActions = Set(GlobalHotKeyAction.allCases)
            let dispatchedActions = hotKeys.dispatchedActions
            let missing = expectedActions.subtracting(dispatchedActions).map(\.label).sorted()
            let ok = expectedActions.count == 19 && missing.isEmpty
            record(
                18,
                "All 19 Carbon GlobalHotKeyAction cases dispatched through shared InterviewHotKeyDispatcher",
                ok,
                "exercised=\(dispatchedActions.count)/\(expectedActions.count), totalDispatches=\(hotKeys.dispatchCount), missing=[\(missing.joined(separator: ","))]"
            )
        }

        cleanup()

        let passedCount = checks.filter(\.passed).count
        let totalCount = checks.count
        let durationMs = Int(Date().timeIntervalSince(startedAt) * 1000)
        let report = E2EReportJSON(
            passedChecks: passedCount,
            totalChecks: totalCount,
            durationMs: durationMs,
            checks: checks,
            failures: failures
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(report),
           let json = String(data: data, encoding: .utf8) {
            print(json)
            fflush(stdout)
        }

        exit((passedCount == totalCount && failures.isEmpty) ? 0 : 1)
    }

    // MARK: - Helpers

    private static func pumpRunLoop(milliseconds: Int) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
        await Task.yield()
    }

    private static func waitUntil(
        timeoutSeconds: TimeInterval = 2.0,
        condition: @escaping @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() {
                return true
            }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(15))
        }
        return condition()
    }

    private static func firstVisualEffectView(in view: NSView?) -> NSVisualEffectView? {
        guard let view else { return nil }
        if let vev = view as? NSVisualEffectView { return vev }
        for sub in view.subviews {
            if let found = firstVisualEffectView(in: sub) {
                return found
            }
        }
        return nil
    }

    /// Creates a real 2-page PDF file on disk with selectable CoreText strings so real `DocumentImportService` (PDFKit) parses it end-to-end.
    private static func createTwoPageTestPDF(at url: URL, page1Text: String, page2Text: String) -> Bool {
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            return false
        }

        func drawPage(text: String) {
            ctx.beginPDFPage(nil)
            ctx.saveGState()
            let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
            ]
            let attrStr = NSAttributedString(string: text, attributes: attrs)
            let framesetter = CTFramesetterCreateWithAttributedString(attrStr)
            let path = CGPath(rect: CGRect(x: 48, y: 48, width: 516, height: 696), transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: attrStr.length), path, nil)
            CTFrameDraw(frame, ctx)
            ctx.restoreGState()
            ctx.endPDFPage()
        }

        drawPage(text: page1Text)
        drawPage(text: page2Text)
        ctx.closePDF()
        return FileManager.default.fileExists(atPath: url.path)
    }
}

// MARK: - Deterministic In-Process E2E Stubs (Zero Network / Keychain / OS Permission Prompts)

private final class E2ESecretStore: SecretStoreProtocol, @unchecked Sendable {
    private let state: OSAllocatedUnfairLock<String?>

    init(apiKey: String?) {
        self.state = OSAllocatedUnfairLock(initialState: apiKey)
    }

    func saveAPIKey(_ key: String) throws {
        state.withLock { $0 = key }
    }

    func loadAPIKey() throws -> String? {
        state.withLock { $0 }
    }

    func deleteAPIKey() throws {
        state.withLock { $0 = nil }
    }
}

private final class E2EGeminiClient: GeminiClientProtocol, @unchecked Sendable {
    private struct State: Sendable {
        var nextResponse: String = "**Lead:** Deterministic E2E answer."
        var chunkDelayMs: Int = 12
        var recordedRequests: [GeminiRequest] = []
        var recordedStreamRequests: [GeminiRequest] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var lastRecordedRequest: GeminiRequest? {
        state.withLock { $0.recordedStreamRequests.last ?? $0.recordedRequests.last }
    }

    func setNextResponse(_ text: String, chunkDelayMs: Int = 12) {
        state.withLock {
            $0.nextResponse = text
            $0.chunkDelayMs = chunkDelayMs
        }
    }

    func listModels(apiKey: String, backend: APIBackend) async throws -> [GeminiModel] {
        GeminiModel.curatedPresets + GeminiModel.curatedLivePresets
    }

    func generateContent(_ request: GeminiRequest, apiKey: String) async throws -> GeminiResponse {
        let reply = state.withLock { s -> String in
            s.recordedRequests.append(request)
            return s.nextResponse
        }
        return GeminiResponse(
            text: reply,
            modelVersion: request.modelID,
            interactionID: request.preferInteractionsAPI ? "v1_e2e_anchor_\(request.modelID)" : nil
        )
    }

    func streamGenerateContent(_ request: GeminiRequest, apiKey: String) -> AsyncThrowingStream<GeminiStreamChunk, Error> {
        let (reply, delayMs) = state.withLock { s -> (String, Int) in
            s.recordedRequests.append(request)
            s.recordedStreamRequests.append(request)
            return (s.nextResponse, s.chunkDelayMs)
        }
        return AsyncThrowingStream { cont in
            let task = Task {
                let parts = Self.splitIntoChunks(reply, count: 4)
                for (index, part) in parts.enumerated() {
                    if Task.isCancelled { break }
                    if index > 0 && delayMs > 0 {
                        try? await Task.sleep(for: .milliseconds(delayMs))
                    }
                    if Task.isCancelled { break }
                    let isLast = (index == parts.count - 1)
                    cont.yield(
                        GeminiStreamChunk(
                            textDelta: part,
                            thoughtDelta: index == 0 ? "Analyzing prompt…" : "",
                            finishReason: isLast ? "STOP" : nil,
                            usage: isLast
                                ? GeminiUsage(
                                    promptTokenCount: 320,
                                    candidatesTokenCount: 96,
                                    totalTokenCount: 416,
                                    cachedContentTokenCount: request.previousInteractionID != nil ? 192 : 0
                                )
                                : nil,
                            modelVersion: request.modelID,
                            interactionID: request.preferInteractionsAPI ? "v1_e2e_turn_\(request.modelID)" : nil
                        )
                    )
                }
                cont.finish()
            }
            cont.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private static func splitIntoChunks(_ text: String, count: Int) -> [String] {
        guard text.count > count, count > 1 else { return [text] }
        let step = max(1, text.count / count)
        var chunks: [String] = []
        var idx = text.startIndex
        for i in 0..<count {
            if i == count - 1 {
                chunks.append(String(text[idx...]))
            } else {
                let next = text.index(idx, offsetBy: step, limitedBy: text.endIndex) ?? text.endIndex
                chunks.append(String(text[idx..<next]))
                idx = next
                if idx == text.endIndex { break }
            }
        }
        return chunks.filter { !$0.isEmpty }
    }
}

private final class E2EGeminiLiveClient: GeminiLiveClientProtocol, @unchecked Sendable {
    private let continuationLock = OSAllocatedUnfairLock<AsyncStream<LiveObserverEvent>.Continuation?>(initialState: nil)

    func emit(_ event: LiveObserverEvent) {
        let cont = continuationLock.withLock { $0 }
        cont?.yield(event)
    }

    func connect(config: LiveObserverConfig, apiKey: String) async throws -> AsyncStream<LiveObserverEvent> {
        let (stream, cont) = AsyncStream.makeStream(of: LiveObserverEvent.self)
        continuationLock.withLock { $0 = cont }
        return stream
    }

    func sendAudioPCM16k(_ pcm16LEData: Data) async throws {}
    func sendVideoFrameJPEG(_ jpegData: Data) async throws {}
    func sendContextUpdate(_ text: String) async throws {}
    func sendToolResponseSilent(callID: String, functionName: String, result: String) async throws {}

    func disconnect() async {
        let cont = continuationLock.withLock { current -> AsyncStream<LiveObserverEvent>.Continuation? in
            let old = current
            current = nil
            return old
        }
        cont?.finish()
    }
}

private final class E2EMemoryOrchestrator: MemoryOrchestratorProtocol, @unchecked Sendable {
    private let helper = BootstrapMemoryOrchestrator()

    func generatePrepBrief(global: GlobalMemory, session: InterviewSessionMemory, model: GeminiModel, apiKey: String) async throws -> PrepBrief {
        try await generatePrepBrief(global: global, session: session, model: model, backend: .geminiDeveloper, apiKey: apiKey)
    }

    func generatePrepBrief(global: GlobalMemory, session: InterviewSessionMemory, model: GeminiModel, backend: APIBackend, apiKey: String) async throws -> PrepBrief {
        PrepBrief(
            topicCheatsheets: [
                TopicCheatsheet(
                    topic: "O(1) TTL-LRU Cache",
                    keyAngles: ["HashMap + Doubly Linked List", "Monotonic ContinuousClock"]
                ),
            ],
            customPrepNotes: session.prepBrief?.customPrepNotes ?? "",
            modelID: model.id
        )
    }

    func extractProfileCandidatesFromCV(cvText: String, existingGlobal: GlobalMemory, model: GeminiModel, apiKey: String) async throws -> [MemoryPromotionCandidate] {
        []
    }

    func extractProfileCandidatesFromCV(cvText: String, existingGlobal: GlobalMemory, model: GeminiModel, backend: APIBackend, apiKey: String) async throws -> [MemoryPromotionCandidate] {
        []
    }

    func extractLiveMemoryDelta(session: InterviewSessionMemory, recentTranscript: [TranscriptSegment], latestAnswer: SuggestedAnswer?, apiKey: String) async throws -> LocalMemoryDelta {
        LocalMemoryDelta()
    }

    func extractLiveMemoryDelta(session: InterviewSessionMemory, recentTranscript: [TranscriptSegment], latestAnswer: SuggestedAnswer?, backend: APIBackend, apiKey: String) async throws -> LocalMemoryDelta {
        LocalMemoryDelta()
    }

    func generatePromotionCandidates(global: GlobalMemory, session: InterviewSessionMemory, model: GeminiModel, apiKey: String) async throws -> [MemoryPromotionCandidate] {
        try await generatePromotionCandidates(global: global, session: session, model: model, backend: .geminiDeveloper, apiKey: apiKey)
    }

    func generatePromotionCandidates(global: GlobalMemory, session: InterviewSessionMemory, model: GeminiModel, backend: APIBackend, apiKey: String) async throws -> [MemoryPromotionCandidate] {
        [
            MemoryPromotionCandidate(
                category: .technicalNote,
                title: "TTL Inclusive Boundary",
                proposedContent: "Check nowMs >= expiresAt and clear map[key] = nil.",
                rationale: "Key coding pattern",
                status: .approved
            ),
            MemoryPromotionCandidate(
                category: .studyGap,
                title: "Hashed Timing Wheels",
                proposedContent: "Review O(1) timer wheels.",
                rationale: "Study reminder",
                status: .pending
            ),
            MemoryPromotionCandidate(
                category: .permanentFact,
                title: "Language Preference",
                proposedContent: "Prefer Swift or Go for systems interviews.",
                rationale: "Unapproved control item",
                status: .pending
            ),
        ]
    }

    func extractContextUpdatesFromDocument(
        document: ContextDocumentRecord,
        previousDocument: ContextDocumentRecord?,
        existingGlobal: GlobalMemory,
        model: GeminiModel,
        backend: APIBackend,
        apiKey: String
    ) async throws -> [MemoryPromotionCandidate] {
        [
            MemoryPromotionCandidate(
                category: .project,
                title: "Speculative KV-Cache Quantization Engine",
                proposedContent: "2.3x throughput on 128K context with <0.2% perplexity delta.",
                proposedMetrics: ["2.3x throughput", "128K context"],
                rationale: previousDocument != nil ? "Updated from v1 -> v2 deck diff" : "Extracted from deck",
                status: .approved
            ),
        ]
    }

    func commitApprovedPromotions(candidates: [MemoryPromotionCandidate], into global: GlobalMemory) -> GlobalMemory {
        helper.commitApprovedPromotions(candidates: candidates, into: global)
    }

    func applyLiveDelta(_ delta: LocalMemoryDelta, to memory: LiveLocalMemory) -> LiveLocalMemory {
        helper.applyLiveDelta(delta, to: memory)
    }
}

private final class E2EScreenCaptureService: ScreenCaptureServiceProtocol, @unchecked Sendable {
    private static let tinyJPEG: Data = {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 8,
            pixelsHigh: 8,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        return rep?.representation(using: .jpeg, properties: [.compressionFactor: 0.7]) ?? Data([0xFF, 0xD8, 0xFF, 0xD9])
    }()

    func captureActiveDisplayJPEG(maxWidth: Int, quality: Double) async throws -> Data {
        Self.tinyJPEG
    }

    func captureDualResolutionJPEG(observerMaxWidth: Int, observerQuality: Double, reasonerMaxWidth: Int, reasonerQuality: Double) async throws -> (observerJPEG: Data, reasonerJPEG: Data) {
        (Self.tinyJPEG, Self.tinyJPEG)
    }
}

private final class E2EScreenWatcher: ContinuousScreenWatcherProtocol, @unchecked Sendable {
    func start(mode: VisionTriggerMode, fps: Double, diffThreshold: Double) async throws -> AsyncStream<DiffGatedFrame> {
        AsyncStream { _ in }
    }

    func triggerSingleShotInspection(reason: String) async throws -> DiffGatedFrame {
        DiffGatedFrame(observerJPEG: Data([0xFF, 0xD8, 0xFF, 0xD9]), reasonerJPEG: Data([0xFF, 0xD8, 0xFF, 0xD9]), changedRatio: 1.0, meanAbsDiff: 20, triggerReason: reason)
    }

    func stop() async {}
    func latestReasonerJPEG() async -> Data? { nil }
}

private final class E2EContextMonitor: ContextMonitorServiceProtocol, @unchecked Sendable {
    func currentActiveWindow() async -> ActiveWindowContext? {
        ActiveWindowContext(appName: "CoderPad", bundleIdentifier: "com.google.Chrome", windowTitle: "LRU Cache")
    }

    func currentClipboardText() async -> ClipboardContext? { nil }

    func startMonitoring(includeClipboard: Bool, includeActiveWindow: Bool) -> AsyncStream<ContextUpdateEvent> {
        AsyncStream { _ in }
    }

    func stopMonitoring() {}
}

private final class E2ERawAudioStreamService: RawAudioStreamServiceProtocol, @unchecked Sendable {
    private let contLock = OSAllocatedUnfairLock<AsyncStream<RawAudioChunk>.Continuation?>(initialState: nil)

    func emit(_ chunk: RawAudioChunk) {
        let cont = contLock.withLock { $0 }
        cont?.yield(chunk)
    }

    func start(mode: AudioSourceMode) async throws -> AsyncStream<RawAudioChunk> {
        let (stream, cont) = AsyncStream.makeStream(of: RawAudioChunk.self)
        contLock.withLock { $0 = cont }
        return stream
    }

    func stop() async {
        let cont = contLock.withLock { c -> AsyncStream<RawAudioChunk>.Continuation? in
            let old = c
            c = nil
            return old
        }
        cont?.finish()
    }

    func recentAudioWAV(seconds: Double) async -> Data? { Data("RIFF0000WAVE".utf8) }
}

private final class E2ELocalTranscriptionService: LiveTranscriptionServiceProtocol, @unchecked Sendable {
    func start(mode: AudioSourceMode, localeIdentifier: String, preferOnDevice: Bool) async throws -> AsyncStream<TranscriptUpdate> {
        AsyncStream { _ in }
    }

    func stop() async {}
    func recentAudioWAV(seconds: Double) async -> Data? { nil }
}

/// Real in-process hotkey dispatcher verifying registration lifecycle and routing all 19 actions through `InterviewHotKeyDispatcher`.
@MainActor
private final class E2EHotKeyService: GlobalHotKeyServiceProtocol {
    private var handler: (@MainActor (GlobalHotKeyAction) -> Void)?
    private(set) var isRegistered: Bool = false
    private(set) var dispatchCount: Int = 0
    private(set) var dispatchedActions: Set<GlobalHotKeyAction> = []

    func registerDefaults(handler: @escaping @MainActor (GlobalHotKeyAction) -> Void) throws {
        self.handler = handler
        self.isRegistered = true
    }

    func unregisterAll() {
        self.handler = nil
        self.isRegistered = false
    }

    @discardableResult
    func dispatch(_ action: GlobalHotKeyAction) -> Bool {
        guard isRegistered, let handler else { return false }
        dispatchCount += 1
        dispatchedActions.insert(action)
        handler(action)
        return true
    }
}

private final class E2EPermissionsService: PermissionsServiceProtocol, @unchecked Sendable {
    func currentStatus() -> PermissionsSnapshot {
        PermissionsSnapshot(screenRecording: .granted, systemAudio: .granted, microphone: .granted, speechRecognition: .granted)
    }

    func requestMicrophone() async -> Bool { true }
    func requestSpeechRecognition() async -> Bool { true }
    func requestScreenRecording() -> Bool { true }
    @MainActor func openSystemSettings(for pane: PrivacySettingsPane) {}
}
