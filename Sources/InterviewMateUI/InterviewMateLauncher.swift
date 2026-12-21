import AppKit
import Foundation
import InterviewMateCore
import InterviewMatePlatform
import SwiftUI

public enum PreviewPreset: String, CaseIterable, Sendable, Equatable {
    // Interview Mode (Locked Stealth HUD — Classic & Ambient v0.0.3)
    case none
    case interviewSysDesign = "interview-sysdesign"
    case interviewExitGuard = "interview-exit-guard"
    case compact
    case diff
    case ambientDormant = "ambient-dormant"
    case ambientWhisper = "ambient-whisper"
    case ambientWhisperFrosted = "ambient-whisper-frosted"
    case ambientExpandedFrosted = "ambient-expanded-frosted"

    // Maintenance Studio Mode (Visible macOS Window)
    case maintenanceLaunch = "maintenance-launch"
    case maintenanceModels = "maintenance-models"
    case maintenanceContext = "maintenance-context"
    case maintenancePrep = "maintenance-prep"
    case maintenanceSettings = "maintenance-settings"

    // Legacy v0.0.1 aliases mapped cleanly to Maintenance Studio tabs
    case models
    case settings
    case context
    case stealth
    case memory
    case memoryPrep = "memory-prep"
    case memoryLive = "memory-live"
    case memoryReview = "memory-review"
    case memoryGlobal = "memory-global"
}

public enum LaunchMode: Sendable, Equatable {
    case normal
    case stealthSelfCheck(holdSeconds: Double, surface: AmbientSurfaceStyle = .matteObsidian)
    case renderPreview(outputPath: String, preset: PreviewPreset)
    case e2eInteractiveCheck
    case invalidArguments(String)

    public static func parse(arguments: [String] = CommandLine.arguments) -> LaunchMode {
        let cliArgs = Array(arguments.dropFirst())
        var idx = 0
        while idx < cliArgs.count {
            let arg = cliArgs[idx]
            if arg == "--e2e-interactive-check" {
                return .e2eInteractiveCheck
            }

            if arg == "--stealth-self-check" {
                var holdSeconds: Double = 0.0
                if let holdFlagIdx = cliArgs.firstIndex(of: "--hold-seconds"),
                   holdFlagIdx + 1 < cliArgs.count,
                   let parsed = Double(cliArgs[holdFlagIdx + 1]),
                   parsed.isFinite {
                    holdSeconds = min(300.0, max(0.0, parsed))
                }
                var surface: AmbientSurfaceStyle = .matteObsidian
                if let surfaceFlagIdx = cliArgs.firstIndex(of: "--surface"),
                   surfaceFlagIdx + 1 < cliArgs.count {
                    let raw = cliArgs[surfaceFlagIdx + 1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    switch raw {
                    case "frosted", "frostedglass", "glass":
                        surface = .frostedGlass
                    case "matte", "matteobsidian", "obsidian":
                        surface = .matteObsidian
                    default:
                        return .invalidArguments("Invalid --surface value '\(cliArgs[surfaceFlagIdx + 1])'. Expected 'matte' or 'frosted'.")
                    }
                }
                return .stealthSelfCheck(holdSeconds: holdSeconds, surface: surface)
            }

            if arg == "--render-preview" {
                let outputPath: String
                if idx + 1 < cliArgs.count && !cliArgs[idx + 1].hasPrefix("--") {
                    let trimmed = cliArgs[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        return .invalidArguments("--render-preview output path must not be empty.")
                    }
                    outputPath = trimmed
                } else {
                    outputPath = "/tmp/interviewmate_preview.png"
                }

                var preset: PreviewPreset = .none
                if let drawerFlagIdx = cliArgs.firstIndex(of: "--drawer"),
                   drawerFlagIdx + 1 < cliArgs.count {
                    let raw = cliArgs[drawerFlagIdx + 1].lowercased()
                    preset = PreviewPreset(rawValue: raw) ?? .none
                }
                return .renderPreview(outputPath: outputPath, preset: preset)
            }
            idx += 1
        }
        return .normal
    }
}

/// Public pure AppKit launcher invoked by the thin `@main` executable wrapper in `InterviewMateApp`.
@MainActor
public enum InterviewMateLauncher {
    public static func run(arguments: [String] = CommandLine.arguments) {
        let launchMode = LaunchMode.parse(arguments: arguments)
        if case .invalidArguments(let message) = launchMode {
            fputs("Error: \(message)\n", stderr)
            fflush(stderr)
            exit(1)
        }

        let app = NSApplication.shared
        switch launchMode {
        case .normal, .e2eInteractiveCheck:
            app.setActivationPolicy(.regular)
        case .stealthSelfCheck, .renderPreview, .invalidArguments:
            app.setActivationPolicy(.accessory)
        }

        let delegate = InterviewMateAppDelegate(launchMode: launchMode)
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
