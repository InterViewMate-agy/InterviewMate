import AppKit
import AVFoundation
import CoreGraphics
import Foundation
@preconcurrency import Speech

/// Inspects and requests macOS Privacy & Security permissions (Screen Recording,
/// System Audio Capture, Microphone, Speech Recognition) and opens System Settings panes.
public final class PermissionsService: PermissionsServiceProtocol, Sendable {
    public init() {}

    public func currentStatus() -> PermissionsSnapshot {
        let screenRecording: PermissionState = CGPreflightScreenCaptureAccess() ? .granted : .denied

        let microphone: PermissionState
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            microphone = .granted
        case .denied:
            microphone = .denied
        case .restricted:
            microphone = .restricted
        case .notDetermined:
            microphone = .notDetermined
        @unknown default:
            microphone = .notDetermined
        }

        let speechRecognition: PermissionState
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            speechRecognition = .granted
        case .denied:
            speechRecognition = .denied
        case .restricted:
            speechRecognition = .restricted
        case .notDetermined:
            speechRecognition = .notDetermined
        @unknown default:
            speechRecognition = .notDetermined
        }

        // macOS does not provide a non-prompting preflight API for CoreAudio Process Tap
        // ("System Audio Recording Only"); report `.notDetermined` unless Screen Recording
        // is already granted (which covers legacy fallback on 14.0–14.1).
        let systemAudio: PermissionState
        if #available(macOS 14.2, *) {
            systemAudio = .notDetermined
        } else {
            systemAudio = screenRecording
        }

        return PermissionsSnapshot(
            screenRecording: screenRecording,
            systemAudio: systemAudio,
            microphone: microphone,
            speechRecognition: speechRecognition
        )
    }

    public func requestMicrophone() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    public func requestSpeechRecognition() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    public func requestScreenRecording() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    public static func settingsURL(for pane: PrivacySettingsPane) -> URL {
        let urlString: String
        switch pane {
        case .screenRecording:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .systemAudio:
            // On macOS 14/15+, "System Audio Recording Only" lives directly inside the
            // Screen & System Audio Recording pane (`Privacy_ScreenCapture`).
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .microphone:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .speechRecognition:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition"
        }
        return URL(string: urlString)!
    }

    @MainActor
    public func openSystemSettings(for pane: PrivacySettingsPane) {
        _ = NSWorkspace.shared.open(Self.settingsURL(for: pane))
    }
}
