import InterviewMateCore
import SwiftUI

/// Locked Stealth Interview HUD view hosted inside the single `StealthPanel`.
/// NON-NEGOTIABLE STEALTH & LOCKING INVARIANTS:
/// - ZERO settings, API key, model editor, memory editor, or file-picker UI in Interview Mode.
/// - ZERO `.sheet`, `.popover`, `.alert`, `.confirmationDialog`, `.contextMenu`, `.help`, `Menu`, or `Picker`.
/// - Exiting back to visible Maintenance Mode requires opening the inline Exit Guard and completing
///   a deliberate 1.5-second Hold-to-Exit gesture.
public struct StealthHUDView: View {
    @Bindable var viewModel: InterviewSessionViewModel

    public init(viewModel: InterviewSessionViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        Group {
            if viewModel.isCompactPillMode {
                CompactPillView(viewModel: viewModel)
            } else {
                switch viewModel.ambientStage {
                case .dormant:
                    AmbientDormantCapsuleView(viewModel: viewModel)
                case .whisper:
                    AmbientWhisperRibbonView(viewModel: viewModel)
                case .expanded:
                    fullHUDView
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var expandedStateAccent: Color? {
        if viewModel.isGeneratingAnswer { return HUDTheme.accent }
        if viewModel.isClickThrough || viewModel.isAudioSilentWarning || viewModel.isShowingExitGuard {
            return HUDTheme.statusAmber
        }
        if viewModel.isListening { return HUDTheme.statusGreen }
        return nil
    }

    private var fullHUDView: some View {
        ZStack {
            AmbientBackdropView(
                surfaceStyle: viewModel.settings.ambient.surfaceStyle,
                cornerRadius: HUDTheme.windowCornerRadius,
                stateAccent: expandedStateAccent,
                isPreviewMode: !viewModel.usesLiveVisualEffectBackdrop
            )

            VStack(spacing: 0) {
                HUDHeaderView(viewModel: viewModel)

                Rectangle()
                    .fill(HUDTheme.hairline)
                    .frame(height: 0.75)

                if viewModel.isShowingExitGuard {
                    ExitGuardBannerView(viewModel: viewModel)
                    Rectangle()
                        .fill(HUDTheme.hairline)
                        .frame(height: 0.75)
                }

                inlineNotificationStrips

                // 70–75% Answer Viewport directly on canvas + Slim Footer
                AnswerStreamView(viewModel: viewModel)
                LiveTranscriptFooterView(viewModel: viewModel)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: HUDTheme.windowCornerRadius, style: .continuous))
        .onKeyPress(.escape) {
            viewModel.handleEscapeKey() ? .handled : .ignored
        }
    }

    // MARK: - Subtle Contextual Inline Strips (Read-Only in Interview Mode)

    @ViewBuilder
    private var inlineNotificationStrips: some View {
        VStack(spacing: 0) {
            if viewModel.isClickThrough {
                HStack(spacing: 8) {
                    Circle()
                        .fill(HUDTheme.statusAmber)
                        .frame(width: 5.5, height: 5.5)
                    Text("Click-Through active · ⌥⇧T to interact · ⌥⇧←/→/↑/↓ move · ⌥⇧[/] scroll")
                        .font(.system(size: 10.5))
                        .foregroundStyle(HUDTheme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(HUDTheme.surfaceSubtle)

                Rectangle()
                    .fill(HUDTheme.hairline)
                    .frame(height: 0.75)
            }

            if viewModel.isAudioSilentWarning {
                HStack(spacing: 8) {
                    Circle()
                        .fill(HUDTheme.statusAmber)
                        .frame(width: 5.5, height: 5.5)
                    Text("No audio signal detected for 6s — verify audio source in Maintenance Mode after the call.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(HUDTheme.textSecondary)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(HUDTheme.surfaceSubtle)

                Rectangle()
                    .fill(HUDTheme.hairline)
                    .frame(height: 0.75)
            }

            if let delegated = viewModel.pendingDelegatedQuestion,
               !viewModel.settings.autoDelegateFromObserver {
                HStack(spacing: 8) {
                    Circle()
                        .fill(HUDTheme.accent)
                        .frame(width: 5.5, height: 5.5)
                    Text("Detected: \(delegated.question)")
                        .font(.system(size: 11))
                        .foregroundStyle(HUDTheme.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        Task { await viewModel.answerNow() }
                    } label: {
                        Text("Answer")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(HUDTheme.accent)
                    }
                    .buttonStyle(.plain)
                    Button {
                        viewModel.pendingDelegatedQuestion = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(HUDTheme.textMuted)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(HUDTheme.surfaceSubtle)

                Rectangle()
                    .fill(HUDTheme.hairline)
                    .frame(height: 0.75)
            }

            if let whisper = viewModel.activeWhisper {
                HStack(spacing: 8) {
                    Text(whisper.category.displayName)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(whisper.isFromTier2Stream ? HUDTheme.accent : HUDTheme.statusGreen)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(whisper.isFromTier2Stream ? HUDTheme.accentSoft : HUDTheme.statusGreen.opacity(0.14))
                        )
                        .fixedSize()
                    Text(whisper.headline)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(HUDTheme.textPrimary)
                        .lineLimit(1)
                    if let detail = whisper.detail, !detail.isEmpty {
                        Text("— \(detail)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(HUDTheme.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Button {
                        viewModel.dismissWhisperToDormant()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(HUDTheme.textMuted)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(HUDTheme.surfaceSubtle)

                Rectangle()
                    .fill(HUDTheme.hairline)
                    .frame(height: 0.75)
            }

            if let banner = viewModel.statusBanner {
                statusBannerRow(banner)
                Rectangle()
                    .fill(HUDTheme.hairline)
                    .frame(height: 0.75)
            }
        }
    }

    private func statusBannerRow(_ banner: HUDStatusBanner) -> some View {
        let dotColor: Color = {
            switch banner.kind {
            case .info: return HUDTheme.accent
            case .success: return HUDTheme.statusGreen
            case .warning: return HUDTheme.statusAmber
            case .error: return HUDTheme.statusRed
            }
        }()

        return HStack(spacing: 8) {
            Circle()
                .fill(dotColor)
                .frame(width: 5.5, height: 5.5)
            Text(banner.message)
                .font(.system(size: 10.5))
                .foregroundStyle(HUDTheme.textSecondary)
                .lineLimit(2)
            Spacer()
            Button {
                viewModel.dismissBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(HUDTheme.textMuted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(HUDTheme.surfaceSubtle)
    }
}

// MARK: - Inline 1.5-Second Accident-Proof Hold-to-Exit Guard

private struct ExitGuardBannerView: View {
    @Bindable var viewModel: InterviewSessionViewModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HUDTheme.statusAmber)

            Text("Stop screen-sharing first — returning to Maintenance opens a visible window.")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(HUDTheme.textPrimary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 8)

            QuietGhostButton(label: "Cancel", tint: HUDTheme.textSecondary) {
                viewModel.cancelExitToMaintenance()
            }

            HoldToExitButton(
                holdDuration: 1.5,
                isPreviewMode: viewModel.isPreviewMode
            ) {
                Task { await viewModel.confirmExitToMaintenanceMode() }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(HUDTheme.statusAmber.opacity(0.11))
    }
}

/// Shared `@MainActor` hold-to-exit state machine backing `HoldToExitButton` so the exact
/// 1.5-second accident-proof gesture (short-hold rejection, drag-off cancellation, single-fire
/// completion) is exercisable directly in both UI interaction and automated E2E/unit tests.
@MainActor
@Observable
public final class HoldToExitController {
    public let holdDuration: Double
    public private(set) var isHolding: Bool = false
    public private(set) var didComplete: Bool = false
    public private(set) var progress: Double = 0.0

    @ObservationIgnored private var holdTask: Task<Void, Never>?
    @ObservationIgnored public var onComplete: (@MainActor () -> Void)?

    public init(holdDuration: Double = 1.5, onComplete: (@MainActor () -> Void)? = nil) {
        self.holdDuration = max(0.2, holdDuration.isFinite ? holdDuration : 1.5)
        self.onComplete = onComplete
    }

    public func handleDragChanged(location: CGPoint, boundsSize: CGSize, isPreviewMode: Bool = false) {
        guard !isPreviewMode, !didComplete else { return }
        if boundsSize != .zero {
            let hitRect = CGRect(origin: .zero, size: boundsSize).insetBy(dx: -8, dy: -8)
            guard hitRect.contains(location) else {
                if isHolding {
                    cancelHold()
                }
                return
            }
        }
        if !isHolding {
            startHold()
        }
    }

    public func handleDragEnded() {
        didComplete = false
        cancelHold()
    }

    public func reset() {
        didComplete = false
        cancelHold()
    }

    public func startHold() {
        isHolding = true
        progress = 0.0
        holdTask?.cancel()
        let duration = holdDuration
        holdTask = Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            while !Task.isCancelled {
                guard let self, self.isHolding else { return }
                let elapsed = clock.now - start
                let seconds = Double(elapsed.components.seconds)
                    + Double(elapsed.components.attoseconds) / 1e18
                let nextProgress = min(1.0, seconds / duration)
                self.progress = nextProgress
                if nextProgress >= 1.0 {
                    self.didComplete = true
                    self.isHolding = false
                    self.holdTask = nil
                    self.progress = 0.0
                    self.onComplete?()
                    return
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    public func cancelHold() {
        holdTask?.cancel()
        holdTask = nil
        isHolding = false
        progress = 0.0
    }
}

private struct HoldToExitButton: View {
    let holdDuration: Double
    let isPreviewMode: Bool
    let onComplete: @MainActor () -> Void

    @State private var controller: HoldToExitController
    @State private var buttonSize: CGSize = .zero

    init(holdDuration: Double, isPreviewMode: Bool, onComplete: @escaping @MainActor () -> Void) {
        self.holdDuration = holdDuration
        self.isPreviewMode = isPreviewMode
        self.onComplete = onComplete
        self._controller = State(initialValue: HoldToExitController(holdDuration: holdDuration, onComplete: onComplete))
    }

    var body: some View {
        let displayedProgress = isPreviewMode ? 0.38 : controller.progress

        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(HUDTheme.statusRed.opacity(0.18))

            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(HUDTheme.statusRed.opacity(0.75))
                    .frame(width: max(0, geo.size.width * displayedProgress))
                    .onAppear { buttonSize = geo.size }
                    .onChange(of: geo.size) { _, next in buttonSize = next }
            }
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            HStack(spacing: 5) {
                Image(systemName: "hand.tap.fill")
                    .font(.system(size: 10, weight: .semibold))
                ZStack {
                    // Fixed sizing reference so holding never shifts button width horizontally
                    Text("Hold 1.5s to Exit")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .opacity(0)
                        .accessibilityHidden(true)
                    Text(controller.isHolding ? "Keep Holding..." : "Hold 1.5s to Exit")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(HUDTheme.textPrimary)
            .padding(.horizontal, 11)
            .padding(.vertical, 5.5)
        }
        .fixedSize(horizontal: true, vertical: true)
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(HUDTheme.statusRed.opacity(0.55), lineWidth: 0.8)
        )
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    controller.onComplete = onComplete
                    controller.handleDragChanged(
                        location: value.location,
                        boundsSize: buttonSize,
                        isPreviewMode: isPreviewMode
                    )
                }
                .onEnded { _ in
                    withAnimation(.easeOut(duration: 0.12)) {
                        controller.handleDragEnded()
                    }
                }
        )
        .onDisappear {
            controller.reset()
        }
    }
}
