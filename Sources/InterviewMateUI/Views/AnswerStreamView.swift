import InterviewMateCore
import SwiftUI

/// Calm, typography-first answer viewport occupying 70–75% of the stealth HUD.
/// Zero outer answer box border, zero rainbow badges, zero dedicated history pill strip.
struct AnswerStreamView: View {
    @Bindable var viewModel: InterviewSessionViewModel

    @State private var currentScrollIndex: Int = 0

    var body: some View {
        VStack(spacing: 0) {
            if let error = viewModel.generationError {
                generationErrorStrip(error)
            }

            if let answer = viewModel.currentAnswer {
                activeAnswerSurface(answer)
            } else {
                readyEmptyState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Calm Borderless Answer Surface

    private func activeAnswerSurface(_ answer: SuggestedAnswer) -> some View {
        let addedDiffCount = answer.codeDiffLines.filter { $0.kind == .added }.count
        let removedDiffCount = answer.codeDiffLines.filter { $0.kind == .removed }.count
        let parsedBlocks = viewModel.isShowingCodeDiff ? [] : MarkdownBlockParser.parse(answer.answerText)
        let stageLandmarks = Self.extractStageLandmarks(from: parsedBlocks)

        return VStack(alignment: .leading, spacing: 0) {
            // Question Headline + Inline < 1/2 > Pager
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(answer.question)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(HUDTheme.textPrimary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 8)

                    if viewModel.answers.count > 1 {
                        inlineAnswerPager
                    }
                }

                // ONE calm typographic metadata line + quiet borderless actions on right
                HStack(spacing: 8) {
                    Text(metadataSummaryLine(for: answer))
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.46))
                        .lineLimit(1)

                    if let fallback = answer.fallbackNotice {
                        Text("· \(fallback)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(HUDTheme.statusAmber)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 10) {
                        if !answer.thoughtSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !viewModel.isShowingCodeDiff {
                            Button {
                                viewModel.isThoughtsExpanded.toggle()
                            } label: {
                                Text(viewModel.isThoughtsExpanded ? "Hide Thoughts" : "Thoughts")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(viewModel.isThoughtsExpanded ? HUDTheme.accent : HUDTheme.textSecondary)
                            }
                            .buttonStyle(.plain)
                        }

                        if !answer.codeDiffLines.isEmpty {
                            Button {
                                viewModel.toggleCodeDiffView()
                                currentScrollIndex = 0
                            } label: {
                                Text(
                                    viewModel.isShowingCodeDiff
                                        ? "Answer"
                                        : "Diff +\(addedDiffCount)/-\(removedDiffCount)"
                                )
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(viewModel.isShowingCodeDiff ? HUDTheme.accent : HUDTheme.textSecondary)
                            }
                            .buttonStyle(.plain)
                        }

                        if answer.isStreaming {
                            Button {
                                viewModel.cancelActiveGeneration()
                            } label: {
                                Text("Stop")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(HUDTheme.statusRed)
                            }
                            .buttonStyle(.plain)
                        }

                        let copyID = "answer-\(answer.id.uuidString)"
                        let isCopied = viewModel.copiedFeedbackID == copyID
                        Button {
                            viewModel.copyToClipboard(answer.answerText, feedbackID: copyID)
                        } label: {
                            Text(isCopied ? "Copied" : "Copy")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(isCopied ? HUDTheme.statusGreen : HUDTheme.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .fixedSize()
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 10)

            // Scrollable Answer / Diff Body (generous 18pt margins, zero enclosing box border)
            ScrollViewReader { proxy in
                VStack(alignment: .leading, spacing: 0) {
                    if !viewModel.isShowingCodeDiff && stageLandmarks.count >= 2 {
                        stageJumpBar(landmarks: stageLandmarks, proxy: proxy)
                    }

                    PreviewSafeScrollView(.vertical, showsIndicators: true, isPreviewMode: viewModel.isPreviewMode) {
                    VStack(alignment: .leading, spacing: 12) {
                        Color.clear
                            .frame(height: 0)
                            .id("answer-top")

                        if viewModel.isShowingCodeDiff && !answer.codeDiffLines.isEmpty {
                            let fixedCode = answer.codeDiffLines
                                .filter { $0.kind != .removed }
                                .map(\.text)
                                .joined(separator: "\n")
                            let diffCopyID = "diff-\(answer.id.uuidString)"
                            CodeDiffBlockView(
                                lines: answer.codeDiffLines,
                                isPreviewMode: viewModel.isPreviewMode,
                                isCopied: viewModel.copiedFeedbackID == diffCopyID,
                                onCopyNewCode: {
                                    viewModel.copyToClipboard(fixedCode, feedbackID: diffCopyID)
                                }
                            )
                        } else {
                            if viewModel.isThoughtsExpanded,
                               !answer.thoughtSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text(answer.thoughtSummary)
                                    .font(.system(size: 12))
                                    .foregroundStyle(HUDTheme.textSecondary)
                                    .lineSpacing(3.5)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(HUDTheme.surfaceSubtle)
                                    )
                                    .textSelection(.enabled)
                            }

                            if answer.answerText.isEmpty && answer.isStreaming {
                                HStack(spacing: 8) {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(HUDTheme.accent)
                                    Text("Thinking with \(shortModelName(answer.modelID))...")
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(HUDTheme.textSecondary)
                                }
                                .padding(.vertical, 16)
                            } else {
                                MarkdownBlockView(
                                    blocks: parsedBlocks,
                                    isStreaming: answer.isStreaming,
                                    isPreviewMode: viewModel.isPreviewMode,
                                    copiedFeedbackID: viewModel.copiedFeedbackID,
                                    onCopyCode: { code, id in
                                        viewModel.copyToClipboard(code, feedbackID: id)
                                    }
                                )
                                .id(answer.id)
                            }
                        }

                        Color.clear
                            .frame(height: 0)
                            .id("answer-bottom")
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 4)
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                }
                .onChange(of: viewModel.scrollTick) { _, _ in
                    scrollWithKeyboard(proxy: proxy, answer: answer, blockCount: parsedBlocks.count)
                }
                .onChange(of: answer.id) { _, _ in
                    currentScrollIndex = 0
                }
            }

            // Monochrome Ghost Refinement Chips Row (zero colored outlines)
            if !answer.isStreaming && !answer.answerText.isEmpty {
                refinementChipsRow
            }
        }
    }

    // MARK: - Inline Quiet Answer Pager (`< 1/2 >  Clear`)

    private var inlineAnswerPager: some View {
        let total = viewModel.answers.count
        let displayNum = total - viewModel.currentAnswerIndex
        let canGoOlder = viewModel.currentAnswerIndex < total - 1
        let canGoNewer = viewModel.currentAnswerIndex > 0

        return HStack(spacing: 6) {
            HStack(spacing: 3) {
                Button {
                    viewModel.selectPreviousAnswer()
                    currentScrollIndex = 0
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(canGoOlder ? HUDTheme.textSecondary : HUDTheme.textMuted.opacity(0.4))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .disabled(!canGoOlder)

                Text(verbatim: "\(displayNum)/\(total)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(HUDTheme.textMuted)

                Button {
                    viewModel.selectNextAnswer()
                    currentScrollIndex = 0
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(canGoNewer ? HUDTheme.textSecondary : HUDTheme.textMuted.opacity(0.4))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .disabled(!canGoNewer)
            }

            Button {
                viewModel.clearCurrentAnswer()
                currentScrollIndex = 0
            } label: {
                Text("Clear")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(HUDTheme.textMuted)
            }
            .buttonStyle(.plain)
        }
        .fixedSize()
    }

    // MARK: - Quiet Stage Jump Bar (Human-Paced Section Landmarks)

    struct StageLandmark: Identifiable, Equatable {
        let blockIndex: Int
        let step: String
        let label: String
        var id: Int { blockIndex }
    }

    static func extractStageLandmarks(from blocks: [MarkdownBlock]) -> [StageLandmark] {
        var result: [StageLandmark] = []
        for (idx, block) in blocks.enumerated() {
            if case .heading(_, let text) = block,
               let parsed = HumanReadingPacer.parseStageHeading(text) {
                result.append(
                    StageLandmark(
                        blockIndex: idx,
                        step: parsed.step,
                        label: parsed.shortLabel
                    )
                )
            }
        }
        return result
    }

    private func stageJumpBar(landmarks: [StageLandmark], proxy: ScrollViewProxy) -> some View {
        PreviewSafeScrollView(.horizontal, showsIndicators: false, isPreviewMode: viewModel.isPreviewMode) {
            HStack(spacing: 6) {
                ForEach(landmarks) { item in
                    Button {
                        currentScrollIndex = item.blockIndex
                        withAnimation(.easeOut(duration: 0.16)) {
                            proxy.scrollTo("md-block-\(item.blockIndex)", anchor: .top)
                        }
                        viewModel.recordHUDInteraction()
                    } label: {
                        HStack(spacing: 4) {
                            Text(item.step)
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(HUDTheme.accent)
                            Text(item.label)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(HUDTheme.textSecondary)
                                .lineLimit(1)
                        }
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(HUDTheme.surfaceChip)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 8)
        }
    }

    // MARK: - Preset-Specific Monochrome Ghost Refinement Chips

    private var refinementChipsRow: some View {
        let chips = viewModel.activePresetProfile.quickChips
        return PreviewSafeScrollView(.horizontal, showsIndicators: false, isPreviewMode: viewModel.isPreviewMode) {
            HStack(spacing: 6) {
                ForEach(chips) { chip in
                    QuietChipButton(
                        label: chip.label,
                        shortcut: chip.isDebugAction ? "⌥⇧D" : nil
                    ) {
                        Task { await viewModel.applyPresetQuickChip(chip) }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
        }
    }

    // MARK: - Keyboard Scroll Helper

    private func scrollWithKeyboard(proxy: ScrollViewProxy, answer: SuggestedAnswer, blockCount: Int) {
        if viewModel.isShowingCodeDiff && !answer.codeDiffLines.isEmpty {
            let maxIdx = max(0, answer.codeDiffLines.count - 1)
            let delta = viewModel.scrollDirection == .down ? 8 : -8
            currentScrollIndex = min(maxIdx, max(0, currentScrollIndex + delta))
            let targetLineID = answer.codeDiffLines[currentScrollIndex].id
            withAnimation(.easeOut(duration: 0.16)) {
                proxy.scrollTo("diff-line-\(targetLineID)", anchor: .top)
            }
            return
        }

        let count = blockCount
        guard count > 0 else { return }
        let delta = viewModel.scrollDirection == .down ? 2 : -2
        currentScrollIndex = min(count - 1, max(0, currentScrollIndex + delta))
        let targetID = currentScrollIndex == 0 ? "answer-top" : "md-block-\(currentScrollIndex)"
        withAnimation(.easeOut(duration: 0.16)) {
            proxy.scrollTo(targetID, anchor: .top)
        }
    }

    // MARK: - Error & Calm Empty States

    private func generationErrorStrip(_ message: String) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(HUDTheme.statusRed)
                .frame(width: 6, height: 6)
            Text(message)
                .font(.system(size: 11.5))
                .foregroundStyle(HUDTheme.textPrimary)
                .lineLimit(2)
            Spacer()
            Button {
                viewModel.generationError = nil
            } label: {
                Text("Dismiss")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(HUDTheme.textMuted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(HUDTheme.statusRed.opacity(0.08))
    }

    private var readyEmptyState: some View {
        let preset = viewModel.activePresetProfile
        return VStack(spacing: 16) {
            Spacer(minLength: 12)

            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    QuietTag(text: preset.displayName, dotColor: HUDTheme.statusGreen)
                    if !preset.usesGlobalMemory {
                        QuietTag(
                            text: preset.usesPrepBrief ? "Prep + Live Only" : "No Global Memory",
                            dotColor: HUDTheme.accent
                        )
                    }
                }
                Text("Stealth Interview Mode active")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(HUDTheme.textPrimary)
                Text("Locked & invisible to screen sharing, Dock, Menu Bar, and Mission Control.")
                    .font(.system(size: 12))
                    .foregroundStyle(HUDTheme.textMuted)
            }

            HStack(spacing: 8) {
                QuietChipButton(systemImage: "waveform", label: viewModel.isListening ? "Listening" : "Start Live", shortcut: "⌥⇧L") {
                    Task { await viewModel.toggleListening() }
                }
                QuietChipButton(systemImage: "sparkles", label: "Answer", shortcut: "⌥⇧A") {
                    Task { await viewModel.answerNow() }
                }
                QuietChipButton(systemImage: "viewfinder", label: "Screen Q&A", shortcut: "⌥⇧S") {
                    Task { await viewModel.captureScreenAndSolve() }
                }
            }

            Spacer(minLength: 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 20)
    }

    // MARK: - Formatting Helpers

    private func metadataSummaryLine(for answer: SuggestedAnswer) -> String {
        var parts: [String] = [
            answer.mode.displayName,
            shortModelName(answer.modelID),
        ]
        if answer.isDebugRefinement {
            parts.append("Debug Fix")
        }
        if let latencyMs = answer.latencyMs {
            parts.append("\(latencyMs) ms")
        }
        if let tokens = answer.usage?.totalTokenCount {
            parts.append(formatCompactTokens(tokens))
        }
        if let cached = answer.usage?.cachedContentTokenCount,
           cached > 0,
           let promptTokens = answer.usage?.promptTokenCount,
           promptTokens > 0 {
            let pct = Int((Double(cached) / Double(promptTokens) * 100.0).rounded())
            parts.append("\(pct)% cached")
        }
        if !answer.isStreaming && !answer.answerText.isEmpty {
            let profile = HumanReadingPacer.analyze(answer.answerText)
            if profile.estimatedGlanceReadSeconds >= 15 {
                let secs = Int(profile.estimatedGlanceReadSeconds.rounded())
                parts.append("~\(secs)s pace")
            }
        }
        if answer.attachedScreenCount > 1 {
            parts.append("Screen ×\(answer.attachedScreenCount)")
        } else if answer.hasScreenAttachment {
            parts.append("Screen")
        }
        if answer.hasAudioAttachment {
            parts.append("20s Audio")
        }
        return parts.joined(separator: " · ")
    }

    private func formatCompactTokens(_ tokens: Int) -> String {
        if tokens >= 1000 {
            let k = Double(tokens) / 1000.0
            return String(format: "%.1fk tok", k)
        }
        return "\(tokens) tok"
    }

    private func shortModelName(_ modelID: String) -> String {
        let found = GeminiModel.find(id: modelID, in: viewModel.availableReasonerModels + GeminiModel.curatedPresets)
        return found.displayName.replacingOccurrences(of: "Gemini ", with: "")
    }
}
