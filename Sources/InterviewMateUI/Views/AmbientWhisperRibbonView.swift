import AppKit
import InterviewMateCore
import SwiftUI

/// Stage 2 Ambient Whisper Ribbon (`560 × 104pt`) showing a single glanceable 1–2 line whisper
/// (`Lead:` hook, edge case, Big-O, metric cue, story prompt, or follow-up) with ONLY 2 quiet controls
/// (`Expand` and `×`) and a calm bottom TTL hairline.
struct AmbientWhisperRibbonView: View {
    @Bindable var viewModel: InterviewSessionViewModel

    @State private var lastDragScreenPoint: NSPoint?

    var body: some View {
        let whisper = viewModel.activeWhisper ?? AmbientWhisper(
            headline: viewModel.isGeneratingAnswer ? "Thinking…" : "Ready for next prompt",
            detail: viewModel.currentAnswer?.question,
            category: .leadHook,
            ttlSeconds: 12,
            isFromTier2Stream: viewModel.isGeneratingAnswer
        )

        let stateAccent: Color? = {
            if viewModel.isGeneratingAnswer || whisper.isFromTier2Stream { return HUDTheme.accent }
            if viewModel.isClickThrough || viewModel.isAudioSilentWarning { return HUDTheme.statusAmber }
            return HUDTheme.statusGreen
        }()

        let shortModel = viewModel.activeRoutedReasonerModel.displayName
            .replacingOccurrences(of: "Gemini ", with: "")

        VStack(alignment: .leading, spacing: 0) {
            // Top bar: stealth dot, live waveform, category tag, preset·model, drag gap, ONLY 2 controls (Expand + ×)
            HStack(spacing: 7) {
                Circle()
                    .fill(viewModel.isStealthCompliant ? HUDTheme.statusGreen : HUDTheme.statusAmber)
                    .frame(width: 6, height: 6)

                AmbientWaveformView(
                    meter: viewModel.audioMeter,
                    isListening: viewModel.isListening,
                    isThinking: viewModel.isGeneratingAnswer,
                    isPreviewMode: viewModel.isPreviewMode
                )

                Text(whisper.category.displayName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(whisper.isFromTier2Stream ? HUDTheme.accent : HUDTheme.textPrimary)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(whisper.isFromTier2Stream ? HUDTheme.accentSoft : HUDTheme.surfaceChip)
                    )
                    .fixedSize()

                Text("\(viewModel.activePresetProfile.shortName) · \(shortModel)")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(HUDTheme.textMuted)
                    .lineLimit(1)

                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: 22)
                    .contentShape(Rectangle())
                    .gesture(windowDragGesture)

                HStack(spacing: 2) {
                    QuietGhostButton(
                        label: "Expand",
                        shortcut: "⌥⇧Z",
                        tint: HUDTheme.textSecondary
                    ) {
                        viewModel.expandFromAmbient()
                    }

                    QuietGhostButton(
                        systemImage: "xmark",
                        tint: HUDTheme.textMuted
                    ) {
                        viewModel.dismissWhisperToDormant()
                    }
                }
            }
            .padding(.horizontal, 13)
            .padding(.top, 7)
            .padding(.bottom, 4)

            // Main glanceable 1–2 line whisper content (clickable to expand cleanly)
            Button {
                viewModel.expandFromAmbient()
            } label: {
                VStack(alignment: .leading, spacing: 3.5) {
                    Text(whisper.headline)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(HUDTheme.textPrimary)
                        .lineLimit((whisper.detail?.isEmpty ?? true) ? 2 : 1)
                        .fixedSize(horizontal: false, vertical: true)

                    if let detail = whisper.detail, !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(HUDTheme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.bottom, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Quiet bottom TTL progress hairline
            GeometryReader { geo in
                let progress = min(1.0, max(0.0, viewModel.whisperProgress))
                let barColor = (whisper.isFromTier2Stream || viewModel.isGeneratingAnswer)
                    ? HUDTheme.accent.opacity(viewModel.isHUDHovered ? 0.35 : 0.68)
                    : HUDTheme.statusGreen.opacity(viewModel.isHUDHovered ? 0.30 : 0.56)

                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(Color.white.opacity(0.05))
                    Rectangle()
                        .fill(barColor)
                        .frame(width: geo.size.width * progress)
                }
            }
            .frame(height: 1.5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            AmbientBackdropView(
                surfaceStyle: viewModel.settings.ambient.surfaceStyle,
                cornerRadius: 14,
                stateAccent: stateAccent,
                isPreviewMode: !viewModel.usesLiveVisualEffectBackdrop
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onKeyPress(.escape) {
            viewModel.handleEscapeKey() ? .handled : .ignored
        }
    }

    private var windowDragGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { _ in
                guard !viewModel.isPreviewMode else { return }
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
