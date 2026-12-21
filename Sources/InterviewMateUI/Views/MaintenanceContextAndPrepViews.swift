import InterviewMateCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Tab 3: Context Documents & Global Memory Library

struct MaintenanceContextDocsTab: View {
    @Bindable var viewModel: InterviewSessionViewModel

    @State private var isDropTargeted = false
    @State private var showAddProjectForm = false
    @State private var newProjectName = ""
    @State private var newProjectRole = ""
    @State private var newProjectSummary = ""
    @State private var newProjectMetrics = ""
    @State private var newProjectStack = ""

    @State private var showAddStoryForm = false
    @State private var newStoryTitle = ""
    @State private var newStoryAction = ""
    @State private var newStoryResult = ""
    @State private var newStoryThemes = ""

    @State private var showAddNoteForm = false
    @State private var newNoteTopic = ""
    @State private var newNoteCategory = "Systems"
    @State private var newNotePoint = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let status = viewModel.memoryStatusMessage {
                HStack(spacing: 8) {
                    Circle()
                        .fill(viewModel.memoryStatusIsError ? HUDTheme.statusRed : HUDTheme.statusGreen)
                        .frame(width: 6, height: 6)
                    Text(status)
                        .font(.system(size: 11.5))
                        .foregroundStyle(viewModel.memoryStatusIsError ? HUDTheme.statusRed : HUDTheme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(HUDTheme.surfaceSubtle))
            }

            // 1. Context Document Updating Library (CV, Research Decks, Briefs, RFCs)
            contextDocumentsSection

            // 2. Pending Extracted Updates Confirmation Queue (strict zero auto-mutation)
            if !viewModel.pendingDocumentCandidates.isEmpty {
                pendingCandidatesSection(
                    title: "PENDING DOCUMENT EXTRACTIONS (REVIEW BEFORE SAVING)",
                    candidates: viewModel.pendingDocumentCandidates,
                    onSetStatus: { viewModel.setDocumentCandidateStatus(id: $0, status: $1) },
                    onCommit: { viewModel.commitApprovedDocumentCandidates() }
                )
            }

            hairline

            // 3. Structured Global Memory Cards (Projects, STAR Stories, Tech Notes, Facts)
            projectsSection
            hairline
            storiesSection
            hairline
            technicalNotesAndFactsSection
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(HUDTheme.hairline)
            .frame(height: 0.75)
    }

    // MARK: - Context Document Library

    private var contextDocumentsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("CONTEXT DOCUMENTS (CV · RESEARCH PROJECT DECKS · ARCHITECTURE DOCS)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HUDTheme.textMuted)
                Spacer()
                Text(verbatim: "\(viewModel.globalMemory.documents.count) document(s)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(HUDTheme.textSecondary)
            }

            // Upload / Drop Zone Box
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("Upload as:")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(HUDTheme.textMuted)
                    ForEach(ContextDocumentKind.allCases) { kind in
                        QuietChipButton(
                            systemImage: kind.iconName,
                            label: kind.displayName,
                            isSelected: viewModel.uploadDocumentKind == kind
                        ) {
                            viewModel.uploadDocumentKind = kind
                        }
                    }
                }

                HStack(spacing: 8) {
                    InlineTextFieldBox(
                        placeholder: "Optional document title (e.g. KV-Cache Research Deck v2)",
                        text: $viewModel.documentTitleInput,
                        isPreviewMode: viewModel.isPreviewMode
                    )
                    .frame(maxWidth: 260)

                    InlineTextFieldBox(
                        placeholder: "Drop .pdf/.md/.txt here or paste file path...",
                        text: $viewModel.documentImportPathInput,
                        isPreviewMode: viewModel.isPreviewMode,
                        monospaced: true,
                        onSubmit: { Task { await viewModel.importContextDocumentFromPathInput() } }
                    )

                    QuietChipButton(label: "Import Path") {
                        Task { await viewModel.importContextDocumentFromPathInput() }
                    }

                    QuietPrimaryButton(
                        systemImage: "doc.badge.plus",
                        label: viewModel.isImportingDocument ? "Importing..." : "Upload File",
                        isLoading: viewModel.isImportingDocument
                    ) {
                        Task {
                            let title = viewModel.documentTitleInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            _ = await viewModel.pickAndImportContextDocument(
                                kind: viewModel.uploadDocumentKind,
                                title: title.isEmpty ? nil : title
                            )
                            viewModel.documentTitleInput = ""
                        }
                    }
                }

                Text("Smart SHA-256 update detection: uploading a new CV replaces the active CV cleanly; re-uploading or replacing a Research Deck tracks diffs for targeted card extraction.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(HUDTheme.textMuted)
            }
            .padding(13)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isDropTargeted ? HUDTheme.accent.opacity(0.12) : HUDTheme.surfaceSubtle)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isDropTargeted ? HUDTheme.accent : HUDTheme.hairline,
                        style: StrokeStyle(lineWidth: isDropTargeted ? 1.2 : 0.75, dash: isDropTargeted ? [5, 3] : [])
                    )
            )
            .modifier(
                PreviewSafeFileDropModifier(
                    isPreviewMode: viewModel.isPreviewMode,
                    isTargeted: $isDropTargeted
                ) { fileURL in
                    let kind = viewModel.uploadDocumentKind
                    Task { @MainActor in
                        _ = await viewModel.importContextDocument(from: fileURL, kind: kind)
                    }
                }
            )

            // Kind Filter Row
            HStack(spacing: 6) {
                QuietChipButton(label: "All (\(viewModel.globalMemory.documents.count))", isSelected: viewModel.selectedDocumentKindFilter == nil) {
                    viewModel.selectedDocumentKindFilter = nil
                }
                ForEach(ContextDocumentKind.allCases) { kind in
                    let count = viewModel.globalMemory.documents.filter { $0.kind == kind }.count
                    if count > 0 {
                        QuietChipButton(
                            label: "\(kind.displayName) (\(count))",
                            isSelected: viewModel.selectedDocumentKindFilter == kind
                        ) {
                            viewModel.selectedDocumentKindFilter = kind
                        }
                    }
                }
            }

            // Document List Rows
            if viewModel.filteredContextDocuments.isEmpty {
                Text("No documents uploaded yet. Upload your CV or a Research Project Deck (.pdf, .md, .txt) above.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HUDTheme.textMuted)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 8) {
                    ForEach(viewModel.filteredContextDocuments) { doc in
                        documentRow(doc)
                    }
                }
            }
        }
    }

    private func documentRow(_ doc: ContextDocumentRecord) -> some View {
        let isAnalyzing = viewModel.analyzingDocumentID == doc.id
        let pageLabel = doc.pageCount.map { "\($0)p · " } ?? ""
        let shortHash = String(doc.contentHash.prefix(8))

        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: doc.kind.iconName)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(HUDTheme.accent)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(HUDTheme.accentSoft))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(doc.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(HUDTheme.textPrimary)
                    QuietTag(text: doc.kind.displayName)
                    Text(verbatim: "#\(shortHash)")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(HUDTheme.textMuted)
                }
                Text(verbatim: "\(doc.filename) · \(pageLabel)\(doc.extractedText.count) chars")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(HUDTheme.textMuted)
                if !doc.summary.isEmpty {
                    Text(doc.summary)
                        .font(.system(size: 11))
                        .foregroundStyle(HUDTheme.textSecondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                QuietPrimaryButton(
                    systemImage: "sparkles",
                    label: isAnalyzing ? "Analyzing..." : "Analyze & Extract Updates",
                    isLoading: isAnalyzing
                ) {
                    Task { await viewModel.analyzeDocumentForUpdates(documentID: doc.id) }
                }

                QuietChipButton(systemImage: "arrow.triangle.2.circlepath", label: "Replace / Update") {
                    Task {
                        _ = await viewModel.pickAndImportContextDocument(
                            kind: doc.kind,
                            title: doc.title,
                            replacingDocumentID: doc.id
                        )
                    }
                }

                QuietGhostButton(systemImage: "trash", tint: HUDTheme.textMuted, hoverTint: HUDTheme.statusRed) {
                    viewModel.deleteContextDocument(id: doc.id)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(HUDTheme.surfaceSubtle)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(HUDTheme.hairline, lineWidth: 0.75)
        )
    }

    // MARK: - Pending Extracted Card Queue

    private func pendingCandidatesSection(
        title: String,
        candidates: [MemoryPromotionCandidate],
        onSetStatus: @escaping (UUID, MemoryPromotionStatus) -> Void,
        onCommit: @escaping () -> Void
    ) -> some View {
        let approvedCount = candidates.filter { $0.status == .approved && $0.category.promotesToGlobalByDefault }.count
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HUDTheme.accent)
                Spacer()
                QuietPrimaryButton(
                    systemImage: "checkmark.circle",
                    label: "Commit Approved (\(approvedCount))",
                    isDisabled: approvedCount == 0,
                    action: onCommit
                )
            }

            VStack(spacing: 8) {
                ForEach(candidates) { candidate in
                    promotionCandidateRow(candidate: candidate, onSetStatus: onSetStatus)
                }
            }
        }
        .padding(13)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(HUDTheme.accent.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(HUDTheme.accent.opacity(0.25), lineWidth: 0.8))
    }

    // MARK: - Structured Global Memory Sections

    private var projectsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("PROJECT CARDS (\(viewModel.globalMemory.projects.count))")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HUDTheme.textMuted)
                Spacer()
                QuietChipButton(systemImage: showAddProjectForm ? "minus" : "plus", label: showAddProjectForm ? "Close" : "Add Project") {
                    showAddProjectForm.toggle()
                }
            }

            if showAddProjectForm {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        InlineTextFieldBox(placeholder: "Project Name", text: $newProjectName, isPreviewMode: viewModel.isPreviewMode)
                        InlineTextFieldBox(placeholder: "Role (e.g. Staff Lead)", text: $newProjectRole, isPreviewMode: viewModel.isPreviewMode)
                    }
                    InlineTextFieldBox(placeholder: "Summary & Impact", text: $newProjectSummary, isPreviewMode: viewModel.isPreviewMode)
                    HStack(spacing: 8) {
                        InlineTextFieldBox(placeholder: "Metrics CSV (e.g. 2.4M RPS, 3.8ms p99)", text: $newProjectMetrics, isPreviewMode: viewModel.isPreviewMode)
                        InlineTextFieldBox(placeholder: "Stack CSV (e.g. Go, Rust, Kafka)", text: $newProjectStack, isPreviewMode: viewModel.isPreviewMode)
                        QuietPrimaryButton(label: "Save Card") {
                            viewModel.addProjectCard(
                                name: newProjectName,
                                role: newProjectRole,
                                summary: newProjectSummary,
                                metricsCSV: newProjectMetrics,
                                stackCSV: newProjectStack
                            )
                            newProjectName = ""; newProjectRole = ""; newProjectSummary = ""; newProjectMetrics = ""; newProjectStack = ""
                            showAddProjectForm = false
                        }
                    }
                }
                .padding(11)
                .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(HUDTheme.surfaceSubtle))
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(viewModel.globalMemory.projects) { project in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(project.name)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(HUDTheme.textPrimary)
                                .lineLimit(1)
                            Spacer()
                            QuietGhostButton(systemImage: "xmark", tint: HUDTheme.textMuted, hoverTint: HUDTheme.statusRed) {
                                viewModel.deleteProjectCard(id: project.id)
                            }
                        }
                        if !project.role.isEmpty {
                            Text(project.role)
                                .font(.system(size: 10.5))
                                .foregroundStyle(HUDTheme.accent)
                        }
                        Text(project.summary)
                            .font(.system(size: 11))
                            .foregroundStyle(HUDTheme.textSecondary)
                            .lineLimit(2)
                        if !project.metrics.isEmpty {
                            Text(project.metrics.joined(separator: " · "))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(HUDTheme.statusGreen)
                                .lineLimit(1)
                        }
                    }
                    .padding(11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(HUDTheme.surfaceSubtle))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(HUDTheme.hairline, lineWidth: 0.75))
                }
            }
        }
    }

    private var storiesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("STAR STORIES (\(viewModel.globalMemory.stories.count))")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HUDTheme.textMuted)
                Spacer()
                QuietChipButton(systemImage: showAddStoryForm ? "minus" : "plus", label: showAddStoryForm ? "Close" : "Add Story") {
                    showAddStoryForm.toggle()
                }
            }

            if showAddStoryForm {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        InlineTextFieldBox(placeholder: "Story Title", text: $newStoryTitle, isPreviewMode: viewModel.isPreviewMode)
                        InlineTextFieldBox(placeholder: "Themes CSV (e.g. ownership, conflict)", text: $newStoryThemes, isPreviewMode: viewModel.isPreviewMode)
                    }
                    InlineTextFieldBox(placeholder: "Personal 'I' Action", text: $newStoryAction, isPreviewMode: viewModel.isPreviewMode)
                    HStack(spacing: 8) {
                        InlineTextFieldBox(placeholder: "Measurable Result", text: $newStoryResult, isPreviewMode: viewModel.isPreviewMode)
                        QuietPrimaryButton(label: "Save Story") {
                            viewModel.addStoryCard(title: newStoryTitle, action: newStoryAction, result: newStoryResult, themesCSV: newStoryThemes)
                            newStoryTitle = ""; newStoryAction = ""; newStoryResult = ""; newStoryThemes = ""
                            showAddStoryForm = false
                        }
                    }
                }
                .padding(11)
                .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(HUDTheme.surfaceSubtle))
            }

            ForEach(viewModel.globalMemory.stories) { story in
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(story.title)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(HUDTheme.textPrimary)
                            ForEach(story.themes.prefix(3), id: \.self) { theme in
                                QuietTag(text: theme)
                            }
                        }
                        if !story.result.isEmpty {
                            Text("Result: \(story.result)")
                                .font(.system(size: 11))
                                .foregroundStyle(HUDTheme.textSecondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer()
                    QuietGhostButton(systemImage: "xmark", tint: HUDTheme.textMuted, hoverTint: HUDTheme.statusRed) {
                        viewModel.deleteStoryCard(id: story.id)
                    }
                }
                .padding(11)
                .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(HUDTheme.surfaceSubtle))
            }
        }
    }

    private var technicalNotesAndFactsSection: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("TECHNICAL NOTES (\(viewModel.globalMemory.technicalNotes.count))")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HUDTheme.textMuted)
                    Spacer()
                    QuietChipButton(systemImage: "plus", label: "Add") { showAddNoteForm.toggle() }
                }

                if showAddNoteForm {
                    VStack(spacing: 6) {
                        InlineTextFieldBox(placeholder: "Topic", text: $newNoteTopic, isPreviewMode: viewModel.isPreviewMode)
                        InlineTextFieldBox(placeholder: "Key technical insight", text: $newNotePoint, isPreviewMode: viewModel.isPreviewMode)
                        HStack {
                            Spacer()
                            QuietPrimaryButton(label: "Save Note") {
                                viewModel.addTechnicalNoteCard(topic: newNoteTopic, category: newNoteCategory, keyPoint: newNotePoint)
                                newNoteTopic = ""; newNotePoint = ""; showAddNoteForm = false
                            }
                        }
                    }
                    .padding(9)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(HUDTheme.surfaceSubtle))
                }

                ForEach(viewModel.globalMemory.technicalNotes) { note in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(note.topic)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(HUDTheme.textPrimary)
                            if let pt = note.keyPoints.first {
                                Text(pt)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(HUDTheme.textSecondary)
                                    .lineLimit(2)
                            }
                        }
                        Spacer()
                        QuietGhostButton(systemImage: "xmark", tint: HUDTheme.textMuted, hoverTint: HUDTheme.statusRed) {
                            viewModel.deleteTechnicalNoteCard(id: note.id)
                        }
                    }
                    .padding(9)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(HUDTheme.surfaceSubtle))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 8) {
                Text("PERMANENT FACTS & PREFERENCES (\(viewModel.globalMemory.permanentFacts.count))")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HUDTheme.textMuted)

                HStack(spacing: 6) {
                    InlineTextFieldBox(
                        placeholder: "Add permanent preference or grounding rule...",
                        text: $viewModel.newFactInput,
                        isPreviewMode: viewModel.isPreviewMode,
                        onSubmit: { viewModel.addPermanentFact() }
                    )
                    QuietChipButton(label: "Add") { viewModel.addPermanentFact() }
                }

                ForEach(viewModel.globalMemory.permanentFacts, id: \.self) { fact in
                    HStack(spacing: 8) {
                        Text("• \(fact)")
                            .font(.system(size: 11))
                            .foregroundStyle(HUDTheme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        QuietGhostButton(systemImage: "xmark", tint: HUDTheme.textMuted, hoverTint: HUDTheme.statusRed) {
                            viewModel.removePermanentFact(fact)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7.5, style: .continuous).fill(HUDTheme.surfaceSubtle))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Tab 4: Session Prep & Post-Interview Review

struct MaintenancePrepReviewTab: View {
    @Bindable var viewModel: InterviewSessionViewModel

    @State private var companyDraft = ""
    @State private var roleDraft = ""
    @State private var jdDraft = ""
    @State private var prepNotesDraft = ""
    @State private var isSyncingDrafts = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Session Switcher & Actions
            sessionSelectorBar

            if let status = viewModel.memoryStatusMessage {
                HStack(spacing: 8) {
                    Circle()
                        .fill(viewModel.memoryStatusIsError ? HUDTheme.statusRed : HUDTheme.statusGreen)
                        .frame(width: 6, height: 6)
                    Text(status)
                        .font(.system(size: 11.5))
                        .foregroundStyle(viewModel.memoryStatusIsError ? HUDTheme.statusRed : HUDTheme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(HUDTheme.surfaceSubtle))
            }

            // Two-section layout: Prep & Post-Interview Review
            prepSection

            Rectangle()
                .fill(HUDTheme.hairline)
                .frame(height: 0.75)

            reviewSection
        }
        .onAppear { syncDraftsFromActiveSession() }
        .onDisappear { flushDirtySessionDrafts() }
        .onChange(of: viewModel.activeSession?.id) { _, _ in syncDraftsFromActiveSession() }
    }

    private func syncDraftsFromActiveSession() {
        isSyncingDrafts = true
        companyDraft = viewModel.activeSession?.companyName ?? ""
        roleDraft = viewModel.activeSession?.roleTitle ?? ""
        jdDraft = viewModel.activeSession?.jobDescription ?? ""
        prepNotesDraft = viewModel.activeSession?.prepBrief?.customPrepNotes ?? ""
        DispatchQueue.main.async {
            isSyncingDrafts = false
        }
    }

    private func flushDirtySessionDrafts() {
        guard !viewModel.isPreviewMode, viewModel.operatingMode == .maintenance else { return }
        let trimmedCompany = companyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRole = roleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasTypedContent = !trimmedCompany.isEmpty || !trimmedRole.isEmpty || !jdDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if viewModel.activeSession == nil && !hasTypedContent {
            return
        }
        let existingCompany = viewModel.activeSession?.companyName ?? ""
        let existingRole = viewModel.activeSession?.roleTitle ?? ""
        let existingJD = viewModel.activeSession?.jobDescription ?? ""
        let existingNotes = viewModel.activeSession?.prepBrief?.customPrepNotes ?? ""
        var dirty = false
        if trimmedCompany != existingCompany || trimmedRole != existingRole || jdDraft != existingJD {
            viewModel.ensureActiveSessionExists()
            viewModel.activeSession?.companyName = trimmedCompany
            viewModel.activeSession?.roleTitle = trimmedRole
            viewModel.activeSession?.jobDescription = jdDraft
            dirty = true
        }
        if prepNotesDraft != existingNotes && (viewModel.activeSession?.prepBrief != nil || !prepNotesDraft.isEmpty) {
            viewModel.updatePrepNotes(prepNotesDraft)
            dirty = false // updatePrepNotes already scheduled save
        }
        if dirty {
            viewModel.saveActiveSession(debounced: false)
        }
    }

    private var sessionSelectorBar: some View {
        HStack(spacing: 8) {
            PreviewSafeScrollView(.horizontal, showsIndicators: false, isPreviewMode: viewModel.isPreviewMode) {
                HStack(spacing: 6) {
                    ForEach(viewModel.sessionSummaries) { summary in
                        QuietChipButton(
                            label: summary.title,
                            isSelected: viewModel.activeSession?.id == summary.id
                        ) {
                            viewModel.selectSession(id: summary.id)
                        }
                    }
                }
            }
            Spacer(minLength: 8)
            QuietChipButton(systemImage: "plus", label: "New Session") {
                _ = viewModel.createSession(company: "New Company", role: "Engineer", roundMode: viewModel.activePresetProfile.interviewMode)
                syncDraftsFromActiveSession()
            }
            if let currentID = viewModel.activeSession?.id {
                QuietGhostButton(systemImage: "trash", tint: HUDTheme.textMuted, hoverTint: HUDTheme.statusRed) {
                    viewModel.deleteSession(id: currentID)
                    syncDraftsFromActiveSession()
                }
            }
        }
    }

    private var prepSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("SESSION PREP BRIEF")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HUDTheme.textMuted)
                Spacer()
                QuietPrimaryButton(
                    systemImage: "sparkles",
                    label: viewModel.isGeneratingPrepBrief ? "Synthesizing..." : "Generate Prep Brief",
                    isLoading: viewModel.isGeneratingPrepBrief
                ) {
                    applySessionMetadataEdits()
                    Task { await viewModel.runPrepSession() }
                }
            }

            HStack(spacing: 10) {
                InlineTextFieldBox(placeholder: "Company (e.g. Stripe)", text: $companyDraft, isPreviewMode: viewModel.isPreviewMode, onSubmit: applySessionMetadataEdits)
                    .onChange(of: companyDraft) { _, next in
                        guard !isSyncingDrafts, !viewModel.isPreviewMode, viewModel.operatingMode == .maintenance else { return }
                        let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard trimmed != (viewModel.activeSession?.companyName ?? "") else { return }
                        if viewModel.activeSession == nil && trimmed.isEmpty { return }
                        viewModel.ensureActiveSessionExists()
                        viewModel.activeSession?.companyName = trimmed
                        viewModel.saveActiveSession(debounced: true)
                    }
                InlineTextFieldBox(placeholder: "Role (e.g. Staff Systems Engineer)", text: $roleDraft, isPreviewMode: viewModel.isPreviewMode, onSubmit: applySessionMetadataEdits)
                    .onChange(of: roleDraft) { _, next in
                        guard !isSyncingDrafts, !viewModel.isPreviewMode, viewModel.operatingMode == .maintenance else { return }
                        let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard trimmed != (viewModel.activeSession?.roleTitle ?? "") else { return }
                        if viewModel.activeSession == nil && trimmed.isEmpty { return }
                        viewModel.ensureActiveSessionExists()
                        viewModel.activeSession?.roleTitle = trimmed
                        viewModel.saveActiveSession(debounced: true)
                    }
                QuietChipButton(label: "Save Meta", action: applySessionMetadataEdits)
            }

            InlineSegmentedControl(
                options: InterviewMode.allCases,
                selection: viewModel.activeSession?.roundMode ?? viewModel.settings.context.interviewMode,
                title: { $0.displayName }
            ) { mode in
                viewModel.ensureActiveSessionExists()
                viewModel.activeSession?.roundMode = mode
                viewModel.saveActiveSession(debounced: false)
            }

            InlineTextEditorBox(
                placeholder: "Paste Job Description or round focus notes...",
                text: $jdDraft,
                height: 64,
                isPreviewMode: viewModel.isPreviewMode
            )
            .onChange(of: jdDraft) { _, next in
                guard !isSyncingDrafts, !viewModel.isPreviewMode, viewModel.operatingMode == .maintenance else { return }
                guard next != (viewModel.activeSession?.jobDescription ?? "") else { return }
                if viewModel.activeSession == nil && next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
                viewModel.ensureActiveSessionExists()
                viewModel.activeSession?.jobDescription = next
                viewModel.saveActiveSession(debounced: true)
            }

            // Prep Topics
            HStack(spacing: 6) {
                InlineTextFieldBox(
                    placeholder: "Add prep topic (e.g. Lock Striping, Idempotency)...",
                    text: $viewModel.newPrepTopicInput,
                    isPreviewMode: viewModel.isPreviewMode,
                    onSubmit: { viewModel.addPrepTopic() }
                )
                QuietChipButton(label: "Add Topic") { viewModel.addPrepTopic() }
            }

            if let topics = viewModel.activeSession?.prepTopics, !topics.isEmpty {
                HStack(spacing: 6) {
                    ForEach(topics, id: \.self) { topic in
                        HStack(spacing: 4) {
                            Text(topic)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(HUDTheme.textSecondary)
                            Button { viewModel.removePrepTopic(topic) } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(HUDTheme.textMuted)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Capsule().fill(HUDTheme.surfaceChip))
                    }
                }
            }

            if let brief = viewModel.activeSession?.prepBrief {
                VStack(alignment: .leading, spacing: 10) {
                    if !brief.topicCheatsheets.isEmpty {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                            ForEach(brief.topicCheatsheets) { sheet in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(sheet.topic)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(HUDTheme.textPrimary)
                                    ForEach(sheet.keyAngles.prefix(2), id: \.self) { angle in
                                        Text("• \(angle)")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(HUDTheme.textSecondary)
                                            .lineLimit(2)
                                    }
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(HUDTheme.surfaceSubtle))
                            }
                        }
                    }

                    InlineTextEditorBox(
                        placeholder: "Custom prep reminders...",
                        text: $prepNotesDraft,
                        height: 52,
                        isPreviewMode: viewModel.isPreviewMode
                    )
                    .onChange(of: prepNotesDraft) { _, next in
                        guard !isSyncingDrafts, !viewModel.isPreviewMode, viewModel.operatingMode == .maintenance else { return }
                        guard next != (viewModel.activeSession?.prepBrief?.customPrepNotes ?? "") else { return }
                        viewModel.updatePrepNotes(next)
                    }
                }
            }
        }
    }

    private func applySessionMetadataEdits() {
        viewModel.ensureActiveSessionExists()
        viewModel.activeSession?.companyName = companyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        viewModel.activeSession?.roleTitle = roleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        viewModel.activeSession?.jobDescription = jdDraft
        viewModel.saveActiveSession(debounced: false)
    }

    private var reviewSection: some View {
        let candidates = viewModel.activeSession?.promotionCandidates ?? []
        let approvedCount = viewModel.approvedPromotionCount
        let live = viewModel.activeSession?.liveMemory ?? .empty

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("POST-INTERVIEW REVIEW & CONFIRMED PROMOTION")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HUDTheme.textMuted)
                    Text("Only explicitly Approved non-Study-Gap items are written into Global Memory.")
                        .font(.system(size: 11))
                        .foregroundStyle(HUDTheme.textMuted)
                }
                Spacer()
                QuietChipButton(
                    systemImage: "sparkles",
                    label: viewModel.isGeneratingReview ? "Generating..." : "Generate Review",
                    isDisabled: viewModel.isGeneratingReview
                ) {
                    Task { await viewModel.generateReviewPromotions() }
                }
                QuietPrimaryButton(
                    systemImage: "arrow.up.doc",
                    label: "Commit Approved (\(approvedCount))",
                    isDisabled: approvedCount == 0
                ) {
                    viewModel.commitApprovedPromotions()
                }
            }

            if !live.qaTakeaways.isEmpty || !live.candidateCommitments.isEmpty {
                HStack(spacing: 10) {
                    QuietTag(text: "\(live.candidateCommitments.count) Commitment(s)", dotColor: HUDTheme.accent)
                    QuietTag(text: "\(live.interviewerConstraints.count) Constraint(s)", dotColor: HUDTheme.statusAmber)
                    QuietTag(text: "\(live.qaTakeaways.count) Q&A Takeaway(s)", dotColor: HUDTheme.statusGreen)
                }
            }

            if candidates.isEmpty {
                Text("Finish a live round and click 'Generate Review' to inspect candidate project metrics, STAR stories, and tech notes for promotion.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HUDTheme.textMuted)
            } else {
                VStack(spacing: 8) {
                    ForEach(candidates) { candidate in
                        promotionCandidateRow(candidate: candidate) { id, status in
                            viewModel.setPromotionStatus(id: id, status: status)
                        }
                    }
                }
            }
        }
    }
}

/// Attaches `.onDrop` for live interactive drag-and-drop while skipping the unsupported AppKit bridge
/// during static `ImageRenderer` `--render-preview` exports.
private struct PreviewSafeFileDropModifier: ViewModifier {
    let isPreviewMode: Bool
    @Binding var isTargeted: Bool
    let onFileURL: @MainActor (URL) -> Void

    func body(content: Content) -> some View {
        if isPreviewMode {
            content
        } else {
            content.onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
                guard let provider = providers.first(where: {
                    $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                }) else { return false }
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let resolvedURL: URL?
                    if let data = item as? Data {
                        resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let url = item as? URL {
                        resolvedURL = url
                    } else {
                        resolvedURL = nil
                    }
                    guard let fileURL = resolvedURL else { return }
                    Task { @MainActor in
                        onFileURL(fileURL)
                    }
                }
                return true
            }
        }
    }
}

// MARK: - Shared Promotion Candidate Card

@MainActor
func promotionCandidateRow(
    candidate: MemoryPromotionCandidate,
    onSetStatus: @escaping (UUID, MemoryPromotionStatus) -> Void
) -> some View {
    let statusDot: Color = {
        switch candidate.status {
        case .approved: return HUDTheme.statusGreen
        case .pending: return HUDTheme.accent
        case .dismissed: return HUDTheme.textMuted
        }
    }()

    return HStack(alignment: .top, spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                QuietTag(text: candidate.category.displayName, dotColor: statusDot)
                Text(candidate.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(candidate.status == .dismissed ? HUDTheme.textMuted : HUDTheme.textPrimary)
                if candidate.category == .studyGap {
                    QuietTag(text: "Local Study Note Only")
                }
            }
            Text(candidate.proposedContent)
                .font(.system(size: 11.5))
                .foregroundStyle(HUDTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if !candidate.rationale.isEmpty {
                Text(candidate.rationale)
                    .font(.system(size: 10.5))
                    .foregroundStyle(HUDTheme.textMuted)
            }
        }

        Spacer(minLength: 8)

        HStack(spacing: 6) {
            if candidate.category.promotesToGlobalByDefault {
                QuietChipButton(
                    systemImage: "checkmark",
                    label: "Approve",
                    isSelected: candidate.status == .approved
                ) {
                    onSetStatus(candidate.id, candidate.status == .approved ? .pending : .approved)
                }
            }
            QuietGhostButton(
                label: candidate.status == .dismissed ? "Restore" : "Dismiss",
                tint: HUDTheme.textMuted
            ) {
                onSetStatus(candidate.id, candidate.status == .dismissed ? .pending : .dismissed)
            }
        }
    }
    .padding(11)
    .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(HUDTheme.surfaceSubtle))
    .overlay(
        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
            .strokeBorder(
                candidate.status == .approved ? HUDTheme.statusGreen.opacity(0.4) : HUDTheme.hairline,
                lineWidth: 0.75
            )
    )
}
