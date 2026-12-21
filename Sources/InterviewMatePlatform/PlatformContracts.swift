import AppKit
import Foundation
import InterviewMateCore
import SwiftUI

// MARK: - Platform Errors

public enum PlatformError: Error, LocalizedError, Sendable, Equatable {
    case screenCapturePermissionDenied
    case systemAudioPermissionDenied
    case microphonePermissionDenied
    case speechRecognitionPermissionDenied
    case speechRecognizerUnavailable(String)
    case audioCaptureFailed(String)
    case screenCaptureFailed(String)
    case hotKeyRegistrationFailed(Int32)
    case notImplemented(String)

    public var errorDescription: String? {
        switch self {
        case .screenCapturePermissionDenied:
            return "Screen Recording permission is required to capture screen snapshots."
        case .systemAudioPermissionDenied:
            return "System Audio Recording permission is required to hear the interviewer."
        case .microphonePermissionDenied:
            return "Microphone permission is required to transcribe your voice."
        case .speechRecognitionPermissionDenied:
            return "Speech Recognition permission is required for local transcription."
        case .speechRecognizerUnavailable(let locale):
            return "Speech recognizer is unavailable for locale '\(locale)'."
        case .audioCaptureFailed(let detail):
            return "Audio capture failed: \(detail)"
        case .screenCaptureFailed(let detail):
            return "Screen capture failed: \(detail)"
        case .hotKeyRegistrationFailed(let status):
            return "Failed to register global hotkey (OSStatus \(status))."
        case .notImplemented(let feature):
            return "\(feature) is not wired yet."
        }
    }
}

// MARK: - Stealth Window & Anti-Leak Guard Contracts

public struct WindowStealthSnapshot: Identifiable, Sendable, Equatable {
    public let id: Int
    public let title: String
    public let windowClass: String
    public let nsSharingTypeRaw: UInt
    public let cgSharingState: Int?
    public let layer: Int?
    public let isOnScreen: Bool
    public let isStealthCompliant: Bool

    public init(
        id: Int,
        title: String,
        windowClass: String,
        nsSharingTypeRaw: UInt,
        cgSharingState: Int?,
        layer: Int?,
        isOnScreen: Bool,
        isStealthCompliant: Bool
    ) {
        self.id = id
        self.title = title
        self.windowClass = windowClass
        self.nsSharingTypeRaw = nsSharingTypeRaw
        self.cgSharingState = cgSharingState
        self.layer = layer
        self.isOnScreen = isOnScreen
        self.isStealthCompliant = isStealthCompliant
    }
}

public struct StealthAuditReport: Sendable, Equatable {
    public let timestamp: Date
    public let activationPolicyIsAccessory: Bool
    public let lsUIElementEnabled: Bool
    public let windows: [WindowStealthSnapshot]
    public let allWindowsCompliant: Bool
    public let visualCapturePassed: Bool?
    public let notes: [String]

    public init(
        timestamp: Date = Date(),
        activationPolicyIsAccessory: Bool,
        lsUIElementEnabled: Bool,
        windows: [WindowStealthSnapshot],
        allWindowsCompliant: Bool,
        visualCapturePassed: Bool? = nil,
        notes: [String] = []
    ) {
        self.timestamp = timestamp
        self.activationPolicyIsAccessory = activationPolicyIsAccessory
        self.lsUIElementEnabled = lsUIElementEnabled
        self.windows = windows
        self.allWindowsCompliant = allWindowsCompliant
        self.visualCapturePassed = visualCapturePassed
        self.notes = notes
    }
}

public enum StealthPanelLevel: String, Codable, Sendable, CaseIterable {
    case floating
    case statusBar
}

public enum StealthAnchorPreset: String, Codable, Sendable, CaseIterable, Hashable {
    case topCenter
    case topRight
    case topLeft
    case bottomRight
    case center

    public var displayName: String {
        switch self {
        case .topCenter: return "Top Center (Camera)"
        case .topRight: return "Top Right"
        case .topLeft: return "Top Left"
        case .bottomRight: return "Bottom Right"
        case .center: return "Center"
        }
    }
}

public enum StealthLayoutPreset: String, Codable, Sendable, CaseIterable, Equatable, Hashable {
    case ambientDormant
    case ambientWhisper
    case compactPill
    case standardHUD
    case wideDiff

    public var displayName: String {
        switch self {
        case .ambientDormant: return "Dormant Capsule"
        case .ambientWhisper: return "Whisper Ribbon"
        case .compactPill: return "Compact Pill"
        case .standardHUD: return "Standard HUD"
        case .wideDiff: return "Wide Diff"
        }
    }
}

@MainActor
public protocol StealthWindowGuarding: AnyObject {
    func start()
    func stop()
    func enforceAllWindows()
    func runSelfAudit(includeVisualCaptureTest: Bool) async -> StealthAuditReport
}

public struct DisplayDescriptor: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UInt32
    public let name: String
    public let width: Int
    public let height: Int
    public let scaleFactor: Double
    public let isPrimary: Bool
    public let isBuiltIn: Bool

    public init(
        id: UInt32,
        name: String,
        width: Int,
        height: Int,
        scaleFactor: Double,
        isPrimary: Bool,
        isBuiltIn: Bool
    ) {
        self.id = id
        self.name = name
        self.width = width
        self.height = height
        self.scaleFactor = scaleFactor
        self.isPrimary = isPrimary
        self.isBuiltIn = isBuiltIn
    }

    public var resolutionSummary: String {
        "\(width)×\(height)"
    }
}

@MainActor
public protocol MaintenanceWindowControlling: AnyObject {
    var isVisible: Bool { get }
    var onWindowWillClose: (@MainActor () -> Void)? { get set }

    func setContentView(_ view: AnyView)
    func show()
    func hide()
    func close()
}

@MainActor
public protocol StealthWindowControlling: AnyObject {
    var isVisible: Bool { get }
    var isClickThrough: Bool { get }
    var panelOpacity: Double { get }
    var allowsKeyInput: Bool { get }
    var panelFrame: CGRect { get }
    var layoutPreset: StealthLayoutPreset { get }
    var currentAnchorPreset: StealthAnchorPreset { get }
    var currentDisplayID: UInt32? { get }
    var onHoverChanged: (@MainActor (Bool) -> Void)? { get set }

    func setContentView(_ view: NSView)
    func show()
    func hide()
    func toggle()
    func setClickThrough(_ enabled: Bool)
    func setOpacity(_ opacity: Double)
    func setOpacity(_ opacity: Double, animated: Bool, duration: TimeInterval)
    func setAllowsKeyInput(_ allowed: Bool)
    func setPanelLevel(_ level: StealthPanelLevel)
    func moveBy(dx: CGFloat, dy: CGFloat)
    func nudge(dx: CGFloat, dy: CGFloat)
    @discardableResult
    func cycleAnchorPreset() -> StealthAnchorPreset
    func setAnchorPreset(_ preset: StealthAnchorPreset, animated: Bool)
    func setLayoutPreset(_ preset: StealthLayoutPreset)
    func setLayoutPreset(_ preset: StealthLayoutPreset, animated: Bool)
    func availableDisplays() -> [DisplayDescriptor]
    @discardableResult
    func moveToNextDisplay() -> DisplayDescriptor?
    func moveToDisplay(mode: DisplaySelectionMode)
}

@MainActor
public extension StealthWindowControlling {
    var layoutPreset: StealthLayoutPreset { .standardHUD }
    var currentAnchorPreset: StealthAnchorPreset { .topRight }
    var currentDisplayID: UInt32? { nil }
    var onHoverChanged: (@MainActor (Bool) -> Void)? {
        get { nil }
        set {}
    }

    func setOpacity(_ opacity: Double, animated: Bool, duration: TimeInterval) {
        setOpacity(opacity)
    }

    func nudge(dx: CGFloat, dy: CGFloat) {
        moveBy(dx: dx, dy: dy)
    }

    @discardableResult
    func cycleAnchorPreset() -> StealthAnchorPreset {
        .topRight
    }

    func setAnchorPreset(_ preset: StealthAnchorPreset, animated: Bool) {}

    func setLayoutPreset(_ preset: StealthLayoutPreset) {}

    func setLayoutPreset(_ preset: StealthLayoutPreset, animated: Bool) {
        setLayoutPreset(preset)
    }

    func availableDisplays() -> [DisplayDescriptor] { [] }

    @discardableResult
    func moveToNextDisplay() -> DisplayDescriptor? { nil }

    func moveToDisplay(mode: DisplaySelectionMode) {}
}

// MARK: - Screen Capture & Perceptual Frame-Diff Contracts

public protocol ScreenCaptureServiceProtocol: Sendable {
    func setCaptureTargetMode(_ mode: ScreenCaptureTargetMode)
    func captureActiveDisplayJPEG(maxWidth: Int, quality: Double) async throws -> Data
    func captureDualResolutionJPEG(
        observerMaxWidth: Int,
        observerQuality: Double,
        reasonerMaxWidth: Int,
        reasonerQuality: Double
    ) async throws -> (observerJPEG: Data, reasonerJPEG: Data)
}

public extension ScreenCaptureServiceProtocol {
    func setCaptureTargetMode(_ mode: ScreenCaptureTargetMode) {}
}

public struct DiffGatedFrame: Sendable, Equatable {
    public let observerJPEG: Data
    public let reasonerJPEG: Data
    public let changedRatio: Double
    public let meanAbsDiff: Double
    public let triggerReason: String
    public let timestamp: Date

    public init(
        observerJPEG: Data,
        reasonerJPEG: Data,
        changedRatio: Double,
        meanAbsDiff: Double,
        triggerReason: String,
        timestamp: Date = Date()
    ) {
        self.observerJPEG = observerJPEG
        self.reasonerJPEG = reasonerJPEG
        self.changedRatio = changedRatio
        self.meanAbsDiff = meanAbsDiff
        self.triggerReason = triggerReason
        self.timestamp = timestamp
    }
}

public struct FrameDiffDecision: Sendable, Equatable {
    public let shouldEmit: Bool
    public let changedRatio: Double
    public let meanAbsDiff: Double
    public let reason: String

    public init(shouldEmit: Bool, changedRatio: Double, meanAbsDiff: Double, reason: String) {
        self.shouldEmit = shouldEmit
        self.changedRatio = changedRatio
        self.meanAbsDiff = meanAbsDiff
        self.reason = reason
    }
}

public protocol ContinuousScreenWatcherProtocol: Sendable {
    func setCaptureTargetMode(_ mode: ScreenCaptureTargetMode)
    func start(
        mode: VisionTriggerMode,
        fps: Double,
        diffThreshold: Double
    ) async throws -> AsyncStream<DiffGatedFrame>
    func triggerSingleShotInspection(reason: String) async throws -> DiffGatedFrame
    func stop() async
    func latestReasonerJPEG() async -> Data?
}

public extension ContinuousScreenWatcherProtocol {
    func setCaptureTargetMode(_ mode: ScreenCaptureTargetMode) {}
}

// MARK: - Zero-Indicator Context Monitor (Clipboard & Active Window)

public enum ContextUpdateEvent: Sendable, Equatable {
    case activeWindow(ActiveWindowContext)
    case clipboard(ClipboardContext)
}

public protocol ContextMonitorServiceProtocol: Sendable {
    func currentActiveWindow() async -> ActiveWindowContext?
    func currentClipboardText() async -> ClipboardContext?
    func startMonitoring(
        includeClipboard: Bool,
        includeActiveWindow: Bool
    ) -> AsyncStream<ContextUpdateEvent>
    func stopMonitoring()
}

// MARK: - Audio Capture & Local Speech Contracts

public struct RawAudioChunk: Sendable, Equatable {
    public let speaker: TranscriptSpeaker
    public let pcm16kMonoLE: Data
    public let rmsLevel: Float
    public let isSilentHint: Bool
    public let timestamp: Date

    public init(
        speaker: TranscriptSpeaker,
        pcm16kMonoLE: Data,
        rmsLevel: Float,
        isSilentHint: Bool = false,
        timestamp: Date = Date()
    ) {
        self.speaker = speaker
        self.pcm16kMonoLE = pcm16kMonoLE
        self.rmsLevel = rmsLevel
        self.isSilentHint = isSilentHint
        self.timestamp = timestamp
    }
}

public protocol RawAudioStreamServiceProtocol: Sendable {
    func start(mode: AudioSourceMode) async throws -> AsyncStream<RawAudioChunk>
    func stop() async
    func recentAudioWAV(seconds: Double) async -> Data?
}

public struct TranscriptUpdate: Sendable, Equatable {
    public let segmentID: UUID
    public let speaker: TranscriptSpeaker
    public let text: String
    public let isFinal: Bool
    public let timestamp: Date

    public init(
        segmentID: UUID = UUID(),
        speaker: TranscriptSpeaker,
        text: String,
        isFinal: Bool,
        timestamp: Date = Date()
    ) {
        self.segmentID = segmentID
        self.speaker = speaker
        self.text = text
        self.isFinal = isFinal
        self.timestamp = timestamp
    }
}

public protocol LiveTranscriptionServiceProtocol: Sendable {
    func start(
        mode: AudioSourceMode,
        localeIdentifier: String,
        preferOnDevice: Bool
    ) async throws -> AsyncStream<TranscriptUpdate>
    func stop() async
    func recentAudioWAV(seconds: Double) async -> Data?
}

// MARK: - Global Hotkeys (Carbon — Zero Accessibility Permission)

public enum GlobalHotKeyAction: UInt32, CaseIterable, Sendable, Hashable {
    case toggleHUD = 1
    case answerNow = 2
    case captureScreen = 3
    case toggleListening = 4
    case toggleClickThrough = 5
    case clearAnswer = 6
    case moveLeft = 7
    case moveRight = 8
    case moveUp = 9
    case moveDown = 10
    case snapPosition = 11
    case scrollAnswerUp = 12
    case scrollAnswerDown = 13
    case askRecentAudio = 14
    case toggleCompactBar = 15
    case stageScreenshot = 16
    case debugScreen = 17
    case moveNextDisplay = 18
    case toggleWhisper = 19

    public var shortcutDisplay: String {
        switch self {
        case .toggleHUD: return "⌥⇧H"
        case .answerNow: return "⌥⇧A"
        case .captureScreen: return "⌥⇧S"
        case .toggleListening: return "⌥⇧L"
        case .toggleClickThrough: return "⌥⇧T"
        case .clearAnswer: return "⌥⇧C"
        case .moveLeft: return "⌥⇧←"
        case .moveRight: return "⌥⇧→"
        case .moveUp: return "⌥⇧↑"
        case .moveDown: return "⌥⇧↓"
        case .snapPosition: return "⌥⇧Space"
        case .scrollAnswerUp: return "⌥⇧["
        case .scrollAnswerDown: return "⌥⇧]"
        case .askRecentAudio: return "⌥⇧V"
        case .toggleCompactBar: return "⌥⇧Z"
        case .stageScreenshot: return "⌥⇧Q"
        case .debugScreen: return "⌥⇧D"
        case .moveNextDisplay: return "⌥⇧M"
        case .toggleWhisper: return "⌥⇧W"
        }
    }

    public var displayName: String {
        label
    }

    public var label: String {
        switch self {
        case .toggleHUD: return "Show / Hide Stealth HUD"
        case .answerNow: return "Answer Now"
        case .captureScreen: return "Capture Screen & Analyze"
        case .toggleListening: return "Start / Stop Listening"
        case .toggleClickThrough: return "Toggle Click-Through"
        case .clearAnswer: return "Clear Answer"
        case .moveLeft: return "Move HUD Left"
        case .moveRight: return "Move HUD Right"
        case .moveUp: return "Move HUD Up"
        case .moveDown: return "Move HUD Down"
        case .snapPosition: return "Snap HUD Anchor Position"
        case .scrollAnswerUp: return "Scroll Answer Up"
        case .scrollAnswerDown: return "Scroll Answer Down"
        case .askRecentAudio: return "Ask from Recent Audio"
        case .toggleCompactBar: return "Expand / Collapse Ambient HUD"
        case .stageScreenshot: return "Stage Screenshot (Multi-Shot)"
        case .debugScreen: return "Debug Screen Against Answer"
        case .moveNextDisplay: return "Move HUD to Next Display"
        case .toggleWhisper: return "Dismiss / Recall Whisper"
        }
    }
}

public protocol GlobalHotKeyServiceProtocol: Sendable {
    @MainActor
    func registerDefaults(handler: @escaping @MainActor (GlobalHotKeyAction) -> Void) throws
    @MainActor
    func unregisterAll()
}

// MARK: - Permissions Contracts

public enum PermissionState: String, Sendable, Equatable {
    case granted
    case denied
    case notDetermined
    case restricted
}

public enum PrivacySettingsPane: String, Sendable, CaseIterable {
    case screenRecording
    case systemAudio
    case microphone
    case speechRecognition
}

public struct PermissionsSnapshot: Sendable, Equatable {
    public let screenRecording: PermissionState
    public let systemAudio: PermissionState
    public let microphone: PermissionState
    public let speechRecognition: PermissionState

    public init(
        screenRecording: PermissionState = .notDetermined,
        systemAudio: PermissionState = .notDetermined,
        microphone: PermissionState = .notDetermined,
        speechRecognition: PermissionState = .notDetermined
    ) {
        self.screenRecording = screenRecording
        self.systemAudio = systemAudio
        self.microphone = microphone
        self.speechRecognition = speechRecognition
    }
}

public protocol PermissionsServiceProtocol: Sendable {
    func currentStatus() -> PermissionsSnapshot
    func requestMicrophone() async -> Bool
    func requestSpeechRecognition() async -> Bool
    func requestScreenRecording() -> Bool
    @MainActor
    func openSystemSettings(for pane: PrivacySettingsPane)
}

// MARK: - Platform Service Bundle

@MainActor
public struct PlatformServiceBundle {
    public let windowGuard: any StealthWindowGuarding
    public let windowController: any StealthWindowControlling
    public let maintenanceWindow: any MaintenanceWindowControlling
    public let screenCapture: any ScreenCaptureServiceProtocol
    public let screenWatcher: any ContinuousScreenWatcherProtocol
    public let contextMonitor: any ContextMonitorServiceProtocol
    public let rawAudioStream: any RawAudioStreamServiceProtocol
    public let localTranscription: any LiveTranscriptionServiceProtocol
    public let hotKeys: any GlobalHotKeyServiceProtocol
    public let permissions: any PermissionsServiceProtocol
    public let documentImport: any DocumentImportServiceProtocol

    public init(
        windowGuard: any StealthWindowGuarding,
        windowController: any StealthWindowControlling,
        maintenanceWindow: any MaintenanceWindowControlling = BootstrapMaintenanceWindowController(),
        screenCapture: any ScreenCaptureServiceProtocol,
        screenWatcher: any ContinuousScreenWatcherProtocol,
        contextMonitor: any ContextMonitorServiceProtocol,
        rawAudioStream: any RawAudioStreamServiceProtocol,
        localTranscription: any LiveTranscriptionServiceProtocol,
        hotKeys: any GlobalHotKeyServiceProtocol,
        permissions: any PermissionsServiceProtocol,
        documentImport: any DocumentImportServiceProtocol = BootstrapDocumentImportService()
    ) {
        self.windowGuard = windowGuard
        self.windowController = windowController
        self.maintenanceWindow = maintenanceWindow
        self.screenCapture = screenCapture
        self.screenWatcher = screenWatcher
        self.contextMonitor = contextMonitor
        self.rawAudioStream = rawAudioStream
        self.localTranscription = localTranscription
        self.hotKeys = hotKeys
        self.permissions = permissions
        self.documentImport = documentImport
    }
}
