import AppKit
import InterviewMateCore
import SwiftUI

/// Collapsed 1-line 28pt live caption bar (expandable on click), slim flat staged screenshot strip,
/// and unified 38pt Raycast-style composer bar (zero neon bordered buttons).
struct LiveTranscriptFooterView: View {
    @Bindable var viewModel: InterviewSessionViewModel
    @FocusState private var isQuickAskFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(HUDTheme.hairline)
                .frame(height: 0.75)

            // 1. Sleek 28pt 1-Line Live Caption Bar (expands smoothly when clicked)
            liveCaptionSection

            // 2. Slim Flat Staged Screenshots Strip (visible ONLY when >= 1 screenshot is staged)
            if !viewModel.stagedScreenshots.isEmpty {
                Rectangle()
                    .fill(HUDTheme.hairline)
                    .frame(height: 0.75)
                stagedScreenshotsStrip
            }

            Rectangle()
                .fill(HUDTheme.hairline)
                .frame(height: 0.75)

            // 3. Unified 38pt Raycast-Style Composer Bar
            unifiedComposerBar
        }
        .onChange(of: isQuickAskFieldFocused) { _, focused in
            if viewModel.isQuickAskFocused != focused {
                viewModel.isQuickAskFocused = focused
            }
        }
        .onChange(of: viewModel.isQuickAskFocused) { _, wanted in
            if wanted && !isQuickAskFieldFocused {
                if viewModel.isHUDVisible && !viewModel.isClickThrough && !viewModel.isCompactPillMode {
                    isQuickAskFieldFocused = true
                } else {
                    viewModel.isQuickAskFocused = false
                }
            } else if !wanted && isQuickAskFieldFocused {
                isQuickAskFieldFocused = false
            }
        }
    }

    // MARK: - 1-Line Live Caption Bar + Optional Expanded Transcript

    private var liveCaptionSection: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    viewModel.isTranscriptExpanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        if let latest = viewModel.transcriptSegments.last {
                            Text("\(latest.speaker.displayName):")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(HUDTheme.textSecondary)
                                .fixedSize()
                            Text("\"\(latest.text)\"")
                                .font(.system(size: 11))
                                .foregroundStyle(HUDTheme.textMuted)
                                .lineLimit(1)
                        } else {
                            Text(
                                viewModel.isListening
                                    ? "Listening for live audio..."
                                    : "Transcript · Press ⌥⇧L to start listening"
                            )
                            .font(.system(size: 11))
                            .foregroundStyle(HUDTheme.textMuted)
                            .lineLimit(1)
                        }

                        Image(systemName: viewModel.isTranscriptExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(HUDTheme.textMuted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if let clip = viewModel.latestClipboard,
                   !clip.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let isAttached = viewModel.attachedClipboard != nil
                    Button {
                        viewModel.toggleAttachLatestClipboard()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isAttached ? "paperclip" : "doc.on.clipboard")
                                .font(.system(size: 9.5, weight: .medium))
                            Text(isAttached ? "Clipboard attached" : "Attach clipboard")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .fixedSize()
                        .foregroundStyle(isAttached ? HUDTheme.accent : HUDTheme.textMuted)
                    }
                    .buttonStyle(.plain)
                }

                if viewModel.isTranscriptExpanded && !viewModel.transcriptSegments.isEmpty {
                    Button {
                        viewModel.clearTranscript()
                    } label: {
                        Text("Clear")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(HUDTheme.textMuted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 28)

            if viewModel.isTranscriptExpanded && !viewModel.transcriptSegments.isEmpty {
                Rectangle()
                    .fill(HUDTheme.hairline)
                    .frame(height: 0.75)

                PreviewSafeScrollView(.vertical, showsIndicators: false, isPreviewMode: viewModel.isPreviewMode) {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(viewModel.transcriptSegments.suffix(5)) { segment in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(segment.speaker.displayName)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(
                                        segment.speaker == .interviewer ? HUDTheme.textSecondary : HUDTheme.textMuted
                                    )
                                    .frame(width: 68, alignment: .leading)
                                Text(segment.text)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(segment.isFinal ? HUDTheme.textSecondary : HUDTheme.textMuted)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                .frame(height: 84)
            }
        }
    }

    // MARK: - Slim Flat Staged Screenshots Strip (Zero Colored Outer Border)

    private var stagedScreenshotsStrip: some View {
        HStack(spacing: 10) {
            Text(verbatim: "Staged \(viewModel.stagedScreenshots.count)/\(InterviewSessionViewModel.maxStagedScreenshots)")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(HUDTheme.textMuted)
                .fixedSize()

            PreviewSafeScrollView(.horizontal, showsIndicators: false, isPreviewMode: viewModel.isPreviewMode) {
                HStack(spacing: 6) {
                    ForEach(Array(viewModel.stagedScreenshots.enumerated()), id: \.element.id) { idx, shot in
                        stagedThumbnailTile(index: idx + 1, shot: shot)
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    viewModel.clearStagedScreenshots()
                } label: {
                    Text("Clear")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(HUDTheme.textMuted)
                }
                .buttonStyle(.plain)

                if viewModel.hasAnswers {
                    Button {
                        Task { await viewModel.debugCurrentAnswerWithScreen() }
                    } label: {
                        Text("Debug")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(HUDTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    Task { await viewModel.captureScreenAndSolve() }
                } label: {
                    Text(verbatim: "Solve (\(viewModel.stagedScreenshots.count))")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(HUDTheme.accent)
                }
                .buttonStyle(.plain)
            }
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private func stagedThumbnailTile(index: Int, shot: StagedScreenshot) -> some View {
        ZStack(alignment: .topTrailing) {
            ZStack(alignment: .bottomLeading) {
                if let thumb = shot.thumbnail {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 42, height: 24)
                        .clipped()
                } else {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(HUDTheme.surfaceCode)
                        .frame(width: 42, height: 24)
                }

                Text(verbatim: "\(index)")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 0.5)
                    .background(Color.black.opacity(0.68))
                    .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
                    .padding(2)
            }
            .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .strokeBorder(HUDTheme.hairline, lineWidth: 0.75)
            )

            Button {
                viewModel.removeStagedScreenshot(id: shot.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 6, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 11, height: 11)
                    .background(Circle().fill(Color.black.opacity(0.78)))
            }
            .buttonStyle(.plain)
            .offset(x: 3, y: -3)
        }
        .padding(.trailing, 2)
    }

    // MARK: - Unified 38pt Raycast-Style Composer Bar

    private var unifiedComposerBar: some View {
        let placeholder = viewModel.hasAnswers
            ? "Ask follow-up or refine..."
            : "Ask Gemini anything..."

        return HStack(spacing: 8) {
            // [+] Stage screenshot button (`⌥⇧Q`) with tiny muted count badge if staged
            Button {
                Task { await viewModel.stageScreenshot() }
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HUDTheme.textSecondary)
                        .frame(width: 24, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(HUDTheme.surfaceSubtle)
                        )

                    if !viewModel.stagedScreenshots.isEmpty {
                        Text(verbatim: "\(viewModel.stagedScreenshots.count)")
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                            .foregroundStyle(HUDTheme.textPrimary)
                            .padding(.horizontal, 3.5)
                            .padding(.vertical, 0.5)
                            .background(Capsule().fill(HUDTheme.accent))
                            .offset(x: 5, y: -4)
                    }
                }
            }
            .buttonStyle(.plain)

            // Clean borderless text field
            ZStack(alignment: .leading) {
                if viewModel.isPreviewMode {
                    Text(placeholder)
                        .font(.system(size: 12.5))
                        .foregroundStyle(HUDTheme.textMuted)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    TextField(placeholder, text: $viewModel.quickQuestionInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .foregroundStyle(HUDTheme.textPrimary)
                        .focused($isQuickAskFieldFocused)
                        .onSubmit {
                            Task { await viewModel.submitQuickQuestion() }
                        }

                    if !viewModel.isQuickAskFocused {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture {
                                viewModel.prepareQuickAskInput()
                                DispatchQueue.main.async {
                                    guard viewModel.isQuickAskFocused
                                        && viewModel.isHUDVisible
                                        && !viewModel.isClickThrough
                                        && !viewModel.isCompactPillMode else {
                                        return
                                    }
                                    isQuickAskFieldFocused = true
                                }
                            }
                    }
                }
            }
            .frame(maxWidth: .infinity)

            // Quiet 20s Audio button (`⌥⇧V`)
            QuietGhostButton(
                systemImage: "waveform",
                label: "20s",
                tint: HUDTheme.textMuted
            ) {
                Task { await viewModel.askFromRecentAudio() }
            }

            // Clean circular ↑ Send CTA button
            Button {
                Task { await viewModel.submitQuickQuestion() }
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(Color.black.opacity(0.85))
                    .frame(width: 24, height: 24)
                    .background(
                        Circle()
                            .fill(HUDTheme.accent)
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
    }
}
