import AppKit
import InterviewMateCore
import SwiftUI

/// Stage 1 Ambient Dormant Capsule (`236 × 36pt`) pinned subtly at top-center near the camera.
/// Displays ONLY `[●]` stealth dot, isolated 5-bar waveform, and `Preset · Model`.
/// - Hovering lifts ghost opacity only (handled by `StealthWindowController.onHoverChanged`) — ZERO geometry jumps or hover menus.
/// - Clicking expands cleanly to Stage 3 Expanded HUD; dragging moves the capsule smoothly.
struct AmbientDormantCapsuleView: View {
    @Bindable var viewModel: InterviewSessionViewModel

    @State private var dragStartScreenPoint: NSPoint?
    @State private var lastDragScreenPoint: NSPoint?
    @State private var didDrag = false

    var body: some View {
        let stateAccent: Color? = {
            if viewModel.isGeneratingAnswer { return HUDTheme.accent }
            if viewModel.isClickThrough || viewModel.isAudioSilentWarning { return HUDTheme.statusAmber }
            if viewModel.isListening { return HUDTheme.statusGreen }
            return nil
        }()

        let shortModel = viewModel.activeRoutedReasonerModel.displayName
            .replacingOccurrences(of: "Gemini ", with: "")

        HStack(spacing: 7) {
            Spacer(minLength: 0)

            Circle()
                .fill(viewModel.isStealthCompliant ? HUDTheme.statusGreen : HUDTheme.statusAmber)
                .frame(width: 6, height: 6)

            AmbientWaveformView(
                meter: viewModel.audioMeter,
                isListening: viewModel.isListening,
                isThinking: viewModel.isGeneratingAnswer,
                isPreviewMode: viewModel.isPreviewMode
            )

            Text("\(viewModel.activePresetProfile.shortName) · \(shortModel)")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(HUDTheme.textPrimary.opacity(0.90))
                .lineLimit(1)
                .truncationMode(.tail)

            if !viewModel.stagedScreenshots.isEmpty {
                Text(verbatim: "\(viewModel.stagedScreenshots.count)")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HUDTheme.accent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(HUDTheme.accentSoft))
            }

            if viewModel.isClickThrough {
                Text("CT")
                    .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HUDTheme.statusAmber)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(HUDTheme.statusAmber.opacity(0.16)))
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            AmbientBackdropView(
                surfaceStyle: viewModel.settings.ambient.surfaceStyle,
                cornerRadius: 18,
                stateAccent: stateAccent,
                isPreviewMode: !viewModel.usesLiveVisualEffectBackdrop
            )
        )
        .contentShape(Capsule(style: .continuous))
        .gesture(clickOrDragGesture)
    }

    private var clickOrDragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard !viewModel.isPreviewMode else { return }
                let current = NSEvent.mouseLocation
                if dragStartScreenPoint == nil {
                    dragStartScreenPoint = current
                    lastDragScreenPoint = current
                    didDrag = false
                    return
                }
                if let start = dragStartScreenPoint, !didDrag {
                    let dist = hypot(current.x - start.x, current.y - start.y)
                    if dist >= 3.0 {
                        didDrag = true
                    }
                }
                if didDrag, let last = lastDragScreenPoint {
                    let dx = current.x - last.x
                    let dy = current.y - last.y
                    if dx != 0 || dy != 0 {
                        viewModel.moveWindowBy(dx: dx, dy: dy)
                    }
                    lastDragScreenPoint = current
                }
            }
            .onEnded { _ in
                let wasDrag = didDrag
                dragStartScreenPoint = nil
                lastDragScreenPoint = nil
                didDrag = false
                if !wasDrag {
                    viewModel.expandFromAmbient()
                }
            }
    }
}
