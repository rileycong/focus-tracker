import SwiftUI

/// What the subtask form sheet presents (issue #17): creating a new subtask
/// under a given parent (`toParentSubtaskID` nil for a task-level add, the
/// parent subtask's ID for a nested add — the #8 contract), or editing an
/// existing one pre-filled from its current `SubtaskItem`. `Identifiable`
/// for `.sheet(item:)` (a fresh ID per presentation, so the same subtask can
/// be re-opened after a cancel).
struct SubtaskFormRequest: Identifiable {
    enum Mode {
        /// Create: `parentTaskID` is the top-level task whose file the write
        /// lands in; `toParentSubtaskID` is nil for a task-level add or the
        /// parent subtask's ID for a nested add (any depth — #8).
        case create(parentTaskID: UUID, toParentSubtaskID: UUID?)
        /// Edit: the subtask is pre-filled and its `id`/`children` preserved
        /// (see `SubtaskFormState.makeSubtask(preserving:)`).
        case edit(parentTaskID: UUID, subtask: SubtaskItem)
    }

    let id = UUID()
    let mode: Mode
    var context: UUID? = nil
    var expectedTree: TaskItem? = nil
}

/// Edits a subtask's fields and description in the owning task note.
/// Subtasks inherit categories and placement and can be nested at any depth.
struct SubtaskFormView: View {

    /// Create or edit (which subtask to pre-fill and preserve identity/tree
    /// fields from — see `SubtaskFormState.makeSubtask(preserving:)`).
    let request: SubtaskFormRequest
    let parentTitle: String?
    let placementLabel: String?
    let presentation: TaskEditorPresentation
    let loadMarkdown: (() async throws -> TaskMarkdownDraft)?
    /// Persists the built subtask (create or update — chosen by the caller
    /// from the mode) through `AppModel`. Thrown errors surface inline.
    let onSave: (SubtaskItem, TaskEditorMarkdown?) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var titleFocused: Bool

    @State private var state: SubtaskFormState
    @State private var hasDeadline: Bool
    @State private var deadlinePick: Date
    @State private var showValidationErrors = false
    @State private var isSaving = false
    @State private var saveErrorMessage: String?
    @State private var completionInputError: String?
    @State private var markdown = ""
    @State private var markdownDraft: TaskMarkdownDraft?
    @State private var markdownError: String?

    init(
        request: SubtaskFormRequest,
        parentTitle: String? = nil,
        placementLabel: String? = nil,
        presentation: TaskEditorPresentation = .sheet,
        loadMarkdown: (() async throws -> TaskMarkdownDraft)? = nil,
        onSave: @escaping (SubtaskItem, TaskEditorMarkdown?) async throws -> Void
    ) {
        self.request = request
        self.parentTitle = parentTitle
        self.placementLabel = placementLabel
        self.presentation = presentation
        self.loadMarkdown = loadMarkdown
        self.onSave = onSave

        let initialState: SubtaskFormState
        switch request.mode {
        case .create: initialState = SubtaskFormState()
        case .edit(_, let subtask): initialState = SubtaskFormState(subtask: subtask)
        }
        _state = State(initialValue: initialState)
        _hasDeadline = State(initialValue: initialState.deadline != nil)
        _deadlinePick = State(
            initialValue: initialState.deadline ?? FormDeadline.canonical(from: .now))
    }

    var body: some View {
        TaskEditorChrome(presentation: presentation, heading: modeTitle, subtitle: parentTitle.map { "Under \($0)" },
                        identifier: "subtaskForm.title") {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 14) {
                    titleField
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 10, alignment: .topLeading)],
                              alignment: .leading, spacing: 14) {
                        statusField
                        priorityField
                        effortField
                        deadlineField
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Placement").foregroundStyle(.secondary)
                            if let placementLabel { Text(placementLabel) }
                            Text("Inherited from the top-level task").foregroundStyle(.secondary)
                        }
                    }
                    if state.status == .done {
                        CompletionDateField(date: $state.completedAt, validationError: $completionInputError)
                    }
                }
                if presentation.metrics != nil { Divider() }
                TaskEditorDescription(
                    markdown: $markdown, loading: loadingMarkdown, error: markdownError,
                    identifier: "subtaskForm.description", fontSize: presentation.metrics?.taskSize ?? 15,
                    headingFont: presentation.metrics?.heading)
                if case .edit(_, let original) = request.mode, original.notes != nil {
                    DisclosureGroup("Legacy Notes") { notesField }
                        .foregroundStyle(.secondary)
                }
                if let saveErrorMessage {
                    inlineError(saveErrorMessage)
                        .accessibilityIdentifier("subtaskForm.error")
                }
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
        if case .create = request.mode { return true }
        return false
    }

    private var modeTitle: String { creating ? "Add Subtask" : "Edit Subtask" }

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
                .accessibilityIdentifier("subtaskForm.cancel")
            if presentation.metrics != nil { Spacer() }
            Button(saveButtonTitle, action: save)
                .keyboardShortcut(presentation.metrics == nil ? .defaultAction : KeyboardShortcut("s", modifiers: .command))
                .disabled(isSaving || loadingMarkdown || completionInputError != nil)
                .accessibilityIdentifier("subtaskForm.save")
        }
    }

    private var saveButtonTitle: String {
        if case .edit = request.mode { return presentation.metrics == nil ? "Save Changes" : "Save" }
        return "Add Subtask"
    }

    // MARK: - Fields

    private var titleField: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingXS) {
            if presentation.metrics == nil { Text("Title") }
            TextField("Subtask title", text: $state.title)
                .accessibilityIdentifier("subtaskForm.taskTitle")
                .modifier(TaskEditorTitleAppearance(metrics: presentation.metrics, focused: titleFocused))
                .focused($titleFocused)
                .onSubmit { if creating { save() } }
            if showValidationErrors && !state.hasValidTitle {
                inlineError("A title is required (whitespace-only counts as empty).")
            }
        }
    }

    private var statusField: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingXS) {
            Text("Status").foregroundStyle(.secondary)
            // All five statuses selectable — including `Done` (same
            // documented reading as #16); default `To Do`.
            Picker("Status", selection: $state.status) {
                ForEach(TaskStatus.allCases, id: \.self) { status in
                    Text(status.rawValue).tag(status)
                }
            }
            .accessibilityIdentifier("subtaskForm.status")
            .pickerStyle(.menu)
            .labelsHidden()
        }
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
            .accessibilityIdentifier("subtaskForm.priority")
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
            .accessibilityIdentifier("subtaskForm.effort")
        }
    }

    private var deadlineField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Deadline").foregroundStyle(.secondary)
            if hasDeadline {
                DatePicker("Deadline", selection: $deadlinePick, displayedComponents: [.date])
                    .labelsHidden()
                    .accessibilityIdentifier("subtaskForm.deadline")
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
    /// `SubtaskFormState` mapping itself stays lossless (the #16 pattern).
    private var notesBinding: Binding<String> {
        Binding(
            get: { state.notes ?? "" },
            set: { state.notes = $0.isEmpty ? nil : $0 })
    }

    // MARK: - Saving

    private func save() {
        guard !isSaving, !loadingMarkdown, completionInputError == nil else { return }
        guard state.isValid else {
            showValidationErrors = true
            return
        }
        showValidationErrors = false
        saveErrorMessage = nil
        isSaving = true
        let original: SubtaskItem?
        if case .edit(_, let subtask) = request.mode { original = subtask } else { original = nil }
        let subtask = state.makeSubtask(preserving: original)
        let change: TaskEditorMarkdown? = creating
            ? .create(markdown) : markdownDraft.map { .edit(markdown, replacing: $0) }
        Task {
            do {
                try await onSave(subtask, change)
                presentation.close(using: dismiss)
            } catch {
                // Store errors surface inline and keep the form open (the
                // #16 pattern) — the user's edits are never discarded.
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
    }
}
