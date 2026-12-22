import InterviewMateCore
import InterviewMatePlatform
import SwiftUI

/// Normal, spacious macOS Maintenance Studio window (NOT stealth — visible standard app window).
/// All API credentials, Gemini 4+ models, explicit fallback chains, context documents,
/// prep sessions, post-interview review, and settings are configured cleanly here BEFORE entering
/// locked zero-footprint Stealth Interview Mode.
public struct MaintenanceStudioView: View {
    @Bindable var viewModel: InterviewSessionViewModel

    @State private var useScratchForLaunch = false
    @State private var revealAPIKey = false

    public init(viewModel: InterviewSessionViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle()
                .fill(HUDTheme.hairline)
                .frame(width: 0.8)
            contentPane
        }
        .background(HUDTheme.canvas)
        .preferredColorScheme(.dark)
        .onAppear {
            viewModel.refreshConnectedDisplays()
            if viewModel.selectedMaintenanceTab == .models,
               !viewModel.isPreviewMode,
               viewModel.effectiveAPIKey != nil,
               !viewModel.hasSyncedLiveModels {
                Task { await viewModel.refreshModels(silent: true) }
            }
        }
        .onChange(of: viewModel.selectedMaintenanceTab) { _, tab in
            if tab == .launch || tab == .settings {
                viewModel.refreshConnectedDisplays()
            }
            if tab == .models, !viewModel.isPreviewMode, viewModel.effectiveAPIKey != nil, !viewModel.hasSyncedLiveModels {
                Task { await viewModel.refreshModels(silent: true) }
            }
        }
        .onChange(of: viewModel.activeSession?.id) { _, newID in
            if newID != nil {
                useScratchForLaunch = false
            }
        }
    }

    // MARK: - Left Sidebar (210pt Matte Obsidian)

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Brand header (extra top inset for hidden transparent titlebar traffic lights)
            HStack(spacing: 10) {
                BrandLogoMark(size: 30)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("InterviewMate")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(HUDTheme.textPrimary)
                    HStack(spacing: 5) {
                        Text("Studio")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(HUDTheme.textSecondary)
                        Text("v0.0.4")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(HUDTheme.textMuted)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, viewModel.isPreviewMode ? 18 : 34)
            .padding(.bottom, 16)

            Rectangle()
                .fill(HUDTheme.hairline)
                .frame(height: 0.75)
                .padding(.horizontal, 14)

            // 5 Clean Sidebar Tabs
            VStack(spacing: 3) {
                ForEach(MaintenanceTab.allCases) { tab in
                    sidebarTabButton(tab)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 12)

            Spacer(minLength: 12)

            // Mode Status Footer Card
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(HUDTheme.accent)
                        .frame(width: 6, height: 6)
                    Text("Maintenance Mode")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HUDTheme.textPrimary)
                }
                Text("Visible desktop window for setup & context updates. Switch to Stealth Mode before sharing your screen.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(HUDTheme.textMuted)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)

                if viewModel.selectedMaintenanceTab != .launch {
                    Button {
                        Task {
                            await viewModel.enterInterviewMode(
                                preset: viewModel.settings.selectedPreset,
                                useScratchSession: useScratchForLaunch
                            )
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "eye.slash.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("Enter Stealth Mode")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(Color.black.opacity(0.88))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                .fill(HUDTheme.statusGreen)
                        )
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(HUDTheme.surfaceSubtle)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(HUDTheme.hairline, lineWidth: 0.75)
            )
            .padding(12)
        }
        .frame(width: 210)
        .background(Color(red: 0.043, green: 0.051, blue: 0.071)) // #0B0D12
    }

    private func sidebarTabButton(_ tab: MaintenanceTab) -> some View {
        let isSelected = viewModel.selectedMaintenanceTab == tab
        let badgeCount: Int = {
            switch tab {
            case .context:
                return viewModel.pendingDocumentCandidates.filter { $0.status == .pending }.count
            case .prepReview:
                return viewModel.pendingPromotionCount
            default:
                return 0
            }
        }()

        return Button {
            viewModel.selectedMaintenanceTab = tab
        } label: {
            HStack(spacing: 9) {
                Image(systemName: tab.iconName)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? HUDTheme.accent : HUDTheme.textSecondary)
                    .frame(width: 16)
                Text(tab.displayName)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? HUDTheme.textPrimary : HUDTheme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if badgeCount > 0 {
                    Text(verbatim: "\(badgeCount)")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HUDTheme.textPrimary)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(HUDTheme.accent.opacity(0.32)))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.085) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Main Content Pane

    private var contentPane: some View {
        VStack(spacing: 0) {
            studioTopBar
            Rectangle()
                .fill(HUDTheme.hairline)
                .frame(height: 0.75)

            PreviewSafeScrollView(.vertical, showsIndicators: true, isPreviewMode: viewModel.isPreviewMode) {
                VStack(alignment: .leading, spacing: 20) {
                    switch viewModel.selectedMaintenanceTab {
                    case .launch:
                        launchTabContent
                    case .models:
                        modelsAndFallbackTabContent
                    case .context:
                        MaintenanceContextDocsTab(viewModel: viewModel)
                    case .prepReview:
                        MaintenancePrepReviewTab(viewModel: viewModel)
                    case .settings:
                        settingsTabContent
                    }
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var studioTopBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(topBarTitle)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(HUDTheme.textPrimary)
                Text(topBarSubtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(HUDTheme.textMuted)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)

            QuietTag(
                text: "Gemini 4+ Only",
                dotColor: HUDTheme.accent
            )
            QuietTag(
                text: viewModel.effectiveAPIKey != nil ? "API Ready" : "No API Key",
                dotColor: viewModel.effectiveAPIKey != nil ? HUDTheme.statusGreen : HUDTheme.statusAmber
            )
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 14)
    }

    private var topBarTitle: String {
        switch viewModel.selectedMaintenanceTab {
        case .launch: return "Interview Mode Launcher"
        case .models: return "Models & Fallback Chain"
        case .context: return "Context Documents & Global Memory"
        case .prepReview: return "Session Prep & Post-Interview Review"
        case .settings: return "Settings, Stealth Audit & Hotkeys"
        }
    }

    private var topBarSubtitle: String {
        switch viewModel.selectedMaintenanceTab {
        case .launch: return "Choose a specialized interview preset, confirm readiness, and launch the locked Stealth HUD"
        case .models: return "Gemini 4+ models only — pre-configure your ordered failover ladder before entering Interview Mode"
        case .context: return "Upload or update CVs, Research Project Decks, and Architecture Docs with SHA-256 diff extraction"
        case .prepReview: return "Synthesize company-specific Prep Briefs and confirm permanent takeaways into Global Memory"
        case .settings: return "API keys, ambient presence, multi-display stealth, permissions, and 19 Carbon shortcuts"
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(HUDTheme.hairline)
            .frame(height: 0.75)
    }

    // MARK: - Tab 1: Launch (Interview Presets + Readiness + Stealth CTA)

    private var launchTabContent: some View {
        let activeProfile = viewModel.activePresetProfile
        return VStack(alignment: .leading, spacing: 11) {
            if let status = viewModel.memoryStatusMessage, viewModel.memoryStatusIsError {
                HStack(spacing: 8) {
                    Circle()
                        .fill(HUDTheme.statusAmber)
                        .frame(width: 6, height: 6)
                    Text(status)
                        .font(.system(size: 11.5))
                        .foregroundStyle(HUDTheme.statusAmber)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(HUDTheme.statusAmber.opacity(0.10)))
            }

            // 1. Readiness Strip
            readinessBar

            // 2. Active Session + Primary Launch CTA Banner (always visible above fold)
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Text("ACTIVE SESSION")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(HUDTheme.textMuted)
                        QuietTag(
                            text: activeProfile.usesGlobalMemory
                                ? "Global + \(viewModel.globalMemory.documents.count) Docs"
                                : (activeProfile.usesPrepBrief ? "Prep + Live Only" : "No Global Memory"),
                            dotColor: activeProfile.usesGlobalMemory ? HUDTheme.statusGreen : HUDTheme.accent
                        )
                        Spacer(minLength: 4)
                        Button {
                            viewModel.selectedMaintenanceTab = .prepReview
                        } label: {
                            Text("Manage")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(HUDTheme.accent)
                        }
                        .buttonStyle(.plain)
                    }

                    PreviewSafeScrollView(.horizontal, showsIndicators: false, isPreviewMode: viewModel.isPreviewMode) {
                        HStack(spacing: 6) {
                            QuietChipButton(
                                systemImage: "bolt",
                                label: "Scratch",
                                isSelected: useScratchForLaunch || (!activeProfile.usesGlobalMemory && !activeProfile.usesPrepBrief && viewModel.activeSession == nil)
                            ) {
                                useScratchForLaunch = true
                            }
                            ForEach(viewModel.sessionSummaries.prefix(3)) { summary in
                                let selected = !useScratchForLaunch && viewModel.activeSession?.id == summary.id
                                QuietChipButton(label: summary.companyName.isEmpty ? summary.title : summary.companyName, isSelected: selected) {
                                    useScratchForLaunch = false
                                    viewModel.selectSession(id: summary.id)
                                }
                            }
                        }
                    }

                    HStack(spacing: 6) {
                        Text("HUD: \(viewModel.hudDisplaySummaryLabel) · Capture: \(viewModel.captureDisplaySummaryLabel)")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(HUDTheme.textSecondary)
                            .lineLimit(1)
                        Text("·")
                            .font(.system(size: 10.5))
                            .foregroundStyle(HUDTheme.textMuted)
                        Button {
                            viewModel.selectedMaintenanceTab = .settings
                        } label: {
                            Text("Displays")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(HUDTheme.accent)
                        }
                        .buttonStyle(.plain)
                    }

                    HStack(spacing: 6) {
                        Text(viewModel.ambientSummaryLabel)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(HUDTheme.textSecondary)
                            .lineLimit(1)
                        Text("·")
                            .font(.system(size: 10.5))
                            .foregroundStyle(HUDTheme.textMuted)
                        Button {
                            viewModel.selectedMaintenanceTab = .settings
                        } label: {
                            Text("Ambient")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(HUDTheme.accent)
                        }
                        .buttonStyle(.plain)
                    }

                    Text("Closes this window and launches a locked, invisible Stealth HUD (1.5s hold to exit).")
                        .font(.system(size: 10.5))
                        .foregroundStyle(HUDTheme.textMuted)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    Task {
                        await viewModel.enterInterviewMode(
                            preset: viewModel.settings.selectedPreset,
                            useScratchSession: useScratchForLaunch
                        )
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "eye.slash.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Enter Stealth Interview Mode")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .fixedSize()
                    .foregroundStyle(Color.black.opacity(0.90))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10.5)
                    .background(
                        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                            .fill(HUDTheme.statusGreen)
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(HUDTheme.statusGreen.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(HUDTheme.statusGreen.opacity(0.24), lineWidth: 0.85)
            )

            // 3. 6 Specialized Interview Preset Cards
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("SPECIALIZED INTERVIEW PRESETS")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HUDTheme.textMuted)
                    Spacer()
                    QuietChipButton(systemImage: "wand.and.stars", label: "Apply Preset Models") {
                        viewModel.applyPresetRecommendedModels()
                    }
                }

                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                    spacing: 8
                ) {
                    ForEach(InterviewPresetKind.allCases) { kind in
                        presetCard(for: kind)
                    }
                }
            }
        }
    }

    private var readinessBar: some View {
        let hasKey = viewModel.effectiveAPIKey != nil
        let chainCount = viewModel.settings.fallbackModelChain.count
        let permsGranted = viewModel.permissions.screenRecording == .granted || viewModel.permissions.microphone == .granted
        let stealthOK = viewModel.isStealthCompliant

        return HStack(spacing: 10) {
            readinessPill(
                title: "API Key",
                detail: hasKey ? "Configured" : "Add Key",
                ok: hasKey
            ) {
                viewModel.selectedMaintenanceTab = .settings
            }
            readinessPill(
                title: "Fallback Chain",
                detail: chainCount > 0 ? "\(chainCount) Gemini 4+ backup(s)" : "None",
                ok: chainCount > 0
            ) {
                viewModel.selectedMaintenanceTab = .models
            }
            readinessPill(
                title: "Permissions",
                detail: permsGranted ? "Ready" : "Check Privacy",
                ok: permsGranted
            ) {
                viewModel.selectedMaintenanceTab = .settings
            }
            readinessPill(
                title: "Stealth Ready",
                detail: stealthOK ? "Verified" : "Run Audit",
                ok: stealthOK
            ) {
                viewModel.selectedMaintenanceTab = .settings
            }
        }
    }

    private func readinessPill(
        title: String,
        detail: String,
        ok: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Circle()
                    .fill(ok ? HUDTheme.statusGreen : HUDTheme.statusAmber)
                    .frame(width: 6.5, height: 6.5)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(HUDTheme.textPrimary)
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundStyle(HUDTheme.textMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .fill(HUDTheme.surfaceSubtle)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .strokeBorder(HUDTheme.hairline, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    private func presetCard(for kind: InterviewPresetKind) -> some View {
        let profile = viewModel.settings.resolvedPresetProfile(for: kind)
        let isSelected = viewModel.settings.selectedPreset == kind

        return Button {
            viewModel.selectPreset(kind)
            if !profile.usesGlobalMemory && !profile.usesPrepBrief {
                useScratchForLaunch = true
            } else {
                useScratchForLaunch = false
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(profile.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(HUDTheme.textPrimary)
                    Spacer(minLength: 4)
                    if !profile.usesGlobalMemory && !profile.usesPrepBrief {
                        QuietTag(text: "No Global Memory", dotColor: HUDTheme.accent)
                    } else if !profile.usesGlobalMemory {
                        QuietTag(text: "Prep + Live Only", dotColor: HUDTheme.accent)
                    } else if kind == .researchDeepDive {
                        QuietTag(text: "Docs + Decks", dotColor: HUDTheme.statusGreen)
                    } else {
                        QuietTag(text: "Global + Prep", dotColor: HUDTheme.statusGreen)
                    }
                }

                Text(profile.tagline)
                    .font(.system(size: 11))
                    .foregroundStyle(HUDTheme.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    Text(shortModelName(profile.defaultPrimaryModelID))
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HUDTheme.accent)
                    if !profile.defaultFallbackChain.isEmpty {
                        Text("→ " + profile.defaultFallbackChain.map(shortModelName).joined(separator: " → "))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(HUDTheme.textMuted)
                            .lineLimit(1)
                    }
                }

                // Quick chips preview
                HStack(spacing: 4) {
                    ForEach(profile.quickChips.prefix(3)) { chip in
                        Text(chip.label)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(HUDTheme.textSecondary)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(HUDTheme.surfaceChip))
                    }
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? HUDTheme.accent.opacity(0.11) : HUDTheme.surfaceSubtle)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? HUDTheme.accent.opacity(0.65) : HUDTheme.hairline, lineWidth: isSelected ? 1.2 : 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab 2: Models & Fallback Chain (Gemini 4+ ONLY)

    private var modelsAndFallbackTabContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Gemini 4+ Policy Banner
            HStack(spacing: 10) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HUDTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Gemini 4+ models only — settings lock during interviews")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(HUDTheme.textPrimary)
                    Text("Legacy Gemini 1.x / 2.x / 3.x models are retired. Configure your ordered Fallback Model Chain below so 429/5xx failover works seamlessly while locked.")
                        .font(.system(size: 11))
                        .foregroundStyle(HUDTheme.textMuted)
                }
                Spacer(minLength: 8)
                QuietPrimaryButton(
                    systemImage: "arrow.triangle.2.circlepath",
                    label: viewModel.isRefreshingModels ? "Syncing..." : "Refresh Catalog",
                    isLoading: viewModel.isRefreshingModels
                ) {
                    Task { await viewModel.refreshModels(silent: false) }
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(HUDTheme.accent.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(HUDTheme.accent.opacity(0.24), lineWidth: 0.75)
            )

            if let status = viewModel.modelRefreshStatus {
                Text(status)
                    .font(.system(size: 11))
                    .foregroundStyle(status.lowercased().contains("invalid") || status.lowercased().contains("only gemini 4+") || status.lowercased().contains("ignored") ? HUDTheme.statusAmber : HUDTheme.textSecondary)
            }

            // Ordered Fallback Model Chain Editor
            fallbackChainSection

            hairline

            // Mode-Aware Routing & Primary / Deep Model Selectors
            VStack(alignment: .leading, spacing: 14) {
                InlineToggleRow(
                    title: "Mode-Aware Dual Model Routing",
                    subtitle: "General & Behavioral use Fast Verbal Primary; Coding, System Design, Screen & Debug use Deep Reasoning Primary.",
                    isOn: viewModel.settings.enableModeAwareModelRouting
                ) { enabled in
                    viewModel.setModeAwareModelRouting(enabled)
                }

                HStack(alignment: .top, spacing: 16) {
                    modelColumn(
                        header: "PRIMARY MODEL (VERBAL / DEFAULT)",
                        selectedID: viewModel.settings.selectedModelID,
                        models: viewModel.availableReasonerModels,
                        customBinding: $viewModel.customReasonerModelID,
                        placeholder: "Custom Gemini 4+ ID (e.g. gemini-5-flash)",
                        onSelect: { _ = viewModel.selectReasonerModel($0) },
                        onApplyCustom: {
                            let id = viewModel.customReasonerModelID.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !id.isEmpty, viewModel.selectReasonerModel(id) {
                                viewModel.customReasonerModelID = ""
                            }
                        }
                    )

                    modelColumn(
                        header: "DEEP CODING / SCREEN / RESEARCH MODEL",
                        selectedID: viewModel.settings.screenAnalysisModelID,
                        models: viewModel.availableReasonerModels,
                        customBinding: $viewModel.customScreenModelID,
                        placeholder: "Custom Gemini 4+ Deep ID",
                        onSelect: { _ = viewModel.selectScreenAnalysisModel($0) },
                        onApplyCustom: {
                            let id = viewModel.customScreenModelID.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !id.isEmpty, viewModel.selectScreenAnalysisModel(id) {
                                viewModel.customScreenModelID = ""
                            }
                        }
                    )
                }
            }

            hairline

            // Live Observer + Thinking Depth (NO Minimal!)
            HStack(alignment: .top, spacing: 16) {
                modelColumn(
                    header: "SILENT LIVE OBSERVER (WEBSOCKET)",
                    selectedID: viewModel.settings.liveObserverModelID,
                    models: viewModel.availableLiveModels,
                    customBinding: $viewModel.customLiveModelID,
                    placeholder: "Custom Gemini 4+ Live ID",
                    onSelect: { _ = viewModel.selectLiveObserverModel($0) },
                    onApplyCustom: {
                        let id = viewModel.customLiveModelID.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !id.isEmpty, viewModel.selectLiveObserverModel(id) {
                            viewModel.customLiveModelID = ""
                        }
                    }
                )

                VStack(alignment: .leading, spacing: 12) {
                    Text("THINKING DEPTH (GEMINI 4+)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HUDTheme.textMuted)

                    let gemini4Levels = viewModel.activeRoutedReasonerModel.supportedThinkingLevels.filter { $0 != .minimal }
                    InlineSegmentedControl(
                        options: gemini4Levels,
                        selection: gemini4Levels.contains(viewModel.settings.thinkingLevel)
                            ? viewModel.settings.thinkingLevel
                            : viewModel.activeRoutedReasonerModel.defaultThinkingLevel,
                        title: { $0.displayName }
                    ) { level in
                        viewModel.selectThinkingLevel(level)
                    }

                    InlineToggleRow(
                        title: "Stream Reasoning Thoughts",
                        subtitle: "Capture model thought summaries behind the quiet Thoughts toggle.",
                        isOn: viewModel.settings.includeThoughts
                    ) { newValue in
                        viewModel.setIncludeThoughts(newValue)
                    }

                    InlineToggleRow(
                        title: "KV-Cache Prefix Prefill (Lower Cost)",
                        subtitle: "Prefills static preamble & decks via Gemini 4 Interactions (~40–50% lower input cost, +~0.6s TTFT).",
                        isOn: viewModel.settings.enablePrefixCachePrefill
                    ) { newValue in
                        viewModel.setEnablePrefixCachePrefill(newValue)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var fallbackChainSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("ORDERED FALLBACK MODEL CHAIN (AUTO-FAILOVER ON 429 / 5XX)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HUDTheme.textMuted)
                Spacer()
                Text(verbatim: "\(viewModel.settings.fallbackModelChain.count) configured")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(HUDTheme.textSecondary)
            }

            if viewModel.settings.fallbackModelChain.isEmpty {
                Text("No explicit fallback models configured — GeminiAPIClient will use default Gemini 4+ ladder.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HUDTheme.textMuted)
                    .padding(10)
            } else {
                VStack(spacing: 6) {
                    ForEach(Array(viewModel.settings.fallbackModelChain.enumerated()), id: \.offset) { idx, modelID in
                        HStack(spacing: 10) {
                            Text(verbatim: "\(idx + 1)")
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(HUDTheme.accent)
                                .frame(width: 20, height: 20)
                                .background(Circle().fill(HUDTheme.accentSoft))

                            VStack(alignment: .leading, spacing: 1) {
                                Text(GeminiModel.find(id: modelID, in: viewModel.availableReasonerModels).displayName)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(HUDTheme.textPrimary)
                                Text(modelID)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(HUDTheme.textMuted)
                            }
                            Spacer()

                            HStack(spacing: 4) {
                                QuietGhostButton(systemImage: "chevron.up", tint: idx > 0 ? HUDTheme.textSecondary : HUDTheme.textMuted.opacity(0.35)) {
                                    viewModel.moveFallbackModelUp(at: idx)
                                }
                                QuietGhostButton(systemImage: "chevron.down", tint: idx < viewModel.settings.fallbackModelChain.count - 1 ? HUDTheme.textSecondary : HUDTheme.textMuted.opacity(0.35)) {
                                    viewModel.moveFallbackModelDown(at: idx)
                                }
                                QuietGhostButton(systemImage: "xmark", tint: HUDTheme.textMuted, hoverTint: HUDTheme.statusRed) {
                                    viewModel.removeFallbackModel(at: idx)
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(HUDTheme.surfaceSubtle)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(HUDTheme.hairline, lineWidth: 0.75)
                        )
                    }
                }
            }

            // Quick add chips from Gemini 4+ catalog + custom Gemini 4+ ID input
            VStack(alignment: .leading, spacing: 8) {
                let addableModels = viewModel.availableReasonerModels.filter { model in
                    !viewModel.settings.fallbackModelChain.contains { $0.caseInsensitiveCompare(model.id) == .orderedSame }
                }
                if !addableModels.isEmpty {
                    PreviewSafeScrollView(.horizontal, showsIndicators: false, isPreviewMode: viewModel.isPreviewMode) {
                        HStack(spacing: 6) {
                            ForEach(addableModels) { model in
                                QuietChipButton(systemImage: "plus", label: shortModelName(model.id)) {
                                    _ = viewModel.addFallbackModel(model.id)
                                }
                            }
                        }
                    }
                }

                HStack(spacing: 6) {
                    InlineTextFieldBox(
                        placeholder: "Custom Gemini 4+ fallback ID...",
                        text: $viewModel.customFallbackModelID,
                        isPreviewMode: viewModel.isPreviewMode,
                        monospaced: true,
                        onSubmit: addCustomFallback
                    )
                    .frame(maxWidth: 280)
                    QuietChipButton(label: "Add", action: addCustomFallback)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func addCustomFallback() {
        let trimmed = viewModel.customFallbackModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if viewModel.addFallbackModel(trimmed) {
            viewModel.customFallbackModelID = ""
        }
    }

    private func modelColumn(
        header: String,
        selectedID: String,
        models: [GeminiModel],
        customBinding: Binding<String>,
        placeholder: String,
        onSelect: @escaping (String) -> Void,
        onApplyCustom: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(header)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HUDTheme.textMuted)
                Spacer()
                Text(selectedID)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(HUDTheme.accent)
            }

            VStack(spacing: 4) {
                ForEach(models) { model in
                    let selected = model.id.caseInsensitiveCompare(selectedID) == .orderedSame
                    Button {
                        onSelect(model.id)
                    } label: {
                        HStack(spacing: 10) {
                            Circle()
                                .fill(selected ? HUDTheme.accent : Color.clear)
                                .frame(width: 7, height: 7)
                                .overlay(
                                    Circle()
                                        .strokeBorder(selected ? HUDTheme.accent : Color.white.opacity(0.24), lineWidth: 1.2)
                                        .frame(width: 13, height: 13)
                                )
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(model.displayName)
                                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                        .foregroundStyle(HUDTheme.textPrimary)
                                        .lineLimit(1)
                                    Text(model.tier.displayName)
                                        .font(.system(size: 10))
                                        .foregroundStyle(HUDTheme.textMuted)
                                    if !model.isCuratedPreset {
                                        QuietTag(text: "API", dotColor: HUDTheme.statusGreen)
                                    }
                                }
                                HStack(spacing: 6) {
                                    Text(model.id)
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(HUDTheme.accent.opacity(0.85))
                                        .lineLimit(1)
                                    if let contextHint = formatTokenWindow(input: model.inputTokenLimit, output: model.outputTokenLimit) {
                                        Text("· \(contextHint)")
                                            .font(.system(size: 9.5, design: .monospaced))
                                            .foregroundStyle(HUDTheme.textMuted)
                                            .lineLimit(1)
                                    }
                                }
                                Text(model.description)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(HUDTheme.textMuted)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(selected ? HUDTheme.accent.opacity(0.11) : HUDTheme.surfaceSubtle)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(selected ? HUDTheme.accent.opacity(0.45) : HUDTheme.hairline, lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 6) {
                InlineTextFieldBox(
                    placeholder: placeholder,
                    text: customBinding,
                    isPreviewMode: viewModel.isPreviewMode,
                    monospaced: true,
                    onSubmit: onApplyCustom
                )
                QuietChipButton(label: "Use", action: onApplyCustom)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Tab 5: Settings, Stealth Audit, Permissions & 17 Carbon Hotkeys

    private var settingsTabContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            // API Key & Backend
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("GEMINI API KEY (MACOS KEYCHAIN)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HUDTheme.textMuted)
                    if viewModel.isUsingEnvAPIKey {
                        QuietTag(text: "GEMINI_API_KEY env", dotColor: HUDTheme.statusGreen)
                    } else if viewModel.hasStoredAPIKey {
                        QuietTag(text: "Stored in Keychain", dotColor: HUDTheme.statusGreen)
                    } else {
                        QuietTag(text: "Not configured", dotColor: HUDTheme.statusAmber)
                    }
                    Spacer()
                }

                HStack(spacing: 8) {
                    InlineTextFieldBox(
                        placeholder: "Paste Gemini AI Studio key (AIza... or AQ....)",
                        text: $viewModel.apiKeyInput,
                        isSecure: !revealAPIKey,
                        isPreviewMode: viewModel.isPreviewMode,
                        monospaced: true,
                        onSubmit: { viewModel.saveAPIKey(viewModel.apiKeyInput) }
                    )
                    QuietGhostButton(systemImage: revealAPIKey ? "eye.slash" : "eye") {
                        revealAPIKey.toggle()
                    }
                    QuietChipButton(label: "Save") {
                        viewModel.saveAPIKey(viewModel.apiKeyInput)
                    }
                    QuietPrimaryButton(
                        label: viewModel.isTestingAPI ? "Testing..." : "Test Connection",
                        isLoading: viewModel.isTestingAPI
                    ) {
                        Task { await viewModel.testAPIConnection() }
                    }
                }

                if let msg = viewModel.apiStatusMessage {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(viewModel.apiStatusIsError ? HUDTheme.statusRed : HUDTheme.statusGreen)
                            .frame(width: 5.5, height: 5.5)
                        Text(msg)
                            .font(.system(size: 11))
                            .foregroundStyle(viewModel.apiStatusIsError ? HUDTheme.statusRed : HUDTheme.textSecondary)
                    }
                }

                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("API BACKEND")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(HUDTheme.textMuted)
                        InlineSegmentedControl(
                            options: APIBackend.allCases,
                            selection: viewModel.settings.apiBackend,
                            title: { $0.displayName }
                        ) { viewModel.selectAPIBackend($0) }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("ASSISTANT PIPELINE")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(HUDTheme.textMuted)
                        InlineSegmentedControl(
                            options: AssistantPipelineMode.allCases,
                            selection: viewModel.settings.pipelineMode,
                            title: { $0.displayName }
                        ) { viewModel.selectPipelineMode($0) }
                    }
                }
            }

            hairline

            // Audio, Vision & HUD Glass Controls
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("AUDIO SOURCE")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(HUDTheme.textMuted)
                        InlineSegmentedControl(
                            options: AudioSourceMode.allCases,
                            selection: viewModel.settings.audioSourceMode,
                            title: { $0.displayName }
                        ) { viewModel.selectAudioSourceMode($0) }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("VISION TRIGGER MODE")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(HUDTheme.textMuted)
                        InlineSegmentedControl(
                            options: VisionTriggerMode.allCases,
                            selection: viewModel.settings.visionTriggerMode,
                            title: { visionShortLabel($0) }
                        ) { viewModel.selectVisionTriggerMode($0) }
                        Text(viewModel.settings.visionTriggerMode.summary)
                            .font(.system(size: 10.5))
                            .foregroundStyle(HUDTheme.textMuted)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("STEALTH HUD OPACITY")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HUDTheme.textMuted)
                            Spacer()
                            Text(verbatim: "\(Int(viewModel.settings.hudOpacity * 100))%")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(HUDTheme.textSecondary)
                        }
                        StudioOpacitySlider(value: viewModel.settings.hudOpacity, range: 0.45...1.0) {
                            viewModel.updateHUDOpacity($0)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("STEALTH PANEL LEVEL")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(HUDTheme.textMuted)
                        InlineSegmentedControl(
                            options: StealthPanelLevel.allCases,
                            selection: viewModel.panelLevel,
                            title: { $0 == .floating ? "Floating" : "Status Bar" }
                        ) { viewModel.updatePanelLevel($0) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 11) {
                    Text("LIVE INTERVIEW BEHAVIOR")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HUDTheme.textMuted)

                    InlineToggleRow(
                        title: "Auto-Delegate from Live Observer",
                        subtitle: "Automatically stream answers when Gemini 4 Live detects a question.",
                        isOn: viewModel.settings.autoDelegateFromObserver
                    ) {
                        viewModel.setAutoDelegateFromObserver($0)
                    }
                    InlineToggleRow(
                        title: "Async Live Local Memory Updates",
                        subtitle: "Track commitments & constraints off the critical path (0ms TTFT impact).",
                        isOn: viewModel.settings.enableAsyncLiveMemoryUpdates
                    ) {
                        viewModel.setEnableAsyncLiveMemoryUpdates($0)
                    }
                    InlineToggleRow(
                        title: "Include Clipboard Context",
                        subtitle: "Zero-indicator pasteboard awareness for copied code snippets.",
                        isOn: viewModel.settings.includeClipboardContext
                    ) {
                        viewModel.setIncludeClipboardContext($0)
                    }
                    InlineToggleRow(
                        title: "Include Active App / Window",
                        subtitle: "Attach foreground app title (e.g. CoderPad, Xcode, Zoom).",
                        isOn: viewModel.settings.includeActiveWindowContext
                    ) {
                        viewModel.setIncludeActiveWindowContext($0)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            hairline

            // Ambient Presence & Progressive Disclosure (v0.0.3)
            ambientPresenceSection

            hairline

            // Multi-Display Routing (Independent HUD Display vs Capture Target)
            multiDisplayRoutingSection

            hairline

            // Stealth Audit & macOS Privacy Permissions
            stealthAndPermissionsSection

            hairline

            // 19 Carbon Global Hotkeys Cheatsheet
            hotkeysCheatsheetSection

            hairline

            HStack {
                Text("Maintenance Studio closes cleanly when entering Stealth Interview Mode. All 19 Carbon global hotkeys stay active without Accessibility permissions.")
                    .font(.system(size: 11))
                    .foregroundStyle(HUDTheme.textMuted)
                Spacer()
                QuietPrimaryButton(systemImage: "power", label: "Quit InterviewMate", isDestructive: true) {
                    viewModel.quitApplication()
                }
            }
        }
    }

    private var ambientPresenceSection: some View {
        let ambient = viewModel.settings.ambient
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("AMBIENT PRESENCE & PROGRESSIVE DISCLOSURE (V0.0.3)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HUDTheme.textMuted)
                Text("Stay peripheral during interviews: start as a quiet top-center capsule, whisper 1–2 line cues, and auto-expand only for code, diffs, or explicit expansion.")
                    .font(.system(size: 11))
                    .foregroundStyle(HUDTheme.textMuted)
            }

            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("LAUNCH POSTURE")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HUDTheme.textMuted)
                    InlineSegmentedControl(
                        options: AmbientPresenceStyle.allCases,
                        selection: ambient.presenceStyle,
                        title: { presenceShortLabel($0) }
                    ) { viewModel.setAmbientPresenceStyle($0) }
                    Text(ambient.presenceStyle.subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(HUDTheme.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 6) {
                    Text("SURFACE MATERIAL")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HUDTheme.textMuted)
                    InlineSegmentedControl(
                        options: AmbientSurfaceStyle.allCases,
                        selection: ambient.surfaceStyle,
                        title: { $0.displayName }
                    ) { viewModel.setAmbientSurfaceStyle($0) }
                    Text(ambient.surfaceStyle.subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(HUDTheme.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    InlineToggleRow(
                        title: "Proactive Micro-Whispers",
                        subtitle: "Allow Live Observer to surface brief edge-case, Big-O, or metric cues with automatic cooldown.",
                        isOn: ambient.enableProactiveWhispers
                    ) { viewModel.setEnableProactiveWhispers($0) }

                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("WHISPER COOLDOWN")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HUDTheme.textMuted)
                            Spacer()
                            Text(verbatim: "\(Int(ambient.whisperCooldownSeconds.rounded()))s")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(HUDTheme.textSecondary)
                        }
                        StudioOpacitySlider(value: ambient.whisperCooldownSeconds, range: 5.0...60.0) {
                            viewModel.setWhisperCooldownSeconds($0.rounded())
                        }
                    }

                    InlineToggleRow(
                        title: "Auto-Expand on Code or Diff",
                        subtitle: "Automatically escalate Whisper Ribbon to Expanded HUD when code blocks or debug diffs stream.",
                        isOn: ambient.autoExpandOnCodeOrDiff
                    ) { viewModel.setAutoExpandOnCodeOrDiff($0) }

                    InlineToggleRow(
                        title: "Top-Center Camera Anchor",
                        subtitle: "Align the Ambient capsule near your webcam for natural eye-line glancing.",
                        isOn: ambient.defaultAnchorTopCenter
                    ) { viewModel.setDefaultAnchorTopCenter($0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 12) {
                    InlineToggleRow(
                        title: "Ghost Dimming on Idle",
                        subtitle: "Softly dim HUD opacity when idle; hovering or pressing any shortcut wakes instantly.",
                        isOn: ambient.ghostDimEnabled
                    ) { viewModel.setGhostDimEnabled($0) }

                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("GHOST OPACITY / DELAY")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HUDTheme.textMuted)
                            Spacer()
                            Text(verbatim: "\(Int((ambient.ghostOpacity * 100).rounded()))% after \(Int(ambient.ghostDimDelaySeconds.rounded()))s")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(HUDTheme.textSecondary)
                        }
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Opacity")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(HUDTheme.textMuted)
                                StudioOpacitySlider(value: ambient.ghostOpacity, range: 0.20...0.85) {
                                    viewModel.setGhostOpacity($0)
                                }
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Delay")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(HUDTheme.textMuted)
                                StudioOpacitySlider(value: ambient.ghostDimDelaySeconds, range: 3.0...120.0) {
                                    viewModel.setGhostDimDelaySeconds($0.rounded())
                                }
                            }
                        }
                    }

                    InlineToggleRow(
                        title: "Idle Auto-Recede to Dormant",
                        subtitle: "Recede Expanded HUD back to the Dormant Capsule after reading (paused while hovering, typing, or viewing diffs).",
                        isOn: ambient.autoRecedeEnabled
                    ) { viewModel.setAutoRecedeEnabled($0) }

                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("AUTO-RECEDE DELAY")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HUDTheme.textMuted)
                            Spacer()
                            Text(verbatim: "\(Int(ambient.autoRecedeDelaySeconds.rounded()))s")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(HUDTheme.textSecondary)
                        }
                        StudioOpacitySlider(value: ambient.autoRecedeDelaySeconds, range: 8.0...300.0) {
                            viewModel.setAutoRecedeDelaySeconds($0.rounded())
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var multiDisplayRoutingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("MULTI-DISPLAY ROUTING (INDEPENDENT HUD VS. CAPTURE DISPLAY)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HUDTheme.textMuted)
                    Text("Keep the Stealth HUD near your camera display while capturing CoderPad / IDE on your main monitor. Press ⌥⇧M anytime to move the HUD.")
                        .font(.system(size: 11))
                        .foregroundStyle(HUDTheme.textMuted)
                }
                Spacer(minLength: 8)
                QuietGhostButton(systemImage: "arrow.clockwise", label: "Refresh", tint: HUDTheme.accent) {
                    viewModel.refreshConnectedDisplays()
                }
            }

            if !viewModel.connectedDisplays.isEmpty {
                HStack(spacing: 8) {
                    ForEach(viewModel.connectedDisplays) { display in
                        HStack(spacing: 6) {
                            Image(systemName: display.isBuiltIn ? "laptopcomputer" : "display")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(HUDTheme.accent)
                            Text(display.name)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(HUDTheme.textPrimary)
                                .lineLimit(1)
                            Text(display.resolutionSummary)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(HUDTheme.textMuted)
                            if display.isBuiltIn {
                                QuietTag(text: "Built-in")
                            }
                            if display.isPrimary {
                                QuietTag(text: "Primary", dotColor: HUDTheme.statusGreen)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 7.5, style: .continuous).fill(HUDTheme.surfaceSubtle))
                        .overlay(RoundedRectangle(cornerRadius: 7.5, style: .continuous).strokeBorder(HUDTheme.hairline, lineWidth: 0.75))
                    }
                }
            }

            HStack(alignment: .top, spacing: 16) {
                // Stealth HUD Display selector
                VStack(alignment: .leading, spacing: 6) {
                    Text("STEALTH HUD DISPLAY")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HUDTheme.textMuted)

                    displayOptionRow(
                        title: "Active Display",
                        subtitle: "Opens on whichever screen your cursor is active on.",
                        isSelected: viewModel.settings.hudDisplayMode == .followActive
                    ) {
                        viewModel.setHUDDisplayMode(.followActive)
                    }
                    displayOptionRow(
                        title: "Primary (Camera)",
                        subtitle: "Pins the HUD to your primary/camera display for natural eye line.",
                        isSelected: viewModel.settings.hudDisplayMode == .primaryDisplay
                    ) {
                        viewModel.setHUDDisplayMode(.primaryDisplay)
                    }
                    ForEach(viewModel.connectedDisplays) { display in
                        let mode = DisplaySelectionMode.specific(displayID: display.id)
                        displayOptionRow(
                            title: display.name,
                            subtitle: "\(display.resolutionSummary) · \(display.isBuiltIn ? "Built-in" : "External")\(display.isPrimary ? " · Primary" : "")",
                            isSelected: viewModel.settings.hudDisplayMode == mode
                        ) {
                            viewModel.setHUDDisplayMode(mode)
                        }
                    }
                    if case .specific(let missingID) = viewModel.settings.hudDisplayMode,
                       !viewModel.connectedDisplays.contains(where: { $0.id == missingID }) {
                        displayOptionRow(
                            title: "Display #\(missingID) (Disconnected — falls back to Primary)",
                            subtitle: "Pinned display is currently disconnected. Reconnect or pick an active display above.",
                            isSelected: true,
                            isWarning: true
                        ) {}
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Screen Capture Target selector
                VStack(alignment: .leading, spacing: 6) {
                    Text("SCREEN CAPTURE TARGET (⌥⇧S / ⌥⇧Q / ⌥⇧D / OBSERVER)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HUDTheme.textMuted)

                    displayOptionRow(
                        title: "Follow Interview App",
                        subtitle: "Captures your IDE/browser monitor even if HUD is on another screen.",
                        isSelected: viewModel.settings.captureDisplayMode == .followInterviewApp
                    ) {
                        viewModel.setCaptureDisplayMode(.followInterviewApp)
                    }
                    displayOptionRow(
                        title: "Primary Display",
                        subtitle: "Always captures your primary macOS display.",
                        isSelected: viewModel.settings.captureDisplayMode == .primaryDisplay
                    ) {
                        viewModel.setCaptureDisplayMode(.primaryDisplay)
                    }
                    ForEach(viewModel.connectedDisplays) { display in
                        let mode = ScreenCaptureTargetMode.specific(displayID: display.id)
                        displayOptionRow(
                            title: display.name,
                            subtitle: "\(display.resolutionSummary) · \(display.isBuiltIn ? "Built-in" : "External")\(display.isPrimary ? " · Primary" : "")",
                            isSelected: viewModel.settings.captureDisplayMode == mode
                        ) {
                            viewModel.setCaptureDisplayMode(mode)
                        }
                    }
                    if case .specific(let missingID) = viewModel.settings.captureDisplayMode,
                       !viewModel.connectedDisplays.contains(where: { $0.id == missingID }) {
                        displayOptionRow(
                            title: "Display #\(missingID) (Disconnected — falls back to Primary)",
                            subtitle: "Pinned display is currently disconnected. Capture safely falls back to Primary.",
                            isSelected: true,
                            isWarning: true
                        ) {}
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func displayOptionRow(
        title: String,
        subtitle: String,
        isSelected: Bool,
        isWarning: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let highlight = isWarning ? HUDTheme.statusAmber : HUDTheme.accent
        return Button(action: action) {
            HStack(spacing: 9) {
                Circle()
                    .fill(isSelected ? highlight : Color.clear)
                    .frame(width: 6.5, height: 6.5)
                    .overlay(
                        Circle()
                            .strokeBorder(isSelected ? highlight : Color.white.opacity(0.24), lineWidth: 1.1)
                            .frame(width: 12, height: 12)
                    )
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isWarning ? HUDTheme.statusAmber : HUDTheme.textPrimary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(HUDTheme.textMuted)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(isSelected ? highlight.opacity(0.11) : HUDTheme.surfaceSubtle)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .strokeBorder(isSelected ? highlight.opacity(0.45) : HUDTheme.hairline, lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var stealthAndPermissionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("STEALTH AUDIT & MACOS PRIVACY PERMISSIONS")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HUDTheme.textMuted)
                Spacer()
                QuietChipButton(systemImage: "checkmark.shield", label: "Run Preflight Audit", isDisabled: viewModel.isRunningStealthAudit) {
                    Task { await viewModel.runStealthAudit(includeVisualCaptureTest: false) }
                }
                QuietGhostButton(label: "Refresh Permissions", tint: HUDTheme.accent) {
                    viewModel.refreshPermissions()
                }
            }

            if let report = viewModel.stealthAuditReport {
                let isMaintenance = viewModel.operatingMode == .maintenance
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(report.allWindowsCompliant ? HUDTheme.statusGreen : (isMaintenance ? HUDTheme.accent : HUDTheme.statusAmber))
                            .frame(width: 6.5, height: 6.5)
                        Text(
                            report.allWindowsCompliant
                                ? "Stealth Ready — \(report.windows.count) window(s) compliant (`sharingType == .none`)"
                                : (isMaintenance
                                    ? "Maintenance Studio window is intentionally visible now — stealth enforces automatically when you enter Interview Mode."
                                    : "Stealth verification flagged non-compliant window(s).")
                        )
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(HUDTheme.textPrimary)
                        Spacer()
                    }
                    if !report.notes.isEmpty {
                        ForEach(Array(report.notes.prefix(3).enumerated()), id: \.offset) { _, note in
                            Text("• \(note)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(HUDTheme.textMuted)
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(HUDTheme.surfaceSubtle))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(HUDTheme.hairline, lineWidth: 0.75))
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 8) {
                permissionCard(title: "System Audio (CoreAudio Tap)", state: viewModel.permissions.systemAudio, pane: .systemAudio, request: nil)
                permissionCard(title: "Microphone", state: viewModel.permissions.microphone, pane: .microphone, request: { Task { await viewModel.requestMicrophonePermission() } })
                permissionCard(title: "Screen Recording", state: viewModel.permissions.screenRecording, pane: .screenRecording, request: { viewModel.requestScreenRecordingPermission() })
                permissionCard(title: "Speech Recognition", state: viewModel.permissions.speechRecognition, pane: .speechRecognition, request: { Task { await viewModel.requestSpeechPermission() } })
            }
        }
    }

    private func permissionCard(
        title: String,
        state: PermissionState,
        pane: PrivacySettingsPane,
        request: (() -> Void)?
    ) -> some View {
        let dot: Color = {
            switch state {
            case .granted: return HUDTheme.statusGreen
            case .denied: return HUDTheme.statusRed
            case .restricted: return HUDTheme.statusAmber
            case .notDetermined: return HUDTheme.textMuted
            }
        }()
        let statusLabel: String = {
            switch state {
            case .granted: return "Granted"
            case .denied: return "Denied"
            case .restricted: return "Restricted"
            case .notDetermined: return "Not Set"
            }
        }()

        return HStack(spacing: 8) {
            Circle()
                .fill(dot)
                .frame(width: 6.5, height: 6.5)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(HUDTheme.textPrimary)
                    .lineLimit(1)
                Text(statusLabel)
                    .font(.system(size: 10))
                    .foregroundStyle(HUDTheme.textMuted)
            }
            Spacer(minLength: 4)
            if let request, state != .granted {
                QuietChipButton(label: "Allow", action: request)
            }
            QuietGhostButton(label: "Open", tint: HUDTheme.textSecondary) {
                viewModel.openPrivacySettings(for: pane)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(HUDTheme.surfaceSubtle)
        )
    }

    private var hotkeysCheatsheetSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("19 CARBON GLOBAL HOTKEYS (ZERO ACCESSIBILITY PERMISSION)")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(HUDTheme.textMuted)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                ForEach(GlobalHotKeyAction.allCases, id: \.self) { action in
                    HStack(spacing: 6) {
                        Text(action.shortcutDisplay)
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(HUDTheme.textPrimary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4.5, style: .continuous).fill(HUDTheme.surfaceChip))
                            .fixedSize()
                        Text(action.label)
                            .font(.system(size: 10.5))
                            .foregroundStyle(HUDTheme.textMuted)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private func presenceShortLabel(_ style: AmbientPresenceStyle) -> String {
        switch style {
        case .ambientWhisperFirst: return "Whisper"
        case .ambientAutoExpand: return "Auto-Expand"
        case .classicHUD: return "Classic HUD"
        }
    }

    private func visionShortLabel(_ mode: VisionTriggerMode) -> String {
        switch mode {
        case .dynamicOnDemand: return "Dynamic"
        case .windowSwitchDiffGated: return "App-Switch"
        case .continuous1FPSDiffGated: return "1 FPS Diff"
        case .off: return "Off"
        }
    }

    private func shortModelName(_ modelID: String) -> String {
        let found = GeminiModel.find(id: modelID, in: viewModel.availableReasonerModels + GeminiModel.curatedPresets)
        return found.displayName.replacingOccurrences(of: "Gemini ", with: "")
    }

    private func formatTokenWindow(input: Int?, output: Int?) -> String? {
        func compact(_ count: Int) -> String {
            if count >= 1_000_000 {
                let m = Double(count) / 1_048_576.0
                return abs(m.rounded() - m) < 0.05 ? "\(Int(m.rounded()))M" : String(format: "%.1fM", m)
            } else if count >= 1_000 {
                let k = Double(count) / 1_024.0
                return "\(Int(k.rounded()))k"
            }
            return "\(count)"
        }
        switch (input, output) {
        case let (i?, o?): return "\(compact(i)) in / \(compact(o)) out"
        case let (i?, nil): return "\(compact(i)) in"
        case let (nil, o?): return "\(compact(o)) out"
        case (nil, nil): return nil
        }
    }
}

private struct StudioOpacitySlider: View {
    let value: Double
    let range: ClosedRange<Double>
    let onChange: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let span = max(0.001, range.upperBound - range.lowerBound)
            let progress = min(1.0, max(0.0, (value - range.lowerBound) / span))
            let knobX = progress * max(1, geo.size.width - 14)

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.10))
                    .frame(height: 5)
                Capsule(style: .continuous)
                    .fill(HUDTheme.accent)
                    .frame(width: max(6, knobX + 7), height: 5)
                Circle()
                    .fill(Color.white)
                    .frame(width: 14, height: 14)
                    .offset(x: knobX)
            }
            .frame(height: 18)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let pct = min(1.0, max(0.0, drag.location.x / max(1, geo.size.width)))
                        onChange(range.lowerBound + pct * span)
                    }
            )
        }
        .frame(height: 18)
    }
}
