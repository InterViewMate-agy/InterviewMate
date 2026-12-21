import AppKit
import InterviewMateCore
import SwiftUI

/// Ultra-clean ~42pt matte monochrome floating stealth capsule (`⌥⇧Z`).
/// Locked read-only Interview Mode capsule (zero drawer buttons) — auto-expands on new streaming answers.
struct CompactPillView: View {
    @Bindable var viewModel: InterviewSessionViewModel

    @State private var lastDragScreenPoint: NSPoint?

    var body: some View {
        HStack(spacing: 6) {
            // [●] Read-only stealth dot + quiet Live toggle + micro RMS meter
            Circle()
                .fill(viewModel.isStealthCompliant ? HUDTheme.statusGreen : HUDTheme.statusAmber)
                .frame(width: 6.5, height: 6.5)
                .padding(.horizontal, 3)

            Button {
                Task { await viewModel.toggleListening() }
            } label: {
                HStack(spacing: 5) {
                    Text(viewModel.settings.pipelineMode == .liveObserver ? "Live" : "Local")
                        .font(.system(size: 11.5, weight: viewModel.isListening ? .semibold : .medium))
                        .foregroundStyle(viewModel.isListening ? HUDTheme.textPrimary : HUDTheme.textMuted)
                    if viewModel.isListening {
                        HUDLiveAudioMeter(meter: viewModel.audioMeter)
                    }
                }
                .fixedSize()
            }
            .buttonStyle(.plain)

            Text("·")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.18))

            // Read-only active preset pill
            Text(viewModel.activePresetProfile.shortName)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(HUDTheme.textPrimary)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(Capsule().fill(HUDTheme.surfaceChip))
                .fixedSize()

            // Read-only active model label
            Text(viewModel.activeRoutedReasonerModel.displayName.replacingOccurrences(of: "Gemini ", with: ""))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(HUDTheme.textSecondary)
                .lineLimit(1)
                .fixedSize()

            if !viewModel.stagedScreenshots.isEmpty {
                Text(verbatim: "\(viewModel.stagedScreenshots.count)")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HUDTheme.textPrimary)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(HUDTheme.surfaceHover))
            }

            // Draggable spacer gap
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .contentShape(Rectangle())
                .gesture(windowDragGesture)

            // Quiet borderless ghost triggers
            HStack(spacing: 2) {
                QuietGhostButton(shortcut: "⌥⇧A", tint: HUDTheme.textSecondary) {
                    Task { await viewModel.answerNow() }
                }
                QuietGhostButton(shortcut: "⌥⇧S", tint: HUDTheme.textSecondary) {
                    Task { await viewModel.captureScreenAndSolve() }
                }
                QuietGhostButton(systemImage: "arrow.up.left.and.arrow.down.right", tint: HUDTheme.textSecondary) {
                    viewModel.setCompactPillMode(false)
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            AmbientBackdropView(
                surfaceStyle: viewModel.settings.ambient.surfaceStyle,
                cornerRadius: 24,
                stateAccent: viewModel.isListening ? HUDTheme.statusGreen : nil,
                isPreviewMode: !viewModel.usesLiveVisualEffectBackdrop
            )
            .gesture(windowDragGesture)
        )
        .clipShape(Capsule(style: .continuous))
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
