import AppKit
import InterviewMateCore
import SwiftUI

/// Ultra-minimal 38pt draggable locked Interview Mode header bar.
/// ZERO settings, model editor, or memory drawer buttons — strictly read-only status + 3 quiet icons.
struct HUDHeaderView: View {
    @Bindable var viewModel: InterviewSessionViewModel

    @State private var lastDragScreenPoint: NSPoint?

    var body: some View {
        HStack(spacing: 5) {
            // Left: [●] emerald stealth dot + Live ||| + Active Preset pill + read-only Active Model
            stealthDotIndicator
            liveListenItem
            headerSeparator
            presetPillIndicator
            headerSeparator
            readOnlyModelIndicator

            // Draggable spacer gap
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .contentShape(Rectangle())
                .gesture(windowDragGesture)

            // Right: ONLY 3 quiet ghost icons (Screen, Compact, End)
            HStack(spacing: 2) {
                QuietGhostButton(
                    systemImage: "viewfinder",
                    shortcut: "⌥⇧S",
                    tint: HUDTheme.textSecondary
                ) {
                    Task { await viewModel.captureScreenAndSolve() }
                }

                QuietGhostButton(
                    systemImage: "rectangle.compress.vertical",
                    shortcut: "⌥⇧Z",
                    tint: HUDTheme.textSecondary
                ) {
                    viewModel.toggleAmbientExpandCollapse()
                }

                QuietGhostButton(
                    systemImage: "rectangle.portrait.and.arrow.right",
                    label: "End",
                    tint: viewModel.isShowingExitGuard ? HUDTheme.statusAmber : HUDTheme.textMuted,
                    hoverTint: HUDTheme.statusAmber,
                    isActive: viewModel.isShowingExitGuard
                ) {
                    if viewModel.isShowingExitGuard {
                        viewModel.cancelExitToMaintenance()
                    } else {
                        viewModel.requestExitToMaintenance()
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(
            Color.clear
                .contentShape(Rectangle())
                .gesture(windowDragGesture)
        )
    }

    // MARK: - Minimal Locked Interview Status Items

    private var stealthDotIndicator: some View {
        Circle()
            .fill(viewModel.isStealthCompliant ? HUDTheme.statusGreen : HUDTheme.statusAmber)
            .frame(width: 6.5, height: 6.5)
            .padding(.trailing, 3)
    }

    private var liveListenItem: some View {
        Button {
            Task { await viewModel.toggleListening() }
        } label: {
            HStack(spacing: 5.5) {
                Text(liveLabel)
                    .font(.system(size: 11.5, weight: viewModel.isListening ? .semibold : .medium))
                    .foregroundStyle(viewModel.isListening ? HUDTheme.textPrimary : HUDTheme.textMuted)
                if viewModel.isListening {
                    HUDLiveAudioMeter(meter: viewModel.audioMeter)
                }
            }
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .fill(viewModel.isListening ? HUDTheme.surfaceSubtle : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var liveLabel: String {
        switch viewModel.settings.pipelineMode {
        case .liveObserver:
            if !viewModel.isListening { return "Live" }
            switch viewModel.liveSessionState {
            case .connecting: return "Connecting"
            case .reconnecting: return "Reconnecting"
            case .failed: return "WS Error"
            case .ready, .disconnected: return "Live"
            }
        case .classicLocalSpeech:
            return "Local"
        }
    }

    private var presetPillIndicator: some View {
        let profile = viewModel.activePresetProfile
        return HStack(spacing: 4.5) {
            Text(profile.shortName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(HUDTheme.textPrimary)
                .lineLimit(1)
            if !profile.usesGlobalMemory {
                Text("No CV")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(HUDTheme.accent)
            }
        }
        .fixedSize()
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(
            Capsule(style: .continuous)
                .fill(HUDTheme.surfaceChip)
        )
    }

    /// Read-only active model display; optional safe recovery click steps ONLY through pre-configured fallback chain.
    private var readOnlyModelIndicator: some View {
        let model = viewModel.activeRoutedReasonerModel
        let isManualFallback = viewModel.manualFallbackStepIndex != nil
        let hasAnswerFallback = viewModel.currentAnswer?.fallbackNotice != nil
        let shortName = model.displayName.replacingOccurrences(of: "Gemini ", with: "")
        let hasConfiguredChain = !viewModel.settings.fallbackModelChain.isEmpty

        return Button {
            if hasConfiguredChain {
                viewModel.cycleToNextFallbackModel()
            }
        } label: {
            HStack(spacing: 4.5) {
                Text(shortName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(isManualFallback ? HUDTheme.statusAmber : HUDTheme.textSecondary)
                    .lineLimit(1)
                if isManualFallback || hasAnswerFallback {
                    Text("FB")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(HUDTheme.statusAmber)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(HUDTheme.statusAmber.opacity(0.16)))
                }
            }
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var headerSeparator: some View {
        Text("·")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(Color.white.opacity(0.18))
            .padding(.horizontal, 1)
    }

    private var windowDragGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { _ in
                let current = NSEvent.mouseLocation
                if let last = lastDragScreenPoint {
                    let dx = current.x - last.x
                    let dy = current.y - last.y
                    if dx != 0 || dy != 0 {
                        viewModel.moveWindowBy(dx: dx, dy: dy)
                    }
                }
                lastDragScreenPoint = current
            }
            .onEnded { _ in
                lastDragScreenPoint = nil
            }
    }
}

/// Isolated leaf subscriber for 10–20 Hz `AudioMeterState` updates so RMS ticks
/// never invalidate `HUDHeaderView.body` or `CompactPillView.body`.
struct HUDLiveAudioMeter: View {
    let meter: AudioMeterState

    var body: some View {
        MicroAudioMeterBars(level: meter.level, isWarning: meter.isWarning)
    }
}

/// Restrained micro 3-bar RMS audio meter shown only while actively listening.
struct MicroAudioMeterBars: View {
    let level: Float
    var isWarning: Bool = false

    private let weights: [Float] = [0.65, 1.0, 0.72]

    var body: some View {
        HStack(alignment: .center, spacing: 1.8) {
            ForEach(0..<3, id: \.self) { idx in
                let normalized = max(0.22, min(1.0, CGFloat(level * weights[idx]) + 0.18))
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(isWarning ? HUDTheme.statusAmber : HUDTheme.statusGreen)
                    .frame(width: 2, height: max(3, normalized * 10))
            }
        }
        .frame(height: 10)
        .animation(.easeOut(duration: 0.09), value: level)
    }
}
