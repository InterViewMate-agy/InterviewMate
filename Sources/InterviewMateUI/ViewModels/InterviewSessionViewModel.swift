import AppKit
import CryptoKit
import Foundation
import ImageIO
import InterviewMateCore
import InterviewMatePlatform
import Observation
import os

/// Active sidebar section inside the normal macOS Maintenance Studio window.
public enum MaintenanceTab: String, CaseIterable, Identifiable, Sendable, Equatable, Hashable {
    case launch
    case models
    case context
    case prepReview
    case settings

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .launch: return "Launch"
        case .models: return "Models & Fallback"
        case .context: return "Context & Docs"
        case .prepReview: return "Prep & Review"
        case .settings: return "Settings"
        }
    }

    public var iconName: String {
        switch self {
        case .launch: return "play.circle"
        case .models: return "cpu"
        case .context: return "doc.text.magnifyingglass"
        case .prepReview: return "list.bullet.clipboard"
        case .settings: return "gearshape"
        }
    }
}

/// Progressive visual stages for the v0.0.3 Ambient Stealth HUD.
/// - `dormant`: Stage 1 (`236×36pt` top-center capsule, ghost-dimmable on idle)
/// - `whisper`: Stage 2 (`560×104pt` glanceable 1–2 line whisper ribbon with TTL)
/// - `expanded`: Stage 3 (`780×560pt` full HUD, or `1040×620pt` when Diff view is active)
public enum AmbientHUDStage: String, CaseIterable, Sendable, Equatable {
    case dormant
    case whisper
    case expanded
}

/// Active inline overlay drawer inside the single `StealthPanel`.
/// All panels render inside the root `ZStack` — ZERO native sheets, popovers, or menus.
public enum HUDDrawer: String, CaseIterable, Sendable, Equatable {
    case none
    case models
    case settings
    case memory
    case stealth
}

public enum MemoryDrawerTab: String, CaseIterable, Sendable, Equatable, Hashable {
    case prep
    case live
    case review
    case global

    public var displayName: String {
        switch self {
        case .prep: return "Prep"
        case .live: return "Live"
        case .review: return "Review"
        case .global: return "Global"
        }
    }
}

public enum AnswerScrollDirection: Sendable, Equatable {
    case up
    case down
}

/// Isolated high-frequency audio meter state so 10–20 Hz RMS updates invalidate ONLY
/// the leaf 3-bar meter view, never `HUDHeaderView.body` or `CompactPillView.body`.
@MainActor
@Observable
public final class AudioMeterState {
    public var level: Float = 0.0
    public var isWarning: Bool = false

    public init() {}

    public func update(level next: Float) {
        if abs(next - level) >= 0.015 || (next < 0.005 && level != 0) {
            level = next < 0.005 ? 0 : next
        }
    }

    public func setWarning(_ warning: Bool) {
        if isWarning != warning {
            isWarning = warning
        }
    }

    public func reset() {
        if level != 0 { level = 0 }
        if isWarning { isWarning = false }
    }
}

/// In-memory staged screenshot for multi-shot problem capture (FIFO cap = 5, zero disk writes).
@MainActor
public struct StagedScreenshot: Identifiable {
    public let id: UUID
    public let jpegData: Data
    public let thumbnail: NSImage?
    public let capturedAt: Date

    public init(
        id: UUID = UUID(),
        jpegData: Data,
        thumbnail: NSImage? = nil,
        capturedAt: Date = Date()
    ) {
        self.id = id
        self.jpegData = jpegData
        self.thumbnail = thumbnail
        self.capturedAt = capturedAt
    }
}

public struct HUDStatusBanner: Identifiable, Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case info
        case success
        case warning
        case error
    }

    public let id: UUID
    public let kind: Kind
    public let message: String
    public let actionLabel: String?

    public init(id: UUID = UUID(), kind: Kind, message: String, actionLabel: String? = nil) {
        self.id = id
        self.kind = kind
        self.message = message
        self.actionLabel = actionLabel
    }
}

/// Serial background actor offloading JSON file & settings disk writes off the main thread.
private actor PersistenceSerialQueue {
    func perform(_ work: @escaping @Sendable () -> Void) {
        work()
    }

    func performReturning<T: Sendable>(_ work: @escaping @Sendable () -> T) -> T {
        work()
    }
}

private struct SessionPersistenceState: Sendable {
    var generation: UInt64 = 0
    var deletedIDs: Set<UUID> = []
}

@MainActor
@Observable
public final class InterviewSessionViewModel {
    // MARK: - Service Dependencies

    @ObservationIgnored private let core: CoreServiceBundle
    @ObservationIgnored private let platform: PlatformServiceBundle

    /// True only when constructed via `makePreviewSample(...)` for `--render-preview` PNG export.
    public let isPreviewMode: Bool

    /// Controls whether `.frostedGlass` hosts a real AppKit `NSVisualEffectView`.
    /// Defaults to `!isPreviewMode`; explicitly enabled in `--stealth-self-check --surface frosted`
    /// so real `NSVisualEffectView` stealth compliance is audited against WindowServer without touching Keychain.
    public var usesLiveVisualEffectBackdrop: Bool

    public static let maxStagedScreenshots = 5

    // MARK: - Isolated High-Frequency Leaf State

    @ObservationIgnored public let audioMeter = AudioMeterState()

    // MARK: - Operating Mode & Maintenance Studio State

    public private(set) var operatingMode: AppOperatingMode = .maintenance
    public var selectedMaintenanceTab: MaintenanceTab = .launch
    public var isShowingExitGuard: Bool = false {
        didSet {
            if oldValue != isShowingExitGuard {
                handleAmbientPauseStateChanged()
            }
        }
    }
    public private(set) var manualFallbackStepIndex: Int? = nil

    // MARK: - v0.0.3 Ambient HUD State Machine

    public private(set) var ambientStage: AmbientHUDStage = .expanded {
        didSet { syncKeyInputCapability() }
    }
    public private(set) var activeWhisper: AmbientWhisper? = nil
    public private(set) var lastDismissedWhisper: AmbientWhisper? = nil
    public private(set) var isHUDHovered: Bool = false
    public private(set) var isGhostDimmed: Bool = false
    public private(set) var whisperProgress: Double = 1.0

    // MARK: - Settings & Model Catalogs

    public var settings: AppSettings
    public var panelLevel: StealthPanelLevel = .floating
    public var availableReasonerModels: [GeminiModel] = GeminiModel.curatedPresets
    public var availableLiveModels: [GeminiModel] = GeminiModel.curatedLivePresets
    public var isRefreshingModels: Bool = false
    public private(set) var hasSyncedLiveModels: Bool = false
    private var modelSyncEpoch: UInt64 = 0
    public var modelRefreshStatus: String?
    public var customReasonerModelID: String = ""
    public var customScreenModelID: String = ""
    public var customFallbackModelID: String = ""
    public var customLiveModelID: String = ""

    // MARK: - API Credentials & Diagnostics

    public var apiKeyInput: String = ""
    public var hasStoredAPIKey: Bool = false
    public var isUsingEnvAPIKey: Bool = false
    public var apiStatusMessage: String?
    public var apiStatusIsError: Bool = false
    public var isTestingAPI: Bool = false

    // MARK: - HUD Window & UI State

    public var activeDrawer: HUDDrawer = .none {
        didSet { syncKeyInputCapability() }
    }
    public var selectedMemoryTab: MemoryDrawerTab = .prep
    public var isHUDVisible: Bool = true {
        didSet { syncKeyInputCapability() }
    }
    public var isClickThrough: Bool = false {
        didSet { syncKeyInputCapability() }
    }
    public var isCompactPillMode: Bool = false {
        didSet { syncKeyInputCapability() }
    }
    public var isShowingCodeDiff: Bool = false {
        didSet {
            if oldValue != isShowingCodeDiff {
                handleAmbientPauseStateChanged()
            }
        }
    }
    public var scrollTick: Int = 0
    public var scrollDirection: AnswerScrollDirection = .down
    public var isQuickAskFocused: Bool = false {
        didSet {
            syncKeyInputCapability()
            if oldValue != isQuickAskFocused {
                handleAmbientPauseStateChanged()
            }
        }
    }
    /// Default collapsed 1-line live caption bar to keep 70–75% of the HUD focused on the answer.
    public var isTranscriptExpanded: Bool = false {
        didSet {
            if oldValue != isTranscriptExpanded {
                handleAmbientPauseStateChanged()
            }
        }
    }
    public var isThoughtsExpanded: Bool = false
    public var quickQuestionInput: String = ""
    public var copiedFeedbackID: String?
    public var statusBanner: HUDStatusBanner?

    // MARK: - Global + Local Interview Memory State

    public var globalMemory: GlobalMemory = .empty
    public var sessionSummaries: [InterviewSessionSummary] = []
    public var activeSession: InterviewSessionMemory?

    public var isGeneratingPrepBrief: Bool = false
    public var isUpdatingLiveMemory: Bool = false
    public var isGeneratingReview: Bool = false
    public var isImportingDocument: Bool = false
    public var isExtractingCVProfile: Bool = false
    public var memoryStatusMessage: String?
    public var memoryStatusIsError: Bool = false

    // Inline Memory & Context Document Library Inputs
    public var newPrepTopicInput: String = ""
    public var newCommitmentInput: String = ""
    public var newConstraintInput: String = ""
    public var newFactInput: String = ""
    public var cvImportPathInput: String = ""
    public var cvProfileCandidates: [MemoryPromotionCandidate] = []
    public var selectedDocumentKindFilter: ContextDocumentKind? = nil
    public var uploadDocumentKind: ContextDocumentKind = .researchDeck
    public var documentImportPathInput: String = ""
    public var documentTitleInput: String = ""
    public var pendingDocumentCandidates: [MemoryPromotionCandidate] = []
    public var analyzingDocumentID: UUID? = nil

    // MARK: - Multi-Screenshot Staging Queue (In-Memory Only, Max 5)

    public var stagedScreenshots: [StagedScreenshot] = []

    // MARK: - Live Observer & Audio State

    public var isListening: Bool = false
    public var liveSessionState: LiveSessionState = .disconnected
    public var isAudioSilentWarning: Bool = false
    public var lastObserverNote: String?
    public var lastScreenInspectionReason: String?
    public var lastScreenInspectionAt: Date?
    public var pendingDelegatedQuestion: DelegatedQuestion?

    // MARK: - Zero-Indicator Context State

    public var latestActiveWindow: ActiveWindowContext?
    public var latestClipboard: ClipboardContext?
    public var attachedClipboard: ClipboardContext?

    // MARK: - Transcript & Streaming Answers

    public var transcriptSegments: [TranscriptSegment] = []
    public var answers: [SuggestedAnswer] = [] {
        didSet {
            let nextHasAnswers = !answers.isEmpty
            if hasAnswers != nextHasAnswers {
                hasAnswers = nextHasAnswers
            }
        }
    }
    /// Stable flag read by `LiveTranscriptFooterView` so SSE streaming does NOT rebuild the footer on every chunk.
    public private(set) var hasAnswers: Bool = false
    public var selectedAnswerID: UUID?
    public var isGeneratingAnswer: Bool = false
    public var generationError: String?
    public private(set) var lastCachedTokenCount: Int? = nil
    public private(set) var lastPromptTokenCount: Int? = nil
    public private(set) var isPrefixCacheWarmed: Bool = false

    // MARK: - Stealth Audit, Multi-Display & Permissions

    public var stealthAuditReport: StealthAuditReport?
    public var isRunningStealthAudit: Bool = false
    public var permissions: PermissionsSnapshot
    public private(set) var connectedDisplays: [DisplayDescriptor] = []

    // MARK: - Non-Observed Internal Bookkeeping, Epochs & Background Queues

    @ObservationIgnored private let persistenceQueue = PersistenceSerialQueue()
    @ObservationIgnored private let settingsPersistenceGate = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    @ObservationIgnored private let sessionPersistenceGate = OSAllocatedUnfairLock<SessionPersistenceState>(initialState: SessionPersistenceState())
    @ObservationIgnored private let globalPersistenceGate = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    @ObservationIgnored private var liveEventsTask: Task<Void, Never>?
    @ObservationIgnored private var audioStreamTask: Task<Void, Never>?
    @ObservationIgnored private var screenWatcherTask: Task<Void, Never>?
    @ObservationIgnored private var localSpeechTask: Task<Void, Never>?
    @ObservationIgnored private var contextMonitorTask: Task<Void, Never>?
    @ObservationIgnored private var generationTask: Task<Void, Never>?
    @ObservationIgnored private var liveMemoryUpdateTask: Task<Void, Never>?
    @ObservationIgnored private var copiedFeedbackTask: Task<Void, Never>?
    @ObservationIgnored private var selectSessionTask: Task<Void, Never>?
    @ObservationIgnored private var observerToolTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var whisperTTLTask: Task<Void, Never>?
    @ObservationIgnored private var ghostDimTask: Task<Void, Never>?
    @ObservationIgnored private var autoRecedeTask: Task<Void, Never>?
    @ObservationIgnored private var lastProactiveWhisperAt: Date?
    @ObservationIgnored private var remainingWhisperTTLSeconds: Double = 0
    @ObservationIgnored private var activeWhisperTotalTTLSeconds: Double = 10
    /// Scaling factor for ambient timers (`1.0` in production; reduced in unit tests / `--e2e-interactive-check`).
    @ObservationIgnored public var ambientTimingScale: Double = 1.0
    /// Enables silent background KV-cache prefix warm-up upon entering Interview Mode.
    @ObservationIgnored public var enableAutomaticPrefixWarmUp: Bool = true
    @ObservationIgnored private var prefillAnchor: (modelID: String, systemInstruction: String, interactionID: String)? = nil
    @ObservationIgnored private var prefillWarmUpTask: Task<Void, Never>? = nil
    @ObservationIgnored private var prefillWarmUpEpoch: UInt64 = 0

    @ObservationIgnored private var settingsSaveTask: Task<Void, Never>?
    @ObservationIgnored private var sessionSaveTask: Task<Void, Never>?
    @ObservationIgnored private var globalSaveTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSettingsSave = false
    @ObservationIgnored private var pendingSessionToSave: InterviewSessionMemory?
    @ObservationIgnored private var pendingGlobalToSave: GlobalMemory?

    @ObservationIgnored private var activeGenerationID: UUID?
    @ObservationIgnored private var suppressedAutoExpandGenerationID: UUID?
    @ObservationIgnored private var requestEpoch: UInt64 = 0
    @ObservationIgnored private var listeningEpoch: UInt64 = 0
    @ObservationIgnored private var sessionSelectionEpoch: UInt64 = 0
    @ObservationIgnored private var stealthAuditEpoch: UInt64 = 0
    @ObservationIgnored private var isTransitioningOperatingMode = false

    @ObservationIgnored private var cachedStoredAPIKey: String?
    @ObservationIgnored private var lastResumptionHandle: String?
    @ObservationIgnored private var latestSingleShotReasonerJPEG: (data: Data, capturedAt: Date)?
    @ObservationIgnored private var silenceStartTime: Date?
    @ObservationIgnored private var receivedNonSilentAudio: Bool = false
    @ObservationIgnored private var lastSentActiveWindowKey: String?
    @ObservationIgnored private var lastSentClipboardText: String?
    @ObservationIgnored private var previousDocumentSnapshots: [UUID: ContextDocumentRecord] = [:]

    // AppDelegate lifecycle hooks for dual-mode window/hotkey handoff
    @ObservationIgnored public var onMountInterviewHUD: (@MainActor () -> Void)?
    @ObservationIgnored public var onRegisterInterviewHotKeys: (@MainActor () -> Void)?
    @ObservationIgnored public var onUnregisterInterviewHotKeys: (@MainActor () -> Void)?

    // MARK: - Computed Properties

    public var isInterviewModeLocked: Bool {
        operatingMode == .interview
    }

    public var ambientSummaryLabel: String {
        "Posture: \(settings.ambient.presenceStyle.displayName) · Surface: \(settings.ambient.surfaceStyle.displayName)"
    }

    /// True whenever idle Ghost Dimming & Auto-Recede timers MUST remain paused.
    public var areAmbientIdleTimersPaused: Bool {
        isPreviewMode
            || operatingMode != .interview
            || !isHUDVisible
            || isHUDHovered
            || isGeneratingAnswer
            || isQuickAskFocused
            || isShowingCodeDiff
            || isShowingExitGuard
            || isTranscriptExpanded
    }

    public var activePresetProfile: InterviewPresetProfile {
        settings.resolvedPresetProfile()
    }

    public var activeManualFallbackModelID: String? {
        guard let idx = manualFallbackStepIndex,
              idx >= 0,
              idx < settings.fallbackModelChain.count else {
            return nil
        }
        return settings.fallbackModelChain[idx]
    }

    public var hasNewLiveMemoryForReview: Bool {
        guard let live = activeSession?.liveMemory else { return false }
        return !live.qaTakeaways.isEmpty
            || !live.candidateCommitments.isEmpty
            || !live.interviewerConstraints.isEmpty
            || !live.unsavedFactsMentioned.isEmpty
    }

    public var filteredContextDocuments: [ContextDocumentRecord] {
        guard let filter = selectedDocumentKindFilter else {
            return globalMemory.documents
        }
        return globalMemory.documents.filter { $0.kind == filter }
    }

    public var hudDisplaySummaryLabel: String {
        switch settings.hudDisplayMode {
        case .followActive:
            return "Active Display"
        case .primaryDisplay:
            return "Primary (Camera)"
        case .specific(let displayID):
            if let found = connectedDisplays.first(where: { $0.id == displayID }) {
                return found.name
            }
            return "Display #\(displayID) (Disconnected)"
        }
    }

    public var captureDisplaySummaryLabel: String {
        switch settings.captureDisplayMode {
        case .followInterviewApp:
            return "Interview App"
        case .primaryDisplay:
            return "Primary Display"
        case .specific(let displayID):
            if let found = connectedDisplays.first(where: { $0.id == displayID }) {
                return found.name
            }
            return "Display #\(displayID) (Disconnected)"
        }
    }

    public var selectedReasonerModel: GeminiModel {
        GeminiModel.find(
            id: settings.selectedModelID,
            in: availableReasonerModels + GeminiModel.curatedPresets
        )
    }

    public var selectedScreenAnalysisModel: GeminiModel {
        GeminiModel.find(
            id: settings.screenAnalysisModelID,
            in: availableReasonerModels + GeminiModel.curatedPresets
        )
    }

    public var activeRoutedReasonerModel: GeminiModel {
        resolveReasonerModel(
            for: effectiveInterviewMode,
            hasScreenAttachment: !stagedScreenshots.isEmpty,
            isDebug: false
        )
    }

    public var selectedLiveModel: GeminiModel {
        GeminiModel.find(
            id: settings.liveObserverModelID,
            in: availableLiveModels + GeminiModel.curatedLivePresets
        )
    }

    public var effectiveInterviewMode: InterviewMode {
        if operatingMode == .interview {
            return activePresetProfile.interviewMode
        }
        return activeSession?.roundMode ?? settings.context.interviewMode
    }

    public var headerSessionLabel: String {
        if let session = activeSession {
            let company = session.companyName.trimmingCharacters(in: .whitespacesAndNewlines)
            let modeShort = Self.compactModeLabel(session.roundMode)
            if !company.isEmpty {
                return "\(company) · \(modeShort)"
            }
            let role = session.roleTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !role.isEmpty {
                return "\(role) · \(modeShort)"
            }
            return "Prep · \(modeShort)"
        }
        let company = settings.context.companyName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !company.isEmpty {
            return "\(company) · \(Self.compactModeLabel(settings.context.interviewMode))"
        }
        return "Prep / Memory"
    }

    public var currentAnswer: SuggestedAnswer? {
        if let selectedAnswerID, let match = answers.first(where: { $0.id == selectedAnswerID }) {
            return match
        }
        return answers.first
    }

    public var currentAnswerIndex: Int {
        guard let current = currentAnswer,
              let idx = answers.firstIndex(where: { $0.id == current.id }) else {
            return 0
        }
        return idx
    }

    public var pendingPromotionCount: Int {
        activeSession?.promotionCandidates.filter { $0.status == .pending }.count ?? 0
    }

    public var approvedPromotionCount: Int {
        activeSession?.promotionCandidates.filter {
            $0.status == .approved && $0.category.promotesToGlobalByDefault
        }.count ?? 0
    }

    public var isStealthCompliant: Bool {
        stealthAuditReport?.allWindowsCompliant ?? true
    }

    /// Reads in-memory cached Keychain/env API key — ZERO synchronous Keychain IPC on hot paths.
    public var effectiveAPIKey: String? {
        let trimmedInput = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedInput.isEmpty {
            return trimmedInput
        }
        if let cached = cachedStoredAPIKey, !cached.isEmpty {
            return cached
        }
        if let env = ProcessInfo.processInfo.environment["GEMINI_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return env
        }
        return nil
    }

    // MARK: - Init

    public init(
        core: CoreServiceBundle,
        platform: PlatformServiceBundle,
        isPreviewMode: Bool = false
    ) {
        self.core = core
        self.platform = platform
        self.isPreviewMode = isPreviewMode
        self.usesLiveVisualEffectBackdrop = !isPreviewMode
        self.settings = core.settingsStore.load()
        self.permissions = platform.permissions.currentStatus()
        self.isHUDVisible = platform.windowController.isVisible
        self.isClickThrough = platform.windowController.isClickThrough

        if !isPreviewMode {
            reloadAPIKeyStatus()
            loadMemoryStateFromDisk()
            refreshConnectedDisplays()
            platform.windowController.setOpacity(settings.hudOpacity)
            platform.windowController.setPanelLevel(panelLevel)
            platform.windowController.setAllowsKeyInput(false)
        }
    }

    // MARK: - Lifecycle & Dual-Mode Transitions (Maintenance vs. Locked Stealth Interview)

    public func onAppReady() async {
        guard !isPreviewMode else { return }
        refreshPermissions()
        refreshConnectedDisplays()
        if operatingMode == .interview {
            await runStealthAudit(includeVisualCaptureTest: false)
        }
        if effectiveAPIKey != nil {
            await refreshModels(silent: true)
        }
    }

    public func refreshConnectedDisplays() {
        guard !isPreviewMode else { return }
        connectedDisplays = platform.windowController.availableDisplays()
    }

    public func setHUDDisplayMode(_ mode: DisplaySelectionMode) {
        guard operatingMode == .maintenance else { return }
        guard settings.hudDisplayMode != mode else { return }
        settings.hudDisplayMode = mode
        persistSettings(debounced: false)
    }

    public func setCaptureDisplayMode(_ mode: ScreenCaptureTargetMode) {
        guard operatingMode == .maintenance else { return }
        guard settings.captureDisplayMode != mode else { return }
        settings.captureDisplayMode = mode
        persistSettings(debounced: false)
    }

    /// Safe during Interview Mode (works even while Click-Through or Compact Pill is active).
    public func moveHUDToNextDisplay() {
        guard !isPreviewMode else { return }
        if let next = platform.windowController.moveToNextDisplay() {
            lastObserverNote = "HUD moved to \(next.name)"
        }
        if operatingMode == .interview {
            platform.windowGuard.enforceAllWindows()
            recordHUDInteraction()
        }
    }

    // MARK: - v0.0.3 Ambient Presence Settings (Maintenance Mode Locked)

    public func setAmbientPresenceStyle(_ style: AmbientPresenceStyle) {
        guard operatingMode == .maintenance else { return }
        guard settings.ambient.presenceStyle != style else { return }
        settings.ambient.presenceStyle = style
        persistSettings(debounced: false)
    }

    public func setAmbientSurfaceStyle(_ style: AmbientSurfaceStyle) {
        guard operatingMode == .maintenance else { return }
        guard settings.ambient.surfaceStyle != style else { return }
        settings.ambient.surfaceStyle = style
        persistSettings(debounced: false)
    }

    public func setEnableProactiveWhispers(_ enabled: Bool) {
        guard operatingMode == .maintenance else { return }
        guard settings.ambient.enableProactiveWhispers != enabled else { return }
        settings.ambient.enableProactiveWhispers = enabled
        persistSettings(debounced: false)
    }

    public func setWhisperCooldownSeconds(_ seconds: Double) {
        guard operatingMode == .maintenance else { return }
        let clamped = min(60.0, max(5.0, seconds.isFinite ? seconds : 12.0))
        settings.ambient.whisperCooldownSeconds = clamped
        persistSettings(debounced: true)
    }

    public func setGhostDimEnabled(_ enabled: Bool) {
        guard operatingMode == .maintenance else { return }
        guard settings.ambient.ghostDimEnabled != enabled else { return }
        settings.ambient.ghostDimEnabled = enabled
        persistSettings(debounced: false)
    }

    public func setGhostDimDelaySeconds(_ seconds: Double) {
        guard operatingMode == .maintenance else { return }
        let clamped = min(120.0, max(3.0, seconds.isFinite ? seconds : 10.0))
        settings.ambient.ghostDimDelaySeconds = clamped
        persistSettings(debounced: true)
    }

    public func setGhostOpacity(_ opacity: Double) {
        guard operatingMode == .maintenance else { return }
        let clamped = min(0.85, max(0.20, opacity.isFinite ? opacity : 0.45))
        settings.ambient.ghostOpacity = clamped
        persistSettings(debounced: true)
    }

    public func setAutoRecedeEnabled(_ enabled: Bool) {
        guard operatingMode == .maintenance else { return }
        guard settings.ambient.autoRecedeEnabled != enabled else { return }
        settings.ambient.autoRecedeEnabled = enabled
        persistSettings(debounced: false)
    }

    public func setAutoRecedeDelaySeconds(_ seconds: Double) {
        guard operatingMode == .maintenance else { return }
        let clamped = min(300.0, max(8.0, seconds.isFinite ? seconds : 25.0))
        settings.ambient.autoRecedeDelaySeconds = clamped
        persistSettings(debounced: true)
    }

    public func setAutoExpandOnCodeOrDiff(_ enabled: Bool) {
        guard operatingMode == .maintenance else { return }
        guard settings.ambient.autoExpandOnCodeOrDiff != enabled else { return }
        settings.ambient.autoExpandOnCodeOrDiff = enabled
        persistSettings(debounced: false)
    }

    public func setDefaultAnchorTopCenter(_ enabled: Bool) {
        guard operatingMode == .maintenance else { return }
        guard settings.ambient.defaultAnchorTopCenter != enabled else { return }
        settings.ambient.defaultAnchorTopCenter = enabled
        persistSettings(debounced: false)
    }

    /// Transitions cleanly from visible Maintenance Studio into locked zero-footprint Stealth Interview Mode.
    public func enterInterviewMode(
        preset: InterviewPresetKind? = nil,
        sessionID: UUID? = nil,
        useScratchSession: Bool = false
    ) async {
        guard !isPreviewMode, operatingMode == .maintenance, !isTransitioningOperatingMode else { return }
        guard !isImportingDocument else {
            let msg = "Finish or cancel document import before entering Stealth Interview Mode."
            setMemoryStatus(msg, isError: true)
            showBanner(.info, msg)
            return
        }

        isTransitioningOperatingMode = true
        defer { isTransitioningOperatingMode = false }

        // Invalidate any in-flight async session switch before entering Interview Mode
        selectSessionTask?.cancel()
        selectSessionTask = nil
        sessionSelectionEpoch &+= 1

        if useScratchSession {
            await flushPendingSaves()
            activeSession = nil
            sessionPersistenceGate.withLock { state in
                state.generation &+= 1
                try? core.memoryStore.setActiveSessionID(nil)
            }
        } else if let sessionID, activeSession?.id != sessionID {
            await flushPendingSaves()
            if let loaded = try? core.memoryStore.loadSession(id: sessionID) {
                activeSession = loaded
                try? core.memoryStore.setActiveSessionID(sessionID)
                syncSettingsContext(from: loaded, debounced: false)
            }
        }

        if let preset {
            selectPreset(preset)
        }

        await flushPendingSaves()

        // Lock configuration and clear any Maintenance-only transient state (including stale Maintenance audit)
        cancelAmbientTimers()
        invalidatePrefixCacheAnchor()
        lastCachedTokenCount = nil
        lastPromptTokenCount = nil
        activeDrawer = .none
        isShowingExitGuard = false
        isQuickAskFocused = false
        isCompactPillMode = false
        isShowingCodeDiff = false
        isTranscriptExpanded = false
        suppressedAutoExpandGenerationID = nil
        manualFallbackStepIndex = nil
        statusBanner = nil
        stealthAuditEpoch &+= 1
        isRunningStealthAudit = false
        stealthAuditReport = nil
        activeWhisper = nil
        lastDismissedWhisper = nil
        whisperProgress = 1.0
        isHUDHovered = false
        isGhostDimmed = false
        lastProactiveWhisperAt = nil
        operatingMode = .interview

        // Close/hide visible Maintenance window and enter zero-footprint Stealth Mode
        platform.maintenanceWindow.hide()
        if let app = NSApp {
            app.setActivationPolicy(.accessory)
        }
        platform.windowGuard.start()
        onMountInterviewHUD?()
        platform.screenCapture.setCaptureTargetMode(settings.captureDisplayMode)
        platform.screenWatcher.setCaptureTargetMode(settings.captureDisplayMode)
        platform.windowController.moveToDisplay(mode: settings.hudDisplayMode)

        if settings.ambient.defaultAnchorTopCenter {
            platform.windowController.setAnchorPreset(.topCenter, animated: false)
        }

        switch settings.ambient.presenceStyle {
        case .ambientWhisperFirst, .ambientAutoExpand:
            ambientStage = .dormant
            platform.windowController.setLayoutPreset(.ambientDormant, animated: false)
        case .classicHUD:
            ambientStage = .expanded
            platform.windowController.setLayoutPreset(.standardHUD, animated: false)
        }

        platform.windowController.onHoverChanged = { [weak self] hovered in
            self?.handleHUDHoverChanged(hovered)
        }

        platform.windowController.setOpacity(settings.hudOpacity, animated: false, duration: 0)
        platform.windowController.setPanelLevel(panelLevel)
        platform.windowController.setAllowsKeyInput(false)
        platform.windowController.show()
        isHUDVisible = platform.windowController.isVisible
        platform.windowGuard.enforceAllWindows()
        onRegisterInterviewHotKeys?()
        scheduleAmbientIdleTimersIfAppropriate()

        // Refresh stealth audit against live Interview Mode WindowServer state
        Task { @MainActor [weak self] in
            guard let self, self.operatingMode == .interview else { return }
            await self.runStealthAudit(includeVisualCaptureTest: false, force: true)
        }

        // Silently prefill the locked static system preamble into Gemini 4 KV cache in the background
        // so the very first live interview question hits warm prefix cache.
        scheduleReasonerPrefixWarmUp()
    }

    /// Opens the inline accident-proof Hold-to-Exit Guard without leaving Interview Mode.
    public func requestExitToMaintenance() {
        guard operatingMode == .interview else { return }
        expandFromCompactPillIfNeeded()
        if ambientStage != .expanded {
            expandFromAmbient()
        }
        isShowingExitGuard = true
    }

    /// Dismisses the inline Exit Guard Banner and remains locked in Stealth Interview Mode.
    public func cancelExitToMaintenance() {
        isShowingExitGuard = false
    }

    /// Invoked ONLY after completing the 1.5s Hold-to-Exit gesture (never single-click).
    public func confirmExitToMaintenanceMode() async {
        guard operatingMode == .interview, !isTransitioningOperatingMode else { return }
        isTransitioningOperatingMode = true
        defer { isTransitioningOperatingMode = false }

        // Synchronously unregister Interview hotkeys BEFORE any async suspension
        onUnregisterInterviewHotKeys?()

        cancelAmbientTimers()
        invalidatePrefixCacheAnchor()
        lastCachedTokenCount = nil
        lastPromptTokenCount = nil
        platform.windowController.onHoverChanged = nil
        isShowingExitGuard = false
        cancelActiveGeneration()
        await stopListening()

        activeDrawer = .none
        isQuickAskFocused = false
        isCompactPillMode = false
        isShowingCodeDiff = false
        isTranscriptExpanded = false
        suppressedAutoExpandGenerationID = nil
        manualFallbackStepIndex = nil
        activeWhisper = nil
        lastDismissedWhisper = nil
        whisperProgress = 1.0
        isHUDHovered = false
        isGhostDimmed = false
        ambientStage = .expanded
        platform.windowController.setAllowsKeyInput(false)
        platform.windowController.hide()
        isHUDVisible = platform.windowController.isVisible

        platform.windowGuard.stop()
        stealthAuditEpoch &+= 1
        isRunningStealthAudit = false

        operatingMode = .maintenance
        refreshConnectedDisplays()
        if hasNewLiveMemoryForReview {
            selectedMaintenanceTab = .prepReview
            selectedMemoryTab = .review
        }
        platform.maintenanceWindow.show()
        if let app = NSApp {
            app.setActivationPolicy(.regular)
            app.activate(ignoringOtherApps: true)
        }
    }

    /// Safe read-only Interview Mode recovery: cycles ONLY through distinct backup models
    /// in the user's preconfigured `fallbackModelChain` (skipping the already-active primary).
    public func cycleToNextFallbackModel() {
        let basePrimary = baseRoutedReasonerModel(
            for: effectiveInterviewMode,
            hasScreenAttachment: !stagedScreenshots.isEmpty,
            isDebug: false
        ).id

        let distinctIndices = settings.fallbackModelChain.indices.filter { idx in
            let id = settings.fallbackModelChain[idx]
            return GeminiModel.isSupportedGemini4OrNewer(id)
                && id.caseInsensitiveCompare(basePrimary) != .orderedSame
        }
        guard !distinctIndices.isEmpty else {
            manualFallbackStepIndex = nil
            return
        }

        if let current = manualFallbackStepIndex,
           let pos = distinctIndices.firstIndex(of: current) {
            let nextPos = pos + 1
            if nextPos < distinctIndices.count {
                let targetIdx = distinctIndices[nextPos]
                manualFallbackStepIndex = targetIdx
                lastObserverNote = "Manual fallback active: \(settings.fallbackModelChain[targetIdx])"
            } else {
                manualFallbackStepIndex = nil
                lastObserverNote = "Returned to primary model"
            }
        } else {
            let firstIdx = distinctIndices[0]
            manualFallbackStepIndex = firstIdx
            lastObserverNote = "Manual fallback active: \(settings.fallbackModelChain[firstIdx])"
        }
        recordHUDInteraction()
    }

    public func shutdown() async {
        requestEpoch &+= 1
        stealthAuditEpoch &+= 1
        isRunningStealthAudit = false
        activeGenerationID = nil
        cancelAmbientTimers()
        invalidatePrefixCacheAnchor()
        platform.windowController.onHoverChanged = nil
        selectSessionTask?.cancel()
        selectSessionTask = nil
        sessionSelectionEpoch &+= 1
        generationTask?.cancel()
        generationTask = nil
        liveMemoryUpdateTask?.cancel()
        liveMemoryUpdateTask = nil
        copiedFeedbackTask?.cancel()
        copiedFeedbackTask = nil
        cancelObserverToolTasks()
        stagedScreenshots.removeAll()
        await stopListening()
        await flushPendingSaves()
    }

    public func quitApplication() {
        guard !isPreviewMode else { return }
        NSApp.terminate(nil)
    }

    // MARK: - Debounced Off-Main-Thread Persistence & Flushing

    public func flushPendingSaves() async {
        guard !isPreviewMode else { return }

        settingsSaveTask?.cancel()
        settingsSaveTask = nil
        sessionSaveTask?.cancel()
        sessionSaveTask = nil
        globalSaveTask?.cancel()
        globalSaveTask = nil

        let shouldSaveSettings = pendingSettingsSave
        pendingSettingsSave = false
        let settingsSnapshot = settings

        let sessionSnapshot = pendingSessionToSave
        pendingSessionToSave = nil

        let globalSnapshot = pendingGlobalToSave
        pendingGlobalToSave = nil

        guard shouldSaveSettings || sessionSnapshot != nil || globalSnapshot != nil else {
            await persistenceQueue.perform {}
            return
        }

        let settingsStore = core.settingsStore
        let memoryStore = core.memoryStore
        let settingsGate = settingsPersistenceGate
        let sessionGate = sessionPersistenceGate
        let globalGate = globalPersistenceGate

        let settingsGen: UInt64? = shouldSaveSettings
            ? settingsGate.withLock { state in state &+= 1; return state }
            : nil
        let sessionGen: UInt64? = sessionSnapshot != nil
            ? sessionGate.withLock { state in state.generation &+= 1; return state.generation }
            : nil
        let globalGen: UInt64? = globalSnapshot != nil
            ? globalGate.withLock { state in state &+= 1; return state }
            : nil

        await persistenceQueue.perform {
            if shouldSaveSettings, let settingsGen {
                settingsGate.withLock { latest in
                    guard settingsGen == latest else { return }
                    settingsStore.save(settingsSnapshot)
                }
            }
            if let sessionSnapshot, let sessionGen {
                sessionGate.withLock { state in
                    guard sessionGen == state.generation,
                          !state.deletedIDs.contains(sessionSnapshot.id) else { return }
                    try? memoryStore.saveSession(sessionSnapshot)
                    try? memoryStore.setActiveSessionID(sessionSnapshot.id)
                }
            }
            if let globalSnapshot, let globalGen {
                globalGate.withLock { latest in
                    guard globalGen == latest else { return }
                    try? memoryStore.saveGlobalMemory(globalSnapshot)
                }
            }
        }
    }

    public func persistSettings(debounced: Bool = true) {
        guard !isPreviewMode else { return }
        pendingSettingsSave = true
        let snapshot = settings
        let settingsStore = core.settingsStore
        let settingsGate = settingsPersistenceGate
        let gen = settingsGate.withLock { state in
            state &+= 1
            return state
        }

        settingsSaveTask?.cancel()
        settingsSaveTask = Task { [weak self] in
            if debounced {
                try? await Task.sleep(for: .milliseconds(300))
            }
            guard !Task.isCancelled, let self else { return }
            self.pendingSettingsSave = false
            await self.persistenceQueue.perform {
                settingsGate.withLock { latest in
                    guard gen == latest else { return }
                    settingsStore.save(snapshot)
                }
            }
        }
    }

    private func upsertSessionSummaryInMemory(_ summary: InterviewSessionSummary) {
        if let idx = sessionSummaries.firstIndex(where: { $0.id == summary.id }) {
            sessionSummaries[idx] = summary
        } else {
            sessionSummaries.append(summary)
        }
        sessionSummaries.sort { $0.updatedAt > $1.updatedAt }
    }

    // MARK: - Global + Local Memory Persistence & Session Management

    private func loadMemoryStateFromDisk() {
        do {
            let migrated = try core.memoryStore.migrateFromInterviewContextIfNeeded(settings.context)
            globalMemory = try core.memoryStore.loadGlobalMemory()
            sessionSummaries = try core.memoryStore.listSessions()

            if let activeID = try core.memoryStore.activeSessionID(),
               let loaded = try core.memoryStore.loadSession(id: activeID) {
                activeSession = loaded
            } else if let migrated {
                activeSession = migrated
                try? core.memoryStore.setActiveSessionID(migrated.id)
            } else if let latest = sessionSummaries.first,
                      let loaded = try core.memoryStore.loadSession(id: latest.id) {
                activeSession = loaded
                try? core.memoryStore.setActiveSessionID(loaded.id)
            }

            if let session = activeSession {
                syncSettingsContext(from: session, debounced: false)
            }
        } catch {
            memoryStatusIsError = true
            memoryStatusMessage = "Memory load warning: \(error.localizedDescription)"
        }
    }

    private func syncSettingsContext(from session: InterviewSessionMemory, debounced: Bool = true) {
        var changed = false
        if settings.context.companyName != session.companyName {
            settings.context.companyName = session.companyName
            changed = true
        }
        if settings.context.roleTitle != session.roleTitle {
            settings.context.roleTitle = session.roleTitle
            changed = true
        }
        if settings.context.jobDescription != session.jobDescription {
            settings.context.jobDescription = session.jobDescription
            changed = true
        }
        if settings.context.interviewMode != session.roundMode {
            settings.context.interviewMode = session.roundMode
            changed = true
        }
        if changed {
            persistSettings(debounced: debounced)
        }
    }

    public func saveActiveSession(debounced: Bool = true) {
        guard var session = activeSession else { return }
        session.updatedAt = Date()
        activeSession = session
        upsertSessionSummaryInMemory(session.summary)
        syncSettingsContext(from: session, debounced: debounced)

        guard !isPreviewMode else { return }
        pendingSessionToSave = session
        let sessionID = session.id
        let memoryStore = core.memoryStore
        let sessionGate = sessionPersistenceGate
        let gen = sessionGate.withLock { state in
            state.generation &+= 1
            state.deletedIDs.remove(sessionID)
            return state.generation
        }

        sessionSaveTask?.cancel()
        sessionSaveTask = Task { [weak self] in
            if debounced {
                try? await Task.sleep(for: .milliseconds(300))
            }
            guard !Task.isCancelled, let self else { return }
            let snapshot = self.pendingSessionToSave ?? session
            self.pendingSessionToSave = nil
            await self.persistenceQueue.perform {
                sessionGate.withLock { state in
                    guard gen == state.generation,
                          !state.deletedIDs.contains(snapshot.id) else { return }
                    try? memoryStore.saveSession(snapshot)
                    try? memoryStore.setActiveSessionID(snapshot.id)
                }
            }
        }
    }

    public func saveGlobalMemory(debounced: Bool = true) {
        guard operatingMode == .maintenance else { return }
        globalMemory.updatedAt = Date()
        if settings.context.resumeSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !globalMemory.cvText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            settings.context.resumeSummary = String(globalMemory.cvText.prefix(1200))
            persistSettings(debounced: debounced)
        }
        guard !isPreviewMode else { return }
        let snapshot = globalMemory
        pendingGlobalToSave = snapshot
        let memoryStore = core.memoryStore
        let gate = globalPersistenceGate
        let gen: UInt64 = gate.withLock { state in
            state &+= 1
            return state
        }

        globalSaveTask?.cancel()
        globalSaveTask = Task { [weak self] in
            if debounced {
                try? await Task.sleep(for: .milliseconds(300))
            }
            guard !Task.isCancelled, let self else { return }
            let toWrite = self.pendingGlobalToSave ?? snapshot
            self.pendingGlobalToSave = nil
            await self.persistenceQueue.perform {
                gate.withLock { latest in
                    guard gen == latest else { return }
                    try? memoryStore.saveGlobalMemory(toWrite)
                }
            }
        }
    }

    /// Synchronous verified save for confirmed promotion commits so we NEVER strip
    /// approved candidates unless the Global Memory file write succeeded, and a stale
    /// in-flight background `saveGlobalMemory` task can NEVER clobber the verified commit.
    @discardableResult
    private func saveGlobalMemoryVerified(_ candidateGlobal: GlobalMemory) -> Bool {
        var updated = candidateGlobal
        updated.updatedAt = Date()
        if isPreviewMode {
            globalMemory = updated
            return true
        }
        globalSaveTask?.cancel()
        globalSaveTask = nil
        pendingGlobalToSave = nil
        let snapshotToPersist = updated
        do {
            try globalPersistenceGate.withLock { latest in
                latest &+= 1
                try core.memoryStore.saveGlobalMemory(snapshotToPersist)
            }
            globalMemory = snapshotToPersist
            return true
        } catch {
            setMemoryStatus("Failed to persist Global Memory: \(error.localizedDescription)", isError: true)
            return false
        }
    }

    @discardableResult
    public func createSession(
        company: String = "",
        role: String = "",
        roundMode: InterviewMode = .coding,
        jd: String = ""
    ) -> InterviewSessionMemory {
        guard operatingMode == .maintenance else {
            return activeSession ?? InterviewSessionMemory(
                companyName: company,
                roleTitle: role,
                roundMode: roundMode,
                jobDescription: jd
            )
        }
        selectSessionTask?.cancel()
        selectSessionTask = nil
        sessionSelectionEpoch &+= 1
        cancelLiveMemoryUpdateTask()
        let session = InterviewSessionMemory(
            companyName: company.trimmingCharacters(in: .whitespacesAndNewlines),
            roleTitle: role.trimmingCharacters(in: .whitespacesAndNewlines),
            roundMode: roundMode,
            jobDescription: jd.trimmingCharacters(in: .whitespacesAndNewlines),
            status: .prep
        )
        activeSession = session
        upsertSessionSummaryInMemory(session.summary)
        syncSettingsContext(from: session, debounced: false)

        if !isPreviewMode {
            pendingSessionToSave = session
            let memoryStore = core.memoryStore
            let sessionGate = sessionPersistenceGate
            let gen = sessionGate.withLock { state in
                state.generation &+= 1
                state.deletedIDs.remove(session.id)
                return state.generation
            }
            sessionSaveTask?.cancel()
            sessionSaveTask = Task { [weak self] in
                guard !Task.isCancelled, let self else { return }
                self.pendingSessionToSave = nil
                await self.persistenceQueue.perform {
                    sessionGate.withLock { state in
                        guard gen == state.generation,
                              !state.deletedIDs.contains(session.id) else { return }
                        try? memoryStore.saveSession(session)
                        try? memoryStore.setActiveSessionID(session.id)
                    }
                }
            }
        }
        setMemoryStatus("Created prep session: \(session.displayTitle)", isError: false)
        return session
    }

    public func selectSession(id: UUID) {
        guard operatingMode == .maintenance else { return }
        if isPreviewMode { return }
        selectSessionTask?.cancel()
        sessionSelectionEpoch &+= 1
        let epoch = sessionSelectionEpoch
        cancelLiveMemoryUpdateTask()
        selectSessionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.flushPendingSaves()
            guard !Task.isCancelled, self.operatingMode == .maintenance, self.sessionSelectionEpoch == epoch else { return }
            do {
                if let loaded = try self.core.memoryStore.loadSession(id: id) {
                    guard !Task.isCancelled, self.operatingMode == .maintenance, self.sessionSelectionEpoch == epoch else { return }
                    self.activeSession = loaded
                    let memoryStore = self.core.memoryStore
                    let sessionGate = self.sessionPersistenceGate
                    await self.persistenceQueue.perform {
                        sessionGate.withLock { state in
                            guard !state.deletedIDs.contains(id) else { return }
                            try? memoryStore.setActiveSessionID(id)
                        }
                    }
                    guard !Task.isCancelled, self.operatingMode == .maintenance, self.sessionSelectionEpoch == epoch else { return }
                    self.syncSettingsContext(from: loaded, debounced: false)
                    self.setMemoryStatus(nil, isError: false)
                }
            } catch {
                guard !Task.isCancelled, self.operatingMode == .maintenance, self.sessionSelectionEpoch == epoch else { return }
                self.setMemoryStatus("Failed to load session: \(error.localizedDescription)", isError: true)
            }
        }
    }

    public func deleteSession(id: UUID) {
        guard operatingMode == .maintenance else { return }
        selectSessionTask?.cancel()
        selectSessionTask = nil
        sessionSelectionEpoch &+= 1
        cancelLiveMemoryUpdateTask()
        if isPreviewMode {
            sessionSummaries.removeAll { $0.id == id }
            if activeSession?.id == id { activeSession = nil }
            return
        }
        if pendingSessionToSave?.id == id {
            sessionSaveTask?.cancel()
            sessionSaveTask = nil
            pendingSessionToSave = nil
        }

        do {
            try sessionPersistenceGate.withLock { state in
                state.deletedIDs.insert(id)
                try core.memoryStore.deleteSession(id: id)
            }
            sessionSummaries.removeAll { $0.id == id }
            if activeSession?.id == id {
                if let next = sessionSummaries.first,
                   let loaded = try core.memoryStore.loadSession(id: next.id) {
                    activeSession = loaded
                    try? core.memoryStore.setActiveSessionID(loaded.id)
                    syncSettingsContext(from: loaded, debounced: false)
                } else {
                    activeSession = nil
                    try? core.memoryStore.setActiveSessionID(nil)
                }
            }
        } catch {
            setMemoryStatus("Delete failed: \(error.localizedDescription)", isError: true)
        }
    }

    public func setActiveSessionRoundMode(_ mode: InterviewMode) {
        guard operatingMode == .maintenance else { return }
        ensureActiveSessionExists()
        activeSession?.roundMode = mode
        saveActiveSession(debounced: false)
    }

    public func updateActiveSessionMetadata(
        company: String? = nil,
        role: String? = nil,
        jobDescription: String? = nil,
        debounced: Bool = true
    ) {
        guard operatingMode == .maintenance else { return }
        ensureActiveSessionExists()
        if let company {
            activeSession?.companyName = company
        }
        if let role {
            activeSession?.roleTitle = role
        }
        if let jobDescription {
            activeSession?.jobDescription = jobDescription
        }
        saveActiveSession(debounced: debounced)
    }

    public func updateSessionStatus(_ status: SessionLifecycleStatus) {
        guard operatingMode == .maintenance else { return }
        ensureActiveSessionExists()
        activeSession?.status = status
        saveActiveSession(debounced: false)
    }

    public func ensureActiveSessionExists() {
        guard activeSession == nil else { return }
        _ = createSession(
            company: settings.context.companyName,
            role: settings.context.roleTitle,
            roundMode: settings.context.interviewMode,
            jd: settings.context.jobDescription
        )
    }

    public func addPrepTopic(_ raw: String? = nil) {
        guard operatingMode == .maintenance else { return }
        let trimmed = (raw ?? newPrepTopicInput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        ensureActiveSessionExists()
        if let existing = activeSession?.prepTopics,
           !existing.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            activeSession?.prepTopics.append(trimmed)
            saveActiveSession(debounced: false)
        }
        newPrepTopicInput = ""
    }

    public func removePrepTopic(_ topic: String) {
        guard operatingMode == .maintenance else { return }
        activeSession?.prepTopics.removeAll { $0 == topic }
        saveActiveSession(debounced: false)
    }

    public func updatePrepNotes(_ notes: String) {
        guard operatingMode == .maintenance else { return }
        ensureActiveSessionExists()
        if activeSession?.prepBrief == nil {
            activeSession?.prepBrief = PrepBrief(customPrepNotes: notes)
        } else {
            activeSession?.prepBrief?.customPrepNotes = notes
        }
        saveActiveSession(debounced: true)
    }

    public func updateCheatsheet(_ sheet: TopicCheatsheet) {
        guard operatingMode == .maintenance else { return }
        guard let idx = activeSession?.prepBrief?.topicCheatsheets.firstIndex(where: { $0.id == sheet.id }) else {
            return
        }
        activeSession?.prepBrief?.topicCheatsheets[idx] = sheet
        saveActiveSession(debounced: true)
    }

    public func startLiveInterviewFromPrep() async {
        guard operatingMode == .maintenance else { return }
        ensureActiveSessionExists()
        activeSession?.status = .live
        saveActiveSession(debounced: false)
        await enterInterviewMode()
        if !isListening {
            await startListening()
        }
    }

    // MARK: - Pre-Interview Prep Brief Generation

    public func runPrepSession() async {
        guard operatingMode == .maintenance else { return }
        guard !isGeneratingPrepBrief else { return }
        ensureActiveSessionExists()
        guard let sessionSnapshot = activeSession else { return }
        guard let apiKey = effectiveAPIKey else {
            setMemoryStatus("Add your Gemini API key in Settings to generate a Prep Brief.", isError: true)
            return
        }

        let targetSessionID = sessionSnapshot.id
        isGeneratingPrepBrief = true
        let model = resolveReasonerModel(for: sessionSnapshot.roundMode, hasScreenAttachment: false, isDebug: false)
        setMemoryStatus("Synthesizing tailored Prep Brief with \(model.displayName)...", isError: false)
        defer { isGeneratingPrepBrief = false }

        do {
            let brief = try await core.memoryOrchestrator.generatePrepBrief(
                global: globalMemory,
                session: sessionSnapshot,
                model: model,
                backend: settings.apiBackend,
                apiKey: apiKey
            )
            guard operatingMode == .maintenance else { return }

            if activeSession?.id == targetSessionID {
                var mergedBrief = brief
                if let editedNotes = activeSession?.prepBrief?.customPrepNotes,
                   !editedNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    mergedBrief.customPrepNotes = editedNotes
                }
                activeSession?.prepBrief = mergedBrief
                activeSession?.status = .prep
                saveActiveSession(debounced: false)
                setMemoryStatus(
                    "Prep Brief ready — \(mergedBrief.topicCheatsheets.count) cheatsheets, \(mergedBrief.matchedProjectIDs.count) matched projects.",
                    isError: false
                )
            } else {
                // User switched to a different session while in-flight; persist cleanly to targetSessionID without corrupting activeSession
                let memoryStore = core.memoryStore
                let sessionGate = sessionPersistenceGate
                let savedSummary: InterviewSessionSummary? = await persistenceQueue.performReturning {
                    sessionGate.withLock { state in
                        guard !state.deletedIDs.contains(targetSessionID),
                              var target = try? memoryStore.loadSession(id: targetSessionID) else {
                            return nil
                        }
                        var mergedBrief = brief
                        if let editedNotes = target.prepBrief?.customPrepNotes,
                           !editedNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            mergedBrief.customPrepNotes = editedNotes
                        }
                        target.prepBrief = mergedBrief
                        target.updatedAt = Date()
                        try? memoryStore.saveSession(target)
                        return target.summary
                    }
                }
                if operatingMode == .maintenance, let savedSummary {
                    upsertSessionSummaryInMemory(savedSummary)
                }
            }
        } catch {
            if operatingMode == .maintenance {
                setMemoryStatus("Prep generation failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    // MARK: - Async Live Local Memory (Off Critical Path — 0ms TTFT Impact)

    private func cancelLiveMemoryUpdateTask() {
        liveMemoryUpdateTask?.cancel()
        liveMemoryUpdateTask = nil
        if isUpdatingLiveMemory {
            isUpdatingLiveMemory = false
        }
    }

    private func scheduleAsyncLiveMemoryUpdate(latestAnswer: SuggestedAnswer?, targetSessionID: UUID?) {
        guard !isPreviewMode,
              settings.enableAsyncLiveMemoryUpdates,
              activePresetProfile.usesLiveLocalMemory,
              let apiKey = effectiveAPIKey,
              let targetSessionID else {
            return
        }

        let transcriptSnapshot = Array(transcriptSegments.suffix(12))
        let backend = settings.apiBackend
        let previousTask = liveMemoryUpdateTask

        liveMemoryUpdateTask = Task { [weak self] in
            // Serialize background memory updates without blocking answer streaming
            await withTaskCancellationHandler {
                await previousTask?.value
            } onCancel: {
                previousTask?.cancel()
            }
            guard let self, !Task.isCancelled else { return }

            // Re-snapshot AFTER awaiting previousTask so we never read stale liveMemory
            guard let freshSession = self.activeSession, freshSession.id == targetSessionID else { return }

            self.isUpdatingLiveMemory = true
            defer { self.isUpdatingLiveMemory = false }

            do {
                let delta = try await self.core.memoryOrchestrator.extractLiveMemoryDelta(
                    session: freshSession,
                    recentTranscript: transcriptSnapshot,
                    latestAnswer: latestAnswer,
                    backend: backend,
                    apiKey: apiKey
                )
                guard !Task.isCancelled, !delta.isEmpty else { return }
                guard var current = self.activeSession, current.id == targetSessionID else { return }
                var merged = self.core.memoryOrchestrator.applyLiveDelta(delta, to: current.liveMemory)
                merged.lastProcessedAnswerID = latestAnswer?.id ?? merged.lastProcessedAnswerID
                merged.lastProcessedTranscriptSegmentID = transcriptSnapshot.last?.id ?? merged.lastProcessedTranscriptSegmentID
                current.liveMemory = merged
                self.activeSession = current
                self.saveActiveSession(debounced: false)
            } catch {
                // Silent failure off critical path — never interrupt live interview answers
            }
        }
    }

    public func addLiveCommitment(_ raw: String? = nil) {
        guard operatingMode == .maintenance else { return }
        let trimmed = (raw ?? newCommitmentInput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        ensureActiveSessionExists()
        if let existing = activeSession?.liveMemory {
            let delta = LocalMemoryDelta(newCandidateCommitments: [trimmed])
            activeSession?.liveMemory = core.memoryOrchestrator.applyLiveDelta(delta, to: existing)
            saveActiveSession(debounced: false)
        }
        newCommitmentInput = ""
    }

    public func removeLiveCommitment(_ value: String) {
        guard operatingMode == .maintenance else { return }
        activeSession?.liveMemory.candidateCommitments.removeAll { $0 == value }
        saveActiveSession(debounced: false)
    }

    public func addLiveConstraint(_ raw: String? = nil) {
        guard operatingMode == .maintenance else { return }
        let trimmed = (raw ?? newConstraintInput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        ensureActiveSessionExists()
        if let existing = activeSession?.liveMemory {
            let delta = LocalMemoryDelta(newInterviewerConstraints: [trimmed])
            activeSession?.liveMemory = core.memoryOrchestrator.applyLiveDelta(delta, to: existing)
            saveActiveSession(debounced: false)
        }
        newConstraintInput = ""
    }

    public func removeLiveConstraint(_ value: String) {
        guard operatingMode == .maintenance else { return }
        activeSession?.liveMemory.interviewerConstraints.removeAll { $0 == value }
        saveActiveSession(debounced: false)
    }

    public func removeQATakeaway(id: UUID) {
        guard operatingMode == .maintenance else { return }
        activeSession?.liveMemory.qaTakeaways.removeAll { $0.id == id }
        saveActiveSession(debounced: false)
    }

    public func removeUnsavedFact(_ value: String) {
        guard operatingMode == .maintenance else { return }
        activeSession?.liveMemory.unsavedFactsMentioned.removeAll { $0 == value }
        saveActiveSession(debounced: false)
    }

    // MARK: - Post-Interview Review & Confirmed Local -> Global Promotion

    public func endInterviewAndGenerateReview() async {
        guard operatingMode == .maintenance else { return }
        guard !isGeneratingReview else { return }
        if isListening {
            await stopListening()
        }
        ensureActiveSessionExists()
        activeSession?.status = .review
        saveActiveSession(debounced: false)
        selectedMaintenanceTab = .prepReview
        selectedMemoryTab = .review
        await generateReviewPromotions()
    }

    public func generateReviewPromotions() async {
        guard operatingMode == .maintenance else { return }
        guard !isGeneratingReview else { return }
        ensureActiveSessionExists()
        guard let sessionSnapshot = activeSession else { return }
        guard let apiKey = effectiveAPIKey else {
            setMemoryStatus("Add your Gemini API key in Settings to generate promotion candidates.", isError: true)
            return
        }

        let targetSessionID = sessionSnapshot.id
        isGeneratingReview = true
        setMemoryStatus("Reviewing session takeaways against Global Memory...", isError: false)
        defer { isGeneratingReview = false }

        do {
            let candidates = try await core.memoryOrchestrator.generatePromotionCandidates(
                global: globalMemory,
                session: sessionSnapshot,
                model: selectedScreenAnalysisModel,
                backend: settings.apiBackend,
                apiKey: apiKey
            )
            guard operatingMode == .maintenance else { return }
            // Enforce strict invariant: all newly generated candidates start `.pending`
            let pendingCandidates = candidates.map { item in
                var copy = item
                copy.status = .pending
                return copy
            }

            if activeSession?.id == targetSessionID {
                activeSession?.promotionCandidates = pendingCandidates
                activeSession?.status = .review
                saveActiveSession(debounced: false)
                setMemoryStatus(
                    pendingCandidates.isEmpty
                        ? "No new permanent facts detected to promote."
                        : "Generated \(pendingCandidates.count) promotion candidates for your review.",
                    isError: false
                )
            } else {
                let memoryStore = core.memoryStore
                let sessionGate = sessionPersistenceGate
                let savedSummary: InterviewSessionSummary? = await persistenceQueue.performReturning {
                    sessionGate.withLock { state in
                        guard !state.deletedIDs.contains(targetSessionID),
                              var target = try? memoryStore.loadSession(id: targetSessionID) else {
                            return nil
                        }
                        target.promotionCandidates = pendingCandidates
                        target.status = .review
                        target.updatedAt = Date()
                        try? memoryStore.saveSession(target)
                        return target.summary
                    }
                }
                if operatingMode == .maintenance, let savedSummary {
                    upsertSessionSummaryInMemory(savedSummary)
                }
            }
        } catch {
            if operatingMode == .maintenance {
                setMemoryStatus("Review generation failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    public func setPromotionStatus(id: UUID, status: MemoryPromotionStatus) {
        guard operatingMode == .maintenance else { return }
        guard let idx = activeSession?.promotionCandidates.firstIndex(where: { $0.id == id }) else { return }
        activeSession?.promotionCandidates[idx].status = status
        saveActiveSession(debounced: false)
    }

    public func updatePromotionContent(
        id: UUID,
        title: String,
        content: String,
        category: MemoryPromotionCategory
    ) {
        guard operatingMode == .maintenance else { return }
        guard let idx = activeSession?.promotionCandidates.firstIndex(where: { $0.id == id }) else { return }
        activeSession?.promotionCandidates[idx].title = title
        activeSession?.promotionCandidates[idx].proposedContent = content
        activeSession?.promotionCandidates[idx].category = category
        saveActiveSession(debounced: true)
    }

    /// STRICT INVARIANT: ONLY explicitly `.approved` non-`.studyGap` items are merged into `GlobalMemory`,
    /// and committed candidates are removed ONLY after Global Memory persistence succeeds.
    public func commitApprovedPromotions() {
        guard operatingMode == .maintenance else { return }
        guard let session = activeSession else { return }
        let approvedPromotable = session.promotionCandidates.filter {
            $0.status == .approved && $0.category.promotesToGlobalByDefault
        }
        guard !approvedPromotable.isEmpty else {
            setMemoryStatus("Approve at least one non-Study-Gap card first.", isError: false)
            return
        }

        let updatedGlobal = core.memoryOrchestrator.commitApprovedPromotions(
            candidates: session.promotionCandidates,
            into: globalMemory
        )
        guard saveGlobalMemoryVerified(updatedGlobal) else { return }

        let committedIDs = Set(approvedPromotable.map(\.id))
        activeSession?.promotionCandidates.removeAll { committedIDs.contains($0.id) }
        saveActiveSession(debounced: false)
        setMemoryStatus("Committed \(approvedPromotable.count) item(s) into Global Memory.", isError: false)
    }

    // MARK: - Global Memory CRUD & Context Document Library (Maintenance Mode Only)

    public static func sha256Hex(of text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func summarizeDocumentText(_ text: String) -> String {
        let collapsed = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard collapsed.count > 220 else { return collapsed }
        return String(collapsed.prefix(217)) + "..."
    }

    /// Upserts a CV, Research Deck, Project Brief, Architecture Doc, or Notes record with SHA-256 change detection.
    /// - Uploading a CV always replaces/updates the active `.cvResume` record AND syncs `globalMemory.cvText`.
    /// - Updating an existing Research Deck (`replacingDocumentID != nil` or matching kind + filename) preserves its `id`
    ///   and caches the prior version for diff-aware card extraction.
    @discardableResult
    public func upsertContextDocument(
        kind: ContextDocumentKind,
        title: String? = nil,
        filename: String,
        extractedText: String,
        pageCount: Int? = nil,
        replacingDocumentID: UUID? = nil
    ) -> (record: ContextDocumentRecord, previous: ContextDocumentRecord?, unchanged: Bool)? {
        guard operatingMode == .maintenance else { return nil }
        let cleanText = extractedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else {
            setMemoryStatus("Document contained no extractable text.", isError: true)
            return nil
        }

        let hash = Self.sha256Hex(of: cleanText)
        let resolvedTitle: String = {
            let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty { return trimmed }
            let stem = (filename as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
            return stem.isEmpty ? kind.displayName : stem
        }()

        let existingIdx: Int?
        if let replacingDocumentID {
            existingIdx = globalMemory.documents.firstIndex(where: { $0.id == replacingDocumentID })
        } else if kind == .cvResume {
            existingIdx = globalMemory.documents.firstIndex(where: { $0.kind == .cvResume })
        } else {
            existingIdx = globalMemory.documents.firstIndex(where: {
                $0.kind == kind && $0.filename.caseInsensitiveCompare(filename) == .orderedSame
            })
        }

        let previous = existingIdx.map { globalMemory.documents[$0] }
        let unchanged = previous?.contentHash == hash

        let record: ContextDocumentRecord
        if let idx = existingIdx, let prev = previous {
            if !unchanged {
                previousDocumentSnapshots[prev.id] = prev
            }
            var updated = prev
            updated.kind = kind
            updated.title = title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? resolvedTitle
                : (prev.title.isEmpty ? resolvedTitle : prev.title)
            updated.filename = filename
            updated.contentHash = hash
            updated.extractedText = cleanText
            updated.summary = Self.summarizeDocumentText(cleanText)
            updated.pageCount = pageCount
            updated.updatedAt = Date()
            globalMemory.documents[idx] = updated
            record = updated
        } else {
            let created = ContextDocumentRecord(
                kind: kind,
                title: resolvedTitle,
                filename: filename,
                contentHash: hash,
                extractedText: cleanText,
                summary: Self.summarizeDocumentText(cleanText),
                pageCount: pageCount,
                updatedAt: Date()
            )
            globalMemory.documents.insert(created, at: 0)
            record = created
        }

        if kind == .cvResume {
            globalMemory.cvText = cleanText
            globalMemory.cvSourceFilename = filename
            settings.context.resumeSummary = String(cleanText.prefix(1200))
            persistSettings(debounced: false)
        }

        saveGlobalMemory(debounced: false)
        let pageInfo = pageCount.map { " (\($0)p)" } ?? ""
        if unchanged {
            setMemoryStatus("\(record.title) unchanged (identical SHA-256).", isError: false)
        } else if previous != nil {
            setMemoryStatus("Updated \(record.kind.displayName): \(record.title)\(pageInfo) — ready to analyze updates.", isError: false)
        } else {
            setMemoryStatus("Added \(record.kind.displayName): \(record.title)\(pageInfo) — \(cleanText.count) chars.", isError: false)
        }
        return (record, previous, unchanged)
    }

    @discardableResult
    public func importContextDocument(
        from url: URL,
        kind: ContextDocumentKind,
        title: String? = nil,
        replacingDocumentID: UUID? = nil
    ) async -> ContextDocumentRecord? {
        guard operatingMode == .maintenance, !isImportingDocument else { return nil }
        isImportingDocument = true
        setMemoryStatus("Extracting text from \(url.lastPathComponent)...", isError: false)
        defer { isImportingDocument = false }

        do {
            let doc = try await platform.documentImport.extractText(from: url)
            guard operatingMode == .maintenance else { return nil }
            return upsertContextDocument(
                kind: kind,
                title: title,
                filename: doc.filename,
                extractedText: doc.text,
                pageCount: doc.pageCount,
                replacingDocumentID: replacingDocumentID
            )?.record
        } catch {
            if operatingMode == .maintenance {
                setMemoryStatus(error.localizedDescription, isError: true)
            }
            return nil
        }
    }

    public func importContextDocumentFromPathInput(replacingDocumentID: UUID? = nil) async {
        guard operatingMode == .maintenance else { return }
        let trimmed = documentImportPathInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        let title = documentTitleInput.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = await importContextDocument(
            from: url,
            kind: uploadDocumentKind,
            title: title.isEmpty ? nil : title,
            replacingDocumentID: replacingDocumentID
        )
        documentImportPathInput = ""
        documentTitleInput = ""
    }

    @discardableResult
    public func pickAndImportContextDocument(
        kind: ContextDocumentKind,
        title: String? = nil,
        replacingDocumentID: UUID? = nil
    ) async -> ContextDocumentRecord? {
        guard operatingMode == .maintenance, !isPreviewMode, !isImportingDocument else { return nil }
        if isListening {
            setMemoryStatus(DocumentImportError.blockedWhileLive.localizedDescription, isError: true)
            return nil
        }
        isImportingDocument = true
        defer { isImportingDocument = false }

        do {
            let doc = try await platform.documentImport.pickAndImportDocument(allowedWhenLive: !isListening)
            guard operatingMode == .maintenance else { return nil }
            return upsertContextDocument(
                kind: kind,
                title: title,
                filename: doc.filename,
                extractedText: doc.text,
                pageCount: doc.pageCount,
                replacingDocumentID: replacingDocumentID
            )?.record
        } catch let err as DocumentImportError where err == .cancelled {
            return nil
        } catch {
            if operatingMode == .maintenance {
                setMemoryStatus(error.localizedDescription, isError: true)
            }
            return nil
        }
    }

    public func deleteContextDocument(id: UUID) {
        guard operatingMode == .maintenance else { return }
        let removed = globalMemory.documents.first(where: { $0.id == id })
        globalMemory.documents.removeAll { $0.id == id }
        previousDocumentSnapshots.removeValue(forKey: id)
        if removed?.kind == .cvResume,
           !globalMemory.documents.contains(where: { $0.kind == .cvResume }) {
            globalMemory.cvText = ""
            globalMemory.cvSourceFilename = nil
            settings.context.resumeSummary = ""
            persistSettings(debounced: false)
        }
        if let filter = selectedDocumentKindFilter,
           !globalMemory.documents.contains(where: { $0.kind == filter }) {
            selectedDocumentKindFilter = nil
        }
        saveGlobalMemory(debounced: false)
    }

    /// Runs diff-aware extraction on a CV or Research Project Deck and stages `.pending` cards for user approval.
    /// STRICT SAFETY INVARIANT: NEVER auto-mutates `GlobalMemory` cards.
    public func analyzeDocumentForUpdates(
        documentID: UUID,
        previousDocument: ContextDocumentRecord? = nil
    ) async {
        guard operatingMode == .maintenance else { return }
        guard analyzingDocumentID == nil else { return }
        guard let document = globalMemory.documents.first(where: { $0.id == documentID }) else { return }
        guard let apiKey = effectiveAPIKey else {
            setMemoryStatus("Add your Gemini API key in Settings to analyze documents.", isError: true)
            return
        }

        let expectedHash = document.contentHash
        analyzingDocumentID = documentID
        setMemoryStatus("Analyzing \(document.title) for Global Memory updates...", isError: false)
        defer { analyzingDocumentID = nil }

        do {
            let candidates = try await core.memoryOrchestrator.extractContextUpdatesFromDocument(
                document: document,
                previousDocument: previousDocument ?? previousDocumentSnapshots[documentID],
                existingGlobal: globalMemory,
                model: selectedScreenAnalysisModel,
                backend: settings.apiBackend,
                apiKey: apiKey
            )
            guard operatingMode == .maintenance,
                  globalMemory.documents.first(where: { $0.id == documentID })?.contentHash == expectedHash else {
                return
            }
            let pending = candidates.map { item -> MemoryPromotionCandidate in
                var copy = item
                copy.status = .pending
                return copy
            }
            pendingDocumentCandidates = pending
            setMemoryStatus(
                pending.isEmpty
                    ? "No new project, story, or note updates found in \(document.title)."
                    : "Extracted \(pending.count) pending update(s) from \(document.title). Review & approve below.",
                isError: false
            )
        } catch {
            if operatingMode == .maintenance {
                setMemoryStatus("Document analysis failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    public func setDocumentCandidateStatus(id: UUID, status: MemoryPromotionStatus) {
        guard operatingMode == .maintenance else { return }
        guard let idx = pendingDocumentCandidates.firstIndex(where: { $0.id == id }) else { return }
        pendingDocumentCandidates[idx].status = status
    }

    public func commitApprovedDocumentCandidates() {
        guard operatingMode == .maintenance else { return }
        let approved = pendingDocumentCandidates.filter {
            $0.status == .approved && $0.category.promotesToGlobalByDefault
        }
        guard !approved.isEmpty else { return }
        let updatedGlobal = core.memoryOrchestrator.commitApprovedPromotions(
            candidates: pendingDocumentCandidates,
            into: globalMemory
        )
        guard saveGlobalMemoryVerified(updatedGlobal) else { return }
        let committedIDs = Set(approved.map(\.id))
        pendingDocumentCandidates.removeAll { committedIDs.contains($0.id) }
        setMemoryStatus("Committed \(approved.count) document update(s) into Global Memory.", isError: false)
    }

    public func importCVFromURL(_ url: URL) async {
        _ = await importContextDocument(from: url, kind: .cvResume)
    }

    public func importCVFromPathInput() async {
        guard operatingMode == .maintenance else { return }
        let trimmed = cvImportPathInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        await importCVFromURL(url)
        cvImportPathInput = ""
    }

    /// Pre-call NSOpenPanel picker — strictly blocked outside Maintenance Mode or while live listening is active.
    public func pickAndImportCVFile() async {
        _ = await pickAndImportContextDocument(kind: .cvResume)
    }

    public func extractProfileCardsFromCV() async {
        guard operatingMode == .maintenance else { return }
        guard !isExtractingCVProfile else { return }
        let cv = globalMemory.cvText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cv.isEmpty else {
            setMemoryStatus("Paste or import your CV first before extracting structured cards.", isError: true)
            return
        }
        guard let apiKey = effectiveAPIKey else {
            setMemoryStatus("Add your Gemini API key in Settings to extract CV cards.", isError: true)
            return
        }

        isExtractingCVProfile = true
        setMemoryStatus("Extracting projects, STAR stories & tech notes from CV...", isError: false)
        defer { isExtractingCVProfile = false }

        do {
            let candidates = try await core.memoryOrchestrator.extractProfileCandidatesFromCV(
                cvText: cv,
                existingGlobal: globalMemory,
                model: selectedScreenAnalysisModel,
                backend: settings.apiBackend,
                apiKey: apiKey
            )
            guard operatingMode == .maintenance,
                  globalMemory.cvText.trimmingCharacters(in: .whitespacesAndNewlines) == cv else {
                return
            }
            cvProfileCandidates = candidates.map { item in
                var copy = item
                copy.status = .pending
                return copy
            }
            setMemoryStatus(
                "Extracted \(cvProfileCandidates.count) draft card(s). Review & approve below to save to Global Memory.",
                isError: false
            )
        } catch {
            if operatingMode == .maintenance {
                setMemoryStatus("CV extraction failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    public func setCVProfileCandidateStatus(id: UUID, status: MemoryPromotionStatus) {
        guard operatingMode == .maintenance else { return }
        guard let idx = cvProfileCandidates.firstIndex(where: { $0.id == id }) else { return }
        cvProfileCandidates[idx].status = status
    }

    public func commitApprovedCVProfileCandidates() {
        guard operatingMode == .maintenance else { return }
        let approved = cvProfileCandidates.filter {
            $0.status == .approved && $0.category.promotesToGlobalByDefault
        }
        guard !approved.isEmpty else { return }
        let updatedGlobal = core.memoryOrchestrator.commitApprovedPromotions(
            candidates: cvProfileCandidates,
            into: globalMemory
        )
        guard saveGlobalMemoryVerified(updatedGlobal) else { return }
        let committedIDs = Set(approved.map(\.id))
        cvProfileCandidates.removeAll { committedIDs.contains($0.id) }
        setMemoryStatus("Added \(approved.count) CV card(s) to Global Memory.", isError: false)
    }

    public func addProjectCard(name: String, role: String, summary: String, metricsCSV: String, stackCSV: String) {
        guard operatingMode == .maintenance else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let metrics = metricsCSV.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let stack = stackCSV.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let card = ProjectMemoryCard(
            name: trimmed,
            role: role.trimmingCharacters(in: .whitespacesAndNewlines),
            techStack: stack,
            summary: summary.trimmingCharacters(in: .whitespacesAndNewlines),
            metrics: metrics
        )
        globalMemory.projects.insert(card, at: 0)
        saveGlobalMemory(debounced: false)
    }

    public func deleteProjectCard(id: UUID) {
        guard operatingMode == .maintenance else { return }
        globalMemory.projects.removeAll { $0.id == id }
        saveGlobalMemory(debounced: false)
    }

    public func addStoryCard(title: String, action: String, result: String, themesCSV: String) {
        guard operatingMode == .maintenance else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let themes = themesCSV.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let card = StoryMemoryCard(
            title: trimmed,
            themes: themes,
            action: action.trimmingCharacters(in: .whitespacesAndNewlines),
            result: result.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        globalMemory.stories.insert(card, at: 0)
        saveGlobalMemory(debounced: false)
    }

    public func deleteStoryCard(id: UUID) {
        guard operatingMode == .maintenance else { return }
        globalMemory.stories.removeAll { $0.id == id }
        saveGlobalMemory(debounced: false)
    }

    public func addTechnicalNoteCard(topic: String, category: String, keyPoint: String) {
        guard operatingMode == .maintenance else { return }
        let trimmed = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let points = keyPoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : [keyPoint.trimmingCharacters(in: .whitespacesAndNewlines)]
        let card = TechnicalNoteCard(
            topic: trimmed,
            category: category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "General" : category,
            keyPoints: points
        )
        globalMemory.technicalNotes.insert(card, at: 0)
        saveGlobalMemory(debounced: false)
    }

    public func deleteTechnicalNoteCard(id: UUID) {
        guard operatingMode == .maintenance else { return }
        globalMemory.technicalNotes.removeAll { $0.id == id }
        saveGlobalMemory(debounced: false)
    }

    public func addPermanentFact(_ raw: String? = nil) {
        guard operatingMode == .maintenance else { return }
        let trimmed = (raw ?? newFactInput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !globalMemory.permanentFacts.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            globalMemory.permanentFacts.append(trimmed)
            saveGlobalMemory(debounced: false)
        }
        newFactInput = ""
    }

    public func removePermanentFact(_ value: String) {
        guard operatingMode == .maintenance else { return }
        globalMemory.permanentFacts.removeAll { $0 == value }
        saveGlobalMemory(debounced: false)
    }

    private func setMemoryStatus(_ message: String?, isError: Bool) {
        memoryStatusMessage = message
        memoryStatusIsError = isError
    }

    private func buildCurrentMemoryContext(for mode: InterviewMode, activeQuery: String?) -> MemoryPromptContext? {
        let ctx = core.memoryBudgeter.buildPromptContext(
            global: globalMemory,
            session: activeSession,
            mode: mode,
            activeQuery: activeQuery,
            preset: activePresetProfile
        )
        return ctx.isEmpty ? nil : ctx
    }

    private func effectivePromptContext(base: InterviewContext) -> InterviewContext {
        var ctx = base
        let preset = activePresetProfile
        ctx.interviewMode = effectiveInterviewMode
        ctx.answerStyle = preset.answerStyle
        if !preset.usesGlobalMemory {
            ctx.resumeSummary = ""
        }
        return ctx
    }

    // MARK: - v0.0.3 Ambient HUD Transitions, Hover Wake, Whisper TTL & Idle Auto-Recede

    public func handleHUDHoverChanged(_ hovered: Bool) {
        guard isHUDHovered != hovered else { return }
        isHUDHovered = hovered
        if hovered {
            cancelGhostDimTimer()
            cancelAutoRecedeTimer()
            pauseWhisperTTLTimer()
            wakeFromGhostDim(rescheduleTimers: false)
        } else {
            resumeWhisperTTLTimerIfNeeded()
            scheduleAmbientIdleTimersIfAppropriate()
        }
    }

    public func recordHUDInteraction() {
        guard operatingMode == .interview, isHUDVisible, !isPreviewMode else { return }
        wakeFromGhostDim(rescheduleTimers: false)
        scheduleAmbientIdleTimersIfAppropriate()
    }

    /// Processes a Tier-1 proactive micro-whisper with cooldown suppression and hover-pausable TTL.
    public func receiveAmbientWhisper(_ whisper: AmbientWhisper) {
        guard operatingMode == .interview,
              isHUDVisible,
              settings.ambient.enableProactiveWhispers,
              !isGeneratingAnswer,
              !isShowingExitGuard else {
            return
        }

        let effectiveCooldown = settings.ambient.whisperCooldownSeconds * ambientTimingScale
        if let last = lastProactiveWhisperAt,
           Date().timeIntervalSince(last) < effectiveCooldown {
            return
        }

        cancelGhostDimTimer()
        cancelAutoRecedeTimer()
        let wasCompactPill = isCompactPillMode
        lastProactiveWhisperAt = Date()
        activeWhisper = whisper
        whisperProgress = 1.0
        isCompactPillMode = false
        wakeFromGhostDim(rescheduleTimers: false)

        if wasCompactPill {
            if settings.ambient.presenceStyle == .classicHUD || ambientStage == .expanded {
                ambientStage = .expanded
                if !isPreviewMode {
                    platform.windowController.setLayoutPreset(isShowingCodeDiff ? .wideDiff : .standardHUD, animated: true)
                }
                scheduleAmbientIdleTimersIfAppropriate()
            } else {
                ambientStage = .whisper
                if !isPreviewMode {
                    platform.windowController.setLayoutPreset(.ambientWhisper, animated: true)
                }
            }
        } else if ambientStage == .dormant {
            ambientStage = .whisper
            if !isPreviewMode {
                platform.windowController.setLayoutPreset(.ambientWhisper, animated: true)
            }
        } else if ambientStage == .expanded {
            // Stay `.expanded` (inline whisper banner) and restart idle timers cleanly from now
            scheduleAmbientIdleTimersIfAppropriate()
        }

        startWhisperTTLTimer(totalSeconds: whisper.ttlSeconds)
    }

    /// `⌥⇧W`: Dismisses the active Whisper Ribbon to Dormant (or clears inline whisper),
    /// or recalls the most recently dismissed whisper when Dormant.
    public func toggleWhisperRibbon() {
        guard operatingMode == .interview else { return }
        if !isHUDVisible {
            showHUD()
        }

        if isCompactPillMode {
            if let current = activeWhisper {
                if current.headline != "Thinking…" {
                    lastDismissedWhisper = current
                }
                activeWhisper = nil
                whisperProgress = 0.0
                cancelWhisperTTLTimer()
                recordHUDInteraction()
                return
            }
            guard let recalled = lastDismissedWhisper else { return }
            cancelGhostDimTimer()
            cancelAutoRecedeTimer()
            isCompactPillMode = false
            activeWhisper = recalled
            whisperProgress = 1.0
            wakeFromGhostDim(rescheduleTimers: false)
            if settings.ambient.presenceStyle == .classicHUD || ambientStage == .expanded {
                ambientStage = .expanded
                if !isPreviewMode {
                    platform.windowController.setLayoutPreset(isShowingCodeDiff ? .wideDiff : .standardHUD, animated: true)
                }
                scheduleAmbientIdleTimersIfAppropriate()
            } else {
                ambientStage = .whisper
                if !isPreviewMode {
                    platform.windowController.setLayoutPreset(.ambientWhisper, animated: true)
                }
            }
            startWhisperTTLTimer(totalSeconds: recalled.ttlSeconds)
            return
        }

        switch ambientStage {
        case .whisper:
            dismissWhisperToDormant()
        case .dormant:
            if let recalled = lastDismissedWhisper ?? activeWhisper {
                cancelGhostDimTimer()
                cancelAutoRecedeTimer()
                activeWhisper = recalled
                ambientStage = .whisper
                whisperProgress = 1.0
                wakeFromGhostDim(rescheduleTimers: false)
                if !isPreviewMode {
                    platform.windowController.setLayoutPreset(.ambientWhisper, animated: true)
                }
                startWhisperTTLTimer(totalSeconds: recalled.ttlSeconds)
            }
        case .expanded:
            if let current = activeWhisper {
                if current.headline != "Thinking…" {
                    lastDismissedWhisper = current
                }
                activeWhisper = nil
                whisperProgress = 0.0
                cancelWhisperTTLTimer()
                recordHUDInteraction()
            } else if let recalled = lastDismissedWhisper {
                cancelGhostDimTimer()
                cancelAutoRecedeTimer()
                activeWhisper = recalled
                whisperProgress = 1.0
                wakeFromGhostDim(rescheduleTimers: false)
                scheduleAmbientIdleTimersIfAppropriate()
                startWhisperTTLTimer(totalSeconds: recalled.ttlSeconds)
            }
        }
    }

    public func dismissWhisperToDormant() {
        if isGeneratingAnswer {
            suppressedAutoExpandGenerationID = activeGenerationID
        }
        if let current = activeWhisper, current.headline != "Thinking…" {
            lastDismissedWhisper = current
        }
        activeWhisper = nil
        whisperProgress = 0.0
        cancelWhisperTTLTimer()
        if ambientStage == .whisper {
            ambientStage = .dormant
            if !isPreviewMode {
                platform.windowController.setLayoutPreset(.ambientDormant, animated: true)
            }
        }
        scheduleAmbientIdleTimersIfAppropriate()
    }

    public func expandFromAmbient() {
        isCompactPillMode = false
        if let current = activeWhisper {
            if current.isFromTier2Stream {
                if current.headline != "Thinking…" {
                    lastDismissedWhisper = current
                }
                activeWhisper = nil
                whisperProgress = 0.0
                cancelWhisperTTLTimer()
            } else if whisperTTLTask == nil && !isGeneratingAnswer {
                let remaining = remainingWhisperTTLSeconds > 0 ? remainingWhisperTTLSeconds : current.ttlSeconds
                startWhisperTTLTimer(totalSeconds: max(activeWhisperTotalTTLSeconds, current.ttlSeconds), remainingSeconds: remaining)
            }
        } else {
            cancelWhisperTTLTimer()
        }
        ambientStage = .expanded
        wakeFromGhostDim(rescheduleTimers: false)
        if !isPreviewMode {
            platform.windowController.setLayoutPreset(isShowingCodeDiff ? .wideDiff : .standardHUD, animated: true)
        }
        scheduleAmbientIdleTimersIfAppropriate()
    }

    public func collapseToAmbientDormant() {
        if isGeneratingAnswer {
            suppressedAutoExpandGenerationID = activeGenerationID
        }
        isCompactPillMode = false
        isShowingExitGuard = false
        activeDrawer = .none
        isQuickAskFocused = false
        isShowingCodeDiff = false
        isTranscriptExpanded = false
        cancelWhisperTTLTimer()
        cancelAutoRecedeTimer()
        if let current = activeWhisper, current.headline != "Thinking…" {
            lastDismissedWhisper = current
        }
        activeWhisper = nil
        whisperProgress = 0.0
        ambientStage = .dormant
        wakeFromGhostDim(rescheduleTimers: false)
        if !isPreviewMode {
            platform.windowController.setLayoutPreset(.ambientDormant, animated: true)
        }
        scheduleGhostDimTimer()
    }

    /// `⌥⇧Z` in Interview Mode: toggles smoothly between Dormant Capsule and Expanded HUD in Ambient modes,
    /// or toggles legacy Compact Pill in Classic HUD / Maintenance mode.
    public func toggleAmbientExpandCollapse() {
        if operatingMode == .interview && settings.ambient.presenceStyle != .classicHUD {
            if ambientStage == .expanded && !isCompactPillMode {
                collapseToAmbientDormant()
            } else {
                expandFromAmbient()
            }
        } else {
            toggleCompactPillMode()
        }
    }

    private func handleAmbientPauseStateChanged() {
        guard operatingMode == .interview, !isPreviewMode else { return }
        if areAmbientIdleTimersPaused {
            cancelGhostDimTimer()
            cancelAutoRecedeTimer()
            if isQuickAskFocused || isShowingCodeDiff || isShowingExitGuard || isHUDHovered || isTranscriptExpanded {
                wakeFromGhostDim(rescheduleTimers: false)
            }
        } else {
            scheduleAmbientIdleTimersIfAppropriate()
        }
    }

    private func wakeFromGhostDim(rescheduleTimers: Bool) {
        if isGhostDimmed {
            isGhostDimmed = false
            if !isPreviewMode {
                platform.windowController.setOpacity(settings.hudOpacity, animated: true, duration: 0.14)
            }
        }
        if rescheduleTimers {
            scheduleAmbientIdleTimersIfAppropriate()
        }
    }

    private func scheduleAmbientIdleTimersIfAppropriate() {
        guard !areAmbientIdleTimersPaused else {
            cancelGhostDimTimer()
            cancelAutoRecedeTimer()
            return
        }
        scheduleGhostDimTimer()
        scheduleAutoRecedeTimer()
    }

    private func scheduleGhostDimTimer() {
        cancelGhostDimTimer()
        guard !areAmbientIdleTimersPaused,
              settings.ambient.ghostDimEnabled,
              !isGhostDimmed else {
            return
        }
        let effectiveGhostSeconds = HumanReadingPacer.recommendedGhostDimSeconds(
            baseGhostDimSeconds: settings.ambient.ghostDimDelaySeconds,
            answerText: currentAnswer?.answerText,
            isExpanded: ambientStage == .expanded
        )
        let delaySeconds = max(0.02, effectiveGhostSeconds * ambientTimingScale)
        ghostDimTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard let self,
                  !Task.isCancelled,
                  !self.areAmbientIdleTimersPaused,
                  self.settings.ambient.ghostDimEnabled else {
                return
            }
            self.isGhostDimmed = true
            let cappedOpacity = min(self.settings.ambient.ghostOpacity, self.settings.hudOpacity)
            self.platform.windowController.setOpacity(
                cappedOpacity,
                animated: true,
                duration: 0.25
            )
        }
    }

    private func scheduleAutoRecedeTimer() {
        cancelAutoRecedeTimer()
        guard !areAmbientIdleTimersPaused,
              settings.ambient.autoRecedeEnabled,
              settings.ambient.presenceStyle != .classicHUD,
              ambientStage == .expanded,
              !isCompactPillMode else {
            return
        }
        let effectiveRecedeSeconds = HumanReadingPacer.recommendedExpandedDwellSeconds(
            baseAutoRecedeSeconds: settings.ambient.autoRecedeDelaySeconds,
            answerText: currentAnswer?.answerText
        )
        let delaySeconds = max(0.03, effectiveRecedeSeconds * ambientTimingScale)
        autoRecedeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard let self,
                  !Task.isCancelled,
                  !self.areAmbientIdleTimersPaused,
                  self.settings.ambient.autoRecedeEnabled,
                  self.settings.ambient.presenceStyle != .classicHUD,
                  self.ambientStage == .expanded,
                  !self.isCompactPillMode else {
                return
            }
            self.cancelWhisperTTLTimer()
            self.activeWhisper = nil
            self.whisperProgress = 0.0
            self.ambientStage = .dormant
            self.platform.windowController.setLayoutPreset(.ambientDormant, animated: true)
            if self.settings.ambient.ghostDimEnabled && !self.isGhostDimmed {
                self.scheduleGhostDimTimer()
            }
        }
    }

    private func startWhisperTTLTimer(totalSeconds: Double, remainingSeconds: Double? = nil) {
        whisperTTLTask?.cancel()
        whisperTTLTask = nil
        guard !isPreviewMode, operatingMode == .interview, isHUDVisible else { return }

        let safeTotal = max(3.0, totalSeconds.isFinite ? totalSeconds : 10.0)
        let safeRemaining = min(safeTotal, max(0.05, remainingSeconds ?? safeTotal))
        activeWhisperTotalTTLSeconds = safeTotal
        remainingWhisperTTLSeconds = safeRemaining
        whisperProgress = min(1.0, max(0.0, safeRemaining / safeTotal))

        guard !isHUDHovered else { return }

        let scaledRemaining = max(0.04, safeRemaining * ambientTimingScale)
        let scaledTotal = max(0.04, safeTotal * ambientTimingScale)
        let tickSeconds = min(0.05, max(0.01, scaledRemaining / 12.0))

        whisperTTLTask = Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            var lastInstant = clock.now
            var remainingScaled = scaledRemaining

            while !Task.isCancelled && remainingScaled > 0 {
                try? await Task.sleep(for: .seconds(tickSeconds))
                guard let self, !Task.isCancelled else { return }
                let now = clock.now
                let elapsed = now - lastInstant
                lastInstant = now
                let dt = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                remainingScaled = max(0, remainingScaled - dt)
                self.remainingWhisperTTLSeconds = self.ambientTimingScale > 0
                    ? (remainingScaled / self.ambientTimingScale)
                    : 0
                self.whisperProgress = min(1.0, max(0.0, remainingScaled / scaledTotal))
            }

            guard let self, !Task.isCancelled else { return }
            self.whisperTTLTask = nil
            self.remainingWhisperTTLSeconds = 0
            self.whisperProgress = 0.0

            if let current = self.activeWhisper, current.headline != "Thinking…" {
                self.lastDismissedWhisper = current
            }
            self.activeWhisper = nil
            if self.ambientStage == .whisper && !self.isGeneratingAnswer && !self.isShowingExitGuard {
                self.ambientStage = .dormant
                self.platform.windowController.setLayoutPreset(.ambientDormant, animated: true)
            }
            self.scheduleAmbientIdleTimersIfAppropriate()
        }
    }

    private func pauseWhisperTTLTimer() {
        whisperTTLTask?.cancel()
        whisperTTLTask = nil
    }

    private func resumeWhisperTTLTimerIfNeeded() {
        guard operatingMode == .interview,
              isHUDVisible,
              activeWhisper != nil,
              !isGeneratingAnswer,
              remainingWhisperTTLSeconds > 0 else {
            return
        }
        startWhisperTTLTimer(
            totalSeconds: activeWhisperTotalTTLSeconds,
            remainingSeconds: remainingWhisperTTLSeconds
        )
    }

    private func cancelWhisperTTLTimer() {
        whisperTTLTask?.cancel()
        whisperTTLTask = nil
        remainingWhisperTTLSeconds = 0
    }

    private func cancelGhostDimTimer() {
        ghostDimTask?.cancel()
        ghostDimTask = nil
    }

    private func cancelAutoRecedeTimer() {
        autoRecedeTask?.cancel()
        autoRecedeTask = nil
    }

    private func cancelAmbientTimers() {
        cancelWhisperTTLTimer()
        cancelGhostDimTimer()
        cancelAutoRecedeTimer()
    }

    private static func fallbackLeadWhisper(from markdown: String, mode: InterviewMode) -> AmbientWhisper {
        let lines = markdown
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("```") }
        let rawFirst = lines.first ?? "Answer ready"
        let cleanedFirst = rawFirst
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "### ", with: "")
            .replacingOccurrences(of: "## ", with: "")
            .replacingOccurrences(of: "# ", with: "")
            .replacingOccurrences(of: "- ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let headline = cleanedFirst.count > 110 ? String(cleanedFirst.prefix(107)) + "…" : cleanedFirst
        let rawSecond = lines.dropFirst().first
        let detail: String? = rawSecond.map {
            let clean = $0.replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "- ", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.count > 120 ? String(clean.prefix(117)) + "…" : clean
        }
        let category: AmbientWhisperCategory = (mode == .behavioral) ? .storyCue : .leadHook
        return AmbientWhisper(
            headline: headline.isEmpty ? "Answer ready" : headline,
            detail: detail,
            category: category,
            ttlSeconds: 14.0,
            isFromTier2Stream: true
        )
    }

    // MARK: - Window, Positioning, Focus Hygiene & Stealth Controls

    public func toggleHUDVisibility() {
        if platform.windowController.isVisible {
            hideHUD()
        } else {
            showHUD()
        }
    }

    public func showHUD() {
        platform.windowController.show()
        isHUDVisible = platform.windowController.isVisible
        platform.windowGuard.enforceAllWindows()
        if operatingMode == .interview && !isPreviewMode {
            isGhostDimmed = false
            platform.windowController.setOpacity(settings.hudOpacity, animated: false, duration: 0)
            if ambientStage == .whisper && !isGeneratingAnswer {
                if let whisper = activeWhisper {
                    startWhisperTTLTimer(totalSeconds: whisper.ttlSeconds)
                } else {
                    ambientStage = .dormant
                    platform.windowController.setLayoutPreset(.ambientDormant, animated: true)
                }
            } else if ambientStage == .expanded, let whisper = activeWhisper, !isGeneratingAnswer {
                startWhisperTTLTimer(totalSeconds: whisper.ttlSeconds)
            }
            scheduleAmbientIdleTimersIfAppropriate()
        }
    }

    public func hideHUD() {
        cancelAmbientTimers()
        isShowingExitGuard = false
        activeDrawer = .none
        isQuickAskFocused = false
        isHUDHovered = false
        isGhostDimmed = false
        platform.windowController.setAllowsKeyInput(false)
        platform.windowController.hide()
        isHUDVisible = platform.windowController.isVisible
    }

    public func toggleClickThrough() {
        setClickThrough(!isClickThrough)
    }

    public func setClickThrough(_ enabled: Bool) {
        platform.windowController.setClickThrough(enabled)
        isClickThrough = platform.windowController.isClickThrough
        if isClickThrough {
            isShowingExitGuard = false
            activeDrawer = .none
            isQuickAskFocused = false
        }
        recordHUDInteraction()
    }

    public func handleWindowDidResignKey() {
        if isQuickAskFocused {
            isQuickAskFocused = false
        }
        syncKeyInputCapability()
    }

    @discardableResult
    public func handleEscapeKey() -> Bool {
        if isShowingExitGuard {
            cancelExitToMaintenance()
            return true
        }
        if activeDrawer != .none {
            closeDrawer()
            return true
        }
        if isQuickAskFocused {
            isQuickAskFocused = false
            return true
        }
        if isShowingCodeDiff {
            toggleCodeDiffView()
            return true
        }
        if isTranscriptExpanded {
            isTranscriptExpanded = false
            return true
        }
        if operatingMode == .interview && settings.ambient.presenceStyle != .classicHUD {
            if ambientStage == .expanded {
                if isGeneratingAnswer {
                    suppressedAutoExpandGenerationID = activeGenerationID
                }
                if let whisper = activeWhisper {
                    ambientStage = .whisper
                    if !isPreviewMode {
                        platform.windowController.setLayoutPreset(.ambientWhisper, animated: true)
                    }
                    if !isGeneratingAnswer {
                        startWhisperTTLTimer(totalSeconds: whisper.ttlSeconds)
                    }
                } else {
                    collapseToAmbientDormant()
                }
                return true
            }
            if ambientStage == .whisper {
                dismissWhisperToDormant()
                return true
            }
        }
        return false
    }

    public func nudgeHUD(dx: CGFloat, dy: CGFloat) {
        guard !isPreviewMode else { return }
        platform.windowController.nudge(dx: dx, dy: dy)
        recordHUDInteraction()
    }

    public func cycleHUDAnchor() {
        guard !isPreviewMode else { return }
        let anchor = platform.windowController.cycleAnchorPreset()
        lastObserverNote = "HUD snapped to \(anchor.displayName)"
        recordHUDInteraction()
    }

    public func toggleCompactPillMode() {
        setCompactPillMode(!isCompactPillMode)
    }

    public func setCompactPillMode(_ compact: Bool) {
        guard isCompactPillMode != compact else { return }
        isCompactPillMode = compact
        if compact {
            isShowingExitGuard = false
            activeDrawer = .none
            isQuickAskFocused = false
            isShowingCodeDiff = false
            if !isPreviewMode {
                platform.windowController.setLayoutPreset(.compactPill)
            }
        } else {
            ambientStage = .expanded
            if !isPreviewMode {
                platform.windowController.setLayoutPreset(isShowingCodeDiff ? .wideDiff : .standardHUD)
            }
        }
    }

    public func expandFromCompactPillIfNeeded() {
        if isCompactPillMode {
            setCompactPillMode(false)
        }
    }

    public func toggleCodeDiffView() {
        guard let answer = currentAnswer, !answer.codeDiffLines.isEmpty else {
            isShowingCodeDiff = false
            return
        }
        if operatingMode == .interview && ambientStage != .expanded {
            expandFromAmbient()
        }
        isShowingCodeDiff.toggle()
        if !isPreviewMode && !isCompactPillMode {
            platform.windowController.setLayoutPreset(isShowingCodeDiff ? .wideDiff : .standardHUD, animated: true)
        }
        recordHUDInteraction()
    }

    public func selectAnswer(_ id: UUID) {
        selectedAnswerID = id
        if let answer = currentAnswer, answer.codeDiffLines.isEmpty, isShowingCodeDiff {
            isShowingCodeDiff = false
            if !isPreviewMode && !isCompactPillMode && ambientStage == .expanded {
                platform.windowController.setLayoutPreset(.standardHUD, animated: true)
            }
        }
        recordHUDInteraction()
    }

    public func selectPreviousAnswer() {
        let nextIdx = currentAnswerIndex + 1
        guard nextIdx < answers.count else { return }
        selectAnswer(answers[nextIdx].id)
    }

    public func selectNextAnswer() {
        let prevIdx = currentAnswerIndex - 1
        guard prevIdx >= 0 && prevIdx < answers.count else { return }
        selectAnswer(answers[prevIdx].id)
    }

    public func scrollAnswer(direction: AnswerScrollDirection) {
        scrollDirection = direction
        scrollTick &+= 1
        recordHUDInteraction()
    }

    public func updateHUDOpacity(_ opacity: Double) {
        guard operatingMode == .maintenance else { return }
        let clamped = min(1.0, max(0.35, opacity.isFinite ? opacity : 0.88))
        settings.hudOpacity = clamped
        platform.windowController.setOpacity(clamped)
        persistSettings(debounced: true)
    }

    public func updatePanelLevel(_ level: StealthPanelLevel) {
        guard operatingMode == .maintenance else { return }
        panelLevel = level
        platform.windowController.setPanelLevel(level)
        if operatingMode == .interview {
            platform.windowGuard.enforceAllWindows()
        }
    }

    public func moveWindowBy(dx: CGFloat, dy: CGFloat) {
        guard !isPreviewMode else { return }
        platform.windowController.moveBy(dx: dx, dy: dy)
    }

    public func openDrawer(_ drawer: HUDDrawer) {
        guard operatingMode == .maintenance else { return }
        isQuickAskFocused = false
        if drawer != .none {
            expandFromCompactPillIfNeeded()
        }
        if activeDrawer == drawer {
            closeDrawer()
        } else {
            activeDrawer = drawer
            if drawer == .stealth {
                refreshPermissions()
                Task { await runStealthAudit(includeVisualCaptureTest: false) }
            }
        }
    }

    public func openMemoryDrawer(tab: MemoryDrawerTab? = nil) {
        guard operatingMode == .maintenance else { return }
        isQuickAskFocused = false
        expandFromCompactPillIfNeeded()
        if let tab {
            selectedMemoryTab = tab
            activeDrawer = .memory
        } else {
            openDrawer(.memory)
        }
    }

    public func closeDrawer() {
        isQuickAskFocused = false
        activeDrawer = .none
        if !isPreviewMode {
            Task { @MainActor [weak self] in
                await self?.flushPendingSaves()
            }
        }
    }

    public func prepareQuickAskInput() {
        guard isHUDVisible && !isClickThrough else { return }
        expandFromCompactPillIfNeeded()
        if operatingMode == .interview && ambientStage != .expanded {
            expandFromAmbient()
        }
        isQuickAskFocused = true
    }

    private func syncKeyInputCapability() {
        guard !isPreviewMode else { return }
        let effectiveClickThrough = platform.windowController.isClickThrough
        if isClickThrough != effectiveClickThrough {
            isClickThrough = effectiveClickThrough
        }
        let needsKey: Bool
        if !isHUDVisible
            || isCompactPillMode
            || effectiveClickThrough
            || (operatingMode == .interview && ambientStage != .expanded) {
            needsKey = false
        } else {
            needsKey = activeDrawer != .none || isQuickAskFocused
        }
        platform.windowController.setAllowsKeyInput(needsKey)
    }

    // MARK: - Interview Presets, Gemini 4+ Model Validation, Fallback Chain & Settings Mutations

    private static func normalizeAndValidateModelID(_ raw: String) -> String? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("publishers/google/models/") {
            cleaned = String(cleaned.dropFirst("publishers/google/models/".count))
        } else if cleaned.hasPrefix("models/") {
            cleaned = String(cleaned.dropFirst("models/".count))
        }
        guard !cleaned.isEmpty, !cleaned.contains("..") else { return nil }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
        guard cleaned.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        guard GeminiModel.isSupportedGemini4OrNewer(cleaned) else { return nil }
        return cleaned
    }

    private func clampThinkingLevelToActiveModel() {
        let model = activeRoutedReasonerModel
        if settings.thinkingLevel == .minimal {
            settings.thinkingLevel = .low
        }
        if !model.supportedThinkingLevels.contains(settings.thinkingLevel) {
            settings.thinkingLevel = model.defaultThinkingLevel
        }
    }

    public func selectPreset(_ kind: InterviewPresetKind, applyRecommendedModels: Bool = false) {
        guard operatingMode == .maintenance else { return }
        settings.selectedPreset = kind
        let profile = settings.resolvedPresetProfile(for: kind)
        settings.context.interviewMode = profile.interviewMode
        settings.context.answerStyle = profile.answerStyle
        if applyRecommendedModels {
            settings.selectedModelID = profile.defaultPrimaryModelID
            if profile.interviewMode == .coding
                || profile.interviewMode == .systemDesign
                || profile.kind == .quant
                || profile.kind == .researchDeepDive {
                settings.screenAnalysisModelID = profile.defaultPrimaryModelID
            }
            settings.fallbackModelChain = AppSettings.sanitizeFallbackChain(profile.defaultFallbackChain)
            settings.thinkingLevel = profile.defaultThinkingLevel
        }
        clampThinkingLevelToActiveModel()
        persistSettings(debounced: false)
    }

    public func applyPresetRecommendedModels(for kind: InterviewPresetKind? = nil) {
        guard operatingMode == .maintenance else { return }
        let target = kind ?? settings.selectedPreset
        selectPreset(target, applyRecommendedModels: true)
    }

    public func updatePresetOverrides(_ overrides: InterviewPresetOverrides?, for kind: InterviewPresetKind) {
        guard operatingMode == .maintenance else { return }
        if let overrides {
            let sanitized = AppSettings.sanitizePresetOverrides([kind.rawValue: overrides])
            settings.presetOverrides[kind.rawValue] = sanitized[kind.rawValue]
        } else {
            settings.presetOverrides.removeValue(forKey: kind.rawValue)
        }
        persistSettings(debounced: false)
    }

    public func updateFallbackModelChain(_ chain: [String]) {
        guard operatingMode == .maintenance else { return }
        var validated: [String] = []
        var seen = Set<String>()
        var rejectedCount = 0
        for raw in chain {
            if let clean = Self.normalizeAndValidateModelID(raw) {
                let key = clean.lowercased()
                if seen.insert(key).inserted {
                    validated.append(clean)
                }
            } else if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                rejectedCount += 1
            }
        }
        settings.fallbackModelChain = validated
        if rejectedCount > 0 {
            modelRefreshStatus = "Ignored \(rejectedCount) non-Gemini-4+ model ID(s). Fallback chain requires Gemini 4+ models."
        }
        persistSettings(debounced: false)
    }

    @discardableResult
    public func addFallbackModel(_ modelID: String) -> Bool {
        guard operatingMode == .maintenance else { return false }
        guard let validated = Self.normalizeAndValidateModelID(modelID) else {
            modelRefreshStatus = "Only Gemini 4+ models are supported in the fallback chain (e.g. gemini-4-neon, gemini-4-hydrogen, gemini-5-flash)."
            return false
        }
        guard !settings.fallbackModelChain.contains(where: { $0.caseInsensitiveCompare(validated) == .orderedSame }) else {
            return true
        }
        settings.fallbackModelChain.append(validated)
        persistSettings(debounced: false)
        return true
    }

    public func removeFallbackModel(at index: Int) {
        guard operatingMode == .maintenance else { return }
        guard settings.fallbackModelChain.indices.contains(index) else { return }
        settings.fallbackModelChain.remove(at: index)
        persistSettings(debounced: false)
    }

    public func removeFallbackModel(id: String) {
        guard operatingMode == .maintenance else { return }
        settings.fallbackModelChain.removeAll { $0.caseInsensitiveCompare(id) == .orderedSame }
        persistSettings(debounced: false)
    }

    public func moveFallbackModelUp(at index: Int) {
        guard operatingMode == .maintenance else { return }
        guard index > 0 && index < settings.fallbackModelChain.count else { return }
        settings.fallbackModelChain.swapAt(index, index - 1)
        persistSettings(debounced: false)
    }

    public func moveFallbackModelDown(at index: Int) {
        guard operatingMode == .maintenance else { return }
        guard index >= 0 && index + 1 < settings.fallbackModelChain.count else { return }
        settings.fallbackModelChain.swapAt(index, index + 1)
        persistSettings(debounced: false)
    }

    public func effectiveFallbackModelIDs(excluding primaryModelID: String) -> [String]? {
        let baseChain: [String]
        if let overrideChain = settings.presetOverrides[settings.selectedPreset.rawValue]?.fallbackModelChain,
           !overrideChain.isEmpty {
            baseChain = overrideChain
        } else {
            baseChain = settings.fallbackModelChain
        }
        var seen = Set<String>([primaryModelID.lowercased()])
        var ordered: [String] = []
        for id in baseChain {
            guard GeminiModel.isSupportedGemini4OrNewer(id) else { continue }
            let key = id.lowercased()
            if seen.insert(key).inserted {
                ordered.append(id)
            }
        }
        return ordered.isEmpty ? nil : ordered
    }

    @discardableResult
    public func selectReasonerModel(_ modelID: String) -> Bool {
        guard operatingMode == .maintenance else { return false }
        guard let validated = Self.normalizeAndValidateModelID(modelID) else {
            modelRefreshStatus = "Invalid or unsupported model ID. Only Gemini 4+ models are supported (e.g. gemini-4-hydrogen, gemini-4-neon, gemini-5-flash)."
            return false
        }
        settings.selectedModelID = validated
        clampThinkingLevelToActiveModel()
        persistSettings(debounced: false)
        return true
    }

    @discardableResult
    public func selectScreenAnalysisModel(_ modelID: String) -> Bool {
        guard operatingMode == .maintenance else { return false }
        guard let validated = Self.normalizeAndValidateModelID(modelID) else {
            modelRefreshStatus = "Invalid or unsupported Deep model ID. Only Gemini 4+ models are supported."
            return false
        }
        settings.screenAnalysisModelID = validated
        clampThinkingLevelToActiveModel()
        persistSettings(debounced: false)
        return true
    }

    public func setModeAwareModelRouting(_ enabled: Bool) {
        guard operatingMode == .maintenance else { return }
        settings.enableModeAwareModelRouting = enabled
        clampThinkingLevelToActiveModel()
        persistSettings(debounced: false)
    }

    private func baseRoutedReasonerModel(
        for mode: InterviewMode,
        hasScreenAttachment: Bool,
        isDebug: Bool
    ) -> GeminiModel {
        guard settings.enableModeAwareModelRouting else {
            return selectedReasonerModel
        }
        let needsDeepModel = isDebug
            || hasScreenAttachment
            || mode == .coding
            || mode == .systemDesign
            || mode == .screenAnalysis
        return needsDeepModel ? selectedScreenAnalysisModel : selectedReasonerModel
    }

    public func resolveReasonerModel(
        for mode: InterviewMode,
        hasScreenAttachment: Bool,
        isDebug: Bool
    ) -> GeminiModel {
        if let manualID = activeManualFallbackModelID {
            return GeminiModel.find(
                id: manualID,
                in: availableReasonerModels + GeminiModel.curatedPresets
            )
        }
        return baseRoutedReasonerModel(
            for: mode,
            hasScreenAttachment: hasScreenAttachment,
            isDebug: isDebug
        )
    }

    @discardableResult
    public func selectLiveObserverModel(_ modelID: String) -> Bool {
        guard operatingMode == .maintenance else { return false }
        guard let validated = Self.normalizeAndValidateModelID(modelID) else {
            modelRefreshStatus = "Invalid or unsupported Live model ID. Only Gemini 4+ Live models are supported."
            return false
        }
        settings.liveObserverModelID = validated
        persistSettings(debounced: false)
        if isListening && settings.pipelineMode == .liveObserver {
            Task { await restartListening() }
        }
        return true
    }

    public func selectThinkingLevel(_ level: ThinkingLevel) {
        guard operatingMode == .maintenance else { return }
        let normalizedLevel: ThinkingLevel = (level == .minimal) ? .low : level
        settings.thinkingLevel = normalizedLevel
        clampThinkingLevelToActiveModel()
        persistSettings(debounced: false)
    }

    public func setIncludeThoughts(_ enabled: Bool) {
        guard operatingMode == .maintenance else { return }
        guard settings.includeThoughts != enabled else { return }
        settings.includeThoughts = enabled
        persistSettings(debounced: false)
    }

    public func setEnablePrefixCachePrefill(_ enabled: Bool) {
        guard operatingMode == .maintenance else { return }
        guard settings.enablePrefixCachePrefill != enabled else { return }
        settings.enablePrefixCachePrefill = enabled
        if !enabled {
            invalidatePrefixCacheAnchor()
        }
        persistSettings(debounced: false)
    }

    public func setAutoDelegateFromObserver(_ enabled: Bool) {
        guard operatingMode == .maintenance else { return }
        guard settings.autoDelegateFromObserver != enabled else { return }
        settings.autoDelegateFromObserver = enabled
        persistSettings(debounced: false)
    }

    public func setEnableAsyncLiveMemoryUpdates(_ enabled: Bool) {
        guard operatingMode == .maintenance else { return }
        guard settings.enableAsyncLiveMemoryUpdates != enabled else { return }
        settings.enableAsyncLiveMemoryUpdates = enabled
        persistSettings(debounced: false)
    }

    public func setIncludeClipboardContext(_ enabled: Bool) {
        guard operatingMode == .maintenance else { return }
        guard settings.includeClipboardContext != enabled else { return }
        settings.includeClipboardContext = enabled
        persistSettings(debounced: false)
    }

    public func setIncludeActiveWindowContext(_ enabled: Bool) {
        guard operatingMode == .maintenance else { return }
        guard settings.includeActiveWindowContext != enabled else { return }
        settings.includeActiveWindowContext = enabled
        persistSettings(debounced: false)
    }

    public func selectPipelineMode(_ mode: AssistantPipelineMode) {
        guard operatingMode == .maintenance else { return }
        guard settings.pipelineMode != mode else { return }
        let wasListening = isListening
        settings.pipelineMode = mode
        persistSettings(debounced: false)
        if wasListening {
            Task { await restartListening() }
        }
    }

    public func selectVisionTriggerMode(_ mode: VisionTriggerMode) {
        guard operatingMode == .maintenance else { return }
        guard settings.visionTriggerMode != mode else { return }
        let wasListening = isListening
        settings.visionTriggerMode = mode
        persistSettings(debounced: false)
        if wasListening && settings.pipelineMode == .liveObserver {
            Task { await restartListening() }
        }
    }

    public func selectAudioSourceMode(_ mode: AudioSourceMode) {
        guard operatingMode == .maintenance else { return }
        guard settings.audioSourceMode != mode else { return }
        let wasListening = isListening
        settings.audioSourceMode = mode
        persistSettings(debounced: false)
        if wasListening {
            Task { await restartListening() }
        }
    }

    private func resetLiveModelCatalogForNewCredentials() {
        modelSyncEpoch &+= 1
        hasSyncedLiveModels = false
        availableReasonerModels = GeminiModel.curatedPresets
        availableLiveModels = GeminiModel.curatedLivePresets
    }

    private func effectiveThinkingLevel(for model: GeminiModel) -> ThinkingLevel {
        if model.supportedThinkingLevels.contains(settings.thinkingLevel) {
            return settings.thinkingLevel
        }
        return model.defaultThinkingLevel
    }

    public func selectAPIBackend(_ backend: APIBackend) {
        guard operatingMode == .maintenance else { return }
        guard settings.apiBackend != backend else { return }
        settings.apiBackend = backend
        resetLiveModelCatalogForNewCredentials()
        persistSettings(debounced: false)
    }

    // MARK: - API Key & Model Discovery (Cached Keychain Lookups — Maintenance Mode Only)

    public func reloadAPIKeyStatus() {
        guard !isPreviewMode else { return }
        let envKey = ProcessInfo.processInfo.environment["GEMINI_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let stored = try? core.secretStore.loadAPIKey()?.trimmingCharacters(in: .whitespacesAndNewlines)

        if let stored, !stored.isEmpty {
            cachedStoredAPIKey = stored
            hasStoredAPIKey = true
            apiKeyInput = stored
            isUsingEnvAPIKey = (envKey == stored && envKey != nil)
        } else if let envKey, !envKey.isEmpty {
            cachedStoredAPIKey = nil
            hasStoredAPIKey = true
            isUsingEnvAPIKey = true
            apiKeyInput = ""
        } else {
            cachedStoredAPIKey = nil
            hasStoredAPIKey = false
            isUsingEnvAPIKey = false
            apiKeyInput = ""
        }
    }

    public func saveAPIKey(_ rawKey: String) {
        guard operatingMode == .maintenance else { return }
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if trimmed.isEmpty {
                try core.secretStore.deleteAPIKey()
                cachedStoredAPIKey = nil
                apiKeyInput = ""
                reloadAPIKeyStatus()
                resetLiveModelCatalogForNewCredentials()
                apiStatusIsError = false
                apiStatusMessage = isUsingEnvAPIKey
                    ? "Cleared saved key. Using GEMINI_API_KEY from environment."
                    : "API key removed from Keychain."
            } else {
                try core.secretStore.saveAPIKey(trimmed)
                cachedStoredAPIKey = trimmed
                apiKeyInput = trimmed
                hasStoredAPIKey = true
                isUsingEnvAPIKey = false
                resetLiveModelCatalogForNewCredentials()
                apiStatusIsError = false
                apiStatusMessage = "API key saved securely."
            }
        } catch {
            apiStatusIsError = true
            apiStatusMessage = "Failed to save API key: \(error.localizedDescription)"
        }
    }

    public func clearAPIKey() {
        guard operatingMode == .maintenance else { return }
        saveAPIKey("")
    }

    public func testAPIConnection() async {
        guard operatingMode == .maintenance else { return }
        guard !isTestingAPI else { return }
        guard let key = effectiveAPIKey else {
            apiStatusIsError = true
            apiStatusMessage = GeminiClientError.missingAPIKey.localizedDescription
            return
        }

        isTestingAPI = true
        apiStatusIsError = false
        apiStatusMessage = "Testing \(settings.apiBackend.displayName)..."
        defer { isTestingAPI = false }

        let start = Date()
        let syncEpoch = modelSyncEpoch
        let requestedBackend = settings.apiBackend
        do {
            let models = try await core.geminiClient.listModels(apiKey: key, backend: requestedBackend)
            guard operatingMode == .maintenance,
                  modelSyncEpoch == syncEpoch,
                  settings.apiBackend == requestedBackend,
                  effectiveAPIKey == key else { return }
            let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
            applyDiscoveredModels(models)
            apiStatusIsError = false
            apiStatusMessage = "Connected (\(elapsedMs) ms) — \(availableReasonerModels.count) Gemini 4+ reasoning & \(availableLiveModels.count) live models."
        } catch {
            if operatingMode == .maintenance && modelSyncEpoch == syncEpoch {
                apiStatusIsError = true
                apiStatusMessage = error.localizedDescription
            }
        }
    }

    public func refreshModels(silent: Bool = false) async {
        guard operatingMode == .maintenance else { return }
        guard !isRefreshingModels else { return }
        guard let key = effectiveAPIKey else {
            if !silent {
                modelRefreshStatus = "Add a Gemini API key in Settings to fetch live Gemini 4+ models."
            }
            return
        }

        isRefreshingModels = true
        if !silent {
            modelRefreshStatus = "Fetching Gemini 4+ models from Gemini API..."
        }
        defer { isRefreshingModels = false }

        let syncEpoch = modelSyncEpoch
        let requestedBackend = settings.apiBackend
        do {
            let discovered = try await core.geminiClient.listModels(apiKey: key, backend: requestedBackend)
            guard operatingMode == .maintenance,
                  modelSyncEpoch == syncEpoch,
                  settings.apiBackend == requestedBackend,
                  effectiveAPIKey == key else { return }
            applyDiscoveredModels(discovered)
            if !silent {
                modelRefreshStatus = "Synced \(availableReasonerModels.count) Gemini 4+ reasoning + \(availableLiveModels.count) live models."
            }
        } catch {
            if operatingMode == .maintenance && modelSyncEpoch == syncEpoch && !silent {
                modelRefreshStatus = "Refresh failed: \(error.localizedDescription)"
            }
        }
    }

    private func applyDiscoveredModels(_ discovered: [GeminiModel]) {
        hasSyncedLiveModels = true
        let supported = discovered.filter { GeminiModel.isSupportedGemini4OrNewer($0.id) }
        let fetchedReasoners = supported.filter { !$0.supportsLiveAPI }
        let fetchedLive = supported.filter { $0.supportsLiveAPI }

        availableReasonerModels = mergeModelCatalog(
            curated: GeminiModel.curatedPresets,
            discovered: fetchedReasoners
        )
        availableLiveModels = mergeModelCatalog(
            curated: GeminiModel.curatedLivePresets,
            discovered: fetchedLive
        )
        clampThinkingLevelToActiveModel()
    }

    private func mergeModelCatalog(curated: [GeminiModel], discovered: [GeminiModel]) -> [GeminiModel] {
        var result: [GeminiModel] = []
        var seen = Set<String>()

        for preset in curated {
            if let remote = discovered.first(where: { $0.id == preset.id }) {
                let merged = GeminiModel(
                    id: preset.id,
                    displayName: preset.displayName,
                    description: preset.description,
                    tier: preset.tier,
                    inputTokenLimit: remote.inputTokenLimit ?? preset.inputTokenLimit,
                    outputTokenLimit: remote.outputTokenLimit ?? preset.outputTokenLimit,
                    supportedThinkingLevels: preset.supportedThinkingLevels,
                    defaultThinkingLevel: preset.defaultThinkingLevel,
                    isCuratedPreset: true,
                    supportsLiveAPI: preset.supportsLiveAPI
                )
                result.append(merged)
            } else {
                result.append(preset)
            }
            seen.insert(preset.id)
        }

        for remote in discovered where !seen.contains(remote.id) {
            result.append(remote)
            seen.insert(remote.id)
        }
        return result
    }

    // MARK: - In-Memory Multi-Screenshot Staging Queue (Off-Main-Thread ImageIO Thumbnail)

    public func stageScreenshot() async {
        guard !isPreviewMode else { return }
        do {
            let jpeg = try await platform.screenCapture.captureActiveDisplayJPEG(
                maxWidth: 1600,
                quality: 0.78
            )
            let now = Date()
            latestSingleShotReasonerJPEG = (jpeg, now)

            let cgThumb: CGImage? = await Task.detached(priority: .utility) {
                Self.decodeThumbnailCGImage(from: jpeg, maxPixelSize: 264)
            }.value
            let thumbImage = cgThumb.map {
                NSImage(cgImage: $0, size: NSSize(width: $0.width / 2, height: $0.height / 2))
            }

            let shot = StagedScreenshot(
                jpegData: jpeg,
                thumbnail: thumbImage,
                capturedAt: now
            )
            stagedScreenshots.append(shot)
            if stagedScreenshots.count > Self.maxStagedScreenshots {
                stagedScreenshots.removeFirst(stagedScreenshots.count - Self.maxStagedScreenshots)
            }
        } catch {
            showBanner(.error, "Failed to stage screenshot: \(error.localizedDescription)", actionLabel: "Permissions")
        }
    }

    public func removeStagedScreenshot(id: UUID) {
        stagedScreenshots.removeAll { $0.id == id }
    }

    public func clearStagedScreenshots() {
        stagedScreenshots.removeAll()
    }

    private nonisolated static func decodeThumbnailCGImage(from jpegData: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(jpegData as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // MARK: - Listening & Two-Tier Orchestration (Epoch-Guarded, Non-Retaining, Non-Blocking)

    public func toggleListening() async {
        if isListening {
            await stopListening()
        } else {
            await startListening()
        }
    }

    public func restartListening() async {
        await stopListening()
        await startListening()
    }

    public func startListening() async {
        guard !isPreviewMode else { return }
        if isImportingDocument {
            showBanner(.info, "Finish or cancel document import before starting Live listening.")
            return
        }

        await stopListening()
        listeningEpoch &+= 1
        let epoch = listeningEpoch

        refreshPermissions()
        isListening = true
        if isAudioSilentWarning { isAudioSilentWarning = false }
        audioMeter.reset()
        receivedNonSilentAudio = false
        silenceStartTime = nil
        generationError = nil

        if activeSession != nil && activeSession?.status == .prep {
            activeSession?.status = .live
            saveActiveSession(debounced: false)
        }

        startContextMonitoringIfEnabled()

        switch settings.pipelineMode {
        case .liveObserver:
            await startLiveObserverPipeline(epoch: epoch)
        case .classicLocalSpeech:
            await startClassicLocalSpeechPipeline(epoch: epoch)
        }
    }

    public func stopListening() async {
        listeningEpoch &+= 1

        liveEventsTask?.cancel()
        liveEventsTask = nil
        audioStreamTask?.cancel()
        audioStreamTask = nil
        screenWatcherTask?.cancel()
        screenWatcherTask = nil
        localSpeechTask?.cancel()
        localSpeechTask = nil
        contextMonitorTask?.cancel()
        contextMonitorTask = nil
        cancelObserverToolTasks()

        await platform.rawAudioStream.stop()
        await platform.screenWatcher.stop()
        await platform.localTranscription.stop()
        await core.liveClient.disconnect()
        platform.contextMonitor.stopMonitoring()

        isListening = false
        liveSessionState = .disconnected
        audioMeter.reset()
        if isAudioSilentWarning { isAudioSilentWarning = false }
        silenceStartTime = nil
    }

    private func cancelObserverToolTasks() {
        for task in observerToolTasks.values {
            task.cancel()
        }
        observerToolTasks.removeAll()
    }

    private func launchObserverToolTask(_ operation: @escaping @MainActor () async -> Void) {
        let taskID = UUID()
        let task = Task { @MainActor [weak self] in
            await operation()
            self?.observerToolTasks.removeValue(forKey: taskID)
        }
        observerToolTasks[taskID] = task
    }

    private func startContextMonitoringIfEnabled() {
        guard settings.includeClipboardContext || settings.includeActiveWindowContext else { return }
        let stream = platform.contextMonitor.startMonitoring(
            includeClipboard: settings.includeClipboardContext,
            includeActiveWindow: settings.includeActiveWindowContext
        )
        contextMonitorTask = Task { [weak self] in
            if let initialWindow = await self?.platform.contextMonitor.currentActiveWindow() {
                self?.latestActiveWindow = initialWindow
            }
            if let initialClip = await self?.platform.contextMonitor.currentClipboardText() {
                self?.latestClipboard = initialClip
            }

            for await event in stream {
                guard let self, !Task.isCancelled else { break }
                switch event {
                case .activeWindow(let windowCtx):
                    self.latestActiveWindow = windowCtx
                    await self.forwardActiveWindowToLiveObserver(windowCtx)
                case .clipboard(let clipCtx):
                    self.latestClipboard = clipCtx
                    await self.forwardClipboardToLiveObserver(clipCtx)
                }
            }
        }
    }

    private func forwardActiveWindowToLiveObserver(_ ctx: ActiveWindowContext) async {
        guard settings.pipelineMode == .liveObserver,
              settings.includeActiveWindowContext,
              liveSessionState == .ready else { return }
        let key = "\(ctx.appName)|\(ctx.windowTitle ?? "")"
        guard key != lastSentActiveWindowKey else { return }
        lastSentActiveWindowKey = key
        let titleSuffix = ctx.windowTitle.map { " — \($0)" } ?? ""
        try? await core.liveClient.sendContextUpdate("[Active Window] \(ctx.appName)\(titleSuffix)")
    }

    private func forwardClipboardToLiveObserver(_ ctx: ClipboardContext) async {
        guard settings.pipelineMode == .liveObserver,
              settings.includeClipboardContext,
              liveSessionState == .ready else { return }
        let trimmed = ctx.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != lastSentClipboardText else { return }
        lastSentClipboardText = trimmed
        let clipped = String(trimmed.prefix(1600))
        try? await core.liveClient.sendContextUpdate("[Clipboard Updated]\n\(clipped)")
    }

    private func startLiveObserverPipeline(epoch: UInt64) async {
        guard let apiKey = effectiveAPIKey else {
            isListening = false
            liveSessionState = .failed
            showBanner(.warning, "Add your Gemini API key in Settings to start Live AI Observer.", actionLabel: "Settings")
            return
        }

        liveSessionState = .connecting
        let memoryContext = buildCurrentMemoryContext(for: effectiveInterviewMode, activeQuery: nil)
        let promptContext = effectivePromptContext(base: settings.context)
        let systemInstruction = core.promptBuilder.buildLiveObserverSystemInstruction(
            context: promptContext,
            visionTriggerMode: settings.visionTriggerMode,
            memoryContext: memoryContext,
            preset: activePresetProfile
        )
        let config = LiveObserverConfig(
            backend: settings.apiBackend,
            modelID: settings.liveObserverModelID,
            systemInstruction: systemInstruction,
            visionTriggerMode: settings.visionTriggerMode,
            resumptionHandle: lastResumptionHandle,
            enableProactiveWhispers: settings.ambient.enableProactiveWhispers
        )

        do {
            let events = try await core.liveClient.connect(config: config, apiKey: apiKey)
            guard listeningEpoch == epoch else {
                if !isListening {
                    await core.liveClient.disconnect()
                }
                return
            }
            liveEventsTask = Task { [weak self] in
                for await event in events {
                    guard let self, !Task.isCancelled else { break }
                    self.handleLiveObserverEvent(event, epoch: epoch)
                }
                if !Task.isCancelled, let self, self.isListening, self.listeningEpoch == epoch {
                    self.liveSessionState = .disconnected
                }
            }
        } catch {
            guard listeningEpoch == epoch else { return }
            isListening = false
            liveSessionState = .failed
            showBanner(.error, "Live Observer failed to connect: \(error.localizedDescription)")
            return
        }

        do {
            let audioStream = try await platform.rawAudioStream.start(mode: settings.audioSourceMode)
            guard listeningEpoch == epoch else {
                if !isListening {
                    await platform.rawAudioStream.stop()
                }
                return
            }
            audioStreamTask = Task { [weak self] in
                for await chunk in audioStream {
                    guard let self, !Task.isCancelled else { break }
                    self.processIncomingAudioChunk(chunk)
                    if self.liveSessionState == .ready {
                        try? await self.core.liveClient.sendAudioPCM16k(chunk.pcm16kMonoLE)
                    }
                }
            }
        } catch {
            guard listeningEpoch == epoch else { return }
            showBanner(.error, "Audio capture error: \(error.localizedDescription)", actionLabel: "Permissions")
        }

        switch settings.visionTriggerMode {
        case .dynamicOnDemand, .off:
            break
        case .windowSwitchDiffGated, .continuous1FPSDiffGated:
            do {
                let frameStream = try await platform.screenWatcher.start(
                    mode: settings.visionTriggerMode,
                    fps: settings.liveScreenFPS,
                    diffThreshold: settings.screenDiffThreshold
                )
                guard listeningEpoch == epoch else {
                    if !isListening {
                        await platform.screenWatcher.stop()
                    }
                    return
                }
                screenWatcherTask = Task { [weak self] in
                    for await frame in frameStream {
                        guard let self, !Task.isCancelled else { break }
                        self.latestSingleShotReasonerJPEG = (frame.reasonerJPEG, frame.timestamp)
                        if self.liveSessionState == .ready {
                            try? await self.core.liveClient.sendVideoFrameJPEG(frame.observerJPEG)
                        }
                    }
                }
            } catch {
                guard listeningEpoch == epoch else { return }
                showBanner(.warning, "Screen vision unavailable: \(error.localizedDescription)", actionLabel: "Permissions")
            }
        }
    }

    func processIncomingAudioChunk(_ chunk: RawAudioChunk) {
        let boosted = min(1.0, max(0.0, chunk.rmsLevel * 4.5))
        let current = audioMeter.level
        let smoothed = boosted > current
            ? (current * 0.35 + boosted * 0.65)
            : (current * 0.70 + boosted * 0.30)
        audioMeter.update(level: smoothed)

        if !chunk.isSilentHint && chunk.rmsLevel >= 0.0008 {
            receivedNonSilentAudio = true
            if isAudioSilentWarning { isAudioSilentWarning = false }
            audioMeter.setWarning(false)
            silenceStartTime = nil
        } else if !receivedNonSilentAudio {
            let now = chunk.timestamp
            let start = silenceStartTime ?? now
            silenceStartTime = start
            if now.timeIntervalSince(start) >= 6.0 {
                if !isAudioSilentWarning { isAudioSilentWarning = true }
                audioMeter.setWarning(true)
            }
        }
    }

    /// Dispatches slow tool handlers (`inspect_screen`, `delegate_to_reasoner`) into tracked child tasks
    /// so `liveEventsTask` NEVER head-of-line blocks live transcripts, `goAway`, or `cancelledDelegation`.
    private func handleLiveObserverEvent(_ event: LiveObserverEvent, epoch: UInt64) {
        guard listeningEpoch == epoch else { return }
        switch event {
        case .stateChanged(let state):
            liveSessionState = state
            if state == .ready, let win = latestActiveWindow {
                launchObserverToolTask { [weak self] in
                    guard let self, self.isListening, self.listeningEpoch == epoch else { return }
                    await self.forwardActiveWindowToLiveObserver(win)
                }
            }

        case .inputTranscript(let text, let isInterim):
            appendLiveTranscript(text: text, isInterim: isInterim)

        case .observerNote(let note):
            let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                lastObserverNote = trimmed
            }

        case .screenInspectionRequested(let callID, let reason):
            launchObserverToolTask { [weak self] in
                await self?.handleScreenInspectionRequest(callID: callID, reason: reason, epoch: epoch)
            }

        case .delegatedQuestion(let delegated):
            let liveClient = core.liveClient
            launchObserverToolTask { [weak self] in
                guard let self, self.isListening, self.listeningEpoch == epoch else { return }
                try? await liveClient.sendToolResponseSilent(
                    callID: delegated.id,
                    functionName: "delegate_to_reasoner",
                    result: "delegated"
                )
            }
            if settings.autoDelegateFromObserver {
                pendingDelegatedQuestion = nil
                launchObserverToolTask { [weak self] in
                    guard let self, self.isListening, self.listeningEpoch == epoch else { return }
                    await self.answerDelegatedQuestion(delegated)
                }
            } else {
                pendingDelegatedQuestion = delegated
            }

        case .ambientWhisper(let whisper):
            receiveAmbientWhisper(whisper)

        case .cancelledDelegation(let ids):
            if let pending = pendingDelegatedQuestion, ids.contains(pending.id) {
                pendingDelegatedQuestion = nil
            }

        case .resumptionHandleUpdated(let handle):
            lastResumptionHandle = handle

        case .goAway(let seconds):
            if let seconds {
                lastObserverNote = "Session rotating smoothly in \(Int(seconds))s..."
            } else {
                lastObserverNote = "Session rotating smoothly..."
            }

        case .error(let message):
            showBanner(.error, "Live Observer: \(message)")
        }
    }

    private func handleScreenInspectionRequest(callID: String, reason: String, epoch: UInt64) async {
        guard !Task.isCancelled, isListening, listeningEpoch == epoch else { return }
        lastScreenInspectionReason = reason
        lastScreenInspectionAt = Date()

        guard settings.visionTriggerMode != .off else {
            guard !Task.isCancelled, isListening, listeningEpoch == epoch else { return }
            try? await core.liveClient.sendToolResponseSilent(
                callID: callID,
                functionName: "inspect_screen",
                result: "screen_capture_disabled"
            )
            return
        }

        do {
            let pair = try await platform.screenCapture.captureDualResolutionJPEG(
                observerMaxWidth: 1024,
                observerQuality: 0.60,
                reasonerMaxWidth: 2048,
                reasonerQuality: 0.84
            )
            guard !Task.isCancelled, isListening, listeningEpoch == epoch else { return }
            latestSingleShotReasonerJPEG = (pair.reasonerJPEG, Date())
            try await core.liveClient.sendVideoFrameJPEG(pair.observerJPEG)
            guard !Task.isCancelled, isListening, listeningEpoch == epoch else { return }
            try await core.liveClient.sendToolResponseSilent(
                callID: callID,
                functionName: "inspect_screen",
                result: "screen_frame_sent"
            )
        } catch {
            guard !Task.isCancelled, isListening, listeningEpoch == epoch else { return }
            do {
                let single = try await platform.screenCapture.captureActiveDisplayJPEG(
                    maxWidth: 1024,
                    quality: 0.60
                )
                guard !Task.isCancelled, isListening, listeningEpoch == epoch else { return }
                latestSingleShotReasonerJPEG = (single, Date())
                try await core.liveClient.sendVideoFrameJPEG(single)
                guard !Task.isCancelled, isListening, listeningEpoch == epoch else { return }
                try await core.liveClient.sendToolResponseSilent(
                    callID: callID,
                    functionName: "inspect_screen",
                    result: "screen_frame_sent"
                )
            } catch {
                guard !Task.isCancelled, isListening, listeningEpoch == epoch else { return }
                try? await core.liveClient.sendToolResponseSilent(
                    callID: callID,
                    functionName: "inspect_screen",
                    result: "screen_capture_failed"
                )
                showBanner(.warning, "Observer requested screen view, but capture failed: \(error.localizedDescription)", actionLabel: "Permissions")
            }
        }
    }

    private func startClassicLocalSpeechPipeline(epoch: UInt64) async {
        liveSessionState = .disconnected
        do {
            let stream = try await platform.localTranscription.start(
                mode: settings.audioSourceMode,
                localeIdentifier: settings.speechLocaleIdentifier,
                preferOnDevice: settings.preferOnDeviceSpeech
            )
            guard listeningEpoch == epoch else {
                if !isListening {
                    await platform.localTranscription.stop()
                }
                return
            }
            localSpeechTask = Task { [weak self] in
                for await update in stream {
                    guard let self, !Task.isCancelled else { break }
                    self.applyLocalTranscriptUpdate(update)
                }
            }
        } catch {
            guard listeningEpoch == epoch else { return }
            isListening = false
            showBanner(.error, "Local speech error: \(error.localizedDescription)", actionLabel: "Permissions")
        }
    }

    private func appendLiveTranscript(text: String, isInterim: Bool) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        let speaker: TranscriptSpeaker = settings.audioSourceMode == .microphoneOnly ? .candidate : .interviewer

        if let lastIndex = transcriptSegments.indices.last,
           !transcriptSegments[lastIndex].isFinal,
           transcriptSegments[lastIndex].speaker == speaker {
            transcriptSegments[lastIndex].text = cleaned
            transcriptSegments[lastIndex].isFinal = !isInterim
        } else {
            transcriptSegments.append(
                TranscriptSegment(
                    speaker: speaker,
                    text: cleaned,
                    timestamp: Date(),
                    isFinal: !isInterim
                )
            )
            if transcriptSegments.count > 60 {
                transcriptSegments.removeFirst(transcriptSegments.count - 60)
            }
        }
    }

    private func applyLocalTranscriptUpdate(_ update: TranscriptUpdate) {
        let cleaned = update.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        audioMeter.update(level: 0.45)

        if let idx = transcriptSegments.firstIndex(where: { $0.id == update.segmentID }) {
            transcriptSegments[idx].text = cleaned
            transcriptSegments[idx].isFinal = update.isFinal
        } else {
            transcriptSegments.append(
                TranscriptSegment(
                    id: update.segmentID,
                    speaker: update.speaker,
                    text: cleaned,
                    timestamp: update.timestamp,
                    isFinal: update.isFinal
                )
            )
            if transcriptSegments.count > 60 {
                transcriptSegments.removeFirst(transcriptSegments.count - 60)
            }
        }

        if settings.autoSuggestOnQuestion,
           update.isFinal,
           update.speaker == .interviewer,
           cleaned.hasSuffix("?"),
           !isGeneratingAnswer {
            Task { await answerNow() }
        }
    }

    // MARK: - Tier-2 Reasoner Generation Actions (Epoch-Guarded, Safe Staging Consumption)

    public func answerDelegatedQuestion(_ delegated: DelegatedQuestion) async {
        guard let apiKey = effectiveAPIKey else {
            showBanner(.warning, "Add your Gemini API key in Settings to generate answers.", actionLabel: "Settings")
            return
        }

        requestEpoch &+= 1
        let epoch = requestEpoch

        var screenJPEG: Data?
        if delegated.needsScreenSnapshot && settings.visionTriggerMode != .off {
            screenJPEG = await resolveFreshHighResScreenJPEG()
            guard epoch == requestEpoch else { return }
        }

        let activeWindow = await resolveFreshActiveWindow()
        guard epoch == requestEpoch else { return }
        let clipboard = resolveClipboardForPrompt()
        let model = resolveReasonerModel(
            for: delegated.interviewMode,
            hasScreenAttachment: screenJPEG != nil,
            isDebug: false
        )
        let memoryContext = buildCurrentMemoryContext(for: delegated.interviewMode, activeQuery: delegated.question)
        let promptContext = effectivePromptContext(base: settings.context)
        let fallbacks = effectiveFallbackModelIDs(excluding: model.id)

        let request = core.promptBuilder.buildDelegatedReasonerRequest(
            backend: settings.apiBackend,
            delegated: delegated,
            transcript: transcriptSegments,
            context: promptContext,
            model: model,
            thinkingLevel: effectiveThinkingLevel(for: model),
            includeThoughts: settings.includeThoughts,
            temperature: settings.temperature,
            screenJPEG: screenJPEG,
            clipboard: clipboard,
            activeWindow: activeWindow,
            memoryContext: memoryContext,
            preset: activePresetProfile,
            fallbackModelIDs: fallbacks
        )

        startReasonerStream(
            request: request,
            apiKey: apiKey,
            displayQuestion: delegated.question,
            mode: delegated.interviewMode,
            attachedScreenCount: screenJPEG != nil ? 1 : 0,
            hasAudio: false,
            triggeredByObserver: true,
            isDebugRefinement: false,
            previousAnswerForDiff: nil
        )
    }

    public func answerNow() async {
        if let pending = pendingDelegatedQuestion {
            pendingDelegatedQuestion = nil
            await answerDelegatedQuestion(pending)
            return
        }

        guard let apiKey = effectiveAPIKey else {
            showBanner(.warning, "Add your Gemini API key in Settings first.", actionLabel: "Settings")
            return
        }

        requestEpoch &+= 1
        let epoch = requestEpoch
        let detected = core.promptBuilder.detectLatestQuestion(from: transcriptSegments)
        let activeWindow: ActiveWindowContext?
        if !stagedScreenshots.isEmpty {
            activeWindow = await resolveFreshActiveWindow()
            guard epoch == requestEpoch else { return }
        } else {
            activeWindow = settings.includeActiveWindowContext ? latestActiveWindow : nil
        }
        let clipboard = resolveClipboardForPrompt()
        let stagedSnapshot = stagedScreenshots
        let consumedIDs = Set(stagedSnapshot.map(\.id))
        let stagedJPEGs = stagedSnapshot.map(\.jpegData)

        let displayQuestion: String
        if let detected, !detected.isEmpty {
            displayQuestion = detected
        } else if let clip = clipboard?.text.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
            displayQuestion = "Clipboard: \(String(clip.prefix(90)))"
        } else if !stagedJPEGs.isEmpty {
            displayQuestion = "Solve staged screen prompt (\(stagedJPEGs.count) screenshot\(stagedJPEGs.count == 1 ? "" : "s"))"
        } else {
            displayQuestion = "Suggest the best response to the current discussion"
        }

        let mode = effectiveInterviewMode
        let model = resolveReasonerModel(
            for: mode,
            hasScreenAttachment: !stagedJPEGs.isEmpty,
            isDebug: false
        )
        let memoryContext = buildCurrentMemoryContext(for: mode, activeQuery: detected ?? displayQuestion)
        let promptContext = effectivePromptContext(base: settings.context)
        let fallbacks = effectiveFallbackModelIDs(excluding: model.id)

        let request = core.promptBuilder.buildRequest(
            backend: settings.apiBackend,
            question: detected,
            transcript: transcriptSegments,
            context: promptContext,
            model: model,
            thinkingLevel: effectiveThinkingLevel(for: model),
            includeThoughts: settings.includeThoughts,
            temperature: settings.temperature,
            screenJPEGs: stagedJPEGs,
            audioWAV: nil,
            clipboard: clipboard,
            activeWindow: activeWindow,
            memoryContext: memoryContext,
            preset: activePresetProfile,
            fallbackModelIDs: fallbacks
        )

        stagedScreenshots.removeAll { consumedIDs.contains($0.id) }

        startReasonerStream(
            request: request,
            apiKey: apiKey,
            displayQuestion: displayQuestion,
            mode: mode,
            attachedScreenCount: stagedJPEGs.count,
            hasAudio: false,
            triggeredByObserver: false,
            isDebugRefinement: false,
            previousAnswerForDiff: nil
        )
    }

    public func captureScreenAndSolve() async {
        guard let apiKey = effectiveAPIKey else {
            showBanner(.warning, "Add your Gemini API key in Settings to analyze your screen.", actionLabel: "Settings")
            return
        }

        requestEpoch &+= 1
        let epoch = requestEpoch

        let stagedSnapshot = stagedScreenshots
        let consumedIDs = Set(stagedSnapshot.map(\.id))
        var screenJPEGs = stagedSnapshot.map(\.jpegData)
        let shouldCaptureFresh = stagedSnapshot.isEmpty
            || Date().timeIntervalSince(stagedSnapshot.last?.capturedAt ?? .distantPast) > 2.0

        if shouldCaptureFresh {
            do {
                let fresh = try await platform.screenCapture.captureActiveDisplayJPEG(
                    maxWidth: 2048,
                    quality: 0.84
                )
                guard epoch == requestEpoch else { return }
                latestSingleShotReasonerJPEG = (fresh, Date())
                screenJPEGs.append(fresh)
            } catch {
                guard epoch == requestEpoch else { return }
                if screenJPEGs.isEmpty {
                    showBanner(.error, "Screen capture failed: \(error.localizedDescription)", actionLabel: "Permissions")
                    return
                }
            }
        }

        let activeWindow = await resolveFreshActiveWindow()
        guard epoch == requestEpoch else { return }
        // Remove ONLY the staged screenshots snapshotted before capture — never drop newly staged frames!
        stagedScreenshots.removeAll { consumedIDs.contains($0.id) }

        let detected = core.promptBuilder.detectLatestQuestion(from: transcriptSegments)
        let clipboard = resolveClipboardForPrompt()
        var screenContext = effectivePromptContext(base: settings.context)
        if screenContext.interviewMode == .general {
            screenContext.interviewMode = .screenAnalysis
        }

        let model = resolveReasonerModel(
            for: screenContext.interviewMode,
            hasScreenAttachment: true,
            isDebug: false
        )
        let questionText = detected ?? "Analyze the coding problem, diagram, or interview prompt visible on my screen and give the optimal solution."
        let memoryContext = buildCurrentMemoryContext(for: screenContext.interviewMode, activeQuery: questionText)
        let fallbacks = effectiveFallbackModelIDs(excluding: model.id)

        let request = core.promptBuilder.buildRequest(
            backend: settings.apiBackend,
            question: questionText,
            transcript: transcriptSegments,
            context: screenContext,
            model: model,
            thinkingLevel: effectiveThinkingLevel(for: model),
            includeThoughts: settings.includeThoughts,
            temperature: settings.temperature,
            screenJPEGs: screenJPEGs,
            audioWAV: nil,
            clipboard: clipboard,
            activeWindow: activeWindow,
            memoryContext: memoryContext,
            preset: activePresetProfile,
            fallbackModelIDs: fallbacks
        )

        let displayTitle: String
        if let detected {
            displayTitle = detected
        } else if screenJPEGs.count > 1 {
            displayTitle = "Multi-Screen Analysis (\(screenJPEGs.count) frames)"
        } else {
            displayTitle = "Screen Analysis & Solution"
        }

        startReasonerStream(
            request: request,
            apiKey: apiKey,
            displayQuestion: displayTitle,
            mode: screenContext.interviewMode,
            attachedScreenCount: screenJPEGs.count,
            hasAudio: false,
            triggeredByObserver: false,
            isDebugRefinement: false,
            previousAnswerForDiff: nil
        )
    }

    public func debugCurrentAnswerWithScreen(note: String? = nil) async {
        guard let previousAnswer = currentAnswer,
              !previousAnswer.answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            await captureScreenAndSolve()
            return
        }

        guard let apiKey = effectiveAPIKey else {
            showBanner(.warning, "Add your Gemini API key in Settings to debug your screen.", actionLabel: "Settings")
            return
        }

        requestEpoch &+= 1
        let epoch = requestEpoch

        let stagedSnapshot = stagedScreenshots
        let consumedIDs = Set(stagedSnapshot.map(\.id))
        var screenJPEGs = stagedSnapshot.map(\.jpegData)
        let shouldCaptureFresh = stagedSnapshot.isEmpty
            || Date().timeIntervalSince(stagedSnapshot.last?.capturedAt ?? .distantPast) > 1.5

        if shouldCaptureFresh {
            do {
                let fresh = try await platform.screenCapture.captureActiveDisplayJPEG(
                    maxWidth: 2048,
                    quality: 0.84
                )
                guard epoch == requestEpoch else { return }
                latestSingleShotReasonerJPEG = (fresh, Date())
                screenJPEGs.append(fresh)
            } catch {
                guard epoch == requestEpoch else { return }
                if screenJPEGs.isEmpty {
                    showBanner(.error, "Screen capture failed for Debug: \(error.localizedDescription)", actionLabel: "Permissions")
                    return
                }
            }
        }

        let activeWindow = await resolveFreshActiveWindow()
        guard epoch == requestEpoch else { return }
        stagedScreenshots.removeAll { consumedIDs.contains($0.id) }

        let clipboard = resolveClipboardForPrompt()
        let model = resolveReasonerModel(
            for: previousAnswer.mode,
            hasScreenAttachment: true,
            isDebug: true
        )
        let memoryContext = buildCurrentMemoryContext(for: previousAnswer.mode, activeQuery: note ?? previousAnswer.question)
        let promptContext = effectivePromptContext(base: settings.context)
        let fallbacks = effectiveFallbackModelIDs(excluding: model.id)

        let request = core.promptBuilder.buildDebugRefinementRequest(
            backend: settings.apiBackend,
            previousAnswer: previousAnswer,
            followUpNote: note,
            currentScreenJPEGs: screenJPEGs,
            transcript: transcriptSegments,
            context: promptContext,
            model: model,
            thinkingLevel: effectiveThinkingLevel(for: model),
            includeThoughts: settings.includeThoughts,
            temperature: settings.temperature,
            clipboard: clipboard,
            activeWindow: activeWindow,
            memoryContext: memoryContext,
            preset: activePresetProfile,
            fallbackModelIDs: fallbacks
        )

        let headline = note.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            ?? "Debug Fix: \(previousAnswer.question)"

        startReasonerStream(
            request: request,
            apiKey: apiKey,
            displayQuestion: headline,
            mode: previousAnswer.mode,
            attachedScreenCount: screenJPEGs.count,
            hasAudio: false,
            triggeredByObserver: false,
            isDebugRefinement: true,
            previousAnswerForDiff: previousAnswer
        )
    }

    public func askFromRecentAudio() async {
        guard let apiKey = effectiveAPIKey else {
            showBanner(.warning, "Add your Gemini API key in Settings first.", actionLabel: "Settings")
            return
        }

        requestEpoch &+= 1
        let epoch = requestEpoch

        let wavData: Data?
        switch settings.pipelineMode {
        case .liveObserver:
            wavData = await platform.rawAudioStream.recentAudioWAV(seconds: 20)
        case .classicLocalSpeech:
            wavData = await platform.localTranscription.recentAudioWAV(seconds: 20)
        }

        guard epoch == requestEpoch else { return }

        guard let wavData, !wavData.isEmpty else {
            showBanner(.info, "No recent audio buffered yet. Start listening (⌥⇧L) first.")
            return
        }

        let clipboard = resolveClipboardForPrompt()
        let activeWindow = settings.includeActiveWindowContext ? latestActiveWindow : nil
        let mode = effectiveInterviewMode
        let model = resolveReasonerModel(for: mode, hasScreenAttachment: false, isDebug: false)
        let prompt = "Listen closely to the attached recent interview audio clip and provide the crispest, strongest answer to what the interviewer just asked."
        let memoryContext = buildCurrentMemoryContext(for: mode, activeQuery: nil)
        let promptContext = effectivePromptContext(base: settings.context)
        let fallbacks = effectiveFallbackModelIDs(excluding: model.id)

        let request = core.promptBuilder.buildRequest(
            backend: settings.apiBackend,
            question: prompt,
            transcript: transcriptSegments,
            context: promptContext,
            model: model,
            thinkingLevel: effectiveThinkingLevel(for: model),
            includeThoughts: settings.includeThoughts,
            temperature: settings.temperature,
            screenJPEGs: [],
            audioWAV: wavData,
            clipboard: clipboard,
            activeWindow: activeWindow,
            memoryContext: memoryContext,
            preset: activePresetProfile,
            fallbackModelIDs: fallbacks
        )

        startReasonerStream(
            request: request,
            apiKey: apiKey,
            displayQuestion: "Answer from Last 20s Audio",
            mode: mode,
            attachedScreenCount: 0,
            hasAudio: true,
            triggeredByObserver: false,
            isDebugRefinement: false,
            previousAnswerForDiff: nil
        )
    }

    public func submitQuickQuestion(_ rawQuestion: String? = nil, forceStandalone: Bool = false) async {
        let text = (rawQuestion ?? quickQuestionInput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        guard let apiKey = effectiveAPIKey else {
            showBanner(.warning, "Add your Gemini API key in Settings first.", actionLabel: "Settings")
            return
        }

        requestEpoch &+= 1
        let epoch = requestEpoch
        let activeWindow: ActiveWindowContext?
        if !stagedScreenshots.isEmpty {
            activeWindow = await resolveFreshActiveWindow()
            guard epoch == requestEpoch else { return }
        } else {
            activeWindow = settings.includeActiveWindowContext ? latestActiveWindow : nil
        }

        quickQuestionInput = ""
        isQuickAskFocused = false

        let clipboard = resolveClipboardForPrompt()
        let stagedSnapshot = stagedScreenshots
        let consumedIDs = Set(stagedSnapshot.map(\.id))
        let stagedJPEGs = stagedSnapshot.map(\.jpegData)

        if !forceStandalone,
           let previous = currentAnswer,
           !previous.answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let model = resolveReasonerModel(
                for: previous.mode,
                hasScreenAttachment: !stagedJPEGs.isEmpty,
                isDebug: false
            )
            let memoryContext = buildCurrentMemoryContext(for: previous.mode, activeQuery: text)
            let promptContext = effectivePromptContext(base: settings.context)
            let fallbacks = effectiveFallbackModelIDs(excluding: model.id)
            let request = core.promptBuilder.buildFollowUpRequest(
                backend: settings.apiBackend,
                previousAnswer: previous,
                followUpPrompt: text,
                transcript: transcriptSegments,
                context: promptContext,
                model: model,
                thinkingLevel: effectiveThinkingLevel(for: model),
                includeThoughts: settings.includeThoughts,
                temperature: settings.temperature,
                screenJPEGs: stagedJPEGs,
                clipboard: clipboard,
                activeWindow: activeWindow,
                memoryContext: memoryContext,
                preset: activePresetProfile,
                fallbackModelIDs: fallbacks
            )

            stagedScreenshots.removeAll { consumedIDs.contains($0.id) }

            startReasonerStream(
                request: request,
                apiKey: apiKey,
                displayQuestion: text,
                mode: previous.mode,
                attachedScreenCount: stagedJPEGs.count,
                hasAudio: false,
                triggeredByObserver: false,
                isDebugRefinement: false,
                previousAnswerForDiff: previous
            )
            return
        }

        let mode = effectiveInterviewMode
        let model = resolveReasonerModel(
            for: mode,
            hasScreenAttachment: !stagedJPEGs.isEmpty,
            isDebug: false
        )
        let memoryContext = buildCurrentMemoryContext(for: mode, activeQuery: text)
        let promptContext = effectivePromptContext(base: settings.context)
        let fallbacks = effectiveFallbackModelIDs(excluding: model.id)
        let request = core.promptBuilder.buildRequest(
            backend: settings.apiBackend,
            question: text,
            transcript: transcriptSegments,
            context: promptContext,
            model: model,
            thinkingLevel: effectiveThinkingLevel(for: model),
            includeThoughts: settings.includeThoughts,
            temperature: settings.temperature,
            screenJPEGs: stagedJPEGs,
            audioWAV: nil,
            clipboard: clipboard,
            activeWindow: activeWindow,
            memoryContext: memoryContext,
            preset: activePresetProfile,
            fallbackModelIDs: fallbacks
        )

        stagedScreenshots.removeAll { consumedIDs.contains($0.id) }

        startReasonerStream(
            request: request,
            apiKey: apiKey,
            displayQuestion: text,
            mode: mode,
            attachedScreenCount: stagedJPEGs.count,
            hasAudio: false,
            triggeredByObserver: false,
            isDebugRefinement: false,
            previousAnswerForDiff: nil
        )
    }

    public func applyRefinementPreset(_ preset: RefinementPreset) async {
        if preset.requiresFreshScreen || preset == .debugScreen {
            await debugCurrentAnswerWithScreen(note: nil)
        } else {
            await submitQuickQuestion(preset.promptText, forceStandalone: false)
        }
    }

    public func applyPresetQuickChip(_ chip: PresetQuickChip) async {
        if chip.isDebugAction || chip.requiresFreshScreen {
            await debugCurrentAnswerWithScreen(note: chip.promptText)
        } else {
            await submitQuickQuestion(chip.promptText, forceStandalone: false)
        }
    }

    public func cancelActiveGeneration() {
        requestEpoch &+= 1
        activeGenerationID = nil
        suppressedAutoExpandGenerationID = nil
        generationTask?.cancel()
        generationTask = nil
        isGeneratingAnswer = false
        for idx in answers.indices where answers[idx].isStreaming {
            answers[idx].isStreaming = false
        }
        if operatingMode == .interview {
            if ambientStage == .whisper && activeWhisper?.isFromTier2Stream == true {
                dismissWhisperToDormant()
            } else {
                scheduleAmbientIdleTimersIfAppropriate()
            }
        }
    }

    public func clearCurrentAnswer() {
        cancelActiveGeneration()
        pendingDelegatedQuestion = nil
        generationError = nil
        isShowingCodeDiff = false
        answers.removeAll()
        selectedAnswerID = nil
        if operatingMode == .interview && ambientStage == .whisper && activeWhisper?.isFromTier2Stream == true {
            dismissWhisperToDormant()
        } else if !isPreviewMode && !isCompactPillMode && ambientStage == .expanded {
            platform.windowController.setLayoutPreset(.standardHUD)
        }
    }

    public func clearTranscript() {
        transcriptSegments.removeAll()
    }

    public func toggleAttachLatestClipboard() {
        if attachedClipboard != nil {
            attachedClipboard = nil
        } else {
            attachedClipboard = latestClipboard
        }
    }

    public func dismissBanner() {
        statusBanner = nil
    }

    public func handleBannerAction() {
        guard let label = statusBanner?.actionLabel else { return }
        if label == "Settings" {
            openDrawer(.settings)
        } else if label == "Permissions" {
            openDrawer(.stealth)
        }
        statusBanner = nil
    }

    private func resolveClipboardForPrompt() -> ClipboardContext? {
        if let attached = attachedClipboard {
            attachedClipboard = nil
            return attached
        }
        guard settings.includeClipboardContext else { return nil }
        return latestClipboard
    }

    /// Refreshes the active external window/browser tab title right before prompt construction
    /// so same-app tab switches (e.g. Chrome Meet -> Colab / Google Docs / CoderPad) are never stale.
    private func resolveFreshActiveWindow() async -> ActiveWindowContext? {
        guard settings.includeActiveWindowContext else { return nil }
        if !isPreviewMode, let fresh = await platform.contextMonitor.currentActiveWindow() {
            latestActiveWindow = fresh
            return fresh
        }
        return latestActiveWindow
    }

    private func resolveFreshHighResScreenJPEG() async -> Data? {
        if let cached = latestSingleShotReasonerJPEG,
           Date().timeIntervalSince(cached.capturedAt) < 8.0 {
            return cached.data
        }
        if let fresh = try? await platform.screenCapture.captureActiveDisplayJPEG(
            maxWidth: 2048,
            quality: 0.84
        ) {
            latestSingleShotReasonerJPEG = (fresh, Date())
            return fresh
        }
        return nil
    }

    /// Single-layer SSE streaming with:
    /// - `activeGenerationID` stale-cancellation protection
    /// - 0ms first-token flush + ~28 Hz (35ms) coalesced struct updates
    /// - Single failover ladder handled inside `GeminiAPIClient` (zero double-failover amplification)
    private func startReasonerStream(
        request: GeminiRequest,
        apiKey: String,
        displayQuestion: String,
        mode: InterviewMode,
        attachedScreenCount: Int,
        hasAudio: Bool,
        triggeredByObserver: Bool,
        isDebugRefinement: Bool,
        previousAnswerForDiff: SuggestedAnswer?
    ) {
        cancelGhostDimTimer()
        cancelAutoRecedeTimer()
        cancelWhisperTTLTimer()
        wakeFromGhostDim(rescheduleTimers: false)
        generationTask?.cancel()

        // Mark any previously streaming answer as stopped before spawning the new stream
        for idx in answers.indices where answers[idx].isStreaming {
            answers[idx].isStreaming = false
        }

        generationError = nil
        isGeneratingAnswer = true
        suppressedAutoExpandGenerationID = nil
        isThoughtsExpanded = false
        isShowingCodeDiff = false

        if operatingMode == .interview {
            switch settings.ambient.presenceStyle {
            case .ambientWhisperFirst:
                if ambientStage == .expanded && !isCompactPillMode {
                    activeWhisper = nil
                    whisperProgress = 0.0
                    if !isPreviewMode {
                        platform.windowController.setLayoutPreset(.standardHUD, animated: true)
                    }
                } else if isDebugRefinement && settings.ambient.autoExpandOnCodeOrDiff {
                    isCompactPillMode = false
                    ambientStage = .expanded
                    activeWhisper = nil
                    whisperProgress = 0.0
                    if !isPreviewMode {
                        platform.windowController.setLayoutPreset(.standardHUD, animated: true)
                    }
                } else {
                    isCompactPillMode = false
                    ambientStage = .whisper
                    activeWhisper = AmbientWhisper(
                        headline: "Thinking…",
                        detail: displayQuestion,
                        category: .leadHook,
                        ttlSeconds: 14.0,
                        isFromTier2Stream: true
                    )
                    whisperProgress = 1.0
                    if !isPreviewMode {
                        platform.windowController.setLayoutPreset(.ambientWhisper, animated: true)
                    }
                }

            case .ambientAutoExpand, .classicHUD:
                expandFromCompactPillIfNeeded()
                ambientStage = .expanded
                activeWhisper = nil
                whisperProgress = 0.0
                if !isPreviewMode {
                    platform.windowController.setLayoutPreset(.standardHUD, animated: true)
                }
            }
        } else {
            expandFromCompactPillIfNeeded()
            ambientStage = .expanded
            activeWhisper = nil
            whisperProgress = 0.0
            if !isPreviewMode {
                platform.windowController.setLayoutPreset(.standardHUD)
            }
        }

        let answer = SuggestedAnswer(
            question: displayQuestion,
            answerText: "",
            thoughtSummary: "",
            modelID: request.modelID,
            mode: mode,
            createdAt: Date(),
            isStreaming: true,
            latencyMs: nil,
            usage: nil,
            hasScreenAttachment: attachedScreenCount > 0,
            hasAudioAttachment: hasAudio,
            triggeredByObserver: triggeredByObserver,
            fallbackNotice: nil,
            attachedScreenCount: attachedScreenCount,
            isDebugRefinement: isDebugRefinement,
            codeDiffLines: [],
            interactionID: nil
        )
        let answerID = answer.id
        activeGenerationID = answerID
        answers.insert(answer, at: 0)
        if answers.count > 20 {
            answers.removeLast(answers.count - 20)
        }
        selectedAnswerID = answerID

        let startedAt = Date()
        let requestedModelID = request.modelID
        let targetSessionID = activeSession?.id
        let priorCodeForDiff = previousAnswerForDiff.flatMap {
            core.promptBuilder.extractPrimaryCodeBlock(from: $0.answerText)
        }
        let resolvedRequest = resolveInteractionsCacheRequest(
            request,
            previousAnswerForDiff: previousAnswerForDiff
        )
        let resolvedContextHash = Self.systemContextHash(for: resolvedRequest.systemInstruction)

        generationTask = Task { [weak self] in
            guard let self else { return }

            let clock = ContinuousClock()
            var lastFlushInstant = clock.now
            var recordedFirstToken = false
            var pendingText = ""
            var pendingThoughts = ""
            var pendingUsage: GeminiUsage?
            var pendingFallbackNotice: String?
            var pendingLatencyMs: Int?
            var pendingInteractionID: String?

            @MainActor
            func flushBufferedUpdates(markCompleted: Bool) {
                guard let idx = self.answers.firstIndex(where: { $0.id == answerID }) else { return }
                var updated = self.answers[idx]
                var mutated = false

                if !pendingText.isEmpty {
                    updated.answerText += pendingText
                    pendingText.removeAll(keepingCapacity: true)
                    mutated = true
                }
                if !pendingThoughts.isEmpty {
                    updated.thoughtSummary += pendingThoughts
                    pendingThoughts.removeAll(keepingCapacity: true)
                    mutated = true
                }
                if let usage = pendingUsage {
                    updated.usage = usage
                    self.lastPromptTokenCount = usage.promptTokenCount
                    self.lastCachedTokenCount = usage.cachedContentTokenCount
                    pendingUsage = nil
                    mutated = true
                }
                if let fallback = pendingFallbackNotice {
                    updated.fallbackNotice = fallback
                    pendingFallbackNotice = nil
                    mutated = true
                }
                if let latency = pendingLatencyMs, updated.latencyMs == nil {
                    updated.latencyMs = latency
                    pendingLatencyMs = nil
                    mutated = true
                }
                if markCompleted {
                    updated.isStreaming = false
                    // Only commit `interactionID` upon clean stream completion so cancelled
                    // or mid-stream failed responses are never chained by follow-ups.
                    if let interactionID = pendingInteractionID, !interactionID.isEmpty {
                        updated.interactionID = interactionID
                        updated.interactionContextHash = resolvedContextHash
                        pendingInteractionID = nil
                    }
                    if updated.latencyMs == nil {
                        updated.latencyMs = Int(Date().timeIntervalSince(startedAt) * 1000)
                    }
                    if let priorCode = priorCodeForDiff,
                       let newCode = self.core.promptBuilder.extractPrimaryCodeBlock(from: updated.answerText) {
                        let diff = self.core.promptBuilder.computeCodeDiff(oldCode: priorCode, newCode: newCode)
                        if diff.contains(where: { $0.kind != .unchanged }) {
                            updated.codeDiffLines = diff
                        }
                    }
                    mutated = true
                }

                if mutated {
                    self.answers[idx] = updated

                    // Progressive Tier-2 Ambient Reveal (`.ambientWhisperFirst`)
                    if self.operatingMode == .interview,
                       self.ambientStage == .whisper,
                       self.activeGenerationID == answerID {
                        if self.settings.ambient.autoExpandOnCodeOrDiff
                            && self.suppressedAutoExpandGenerationID != answerID
                            && (isDebugRefinement || self.core.promptBuilder.containsCodeFence(updated.answerText)) {
                            self.ambientStage = .expanded
                            self.activeWhisper = nil
                            self.whisperProgress = 0.0
                            self.cancelWhisperTTLTimer()
                            if !self.isPreviewMode {
                                self.platform.windowController.setLayoutPreset(.standardHUD, animated: true)
                            }
                        } else if let lead = self.core.promptBuilder.extractLeadWhisper(
                            from: updated.answerText,
                            mode: mode,
                            preset: self.activePresetProfile
                        ) {
                            self.activeWhisper = lead
                            self.whisperProgress = 1.0
                        } else if markCompleted,
                                  !updated.answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            self.activeWhisper = Self.fallbackLeadWhisper(from: updated.answerText, mode: mode)
                            self.whisperProgress = 1.0
                        }
                    }
                }
                lastFlushInstant = clock.now
            }

            do {
                let stream = self.core.geminiClient.streamGenerateContent(resolvedRequest, apiKey: apiKey)
                for try await chunk in stream {
                    if Task.isCancelled {
                        if let idx = self.answers.firstIndex(where: { $0.id == answerID }) {
                            self.answers[idx].isStreaming = false
                        }
                        return
                    }

                    if let interactionID = chunk.interactionID, !interactionID.isEmpty {
                        pendingInteractionID = interactionID
                    }

                    if let servedVersion = chunk.modelVersion,
                       !servedVersion.isEmpty,
                       !Self.modelVersionMatchesRequested(servedVersion, requested: requestedModelID) {
                        let cleanServed = servedVersion.hasPrefix("models/")
                            ? String(servedVersion.dropFirst("models/".count))
                            : servedVersion
                        pendingFallbackNotice = "Fallback: \(cleanServed)"
                    }

                    let isFirstToken = !recordedFirstToken && (!chunk.textDelta.isEmpty || !chunk.thoughtDelta.isEmpty)
                    if isFirstToken {
                        recordedFirstToken = true
                        pendingLatencyMs = Int(Date().timeIntervalSince(startedAt) * 1000)
                    }

                    if !chunk.textDelta.isEmpty {
                        pendingText += chunk.textDelta
                    }
                    if !chunk.thoughtDelta.isEmpty {
                        pendingThoughts += chunk.thoughtDelta
                    }
                    if let usage = chunk.usage {
                        pendingUsage = usage
                    }

                    // Immediate flush on very first token (0ms TTFT), then coalesce at ~28 Hz (35ms)
                    if isFirstToken || clock.now - lastFlushInstant >= .milliseconds(35) {
                        flushBufferedUpdates(markCompleted: false)
                    }
                }

                if Task.isCancelled {
                    if let idx = self.answers.firstIndex(where: { $0.id == answerID }) {
                        self.answers[idx].isStreaming = false
                    }
                    return
                }

                flushBufferedUpdates(markCompleted: true)

                guard self.activeGenerationID == answerID else { return }
                self.isGeneratingAnswer = false

                if self.operatingMode == .interview {
                    if self.ambientStage == .whisper, let whisper = self.activeWhisper {
                        self.startWhisperTTLTimer(totalSeconds: whisper.ttlSeconds)
                        self.scheduleGhostDimTimer()
                    } else {
                        self.scheduleAmbientIdleTimersIfAppropriate()
                    }
                }

                if let finishedAnswer = self.answers.first(where: { $0.id == answerID }),
                   !finishedAnswer.answerText.isEmpty {
                    self.scheduleAsyncLiveMemoryUpdate(
                        latestAnswer: finishedAnswer,
                        targetSessionID: targetSessionID
                    )
                }
            } catch {
                if let idx = self.answers.firstIndex(where: { $0.id == answerID }) {
                    self.answers[idx].isStreaming = false
                }
                if Task.isCancelled {
                    return
                }
                guard self.activeGenerationID == answerID else { return }
                self.generationError = error.localizedDescription
                self.isGeneratingAnswer = false
                if self.operatingMode == .interview {
                    if self.ambientStage == .whisper {
                        self.ambientStage = .expanded
                        self.activeWhisper = nil
                        if !self.isPreviewMode {
                            self.platform.windowController.setLayoutPreset(.standardHUD, animated: true)
                        }
                    }
                    self.scheduleAmbientIdleTimersIfAppropriate()
                }
            }
        }
    }

    // MARK: - Gemini 4 KV-Cache Prefix Warm-Up & Interaction Chaining

    /// Gemini 4 `/v1beta/interactions` begins returning KV-cache hits once the shared prefix
    /// crosses ~2,560 tokens (`2048 + 512`). Skip background warm-up when the locked static
    /// system preamble is shorter (e.g. `.leetcode` with Global Memory disabled) to avoid an
    /// unproductive warm-up call, while still routing live turns through `/v1beta/interactions`
    /// so multi-turn follow-ups and screenshot-heavy turns hit KV cache once above threshold.
    public static let minimumPrefixWarmUpEstimatedTokens = 2_400

    /// Silently prefills the locked static system preamble (rubric + custom instructions +
    /// Global Memory + Active Prep Brief) via `/v1beta/interactions` upon entering Interview Mode
    /// so the very first live interview question hits warm TPU KV-cache prefix affinity.
    public func scheduleReasonerPrefixWarmUp() {
        guard settings.enablePrefixCachePrefill,
              enableAutomaticPrefixWarmUp,
              !isPreviewMode,
              operatingMode == .interview,
              settings.apiBackend == .geminiDeveloper,
              let apiKey = effectiveAPIKey else {
            return
        }

        let mode = effectiveInterviewMode
        let model = resolveReasonerModel(for: mode, hasScreenAttachment: false, isDebug: false)
        guard GeminiModel.isSupportedGemini4OrNewer(model.id) else { return }

        let memoryContext = buildCurrentMemoryContext(for: mode, activeQuery: nil)
        let promptContext = effectivePromptContext(base: settings.context)
        let templateRequest = core.promptBuilder.buildRequest(
            backend: settings.apiBackend,
            question: "Interview session initialized.",
            transcript: [],
            context: promptContext,
            model: model,
            thinkingLevel: .low,
            includeThoughts: false,
            temperature: settings.temperature,
            screenJPEGs: [],
            audioWAV: nil,
            clipboard: nil,
            activeWindow: nil,
            memoryContext: memoryContext,
            preset: activePresetProfile,
            fallbackModelIDs: []
        )

        guard let staticSystem = templateRequest.systemInstruction?.trimmingCharacters(in: .whitespacesAndNewlines),
              !staticSystem.isEmpty,
              MemoryBudgeter.estimateTokens(for: staticSystem) >= Self.minimumPrefixWarmUpEstimatedTokens else {
            return
        }

        if let existing = prefillAnchor,
           Self.modelVersionMatchesRequested(existing.modelID, requested: model.id),
           existing.systemInstruction == staticSystem {
            isPrefixCacheWarmed = true
            return
        }

        prefillWarmUpEpoch &+= 1
        let epoch = prefillWarmUpEpoch
        prefillWarmUpTask?.cancel()
        isPrefixCacheWarmed = false

        let warmUpRequest = GeminiRequest(
            backend: settings.apiBackend,
            modelID: model.id,
            systemInstruction: staticSystem,
            messages: [
                GeminiMessage(
                    role: .user,
                    text: "Interview session initialized. Acknowledge readiness in one word: OK."
                ),
            ],
            temperature: 0.0,
            maxOutputTokens: 128,
            thinkingLevel: .low,
            includeThoughts: false,
            fallbackModelIDs: [],
            previousInteractionID: nil,
            preferInteractionsAPI: true
        )

        let client = core.geminiClient
        prefillWarmUpTask = Task { [weak self] in
            guard let response = try? await client.generateContent(warmUpRequest, apiKey: apiKey),
                  !Task.isCancelled else {
                return
            }
            guard let interactionID = response.interactionID?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !interactionID.isEmpty else {
                return
            }
            await MainActor.run { [weak self] in
                guard let self,
                      self.operatingMode == .interview,
                      self.prefillWarmUpEpoch == epoch else {
                    return
                }
                self.prefillAnchor = (
                    modelID: model.id,
                    systemInstruction: staticSystem,
                    interactionID: interactionID
                )
                self.isPrefixCacheWarmed = true
            }
        }
    }

    private func invalidatePrefixCacheAnchor() {
        prefillWarmUpEpoch &+= 1
        prefillWarmUpTask?.cancel()
        prefillWarmUpTask = nil
        prefillAnchor = nil
        isPrefixCacheWarmed = false
        // Clear server-side interaction anchors on historical answers so mode transitions,
        // preset switches (e.g. System Design -> LeetCode), or CV/memory/API-key edits can
        // never chain onto stale server-side KV state.
        for idx in answers.indices {
            if answers[idx].interactionID != nil || answers[idx].interactionContextHash != nil {
                answers[idx].interactionID = nil
                answers[idx].interactionContextHash = nil
            }
        }
    }

    private func resolveInteractionsCacheRequest(
        _ request: GeminiRequest,
        previousAnswerForDiff: SuggestedAnswer?
    ) -> GeminiRequest {
        let useInteractions = settings.enablePrefixCachePrefill
            && request.backend == .geminiDeveloper
            && request.responseJsonSchema == nil
            && request.responseMimeType == nil
            && GeminiModel.isSupportedGemini4OrNewer(request.modelID)

        guard useInteractions else {
            return request
        }

        var previousInteractionID = request.previousInteractionID
        var historyAnchored = request.historyAnchoredByPreviousInteraction
        let requestContextHash = Self.systemContextHash(for: request.systemInstruction)

        if previousInteractionID == nil {
            // 1. Follow-up / Debug refinement: chain directly onto the prior answer's interaction
            // ONLY when served by the same model AND matching the exact current systemInstruction hash
            // so BOTH system preamble AND Turn-1 Q+A stay KV-cached without cross-preset/memory leaks.
            if let prev = previousAnswerForDiff,
               let prevID = prev.interactionID?.trimmingCharacters(in: .whitespacesAndNewlines),
               !prevID.isEmpty,
               prev.fallbackNotice == nil,
               prev.interactionContextHash == requestContextHash,
               Self.modelVersionMatchesRequested(prev.modelID, requested: request.modelID) {
                previousInteractionID = prevID
                historyAnchored = true
            } else if let anchor = prefillAnchor,
                      Self.modelVersionMatchesRequested(anchor.modelID, requested: request.modelID),
                      let systemText = request.systemInstruction?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !systemText.isEmpty,
                      systemText == anchor.systemInstruction || systemText.hasPrefix(anchor.systemInstruction) {
                // 2. Fresh question: branch from the clean warm-up anchor for instant Turn-1 KV-cache hit
                // without carrying over prior unrelated Q&A history.
                previousInteractionID = anchor.interactionID
                historyAnchored = false
            }
        }

        return request.withInteractionsCache(
            previousInteractionID: previousInteractionID,
            preferInteractionsAPI: true,
            historyAnchoredByPreviousInteraction: historyAnchored
        )
    }

    private static func systemContextHash(for systemInstruction: String?) -> String {
        let normalized = (systemInstruction ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let digest = SHA256.hash(data: Data(normalized.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func modelVersionMatchesRequested(_ served: String, requested: String) -> Bool {
        let s = GeminiModel.canonicalModelID(served).lowercased()
        let r = GeminiModel.canonicalModelID(requested).lowercased()
        if s == r {
            return true
        }
        // Google's endpoints report `gemini-helium` as the served version for `gemini-4-helium`.
        if (s == "gemini-helium" && r == "gemini-4-helium")
            || (s == "gemini-4-helium" && r == "gemini-helium") {
            return true
        }
        // Only treat a `-<qualifier>` suffix as matching when it is a version/preview tag
        // (e.g. `-001`, `-preview-05`, `-exp`, `-latest`), never a distinct tier (`-lite`, `-pro`, `-flash`, `-live`).
        return matchesVersionQualifiedSuffix(longer: s, shorter: r)
            || matchesVersionQualifiedSuffix(longer: r, shorter: s)
    }

    private static func matchesVersionQualifiedSuffix(longer: String, shorter: String) -> Bool {
        guard !shorter.isEmpty, longer.hasPrefix(shorter + "-") else {
            return false
        }
        let suffix = String(longer.dropFirst(shorter.count + 1))
        guard let first = suffix.first else { return false }
        if let ascii = first.asciiValue, ascii >= 48 && ascii <= 57 {
            return true // e.g., -001, -20260401
        }
        let allowedQualifierPrefixes = ["preview", "exp", "latest", "rc", "beta", "alpha"]
        return allowedQualifierPrefixes.contains { prefix in
            suffix == prefix || suffix.hasPrefix(prefix + "-") || suffix.hasPrefix(prefix + ".")
        }
    }

    private static func compactModeLabel(_ mode: InterviewMode) -> String {
        switch mode {
        case .general: return "General"
        case .coding: return "Coding"
        case .systemDesign: return "SysDesign"
        case .behavioral: return "Behavioral"
        case .screenAnalysis: return "Screen"
        }
    }

    // MARK: - Stealth Audit & Permissions

    public func runStealthAudit(includeVisualCaptureTest: Bool, force: Bool = false) async {
        guard force || !isRunningStealthAudit else { return }
        if force {
            stealthAuditEpoch &+= 1
        }
        let epoch = stealthAuditEpoch
        let startingMode = operatingMode
        isRunningStealthAudit = true
        defer {
            if stealthAuditEpoch == epoch {
                isRunningStealthAudit = false
            }
        }
        platform.windowGuard.enforceAllWindows()
        let report = await platform.windowGuard.runSelfAudit(
            includeVisualCaptureTest: includeVisualCaptureTest
        )
        guard !Task.isCancelled, stealthAuditEpoch == epoch, operatingMode == startingMode else { return }
        stealthAuditReport = report
        refreshPermissions()
    }

    public func refreshPermissions() {
        permissions = platform.permissions.currentStatus()
    }

    public func requestMicrophonePermission() async {
        _ = await platform.permissions.requestMicrophone()
        refreshPermissions()
    }

    public func requestSpeechPermission() async {
        _ = await platform.permissions.requestSpeechRecognition()
        refreshPermissions()
    }

    public func requestScreenRecordingPermission() {
        _ = platform.permissions.requestScreenRecording()
        refreshPermissions()
    }

    public func openPrivacySettings(for pane: PrivacySettingsPane) {
        platform.permissions.openSystemSettings(for: pane)
    }

    // MARK: - Clipboard Copy Helper

    public func copyToClipboard(_ text: String, feedbackID: String) {
        guard !isPreviewMode else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedFeedbackID = feedbackID
        copiedFeedbackTask?.cancel()
        copiedFeedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            if !Task.isCancelled {
                self?.copiedFeedbackID = nil
            }
        }
    }

    private func showBanner(_ kind: HUDStatusBanner.Kind, _ message: String, actionLabel: String? = nil) {
        statusBanner = HUDStatusBanner(kind: kind, message: message, actionLabel: actionLabel)
    }

    // MARK: - Realistic Preview Sample Factory (for `--render-preview` Visual QA)

    public static func makePreviewSample(
        activeDrawer: HUDDrawer = .none,
        memoryTab: MemoryDrawerTab = .prep,
        compactPillMode: Bool = false,
        showCodeDiff: Bool = false,
        operatingMode: AppOperatingMode = .interview,
        maintenanceTab: MaintenanceTab = .launch,
        preset: InterviewPresetKind = .leetcode,
        showExitGuard: Bool = false,
        ambientStage: AmbientHUDStage = .expanded,
        surfaceStyle: AmbientSurfaceStyle = .matteObsidian,
        sampleWhisper: AmbientWhisper? = nil,
        core: CoreServiceBundle? = nil,
        platform: PlatformServiceBundle? = nil
    ) -> InterviewSessionViewModel {
        let resolvedCore = core ?? CoreServiceFactory.makeDefault()
        let resolvedPlatform = platform ?? PlatformServiceFactory.makeDefault()
        let vm = InterviewSessionViewModel(core: resolvedCore, platform: resolvedPlatform, isPreviewMode: true)
        vm.operatingMode = operatingMode
        vm.selectedMaintenanceTab = maintenanceTab
        vm.isShowingExitGuard = showExitGuard

        let projectA = ProjectMemoryCard(
            name: "Multi-Region Idempotent Payment Ledger",
            role: "Staff Tech Lead",
            timeframe: "2024–2026",
            techStack: ["Go", "PostgreSQL", "Kafka", "Redis"],
            summary: "Led double-entry ledger & idempotency gateway serving 2.4M peak RPS across 3 active-active regions.",
            metrics: ["2.4M peak RPS", "p99 latency 3.8 ms", "99.995% availability"],
            architectureDecisions: ["Cell-based sharding by merchant_id", "Two-phase outbox for exactly-once settlement"],
            tags: ["payments", "idempotency", "distributed"]
        )
        let projectB = ProjectMemoryCard(
            name: "Adaptive Token-Bucket Rate Limiter",
            role: "Staff Engineer",
            timeframe: "2023–2024",
            techStack: ["Rust", "Envoy", "Redis Cluster"],
            summary: "Built local lease-batching token bucket eliminating hot-key Redis contention during flash traffic.",
            metrics: ["82% lower Redis CPU", "< 0.4ms p99 check"],
            architectureDecisions: ["50ms async gossip reconciliation", "Bounded worst-case burst drift"],
            tags: ["rate-limiting", "caching", "performance"]
        )

        let storyA = StoryMemoryCard(
            title: "Zero-Downtime Hot-Key Shard Split Under Black Friday Peak",
            themes: ["ownership", "incident", "scale"],
            situation: "Single top merchant exceeded 400k RPS causing shard saturation 3 hours before peak.",
            task: "Split hot merchant partition live without dropping in-flight payment authorizations.",
            action: "Implemented dual-write shadow ring + monotonic version fence, verified parity via live diff, cut over traffic in 5% increments.",
            result: "Zero failed charges, p99 dropped from 420ms to 4.1ms in 18 minutes.",
            metrics: ["0 dropped charges", "420ms → 4.1ms p99"],
            takeaway: "Design shard keys with composite salt from day 1 for mega-tenants."
        )

        let noteA = TechnicalNoteCard(
            topic: "LRU + Per-Key TTL Eviction",
            category: "Coding",
            keyPoints: ["HashMap + Doubly Linked List for O(1) get/put", "Use monotonic ContinuousClock to prevent NTP drift"],
            tradeoffs: ["Lazy expiry keeps get O(1); bounded k-probe cleanup on put prevents stale memory bloat"],
            tags: ["cache", "concurrency"]
        )

        let cvTextSample = "Staff Distributed Systems Engineer (8+ yrs Go/Rust/Swift). Architected multi-region idempotent payment ledger (2.4M RPS, p99 3.8ms) and adaptive local-lease token-bucket rate limiter (-82% Redis CPU). Led 6 engineers through zero-downtime Black Friday shard split."
        let researchDeckTextSample = "Speculative KV-Cache Quantization for Long-Context Serving (2026 Deck). Evaluated FP8 + 4-bit grouped KV quantization on 128K context benchmarks: 2.3x throughput gain at <0.2% perplexity delta across MMLU-Pro and LongBench. Led custom CUDA kernel fusion and online calibration ablation."

        let sampleDocs: [ContextDocumentRecord] = [
            ContextDocumentRecord(
                kind: .cvResume,
                title: "Alex Chen — Staff Engineer CV (2026)",
                filename: "Alex_Chen_Staff_CV_2026.pdf",
                contentHash: Self.sha256Hex(of: cvTextSample),
                extractedText: cvTextSample,
                summary: Self.summarizeDocumentText(cvTextSample),
                pageCount: 2,
                updatedAt: Date().addingTimeInterval(-86_400 * 3)
            ),
            ContextDocumentRecord(
                kind: .researchDeck,
                title: "Speculative KV-Cache Quantization Deck (v2)",
                filename: "KV_Cache_Quantization_DeepDive_v2.pdf",
                contentHash: Self.sha256Hex(of: researchDeckTextSample),
                extractedText: researchDeckTextSample,
                summary: Self.summarizeDocumentText(researchDeckTextSample),
                pageCount: 18,
                linkedProjectID: projectA.id,
                updatedAt: Date().addingTimeInterval(-3_600 * 5)
            ),
            ContextDocumentRecord(
                kind: .architectureDoc,
                title: "Multi-Region Payment Ledger RFC",
                filename: "Payment_Ledger_Cell_Architecture.md",
                contentHash: Self.sha256Hex(of: "Cell-based sharding by merchant_id with two-phase outbox settlement."),
                extractedText: "Cell-based sharding by merchant_id with two-phase outbox settlement and bounded 50ms cross-region reconciliation.",
                summary: "Cell-based sharding by merchant_id with two-phase outbox settlement and bounded 50ms cross-region reconciliation.",
                pageCount: nil,
                linkedProjectID: projectA.id,
                updatedAt: Date().addingTimeInterval(-86_400 * 9)
            ),
        ]

        vm.globalMemory = GlobalMemory(
            cvText: cvTextSample,
            cvSourceFilename: "Alex_Chen_Staff_CV_2026.pdf",
            coreTechStack: ["Go", "Rust", "Swift", "PostgreSQL", "Kafka", "Redis"],
            targetLevel: "L6 / Staff Engineer",
            projects: [projectA, projectB],
            stories: [storyA],
            technicalNotes: [noteA],
            permanentFacts: [
                "Always clarify monotonic vs wall-clock timestamps on TTL questions.",
                "Prefer Go or Swift for clean concurrency walkthroughs."
            ],
            documents: sampleDocs
        )

        vm.pendingDocumentCandidates = [
            MemoryPromotionCandidate(
                category: .project,
                title: "Speculative KV-Cache Quantization Serving Engine",
                proposedContent: "Built FP8 + 4-bit grouped KV quantization with fused CUDA kernels achieving 2.3x throughput at <0.2% perplexity delta on 128K context.",
                proposedMetrics: ["2.3x serving throughput", "<0.2% perplexity delta", "128K context"],
                proposedTags: ["inference", "quantization", "cuda"],
                rationale: "Extracted from KV_Cache_Quantization_DeepDive_v2.pdf — review before committing to Global Memory.",
                status: .pending
            ),
        ]

        let prepBrief = PrepBrief(
            topicCheatsheets: [
                TopicCheatsheet(
                    topic: "O(1) TTL-Aware LRU Cache & Concurrency",
                    keyAngles: [
                        "HashMap + Doubly Linked List with monotonic expiresAt",
                        "Sharded striped locks (16–64 buckets) because LRU get mutates pointers"
                    ],
                    pitfallsToAvoid: ["Using plain RWLock (get writes list pointers)", "Wall clock Date() susceptible to NTP jumps"],
                    suggestedMetricsOrNumbers: ["16–64 lock stripes", "k = 4 tail probes on put"]
                ),
                TopicCheatsheet(
                    topic: "Distributed Idempotency & Rate Limiting",
                    keyAngles: [
                        "Composite idempotency key (merchant_id + client_key) with atomic lock state",
                        "Local lease batching to insulate hot keys from Redis round-trips"
                    ],
                    pitfallsToAvoid: ["Unbounded in-memory retry caches"],
                    suggestedMetricsOrNumbers: ["2.4M RPS", "3.8ms p99", "50ms gossip window"]
                ),
            ],
            matchedProjectIDs: [projectA.id, projectB.id],
            matchedStoryIDs: [storyA.id],
            likelyQuestions: [
                "Design an O(1) LRU cache with per-key TTL and explain lock granularity.",
                "How do you prevent double-charging when a payment gateway times out mid-commit?"
            ],
            questionsToAsk: [
                "How does Stripe's core ledger team balance cell isolation vs cross-cell merchant transfers?"
            ],
            customPrepNotes: "Emphasize monotonic clocks and graceful degradation under hot-key skew.",
            modelID: "gemini-4-neon"
        )

        let liveLocal = LiveLocalMemory(
            candidateCommitments: [
                "Proposed HashMap + Doubly Linked List with O(1) lazy TTL eviction on get()",
                "Chose monotonic ContinuousClock (UInt64 ms) to avoid NTP drift",
                "Recommended 32-bucket striped locks over a single global RWLock"
            ],
            interviewerConstraints: [
                "Must evict exact-boundary timestamps (nowMs >= expiresAt)",
                "Must reclaim HashMap entry immediately so capacity stays exact",
                "Keep put() cleanup bounded O(1) amortized (no full-list scan)"
            ],
            qaTakeaways: [
                QATakeaway(
                    question: "O(1) LRU Cache with per-key TTL & test 4 fix",
                    keyAnswerPoint: "Fixed inclusive >= expiry check and cleared map[key] = nil on eviction.",
                    mode: .coding
                ),
                QATakeaway(
                    question: "Hot-key skew in multi-region rate limiter",
                    keyAnswerPoint: "Local burst leases + 50ms async gossip cap worst-case drift.",
                    mode: .systemDesign
                ),
            ],
            unsavedFactsMentioned: [
                "Mentioned reducing P99 tail latency on checkout webhooks from 190ms to 11ms via batching."
            ]
        )

        let promotions: [MemoryPromotionCandidate] = [
            MemoryPromotionCandidate(
                category: .project,
                targetCardID: projectA.id,
                title: "Enrich Payment Ledger with Webhook Batching Metric",
                proposedContent: "Added adaptive webhook delivery batching reducing P99 tail latency from 190ms to 11ms.",
                proposedMetrics: ["190ms → 11ms webhook p99"],
                proposedTags: ["webhooks", "latency"],
                rationale: "You cited this metric live; adding it keeps future rounds consistent.",
                status: .approved
            ),
            MemoryPromotionCandidate(
                category: .technicalNote,
                title: "Inclusive Expiry Boundary & Map Reclamation in TTL-LRU",
                proposedContent: "Always check nowMs >= expiresAt and explicitly clear map[key] = nil when unlinking expired nodes.",
                proposedTags: ["lru", "ttl", "bug-pattern"],
                rationale: "High-frequency coding edge case surfaced during Test 4 debugging.",
                status: .pending
            ),
            MemoryPromotionCandidate(
                category: .studyGap,
                title: "Hierarchical Timing Wheels vs Min-Heap for Active TTL",
                proposedContent: "Review O(1) Hashed Timing Wheel trade-offs for millions of concurrent short-lived timers.",
                proposedTags: ["timers", "systems"],
                rationale: "Follow-up depth area to review after the round (not promoted to Global CV).",
                status: .pending
            ),
        ]

        let sampleSession = InterviewSessionMemory(
            title: "Stripe — Staff Coding & Systems",
            companyName: "Stripe",
            roleTitle: "Staff Distributed Systems Engineer",
            roundMode: .coding,
            jobDescription: "Design resilient high-throughput API gateways, token-bucket rate limiters, and fault-tolerant storage pipelines.",
            status: memoryTab == .review ? .review : (memoryTab == .live ? .live : .prep),
            prepTopics: ["TTL LRU Cache", "Lock Striping", "Idempotent Ledger", "Hot-Key Rate Limiting"],
            prepBrief: prepBrief,
            liveMemory: liveLocal,
            promotionCandidates: promotions
        )

        let priorSession = InterviewSessionMemory(
            title: "Anthropic — Inference Systems",
            companyName: "Anthropic",
            roleTitle: "Staff Systems Engineer",
            roundMode: .systemDesign,
            status: .archived
        )

        vm.activeSession = sampleSession
        vm.sessionSummaries = [sampleSession.summary, priorSession.summary]

        let presetProfile = InterviewPresetProfile.builtIn(for: preset)
        vm.settings = AppSettings(
            apiBackend: .geminiDeveloper,
            pipelineMode: .liveObserver,
            selectedModelID: "gemini-4-hydrogen",
            screenAnalysisModelID: (preset == .systemDesign || preset == .researchDeepDive || preset == .quant) ? "gemini-4-carbon" : "gemini-4-neon",
            enableModeAwareModelRouting: true,
            fallbackModelChain: ["gemini-4-neon", "gemini-4-hydrogen", "gemini-4-carbon"],
            selectedPreset: preset,
            liveObserverModelID: "gemini-4-live",
            visionTriggerMode: .dynamicOnDemand,
            autoDelegateFromObserver: true,
            includeClipboardContext: true,
            includeActiveWindowContext: true,
            thinkingLevel: presetProfile.defaultThinkingLevel,
            includeThoughts: true,
            temperature: 0.35,
            audioSourceMode: .interviewerOnly,
            hudOpacity: 0.92,
            context: InterviewContext(
                roleTitle: sampleSession.roleTitle,
                companyName: sampleSession.companyName,
                resumeSummary: vm.globalMemory.cvText,
                jobDescription: sampleSession.jobDescription,
                customInstructions: "Lead with crisp complexity & trade-off bullets first, then concise production-grade code.",
                interviewMode: presetProfile.interviewMode,
                answerStyle: presetProfile.answerStyle
            )
        )

        vm.hasStoredAPIKey = true
        vm.apiKeyInput = "AQ.sample-key-for-visual-preview-only"
        vm.apiStatusMessage = "Connected (184 ms) — 3 curated Gemini 4+ reasoning & 1 live model ready."
        vm.isListening = true
        vm.liveSessionState = .ready
        vm.audioMeter.level = 0.68
        vm.latestActiveWindow = ActiveWindowContext(
            appName: "CoderPad",
            bundleIdentifier: "com.google.Chrome",
            windowTitle: "LRU Cache with O(1) TTL Eviction"
        )
        vm.latestClipboard = ClipboardContext(
            text: "func get(_ key: Int) -> Int // O(1) lazy TTL expiration",
            sourceAppName: "CoderPad"
        )

        if compactPillMode || showCodeDiff {
            vm.stagedScreenshots = [
                StagedScreenshot(
                    jpegData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
                    thumbnail: Self.makeSyntheticPreviewThumbnail(accent: NSColor(red: 0.42, green: 0.65, blue: 1.0, alpha: 1)),
                    capturedAt: Date().addingTimeInterval(-14)
                ),
                StagedScreenshot(
                    jpegData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
                    thumbnail: Self.makeSyntheticPreviewThumbnail(accent: NSColor(red: 0.22, green: 0.80, blue: 0.52, alpha: 1)),
                    capturedAt: Date().addingTimeInterval(-4)
                ),
            ]
        }

        vm.transcriptSegments = [
            TranscriptSegment(
                speaker: .interviewer,
                text: "Let's extend a standard O(1) LRU cache so each entry carries a per-key TTL in milliseconds.",
                timestamp: Date().addingTimeInterval(-28),
                isFinal: true
            ),
            TranscriptSegment(
                speaker: .candidate,
                text: "Should expired keys be reclaimed lazily on read/write, or also proactively to cap memory?",
                timestamp: Date().addingTimeInterval(-17),
                isFinal: true
            ),
            TranscriptSegment(
                speaker: .interviewer,
                text: "Start with O(1) lazy eviction on access plus bounded cleanup on put, and fix test 4.",
                timestamp: Date().addingTimeInterval(-6),
                isFinal: true
            ),
        ]

        let oldCode = """
        final class TTLLRUCache<Key: Hashable, Value> {
            private var map: [Key: Node] = [:]
            func get(_ key: Key, nowMs: UInt64) -> Value? {
                guard let node = map[key] else { return nil }
                if nowMs > node.expiresAt {
                    remove(node)
                    return nil
                }
                moveToHead(node)
                return node.value
            }
        }
        """

        let fixedCode = """
        final class TTLLRUCache<Key: Hashable, Value> {
            private var map: [Key: Node] = [:]
            func get(_ key: Key, nowMs: UInt64) -> Value? {
                guard let node = map[key] else { return nil }
                if nowMs >= node.expiresAt { // Fix: inclusive expiry boundary
                    remove(node)
                    map[key] = nil           // Fix: reclaim map entry immediately
                    return nil
                }
                moveToHead(node)
                return node.value
            }
        }
        """

        let sampleDiff = resolvedCore.promptBuilder.computeCodeDiff(oldCode: oldCode, newCode: fixedCode)

        let primaryAnswer = SuggestedAnswer(
            question: "Design an O(1) LRU Cache with per-key TTL expiration and fix boundary test 4",
            answerText: """
            **Lead:** Use an O(1) HashMap + Doubly Linked List with monotonic `expiresAt`, inclusive `>=` boundary check, and immediate map cleanup on expiry.

            ### What Changed
            - **Boundary fix**: Changed `nowMs > node.expiresAt` to `>=` so entries expiring at exact tick `T` evict immediately.
            - **Memory leak fix**: Cleared `map[key] = nil` during lazy eviction so stale nodes never pin capacity.

            ```swift
            \(fixedCode)
            ```
            """,
            thoughtSummary: "Test 4 failed at exact expiry tick (nowMs == expiresAt) and capacity check stayed inflated because remove(node) unlinked the list without clearing map[key].",
            modelID: "gemini-4-neon",
            mode: .coding,
            createdAt: Date().addingTimeInterval(-3),
            isStreaming: false,
            latencyMs: 312,
            usage: GeminiUsage(promptTokenCount: 842, candidatesTokenCount: 286, thoughtsTokenCount: 94, totalTokenCount: 1222),
            hasScreenAttachment: true,
            hasAudioAttachment: false,
            triggeredByObserver: true,
            fallbackNotice: nil,
            attachedScreenCount: 2,
            isDebugRefinement: true,
            codeDiffLines: sampleDiff
        )

        let priorAnswer = SuggestedAnswer(
            question: "How would you handle hot-key skew in a multi-region distributed rate limiter?",
            answerText: """
            **Lead:** Pair local gateway burst leases with async regional gossip so hot keys resolve in sub-millisecond memory without hammering Redis.
            - **Local burst leases**: Lease batches of `K` tokens from cell store to absorb hot-key spikes locally.
            - **Bounded over-admission**: Reconcile every 50–100ms; worst-case drift is capped at `regions × leaseSize`.
            """,
            modelID: "gemini-4-carbon",
            mode: .systemDesign,
            createdAt: Date().addingTimeInterval(-240),
            isStreaming: false,
            latencyMs: 194,
            usage: GeminiUsage(promptTokenCount: 510, candidatesTokenCount: 132, totalTokenCount: 642),
            hasScreenAttachment: false,
            hasAudioAttachment: false,
            triggeredByObserver: true
        )

        if preset == .systemDesign {
            vm.answers = [priorAnswer, primaryAnswer]
            vm.selectedAnswerID = priorAnswer.id
        } else {
            vm.answers = [primaryAnswer, priorAnswer]
            vm.selectedAnswerID = primaryAnswer.id
        }
        vm.isGeneratingAnswer = false
        vm.isTranscriptExpanded = false
        vm.isCompactPillMode = compactPillMode
        vm.isShowingCodeDiff = showCodeDiff
        vm.selectedMemoryTab = memoryTab
        vm.settings.ambient.surfaceStyle = surfaceStyle
        vm.ambientStage = ambientStage
        if let sampleWhisper {
            vm.activeWhisper = sampleWhisper
            vm.whisperProgress = 0.72
        } else if ambientStage == .whisper {
            vm.activeWhisper = AmbientWhisper(
                headline: "Check inclusive nowMs >= expiresAt and clear map[key] = nil on lazy eviction.",
                detail: "O(1) time · HashMap + Doubly Linked List · avoid wall-clock Date() drift",
                category: .edgeCase,
                ttlSeconds: 12.0,
                isFromTier2Stream: false
            )
            vm.whisperProgress = 0.72
        }

        vm.stealthAuditReport = StealthAuditReport(
            timestamp: Date(),
            activationPolicyIsAccessory: true,
            lsUIElementEnabled: true,
            windows: [
                WindowStealthSnapshot(
                    id: 4182,
                    title: "InterviewMate Stealth HUD",
                    windowClass: "StealthPanel",
                    nsSharingTypeRaw: 0,
                    cgSharingState: 0,
                    layer: 3,
                    isOnScreen: true,
                    isStealthCompliant: true
                ),
            ],
            allWindowsCompliant: true,
            visualCapturePassed: true,
            notes: [
                "Menu Bar Icon: Hidden (zero NSStatusItem footprint).",
                "NSApp activation policy is .accessory (hidden from Dock & Cmd+Tab).",
                "Mission Control hidden (.transient) and no WindowServer shadow (hasShadow == false).",
                "All 1 on-screen windows verified sharingType == .none and kCGWindowSharingState == 0.",
                "Visual ScreenCaptureKit proof confirmed HUD absent from screen-share frame."
            ]
        )

        vm.permissions = PermissionsSnapshot(
            screenRecording: .granted,
            systemAudio: .granted,
            microphone: .granted,
            speechRecognition: .granted
        )
        vm.connectedDisplays = [
            DisplayDescriptor(
                id: 1,
                name: "Built-in Retina Display",
                width: 1512,
                height: 982,
                scaleFactor: 2.0,
                isPrimary: true,
                isBuiltIn: true
            ),
            DisplayDescriptor(
                id: 2,
                name: "Studio Display",
                width: 2560,
                height: 1440,
                scaleFactor: 2.0,
                isPrimary: false,
                isBuiltIn: false
            ),
        ]

        vm.activeDrawer = activeDrawer
        return vm
    }

    private static func makeSyntheticPreviewThumbnail(accent: NSColor) -> NSImage {
        let size = NSSize(width: 88, height: 56)
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor(red: 0.07, green: 0.085, blue: 0.12, alpha: 1.0).setFill()
        NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: 5, yRadius: 5).fill()
        accent.withAlphaComponent(0.45).setFill()
        NSBezierPath(roundedRect: NSRect(x: 7, y: 40, width: 40, height: 5), xRadius: 2, yRadius: 2).fill()
        NSColor.white.withAlphaComponent(0.24).setFill()
        NSBezierPath(roundedRect: NSRect(x: 7, y: 30, width: 66, height: 4), xRadius: 2, yRadius: 2).fill()
        NSBezierPath(roundedRect: NSRect(x: 14, y: 21, width: 52, height: 4), xRadius: 2, yRadius: 2).fill()
        NSBezierPath(roundedRect: NSRect(x: 22, y: 12, width: 44, height: 4), xRadius: 2, yRadius: 2).fill()
        img.unlockFocus()
        return img
    }
}
