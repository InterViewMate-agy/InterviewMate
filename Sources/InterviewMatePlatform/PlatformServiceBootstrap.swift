import AppKit
import Foundation
import InterviewMateCore
import SwiftUI

/// Default factory wiring for `InterviewMatePlatform`.
/// Connects the concrete Stealth window & guard, Maintenance window controller, CoreAudio Process Tap + AVAudioEngine
/// audio stream, single-shot ScreenCaptureKit + diff-gated dynamic watcher, zero-indicator context monitor,
/// rolling local Speech recognizer, Carbon global hotkeys, permissions, and PDFKit document import services.
@MainActor
public enum PlatformServiceFactory {
    public static func makeDefault() -> PlatformServiceBundle {
        let guardService = StealthWindowGuard()
        let windowController = StealthWindowController(windowGuard: guardService)
        let maintenanceWindow = MaintenanceWindowController()
        let screenCapture = ScreenCaptureKitService()
        let screenWatcher = DynamicScreenWatcher(captureService: screenCapture)
        let contextMonitor = ContextMonitorService()
        let rawAudioStream = CoreAudioAndMicStreamService()
        let localTranscription = LiveTranscriptionService()
        let hotKeys = CarbonHotKeyService()
        let permissions = PermissionsService()
        let documentImport = DocumentImportService()

        return PlatformServiceBundle(
            windowGuard: guardService,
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
    }
}

/// Preserves source compatibility with `PlatformServiceBundle.init`'s default parameters
/// in `PlatformContracts.swift` while wiring the full concrete implementations.
public typealias BootstrapDocumentImportService = DocumentImportService
public typealias BootstrapMaintenanceWindowController = MaintenanceWindowController
