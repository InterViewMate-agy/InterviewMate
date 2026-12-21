import Foundation
import InterviewMateCore
import InterviewMatePlatform
@testable import InterviewMateUI
import XCTest

@MainActor
final class AmbientAndInteractiveE2ETests: XCTestCase {

    // MARK: - 1. Ambient Launch Postures & Top-Center Anchor

    func testAmbientLaunchPosturesAndTopCenterAnchor() async {
        // Part A: Ambient Whisper-First launches Dormant (236x36) at Top Center
        var settings = AppSettings.default
        settings.ambient.presenceStyle = .ambientWhisperFirst
        settings.ambient.defaultAnchorTopCenter = true
        settings.ambient.ghostDimEnabled = false
        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel
        let win = harness.windowController

        await vm.enterInterviewMode(preset: .leetcode)
        XCTAssertEqual(vm.ambientStage, .dormant)
        XCTAssertEqual(win.layoutPreset, .ambientDormant)
        XCTAssertEqual(win.currentAnchorPreset, .topCenter)
        XCTAssertNotNil(win.onHoverChanged)
        XCTAssertFalse(win.allowsKeyInput, "Dormant capsule must never steal key focus")

        await vm.confirmExitToMaintenanceMode()
        XCTAssertNil(win.onHoverChanged, "Exiting Interview Mode must detach hover callback")
        XCTAssertEqual(vm.ambientStage, .expanded)

        // Part B: Classic HUD launches straight into Expanded (780x560)
        vm.setAmbientPresenceStyle(.classicHUD)
        vm.setDefaultAnchorTopCenter(false)
        win.currentAnchorPreset = .topRight
        await vm.enterInterviewMode(preset: .systemDesign)
        XCTAssertEqual(vm.ambientStage, .expanded)
        XCTAssertEqual(win.layoutPreset, .standardHUD)
        XCTAssertEqual(win.currentAnchorPreset, .topRight)

        await vm.shutdown()
    }

    // MARK: - 2. Ghost Dimming, Hover-to-Wake, Interaction Wake & Timer Pause Locks

    func testGhostDimmingHoverWakeAndAllIdlePauseLocks() async throws {
        var settings = AppSettings.default
        settings.ambient.presenceStyle = .ambientWhisperFirst
        settings.ambient.ghostDimEnabled = true
        settings.ambient.ghostDimDelaySeconds = 3.0
        settings.ambient.ghostOpacity = 0.40
        settings.ambient.autoRecedeEnabled = true
        settings.ambient.autoRecedeDelaySeconds = 8.0
        settings.hudOpacity = 0.90
        settings.enableAsyncLiveMemoryUpdates = false

        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel
        let win = harness.windowController
        vm.ambientTimingScale = 0.015 // 3s -> 45ms, 8s -> 120ms

        await vm.enterInterviewMode(preset: .leetcode)
        XCTAssertEqual(vm.ambientStage, .dormant)
        XCTAssertFalse(vm.isGhostDimmed)
        XCTAssertEqual(win.panelOpacity, 0.90, accuracy: 0.001)

        // 1. Idle Dormant dims to ghostOpacity
        let dimmed = await waitUntil(timeoutSeconds: 1.5) { vm.isGhostDimmed }
        XCTAssertTrue(dimmed)
        XCTAssertEqual(win.panelOpacity, 0.40, accuracy: 0.001)

        // 2. Hover wakes opacity immediately and keeps ghost-dim paused
        win.onHoverChanged?(true)
        XCTAssertTrue(vm.isHUDHovered)
        XCTAssertFalse(vm.isGhostDimmed)
        XCTAssertEqual(win.panelOpacity, 0.90, accuracy: 0.001)

        try await Task.sleep(for: .milliseconds(90))
        XCTAssertFalse(vm.isGhostDimmed, "Ghost dim must remain paused while HUD is hovered")

        // 3. Leaving hover resumes ghost-dim timer
        win.onHoverChanged?(false)
        let reDimmed = await waitUntil(timeoutSeconds: 1.5) { vm.isGhostDimmed }
        XCTAssertTrue(reDimmed)

        // 4. Keyboard interaction wakes opacity
        vm.scrollAnswer(direction: .down)
        XCTAssertFalse(vm.isGhostDimmed)
        XCTAssertEqual(win.panelOpacity, 0.90, accuracy: 0.001)

        // 5. Expand -> Quick Ask focus pauses BOTH ghost-dim and idle auto-recede
        vm.expandFromAmbient()
        XCTAssertEqual(vm.ambientStage, .expanded)
        vm.prepareQuickAskInput()
        XCTAssertTrue(vm.isQuickAskFocused)
        try await Task.sleep(for: .milliseconds(170))
        XCTAssertEqual(vm.ambientStage, .expanded, "Quick Ask focus must pause idle auto-recede")
        XCTAssertFalse(vm.isGhostDimmed, "Quick Ask focus must pause ghost-dim")
        vm.isQuickAskFocused = false

        // 6. Exit Guard pauses BOTH ghost-dim and idle auto-recede
        vm.requestExitToMaintenance()
        XCTAssertTrue(vm.isShowingExitGuard)
        try await Task.sleep(for: .milliseconds(170))
        XCTAssertEqual(vm.ambientStage, .expanded, "Exit Guard must pause idle auto-recede")
        XCTAssertFalse(vm.isGhostDimmed, "Exit Guard must pause ghost-dim")
        vm.cancelExitToMaintenance()

        // 7. Once idle with no pause locks, Expanded auto-recedes cleanly to Dormant
        let receded = await waitUntil(timeoutSeconds: 1.5) { vm.ambientStage == .dormant }
        XCTAssertTrue(receded)
        XCTAssertEqual(win.layoutPreset, .ambientDormant)

        // 8. Panic-hide (⌥⇧H) clears timers and stays hidden/un-dimmed
        vm.hideHUD()
        XCTAssertFalse(vm.isHUDVisible)
        XCTAssertFalse(vm.isGhostDimmed)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(vm.isGhostDimmed, "Hidden HUD must never run ghost-dim timers")

        await vm.shutdown()
    }

    // MARK: - 3. Proactive Tier-1 Whispers: Cooldown, Hover-Paused TTL, ⌥⇧W Dismiss/Recall & Expanded Inline Strip

    func testProactiveWhispersCooldownHoverPausedTTLDismissRecallAndExpandedBehavior() async throws {
        var settings = AppSettings.default
        settings.ambient.presenceStyle = .ambientWhisperFirst
        settings.ambient.enableProactiveWhispers = true
        settings.ambient.whisperCooldownSeconds = 12.0
        settings.ambient.ghostDimEnabled = false
        settings.ambient.autoRecedeEnabled = false

        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel
        let win = harness.windowController
        vm.ambientTimingScale = 0.015 // 12s cooldown -> 180ms, 8s TTL -> 120ms

        await vm.enterInterviewMode(preset: .leetcode)
        await vm.startListening()
        XCTAssertEqual(harness.liveClient.lastConfig?.enableProactiveWhispers, true)
        harness.liveClient.emit(.stateChanged(.ready))

        // 1. Emit Tier-1 proactive whisper while Dormant -> morphs to Whisper Ribbon
        let w1 = AmbientWhisper(
            headline: "Watch inclusive >= boundary on TTL check",
            detail: "Clear map[key] = nil when evicting",
            category: .edgeCase,
            ttlSeconds: 8.0
        )
        harness.liveClient.emit(.ambientWhisper(w1))
        let shown = await waitUntil { vm.ambientStage == .whisper && vm.activeWhisper?.id == w1.id }
        XCTAssertTrue(shown)
        XCTAssertEqual(win.layoutPreset, .ambientWhisper)

        // 2. Second proactive whisper inside cooldown MUST be suppressed
        let w2 = AmbientWhisper(headline: "Suppressed whisper", category: .complexity, ttlSeconds: 8.0)
        harness.liveClient.emit(.ambientWhisper(w2))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(vm.activeWhisper?.id, w1.id)

        // 3. Hovering pauses whisper TTL expiry
        win.onHoverChanged?(true)
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(vm.ambientStage, .whisper, "Hovering must pause whisper TTL auto-dismiss")
        XCTAssertEqual(vm.activeWhisper?.id, w1.id)
        win.onHoverChanged?(false)

        // 4. ⌥⇧W dismisses to Dormant and remembers lastDismissedWhisper
        vm.toggleWhisperRibbon()
        XCTAssertEqual(vm.ambientStage, .dormant)
        XCTAssertEqual(win.layoutPreset, .ambientDormant)
        XCTAssertNil(vm.activeWhisper)
        XCTAssertEqual(vm.lastDismissedWhisper?.id, w1.id)

        // 5. ⌥⇧W recalls last dismissed whisper
        vm.toggleWhisperRibbon()
        XCTAssertEqual(vm.ambientStage, .whisper)
        XCTAssertEqual(win.layoutPreset, .ambientWhisper)
        XCTAssertEqual(vm.activeWhisper?.id, w1.id)

        // 6. Letting TTL expire auto-recedes cleanly to Dormant
        let expired = await waitUntil(timeoutSeconds: 1.5) { vm.ambientStage == .dormant && vm.activeWhisper == nil }
        XCTAssertTrue(expired)
        XCTAssertEqual(win.layoutPreset, .ambientDormant)

        // 7. When already Expanded, incoming whisper shows inline WITHOUT shrinking Expanded HUD
        vm.expandFromAmbient()
        XCTAssertEqual(vm.ambientStage, .expanded)
        try await Task.sleep(for: .milliseconds(200)) // clear cooldown
        let w3 = AmbientWhisper(headline: "Mention 2.4M RPS benchmark", category: .metricRecall, ttlSeconds: 8.0)
        harness.liveClient.emit(.ambientWhisper(w3))
        let inlineShown = await waitUntil { vm.activeWhisper?.id == w3.id }
        XCTAssertTrue(inlineShown)
        XCTAssertEqual(vm.ambientStage, .expanded, "Whisper arriving while Expanded must NOT shrink HUD")
        XCTAssertEqual(win.layoutPreset, .standardHUD)

        await vm.shutdown()
    }

    // MARK: - 4. Tier-2 Progressive Reveal (Verbal Whisper vs Code Fence Auto-Escalation & ⌥⇧Z / Esc)

    func testTier2ProgressiveRevealVerbalWhisperVsCodeFenceEscalationAndHotkeys() async {
        var settings = AppSettings.default
        settings.ambient.presenceStyle = .ambientWhisperFirst
        settings.ambient.autoExpandOnCodeOrDiff = true
        settings.ambient.ghostDimEnabled = false
        settings.ambient.autoRecedeEnabled = false
        settings.enableAsyncLiveMemoryUpdates = false

        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel
        let win = harness.windowController
        vm.ambientTimingScale = 0.05

        await vm.enterInterviewMode(preset: .general)
        XCTAssertEqual(vm.ambientStage, .dormant)

        // 1. Verbal-only Tier-2 answer stays in Whisper Ribbon with extracted lead headline
        harness.geminiClient.setStreamHandler { request, _ in
            AsyncThrowingStream { cont in
                cont.yield(
                    GeminiStreamChunk(
                        textDelta: "**Lead:** Separate read/write locks by sharding into 32 striped buckets.\nMention bounded worst-case contention.",
                        finishReason: "STOP",
                        modelVersion: request.modelID
                    )
                )
                cont.finish()
            }
        }

        await vm.submitQuickQuestion("How do you reduce lock contention in an LRU cache?", forceStandalone: true)
        let verbalDone = await waitUntil { !vm.isGeneratingAnswer && vm.currentAnswer?.isStreaming == false }
        XCTAssertTrue(verbalDone)
        XCTAssertEqual(vm.ambientStage, .whisper)
        XCTAssertEqual(win.layoutPreset, .ambientWhisper)
        XCTAssertNotNil(vm.activeWhisper)
        XCTAssertTrue(vm.activeWhisper?.headline.contains("32 striped buckets") ?? false)

        // 2. Coding answer containing ```swift code fence auto-escalates Whisper -> Expanded!
        harness.geminiClient.setStreamHandler { request, _ in
            AsyncThrowingStream { cont in
                cont.yield(
                    GeminiStreamChunk(
                        textDelta: "**Lead:** Return early when `nowMs >= expiresAt`.\n```swift\nfunc expired(_ now: UInt64, _ exp: UInt64) -> Bool { now >= exp }\n```",
                        finishReason: "STOP",
                        modelVersion: request.modelID
                    )
                )
                cont.finish()
            }
        }

        await vm.submitQuickQuestion("Show the Swift code", forceStandalone: true)
        let codeDone = await waitUntil { !vm.isGeneratingAnswer && vm.currentAnswer?.isStreaming == false }
        XCTAssertTrue(codeDone)
        XCTAssertEqual(vm.ambientStage, .expanded, "Streaming a fenced code block must auto-escalate to Expanded HUD")
        XCTAssertEqual(win.layoutPreset, .standardHUD)

        // 3. ⌥⇧Z collapses Expanded -> Dormant and expands Dormant -> Expanded
        vm.toggleAmbientExpandCollapse()
        XCTAssertEqual(vm.ambientStage, .dormant)
        XCTAssertEqual(win.layoutPreset, .ambientDormant)

        vm.toggleAmbientExpandCollapse()
        XCTAssertEqual(vm.ambientStage, .expanded)
        XCTAssertEqual(win.layoutPreset, .standardHUD)

        // 4. Esc recedes Expanded -> Dormant when no overlay/focus/diff is active
        XCTAssertTrue(vm.handleEscapeKey())
        XCTAssertEqual(vm.ambientStage, .dormant)
        XCTAssertEqual(win.layoutPreset, .ambientDormant)

        // 5. Ambient Auto-Expand escalates immediately even for verbal answers
        await vm.confirmExitToMaintenanceMode()
        vm.setAmbientPresenceStyle(.ambientAutoExpand)
        await vm.enterInterviewMode(preset: .general)
        XCTAssertEqual(vm.ambientStage, .dormant)

        harness.geminiClient.setStreamHandler { request, _ in
            AsyncThrowingStream { cont in
                cont.yield(GeminiStreamChunk(textDelta: "**Lead:** Plain verbal answer without code.", finishReason: "STOP", modelVersion: request.modelID))
                cont.finish()
            }
        }
        await vm.submitQuickQuestion("Verbal question in Auto-Expand posture", forceStandalone: true)
        let autoExpandDone = await waitUntil { !vm.isGeneratingAnswer }
        XCTAssertTrue(autoExpandDone)
        XCTAssertEqual(vm.ambientStage, .expanded)
        XCTAssertEqual(win.layoutPreset, .standardHUD)

        await vm.shutdown()
    }

    // MARK: - 5. Maintenance Ambient Settings Validation & Strict Interview Mode Locking

    func testAmbientSettingsClampingSummaryAndStrictInterviewLocking() async {
        let harness = ViewModelTestHarness()
        let vm = harness.viewModel

        // Maintenance edits + clamping
        vm.setAmbientPresenceStyle(.ambientAutoExpand)
        vm.setAmbientSurfaceStyle(.frostedGlass)
        vm.setEnableProactiveWhispers(false)
        vm.setWhisperCooldownSeconds(1.0)
        XCTAssertEqual(vm.settings.ambient.whisperCooldownSeconds, 5.0)
        vm.setWhisperCooldownSeconds(999.0)
        XCTAssertEqual(vm.settings.ambient.whisperCooldownSeconds, 60.0)

        vm.setGhostOpacity(0.05)
        XCTAssertEqual(vm.settings.ambient.ghostOpacity, 0.20, accuracy: 0.001)
        vm.setGhostOpacity(1.5)
        XCTAssertEqual(vm.settings.ambient.ghostOpacity, 0.85, accuracy: 0.001)

        vm.setGhostDimDelaySeconds(0.5)
        XCTAssertEqual(vm.settings.ambient.ghostDimDelaySeconds, 3.0)
        vm.setAutoRecedeDelaySeconds(2.0)
        XCTAssertEqual(vm.settings.ambient.autoRecedeDelaySeconds, 8.0)

        XCTAssertEqual(vm.ambientSummaryLabel, "Posture: Ambient Auto-Expand · Surface: Frosted Glass")

        // Enter Interview Mode -> ALL Ambient mutators MUST be locked!
        await vm.enterInterviewMode(preset: .leetcode)
        vm.setAmbientPresenceStyle(.classicHUD)
        vm.setAmbientSurfaceStyle(.matteObsidian)
        vm.setEnableProactiveWhispers(true)
        vm.setWhisperCooldownSeconds(15.0)
        vm.setGhostDimEnabled(false)
        vm.setGhostDimDelaySeconds(20.0)
        vm.setGhostOpacity(0.50)
        vm.setAutoRecedeEnabled(false)
        vm.setAutoRecedeDelaySeconds(45.0)
        vm.setAutoExpandOnCodeOrDiff(false)
        vm.setDefaultAnchorTopCenter(false)

        XCTAssertEqual(vm.settings.ambient.presenceStyle, .ambientAutoExpand)
        XCTAssertEqual(vm.settings.ambient.surfaceStyle, .frostedGlass)
        XCTAssertEqual(vm.settings.ambient.enableProactiveWhispers, false)
        XCTAssertEqual(vm.settings.ambient.whisperCooldownSeconds, 60.0)
        XCTAssertEqual(vm.settings.ambient.ghostDimEnabled, true)
        XCTAssertEqual(vm.settings.ambient.ghostDimDelaySeconds, 3.0)
        XCTAssertEqual(vm.settings.ambient.ghostOpacity, 0.85, accuracy: 0.001)
        XCTAssertEqual(vm.settings.ambient.autoRecedeEnabled, true)
        XCTAssertEqual(vm.settings.ambient.autoRecedeDelaySeconds, 8.0)
        XCTAssertEqual(vm.settings.ambient.autoExpandOnCodeOrDiff, true)
        XCTAssertEqual(vm.settings.ambient.defaultAnchorTopCenter, true)

        await vm.shutdown()
    }

    // MARK: - 6. C1 Regression: Classic HUD Compact Pill + Proactive Whisper & ⌥⇧W Recall

    func testC1ClassicHUDCompactPillProactiveWhisperAndToggleRecallResizeCleanly() async {
        var settings = AppSettings.default
        settings.ambient.presenceStyle = .classicHUD
        settings.ambient.enableProactiveWhispers = true
        settings.ambient.ghostDimEnabled = false
        settings.ambient.autoRecedeEnabled = false

        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel
        let win = harness.windowController
        vm.ambientTimingScale = 0.05

        await vm.enterInterviewMode(preset: .general)
        XCTAssertEqual(vm.ambientStage, .expanded)
        XCTAssertEqual(win.layoutPreset, .standardHUD)

        // Collapse to Compact Pill (560x48)
        vm.toggleAmbientExpandCollapse()
        XCTAssertTrue(vm.isCompactPillMode)
        XCTAssertEqual(win.layoutPreset, .compactPill)

        // Proactive whisper arrives while in Compact Pill -> MUST exit Compact Pill AND resize to .standardHUD!
        let whisper = AmbientWhisper(headline: "Highlight cell isolation", category: .metricRecall, ttlSeconds: 10.0)
        vm.receiveAmbientWhisper(whisper)
        XCTAssertFalse(vm.isCompactPillMode)
        XCTAssertEqual(vm.ambientStage, .expanded)
        XCTAssertEqual(vm.activeWhisper?.id, whisper.id)
        XCTAssertEqual(win.layoutPreset, .standardHUD, "Exiting Compact Pill on proactive whisper must resize out of 560x48")

        // Dismiss via ⌥⇧W, re-enter Compact Pill, recall via ⌥⇧W -> MUST resize back to .standardHUD!
        vm.toggleWhisperRibbon()
        XCTAssertNil(vm.activeWhisper)
        vm.toggleAmbientExpandCollapse()
        XCTAssertTrue(vm.isCompactPillMode)
        XCTAssertEqual(win.layoutPreset, .compactPill)

        vm.toggleWhisperRibbon()
        XCTAssertFalse(vm.isCompactPillMode)
        XCTAssertEqual(vm.activeWhisper?.id, whisper.id)
        XCTAssertEqual(win.layoutPreset, .standardHUD, "Recalling whisper from Compact Pill must resize out of 560x48")

        await vm.shutdown()
    }

    // MARK: - 7. H2 Regression: ⌥⇧H Hide/Show Resumes Whisper TTL & Cancel/Clear Removes "Thinking…"

    func testH2HideShowResumesWhisperTTLAndCancelClearRemovesThinkingPlaceholder() async throws {
        var settings = AppSettings.default
        settings.ambient.presenceStyle = .ambientWhisperFirst
        settings.ambient.ghostDimEnabled = false
        settings.ambient.autoRecedeEnabled = false
        settings.enableAsyncLiveMemoryUpdates = false

        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel
        let win = harness.windowController
        vm.ambientTimingScale = 0.015 // 8s TTL -> 120ms

        await vm.enterInterviewMode(preset: .leetcode)

        // 1. Show whisper, hide via ⌥⇧H (cancels TTL), show again -> TTL MUST restart and auto-recede!
        let w = AmbientWhisper(headline: "Check empty array edge case", category: .edgeCase, ttlSeconds: 8.0)
        vm.receiveAmbientWhisper(w)
        XCTAssertEqual(vm.ambientStage, .whisper)

        vm.hideHUD()
        XCTAssertFalse(vm.isHUDVisible)
        try await Task.sleep(for: .milliseconds(160))
        // Still .whisper while hidden because timer was cancelled cleanly
        XCTAssertEqual(vm.ambientStage, .whisper)

        vm.showHUD()
        XCTAssertTrue(vm.isHUDVisible)
        let autoRecededAfterShow = await waitUntil(timeoutSeconds: 1.5) {
            vm.ambientStage == .dormant && vm.activeWhisper == nil
        }
        XCTAssertTrue(autoRecededAfterShow, "showHUD() must restart whisper TTL so Whisper Ribbon never freezes")
        XCTAssertEqual(win.layoutPreset, .ambientDormant)

        // 2. Mid-stream cancelActiveGeneration / clearCurrentAnswer removes "Thinking…" and returns to Dormant
        let started = AsyncGate()
        harness.geminiClient.setStreamHandler { _, _ in
            AsyncThrowingStream { cont in
                Task { await started.open() }
                cont.onTermination = { _ in }
            }
        }
        await vm.submitQuickQuestion("Slow question to cancel", forceStandalone: true)
        await started.wait()
        XCTAssertEqual(vm.ambientStage, .whisper)
        XCTAssertEqual(vm.activeWhisper?.headline, "Thinking…")

        vm.cancelActiveGeneration()
        XCTAssertFalse(vm.isGeneratingAnswer)
        XCTAssertEqual(vm.ambientStage, .dormant, "Cancelling a Tier-2 whisper stream must recede to Dormant")
        XCTAssertNil(vm.activeWhisper)
        XCTAssertEqual(vm.lastDismissedWhisper?.id, w.id, "Thinking… placeholder must not overwrite lastDismissedWhisper")

        await vm.shutdown()
    }

    // MARK: - 8. H3 Regression: Whisper Cancels Stale Idle Timers & Expanded TTL Expiry Reschedules Idle

    func testH3WhisperCancelsStaleIdleTimersAndExpandedTTLExpiryReschedulesIdle() async throws {
        var settings = AppSettings.default
        settings.ambient.presenceStyle = .ambientWhisperFirst
        settings.ambient.ghostDimEnabled = true
        settings.ambient.ghostDimDelaySeconds = 4.0
        settings.ambient.ghostOpacity = 0.40
        settings.ambient.autoRecedeEnabled = true
        settings.ambient.autoRecedeDelaySeconds = 8.0
        settings.hudOpacity = 0.90

        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel
        vm.ambientTimingScale = 0.02 // ghostDim -> 80ms, autoRecede -> 160ms, 6s TTL -> 120ms

        await vm.enterInterviewMode(preset: .general)
        // Wait 55ms into the 80ms ghostDim window, then receive a whisper -> MUST cancel stale ghostDimTask!
        try await Task.sleep(for: .milliseconds(55))
        let w = AmbientWhisper(headline: "Fresh whisper cancels pending dim", category: .leadHook, ttlSeconds: 6.0)
        vm.receiveAmbientWhisper(w)
        XCTAssertEqual(vm.ambientStage, .whisper)

        try await Task.sleep(for: .milliseconds(55))
        XCTAssertFalse(vm.isGhostDimmed, "Stale ghostDimTask must be cancelled when proactive whisper arrives")

        // When expanded with an inline whisper, letting TTL expire must reschedule idle timers cleanly
        vm.expandFromAmbient()
        XCTAssertEqual(vm.ambientStage, .expanded)
        let bannerClearedAndReceded = await waitUntil(timeoutSeconds: 2.0) {
            vm.activeWhisper == nil && vm.ambientStage == .dormant
        }
        XCTAssertTrue(bannerClearedAndReceded, "Expanded inline whisper TTL expiry must reschedule idle auto-recede")

        await vm.shutdown()
    }

    // MARK: - 9. H4 Regression: Expand Clears Tier-2 Whisper, Keeps Tier-1 TTL & Mid-Stream Esc Prevents Yank-Back

    func testH4ExpandWhisperHygieneAndMidStreamEscPreventsYankBack() async throws {
        var settings = AppSettings.default
        settings.ambient.presenceStyle = .ambientWhisperFirst
        settings.ambient.autoExpandOnCodeOrDiff = true
        settings.ambient.ghostDimEnabled = false
        settings.ambient.autoRecedeEnabled = false
        settings.enableAsyncLiveMemoryUpdates = false

        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel
        vm.ambientTimingScale = 0.015 // 8s TTL -> 120ms

        await vm.enterInterviewMode(preset: .leetcode)

        // 1. Expanding from a Tier-1 proactive whisper MUST keep TTL running so inline banner auto-clears (never stuck!)
        let tier1 = AmbientWhisper(headline: "Tier-1 proactive edge case", category: .edgeCase, ttlSeconds: 8.0, isFromTier2Stream: false)
        vm.receiveAmbientWhisper(tier1)
        XCTAssertEqual(vm.ambientStage, .whisper)
        vm.expandFromAmbient()
        XCTAssertEqual(vm.ambientStage, .expanded)
        XCTAssertEqual(vm.activeWhisper?.id, tier1.id)
        let tier1Cleared = await waitUntil(timeoutSeconds: 1.5) { vm.activeWhisper == nil }
        XCTAssertTrue(tier1Cleared, "Tier-1 inline whisper banner must still auto-expire after expandFromAmbient()")

        // 2. Expanding from a Tier-2 whisper clears the duplicate inline whisper immediately
        vm.collapseToAmbientDormant()
        harness.geminiClient.setStreamHandler { request, _ in
            AsyncThrowingStream { cont in
                cont.yield(GeminiStreamChunk(textDelta: "**Lead:** Monotonic clock avoids NTP drift.", finishReason: "STOP", modelVersion: request.modelID))
                cont.finish()
            }
        }
        await vm.submitQuickQuestion("Verbal lead question", forceStandalone: true)
        let done1 = await waitUntil { !vm.isGeneratingAnswer }
        XCTAssertTrue(done1)
        XCTAssertEqual(vm.ambientStage, .whisper)
        XCTAssertEqual(vm.activeWhisper?.isFromTier2Stream, true)

        vm.expandFromAmbient()
        XCTAssertEqual(vm.ambientStage, .expanded)
        XCTAssertNil(vm.activeWhisper, "Tier-2 whisper must clear when full answer is already shown in Expanded HUD")

        // 3. Manual Esc collapse mid-stream MUST NOT yank HUD back open when subsequent fenced code arrives!
        vm.collapseToAmbientDormant()
        let firstChunkSent = AsyncGate()
        let releaseCodeChunk = AsyncGate()
        harness.geminiClient.setStreamHandler { request, _ in
            AsyncThrowingStream { cont in
                Task {
                    cont.yield(GeminiStreamChunk(textDelta: "**Lead:** Starting explanation…\n", modelVersion: request.modelID))
                    await firstChunkSent.open()
                    await releaseCodeChunk.wait()
                    cont.yield(GeminiStreamChunk(textDelta: "```swift\nfunc f() -> Int { 1 }\n```", finishReason: "STOP", modelVersion: request.modelID))
                    cont.finish()
                }
            }
        }

        await vm.submitQuickQuestion("Stream with manual collapse", forceStandalone: true)
        await firstChunkSent.wait()
        XCTAssertEqual(vm.ambientStage, .whisper)

        // User manually dismisses mid-stream via Esc
        XCTAssertTrue(vm.handleEscapeKey())
        XCTAssertEqual(vm.ambientStage, .dormant)

        // Code chunk arrives -> MUST NOT yank back to .expanded!
        await releaseCodeChunk.open()
        let streamDone = await waitUntil { !vm.isGeneratingAnswer }
        XCTAssertTrue(streamDone)
        XCTAssertEqual(vm.ambientStage, .dormant, "Manual Esc collapse mid-stream must suppress auto-expand for active generation")

        await vm.shutdown()
    }

    // MARK: - 10. M1 (`isTranscriptExpanded` Pause Lock) & M3 (Ghost Dim Brightness Cap)

    func testM1TranscriptExpandedPauseLockAndM3GhostDimBrightnessCap() async throws {
        var settings = AppSettings.default
        settings.ambient.presenceStyle = .ambientWhisperFirst
        settings.ambient.ghostDimEnabled = true
        settings.ambient.ghostDimDelaySeconds = 3.0
        settings.ambient.ghostOpacity = 0.80 // intentionally HIGHER than hudOpacity (0.50) to verify M3 cap!
        settings.ambient.autoRecedeEnabled = true
        settings.ambient.autoRecedeDelaySeconds = 8.0
        settings.hudOpacity = 0.50

        let harness = ViewModelTestHarness(settings: settings)
        let vm = harness.viewModel
        let win = harness.windowController
        vm.ambientTimingScale = 0.015 // ghostDim -> 45ms, autoRecede -> 120ms

        await vm.enterInterviewMode(preset: .general)

        // M3: Ghost dim must NEVER brighten above hudOpacity (capped to min(0.80, 0.50) == 0.50)
        let dimmed = await waitUntil(timeoutSeconds: 1.5) { vm.isGhostDimmed }
        XCTAssertTrue(dimmed)
        XCTAssertLessThanOrEqual(win.panelOpacity, 0.5001, "Ghost dim must never exceed hudOpacity")

        // M1: isTranscriptExpanded pauses BOTH ghost dim and idle auto-recede, and resets cleanly on Esc/collapse
        vm.expandFromAmbient()
        vm.isTranscriptExpanded = true
        XCTAssertTrue(vm.areAmbientIdleTimersPaused)
        try await Task.sleep(for: .milliseconds(170))
        XCTAssertEqual(vm.ambientStage, .expanded, "Expanded transcript must pause idle auto-recede")
        XCTAssertFalse(vm.isGhostDimmed, "Expanded transcript must pause ghost dim")

        // Esc closes expanded transcript first without dropping out of .expanded
        XCTAssertTrue(vm.handleEscapeKey())
        XCTAssertFalse(vm.isTranscriptExpanded)
        XCTAssertEqual(vm.ambientStage, .expanded)

        // collapseToAmbientDormant also clears isTranscriptExpanded
        vm.isTranscriptExpanded = true
        vm.collapseToAmbientDormant()
        XCTAssertFalse(vm.isTranscriptExpanded)
        XCTAssertEqual(vm.ambientStage, .dormant)

        await vm.shutdown()
    }

    // MARK: - 11. HoldToExitController & InterviewHotKeyDispatcher Unit Verification

    func testHoldToExitControllerAndHotKeyDispatcher() async throws {
        var completed = 0
        let controller = HoldToExitController(holdDuration: 0.25) {
            completed += 1
        }
        let size = CGSize(width: 140, height: 28)

        // Short press released early does not complete
        controller.handleDragChanged(location: CGPoint(x: 70, y: 14), boundsSize: size)
        try await Task.sleep(for: .milliseconds(80))
        controller.handleDragEnded()
        XCTAssertEqual(completed, 0)
        XCTAssertFalse(controller.isHolding)

        // Drag outside hitRect cancels hold
        controller.handleDragChanged(location: CGPoint(x: 70, y: 14), boundsSize: size)
        try await Task.sleep(for: .milliseconds(60))
        controller.handleDragChanged(location: CGPoint(x: 240, y: 100), boundsSize: size)
        XCTAssertFalse(controller.isHolding)
        XCTAssertEqual(controller.progress, 0)
        controller.handleDragEnded()

        // Full hold completes exactly once
        controller.handleDragChanged(location: CGPoint(x: 70, y: 14), boundsSize: size)
        let fired = await waitUntil(timeoutSeconds: 1.0) { completed == 1 }
        XCTAssertTrue(fired)
        controller.handleDragEnded()

        // InterviewHotKeyDispatcher ignores actions in Maintenance Mode and dispatches in Interview Mode
        let harness = ViewModelTestHarness()
        let vm = harness.viewModel
        InterviewHotKeyDispatcher.handle(.toggleClickThrough, viewModel: vm)
        XCTAssertFalse(vm.isClickThrough, "Hotkeys must no-op outside Interview Mode")

        await vm.enterInterviewMode(preset: .leetcode)
        InterviewHotKeyDispatcher.handle(.toggleClickThrough, viewModel: vm)
        XCTAssertTrue(vm.isClickThrough)
        InterviewHotKeyDispatcher.handle(.toggleClickThrough, viewModel: vm)
        XCTAssertFalse(vm.isClickThrough)

        InterviewHotKeyDispatcher.handle(.toggleCompactBar, viewModel: vm)
        XCTAssertEqual(vm.ambientStage, .expanded)
        InterviewHotKeyDispatcher.handle(.toggleCompactBar, viewModel: vm)
        XCTAssertEqual(vm.ambientStage, .dormant)

        await vm.shutdown()
    }
}
