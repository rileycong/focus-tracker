import SwiftUI

/// What the task form sheet presents (issue #16): creating a new task, or
/// editing an existing one pre-filled from its current `TaskItem`.
/// `Identifiable` for `.sheet(item:)` (a fresh ID per presentation, so the
/// same task can be re-opened after a cancel).
struct TaskFormRequest: Identifiable {
    enum Mode {
        case create
        case edit(TaskItem)
    }

    let id = UUID()
    let mode: Mode
    var context: UUID? = nil
    var workspaceScope: TaskPresentationScope? = nil
    var workspacePlacementLabel: String? = nil
}

enum TaskEditorPresentation {
    case sheet
    case inline(metrics: TaskWorkspaceMetrics, onClose: () -> Void)

    var metrics: TaskWorkspaceMetrics? {
        if case .inline(let metrics, _) = self { return metrics }
        return nil
    }

    @MainActor
    func close(using dismiss: DismissAction) {
        switch self {
        case .sheet: dismiss()
        case .inline(_, let onClose): onClose()
        }
    }
}

struct TaskEditorChrome<Fields: View, Footer: View>: View {
    let presentation: TaskEditorPresentation
    let heading: String
    let subtitle: String?
    let identifier: String
    @ViewBuilder let fields: Fields
    @ViewBuilder let footer: Footer

    var body: some View {
        switch presentation {
        case .sheet:
            VStack(alignment: .leading, spacing: 14) {
                Text(heading)
                    .font(WorkspaceTypography.font(17, emphasized: true))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(identifier)
                if let subtitle { Text(subtitle).foregroundStyle(.secondary) }
                ScrollView {
                    fields.padding(2)
                }
                .frame(maxHeight: 440)
                footer
            }
            .font(WorkspaceTypography.font(14))
            .controlSize(.regular)
            .padding(24)
            .frame(width: 440)
        case .inline(let metrics, _):
            VStack(spacing: 0) {
                footer
                    .font(metrics.supporting)
                    .frame(maxWidth: metrics.detailWidth)
                    .padding(.horizontal, metrics.inset)
                    .padding(.vertical, metrics.headerGap)
                    .frame(maxWidth: .infinity)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: metrics.sectionGap) {
                        fields
                    }
                    .frame(maxWidth: metrics.detailWidth, alignment: .leading)
                    .padding(.horizontal, metrics.inset)
                    .padding(.vertical, metrics.sectionGap)
                    .frame(maxWidth: .infinity)
                }
                .font(metrics.formControl)
            }
        }
    }
}

private extension TaskWorkspaceMetrics {
    var editorTitleLineHeight: CGFloat { (29 + (taskSize - 15) * 2.25) * 1.35 }
}

struct TaskEditorTitleAppearance: ViewModifier {
    let metrics: TaskWorkspaceMetrics?
    let focused: Bool

    func body(content: Content) -> some View {
        if let metrics {
            content
                .font(metrics.title)
                .textFieldStyle(.plain)
                .frame(minHeight: metrics.editorTitleLineHeight)
                .padding(.horizontal, metrics.itemGap)
                .padding(.vertical, metrics.lineGap)
                .background(DesignTokens.workspaceSidebar, in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(focused ? DesignTokens.focusRing.opacity(0.8) : .white.opacity(0.24))
                        .allowsHitTesting(false)
                }
        } else {
            content
                .font(WorkspaceTypography.font(14))
                .textFieldStyle(.roundedBorder)
        }
    }
}

struct TaskEditorDescription: View {
    @Binding var markdown: String
    let loading: Bool
    let error: String?
    let identifier: String
    var fontSize: CGFloat = 15
    var headingFont: Font? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Description (Markdown)").font(headingFont)
            if loading {
                ProgressView()
            } else if let error {
                Text(error)
                    .foregroundStyle(.secondary)
            } else {
                TextEditor(text: $markdown)
                    .font(.system(size: fontSize))
                    .scrollContentBackground(.hidden)
                    .padding(3)
                    .frame(height: 150)
                    .background(Color(white: 0.10), in: RoundedRectangle(cornerRadius: 6))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(.white.opacity(0.24))
                            .allowsHitTesting(false)
                    }
                    .accessibilityLabel("Description (Markdown)")
                    .accessibilityIdentifier(identifier)
            }
        }
    }
}

/// Creates a task in its selected Space or Project and edits the selected
/// task in detail. The form sends metadata and the captured Markdown
/// revision together so a stale description cannot partially save a task.
struct TaskFormView: View {

    /// Create or edit (which task to pre-fill and preserve identity fields
    /// from — see `TaskFormState.makeTask(preserving:)`).
    let mode: TaskFormRequest.Mode
    /// Distinct category names across the current inventory (the combobox's
    /// suggestion list).
    let knownCategoryNames: [String]
    /// Distinct project names across the current inventory (the project
    /// picker's existing entries).
    let knownProjectNames: [String]
    let workspacePlacementLabel: String?
    let catalog: TaskWorkspaceCatalog?
    let loadMarkdown: (() async throws -> TaskMarkdownDraft)?
    let presentation: TaskEditorPresentation
    /// Persists the built task (create or update — chosen by the caller from
    /// the mode) through `AppModel`. Thrown errors surface inline.
    let onSave: (TaskItem, TaskPresentationScope?, TaskEditorMarkdown?) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var titleFocused: Bool

    @State private var state: TaskFormState
    @State private var hasDeadline: Bool
    @State private var deadlinePick: Date
    @State private var projectChoice: ProjectChoice
    @State private var newProjectName = ""
    @State private var showValidationErrors = false
    @State private var isSaving = false
    @State private var saveErrorMessage: String?
    @State private var completionInputError: String?
    @State private var scope: TaskPresentationScope
    @State private var markdown = ""
    @State private var markdownDraft: TaskMarkdownDraft?
    @State private var markdownError: String?

    /// The project picker's selection shape (issue #16: optional project —
    /// existing projects from the inventory + free-text entry for a new
    /// one); defined on `TaskFormState`, which owns the choice → state
    /// wiring (`applyProjectChoice`).
    private typealias ProjectChoice = TaskFormState.ProjectChoice

    init(
        mode: TaskFormRequest.Mode,
        knownCategoryNames: [String],
        knownProjectNames: [String],
        workspacePlacementLabel: String? = nil,
        catalog: TaskWorkspaceCatalog? = nil,
        scope: TaskPresentationScope? = nil,
        presentation: TaskEditorPresentation = .sheet,
        loadMarkdown: (() async throws -> TaskMarkdownDraft)? = nil,
        onSave: @escaping (TaskItem, TaskPresentationScope?, TaskEditorMarkdown?) async throws -> Void
    ) {
        self.mode = mode
        self.knownCategoryNames = knownCategoryNames
        self.knownProjectNames = knownProjectNames
        self.workspacePlacementLabel = workspacePlacementLabel
        self.catalog = catalog
        self.loadMarkdown = loadMarkdown
        self.presentation = presentation
        self.onSave = onSave
        _scope = State(initialValue: scope == .all ? .unassigned : (scope ?? .unassigned))

        let initialState: TaskFormState
        switch mode {
        case .create: initialState = TaskFormState()
        case .edit(let task): initialState = TaskFormState(task: task)
        }
        _state = State(initialValue: initialState)
        _hasDeadline = State(initialValue: initialState.deadline != nil)
        _deadlinePick = State(
            initialValue: initialState.deadline ?? FormDeadline.canonical(from: .now))
        _projectChoice = State(
            initialValue: initialState.projectName.map(ProjectChoice.existing) ?? .none)
    }

    var body: some View {
        TaskEditorChrome(presentation: presentation, heading: modeTitle, subtitle: nil, identifier: "taskForm.title") {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 14) {
                    titleField
                    categoriesField
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 10, alignment: .topLeading)],
                              alignment: .leading, spacing: 14) {
                        statusField
                        priorityField
                        effortField
                        deadlineField
                        placementField
                    }
                    if state.status == .done {
                        CompletionDateField(date: $state.completedAt, validationError: $completionInputError)
                    }
                }
                if presentation.metrics != nil { Divider() }
                TaskEditorDescription(
                    markdown: $markdown, loading: loadingMarkdown, error: markdownError,
                    identifier: "taskForm.description", fontSize: presentation.metrics?.taskSize ?? 15,
                    headingFont: presentation.metrics?.heading)
                if case .edit(let original) = mode, original.notes != nil {
                    DisclosureGroup("Legacy Notes") { notesField }
                        .foregroundStyle(.secondary)
                }
                if let saveErrorMessage { inlineError(saveErrorMessage) }
            }
            .disabled(isSaving)
        } footer: {
            footer
        }
        .background(DesignTokens.background)
        .interactiveDismissDisabled(isSaving)
        .task { titleFocused = true }
        .task { await prepareMarkdown() }
        .onChange(of: state.status) { old, new in
            completionInputError = nil
            if new == .done, old != .done { state.completedAt = Date() }
            if new != .done { state.completedAt = nil }
        }
    }

    private var creating: Bool {
        if case .create = mode { return true }
        return false
    }

    private var modeTitle: String { creating ? "New Task" : "Edit Task" }

    private var loadingMarkdown: Bool { loadMarkdown != nil && markdownDraft == nil && markdownError == nil }

    private func prepareMarkdown() async {
        guard let loadMarkdown, markdownDraft == nil else { return }
        do {
            let draft = try await loadMarkdown()
            markdown = draft.markdown
            markdownDraft = draft
        } catch {
            markdownError = "Could not read the description."
        }
    }

    private var footer: some View {
        HStack {
            if presentation.metrics == nil { Spacer() }
            Button("Cancel", role: .cancel) { presentation.close(using: dismiss) }
                .keyboardShortcut(.cancelAction)
                .disabled(isSaving)
                .accessibilityIdentifier("taskForm.cancel")
            if presentation.metrics != nil { Spacer() }
            Button(saveButtonTitle, action: save)
                .keyboardShortcut(presentation.metrics == nil ? .defaultAction : KeyboardShortcut("s", modifiers: .command))
                .disabled(isSaving || loadingMarkdown || completionInputError != nil)
                .accessibilityIdentifier("taskForm.save")
        }
    }

    private var saveButtonTitle: String {
        if case .edit = mode { return presentation.metrics == nil ? "Save Changes" : "Save" }
        return "Create Task"
    }

    // MARK: - Fields

    private var titleField: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingXS) {
            if presentation.metrics == nil { Text("Title") }
            TextField("Task title", text: $state.title)
                .accessibilityIdentifier("taskForm.taskTitle")
                .modifier(TaskEditorTitleAppearance(metrics: presentation.metrics, focused: titleFocused))
                .focused($titleFocused)
                .onSubmit { if creating { save() } }
            if showValidationErrors && !state.hasValidTitle {
                inlineError("A title is required (whitespace-only counts as empty).")
            }
        }
    }

    private var categoriesField: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingXS) {
            Text("Categories")
            HStack(spacing: 6) {
                TextField("Add a category…", text: $state.categoryDraft)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("taskForm.categoriesDraft")
                    .onSubmit { state.commitWholeDraft() }
                    .onChange(of: state.categoryDraft) { _, draft in
                        if draft.contains(",") { state.commitCompletedCategorySegments() }
                    }
                Button("Add") { state.commitWholeDraft() }
                    .disabled(state.categoryDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if !categorySuggestions.isEmpty {
                    Menu {
                        ForEach(categorySuggestions, id: \.self) { name in
                            Button(name) { state.commitCategory(name) }
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Existing categories")
                }
            }
            if !state.categoryNames.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(state.categoryNames, id: \.self) { name in categoryToken(name) }
                    }
                }
                .scrollIndicators(.never)
            }
            if showValidationErrors && !state.hasValidCategories {
                inlineError("Add at least one category.")
            }
        }
    }

    private func categoryToken(_ name: String) -> some View {
        Button {
            state.removeCategory(name)
        } label: {
            Label(name, systemImage: "xmark.circle")
        }
        .accessibilityLabel("Remove \(name)")
    }

    /// Existing inventory categories not already committed as tokens.
    private var categorySuggestions: [String] {
        knownCategoryNames.filter { !state.containsCategory(named: $0) }
    }

    private var statusField: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingXS) {
            Text("Status").foregroundStyle(.secondary)
            // All five statuses selectable — including `Done` (§8.5 says
            // "status required", not "status restricted"); default `To Do`.
            Picker("Status", selection: $state.status) {
                ForEach(TaskStatus.allCases, id: \.self) { status in
                    Text(status.rawValue).tag(status)
                }
            }
            .accessibilityIdentifier("taskForm.status")
            .pickerStyle(.menu)
            .labelsHidden()
        }
    }

    private var projectField: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingXS) {
            Text("Project")
                .font(DesignTokens.statusGroupFont)
            Picker("Project", selection: $projectChoice) {
                Text("None").tag(ProjectChoice.none)
                ForEach(projectOptions, id: \.self) { name in
                    Text(name).tag(ProjectChoice.existing(name))
                }
                Divider()
                Text("New Project…").tag(ProjectChoice.new)
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .onChange(of: projectChoice) { _, choice in
                // The picker's choice lands in the form state as it
                // changes, so the picked project is never silently
                // dropped and a stale one never persists (issue #16).
                state.applyProjectChoice(choice, newProjectName: newProjectName)
            }
            if projectChoice == .new {
                TextField("New project name", text: $newProjectName)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: newProjectName) { _, name in
                        // The typed new-project name flows into the state
                        // as it is typed (issue #16).
                        state.applyProjectChoice(.new, newProjectName: name)
                    }
            }
        }
    }

    /// Existing projects, plus the edited task's current project when it is
    /// no longer among the inventory's names (so the picker can display it).
    private var projectOptions: [String] {
        if case .existing(let current) = projectChoice,
            !knownProjectNames.contains(current)
        {
            return knownProjectNames + [current]
        }
        return knownProjectNames
    }

    private var priorityField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Priority").foregroundStyle(.secondary)
            Picker("Priority", selection: $state.priority) {
                Text("None").tag(Priority?.none)
                ForEach(Priority.allCases, id: \.self) { priority in
                    Text(priority.rawValue.capitalized).tag(Priority?.some(priority))
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .accessibilityIdentifier("taskForm.priority")
        }
    }

    private var effortField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Effort").foregroundStyle(.secondary)
            Picker("Effort", selection: $state.effort) {
                Text("None").tag(Effort?.none)
                ForEach(Effort.allCases, id: \.self) { effort in
                    Text(effort.rawValue).tag(Effort?.some(effort))
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .accessibilityIdentifier("taskForm.effort")
        }
    }

    private var deadlineField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Deadline").foregroundStyle(.secondary)
            if hasDeadline {
                DatePicker("Deadline", selection: $deadlinePick, displayedComponents: [.date])
                    .labelsHidden()
                    .accessibilityIdentifier("taskForm.deadline")
                    .onChange(of: deadlinePick) { _, picked in state.deadline = FormDeadline.canonical(from: picked) }
            }
            Button(hasDeadline ? "Clear deadline" : "Set deadline") {
                if hasDeadline {
                    state.deadline = nil
                } else {
                    let day = FormDeadline.canonical(from: .now)
                    deadlinePick = day
                    state.deadline = day
                }
                hasDeadline.toggle()
            }
            .font(.system(size: 13))
        }
    }

    @ViewBuilder private var placementField: some View {
        if let catalog, creating {
            VStack(alignment: .leading, spacing: 8) {
                Text("Placement").foregroundStyle(.secondary)
                Picker("Placement", selection: $scope) {
                    Text("No Project").tag(TaskPresentationScope.unassigned)
                    Section("Projects") {
                        ForEach(catalog.projects) { project in
                            Text(placementLabel(.project(project.id), in: catalog)).tag(TaskPresentationScope.project(project.id))
                        }
                    }
                    Section("Directly in a Space") {
                        ForEach(catalog.spaces) { space in
                            Text(space.name).tag(TaskPresentationScope.space(space.id))
                        }
                    }
                }
                .labelsHidden()
                .accessibilityIdentifier("taskForm.placement")
            }
        } else if let catalog, case .edit(let task) = mode {
            let label: String = switch catalog.membershipByTaskID[task.id] {
            case .space(let id): placementLabel(.space(id), in: catalog)
            case .project(let id, _): placementLabel(.project(id), in: catalog)
            case .none, .unassigned, .unresolved: "No Project"
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Placement").foregroundStyle(.secondary)
                Text(label)
            }
        } else if let workspacePlacementLabel {
            LabeledContent("Placement", value: workspacePlacementLabel)
        } else {
            projectField
        }
    }

    private func placementLabel(_ scope: TaskPresentationScope, in catalog: TaskWorkspaceCatalog) -> String {
        switch scope {
        case .space(let id): return catalog.spaces.first { $0.id == id }?.name ?? "No Project"
        case .project(let id):
            guard let project = catalog.projects.first(where: { $0.id == id }) else { return "No Project" }
            if let space = catalog.spaces.first(where: { $0.id == project.spaceID }) {
                return "\(space.name) / \(project.name)"
            }
            return project.name
        case .all, .unassigned: return "No Project"
        }
    }

    private var notesField: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingXS) {
            Text("Notes")
                .font(DesignTokens.statusGroupFont)
            TextEditor(text: notesBinding)
                .font(DesignTokens.bodyFont)
                .frame(minHeight: DesignTokens.notesEditorMinHeight)
                .scrollContentBackground(.hidden)
                .padding(DesignTokens.spacingXS)
                .background(DesignTokens.chipBackground)
                .cornerRadius(DesignTokens.cornerRadius)
        }
    }

    /// The editor binds to the *string* view of `state.notes`: the empty
    /// text means "no notes" (nil) — a UI-layer normalization only; the
    /// `TaskFormState` mapping itself stays lossless.
    private var notesBinding: Binding<String> {
        Binding(
            get: { state.notes ?? "" },
            set: { state.notes = $0.isEmpty ? nil : $0 })
    }

    // MARK: - Saving

    private func save() {
        guard !isSaving, !loadingMarkdown, completionInputError == nil else { return }
        // A pending category draft commits on save so a half-typed name is
        // not silently lost (documented).
        state.commitWholeDraft()
        // The project picker's current choice lands in the state here too —
        // the onChange handlers keep it in sync live; this is the save-time
        // guarantee that the chosen project (existing, new, or None)
        // reaches the saved task in both create and edit modes (issue #16).
        if catalog == nil, workspacePlacementLabel == nil {
            state.applyProjectChoice(projectChoice, newProjectName: newProjectName)
        }
        guard state.isValid else {
            showValidationErrors = true
            return
        }
        showValidationErrors = false
        saveErrorMessage = nil
        isSaving = true
        let original: TaskItem?
        if case .edit(let task) = mode { original = task } else { original = nil }
        let task: TaskItem
        do {
            task = try state.makeTask(preserving: original)
        } catch {
            // The model enforces ≥1 category; an invalid state cannot reach
            // here through the guarded flow — surfaced as validation errors.
            showValidationErrors = true
            isSaving = false
            return
        }
        let change: TaskEditorMarkdown? = creating
            ? .create(markdown) : markdownDraft.map { .edit(markdown, replacing: $0) }
        let selectedScope = catalog != nil && creating ? scope : nil
        Task {
            do {
                try await onSave(task, selectedScope, change)
                presentation.close(using: dismiss)
            } catch {
                saveErrorMessage = String(describing: error)
                isSaving = false
            }
        }
    }

    // MARK: - Small building blocks

    private func inlineError(_ message: String) -> some View {
        Label {
            Text(message)
        } icon: {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(DesignTokens.overdue)
        }
        .font(DesignTokens.annotationFont)
        .accessibilityIdentifier("taskForm.error")
    }
}
