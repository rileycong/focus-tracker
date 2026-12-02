import SwiftUI

struct WorkspaceHierarchyRequest: Identifiable {
    enum Kind {
        case newSpace
        case editSpace(SpaceRecord)
        case deleteSpace(SpaceRecord)
        case newProject(UUID?)
        case editProject(ProjectRecord)
        case deleteProject(ProjectRecord)
        case placement(taskID: UUID, selection: WorkspacePlacement?)
        case page(UUID)
        case folderPreview
    }

    let id = UUID()
    let kind: Kind
    let catalog: TaskWorkspaceCatalog
    let snapshot: VaultHierarchySnapshot
    let context: UUID
}

struct WorkspaceHierarchyEditor: View {
    @Environment(\.dismiss) private var dismiss
    let model: AppModel
    let request: WorkspaceHierarchyRequest
    let save: (WorkspaceHierarchyEdit) async throws -> UUID?
    @FocusState private var nameFocused: Bool
    @State private var createdScopeID: UUID?
    @State private var name = ""
    @State private var spaceIcon: String?
    @State private var showPage = false
    @State private var markdown = ""
    @State private var spaceID: UUID?
    @State private var placement: WorkspacePlacement?
    @State private var busy = false
    @State private var error: String?

    init(model: AppModel, request: WorkspaceHierarchyRequest,
         save: @escaping (WorkspaceHierarchyEdit) async throws -> UUID?) {
        self.model = model
        self.request = request
        self.save = save
        switch request.kind {
        case .newSpace, .deleteSpace, .deleteProject, .page, .folderPreview: break
        case .editSpace(let space):
            _name = State(initialValue: space.name)
            _spaceIcon = State(initialValue: space.icon)
        case .newProject(let spaceID):
            _spaceID = State(initialValue: spaceID)
        case .editProject(let project):
            _name = State(initialValue: project.name)
            _spaceID = State(initialValue: project.spaceID)
        case .placement(_, let selection):
            _placement = State(initialValue: selection)
        }
    }

    var body: some View {
        switch request.kind {
        case .page(let id):
            WorkspaceMarkdownEditor(model: model, request: .init(target: .scope(id), context: request.context))
        case .folderPreview:
            WorkspaceFolderPreviewView(model: model, context: request.context)
        default:
            hierarchyEditor
        }
    }

    private var hierarchyEditor: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(WorkspaceTypography.font(17, emphasized: true))
                .accessibilityAddTraits(.isHeader)
            content.disabled(busy || createdScopeID != nil)
            if let entity = creationEntity {
                if showPage {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Page (Markdown)")
                        WorkspacePageTextEditor(markdown: $markdown, label: "Page (Markdown)")
                            .disabled(busy)
                    }
                } else {
                    Button("Add Page Content") { showPage = true }
                        .disabled(busy)
                }
                if createdScopeID != nil {
                    Text("\(entity) created. Save the page content or finish without it.")
                        .foregroundStyle(.secondary)
                }
            }
            if let error { Text(error).foregroundStyle(DesignTokens.warning) }
            HStack {
                Spacer()
                Button(createdScopeID == nil ? "Cancel" : "Done", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(busy)
                if let entity = creationEntity {
                    Button(createdScopeID == nil ? "Create \(entity)" : "Save Page", action: submit)
                        .disabled(busy || edit == nil)
                } else if deletesScope {
                    Button("Delete", role: .destructive, action: submit)
                        .disabled(busy || edit == nil)
                } else {
                    Button("Save", action: submit)
                        .keyboardShortcut(.defaultAction)
                        .disabled(busy || edit == nil)
                }
            }
        }
        .font(WorkspaceTypography.font(14))
        .controlSize(.regular)
        .padding(24)
        .frame(width: creationEntity == nil ? 420 : 368)
        .background(DesignTokens.background)
        .interactiveDismissDisabled(busy)
        .defaultFocus($nameFocused, true)
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Name")
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(submit)
                .focused($nameFocused)
                .accessibilityIdentifier("workspace.hierarchy.name")
        }
    }

    private var title: String {
        switch request.kind {
        case .newSpace: "New Space"
        case .editSpace: "Edit Space"
        case .deleteSpace(let space): "Delete “\(space.name)”?"
        case .newProject: "New Project"
        case .editProject: "Edit Project"
        case .deleteProject(let project): "Delete “\(project.name)”?"
        case .placement: "Move Task"
        case .page, .folderPreview: ""
        }
    }

    @ViewBuilder
    private var content: some View {
        switch request.kind {
        case .newSpace, .editSpace:
            nameField
            SpaceIconPicker(selection: $spaceIcon)
        case .newProject, .editProject:
            nameField
            VStack(alignment: .leading, spacing: 8) {
                Text("Space")
                Picker("Space", selection: $spaceID) {
                    if case .editProject(let project) = request.kind, project.spaceID == nil {
                        Text("No Space").tag(nil as UUID?)
                    } else if spaceID == nil {
                        Text("Choose a Space").tag(nil as UUID?)
                    }
                    ForEach(request.catalog.spaces) { space in
                        Text(space.name).tag(Optional(space.id))
                    }
                }
                .labelsHidden()
                .accessibilityIdentifier("workspace.hierarchy.space")
            }
        case .deleteSpace:
            Text("Projects move out of this Space. Tasks directly in the Space stay in All Tasks. Markdown files and session history stay in your vault.")
                .fixedSize(horizontal: false, vertical: true)
        case .deleteProject(let project):
            Text(project.spaceID == nil
                 ? "Tasks stay in All Tasks. Markdown files and session history stay in your vault."
                 : "Tasks move to the parent Space. Markdown files and session history stay in your vault.")
                .fixedSize(horizontal: false, vertical: true)
        case .page, .folderPreview:
            EmptyView()
        case .placement:
            Picker("Placement", selection: $placement) {
                if placement == nil { Text("Choose a destination").tag(nil as WorkspacePlacement?) }
                Text("No Project").tag(WorkspacePlacement.unassigned as WorkspacePlacement?)
                Section("Projects") {
                    ForEach(request.catalog.projects) { project in
                        let name = request.catalog.spaces.first { $0.id == project.spaceID }?.name
                        Text(name.map { "\($0) / \(project.name)" } ?? project.name)
                            .tag(WorkspacePlacement.project(project.id) as WorkspacePlacement?)
                    }
                }
                Section("Directly in a Space") {
                    ForEach(request.catalog.spaces) { space in
                        Text(space.name).tag(WorkspacePlacement.space(space.id) as WorkspacePlacement?)
                    }
                }
            }
            .accessibilityIdentifier("workspace.hierarchy.placement")
        }
    }

    private var edit: WorkspaceHierarchyEdit? {
        if case .placement(let taskID, _) = request.kind {
            return placement.map { .placeTask(taskID, $0) }
        }
        switch request.kind {
        case .deleteSpace(let space): return .deleteSpace(space.id)
        case .deleteProject(let project): return .deleteProject(project.id)
        default: break
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        switch request.kind {
        case .newSpace: return .createSpace(name, icon: spaceIcon)
        case .editSpace(let space): return .editSpace(space.id, name: name, icon: spaceIcon)
        case .newProject: return spaceID.map { .createProject(name, spaceID: $0) }
        case .editProject(let project): return .editProject(project.id, name: name, spaceID: spaceID)
        case .placement, .deleteSpace, .deleteProject, .page, .folderPreview: return nil
        }
    }

    private var deletesScope: Bool {
        switch request.kind {
        case .deleteSpace, .deleteProject: true
        default: false
        }
    }

    private var creationEntity: String? {
        switch request.kind {
        case .newSpace: "Space"
        case .newProject: "Project"
        default: nil
        }
    }

    private func submit() {
        guard !busy, let edit else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                if creationEntity == nil {
                    _ = try await save(edit)
                } else {
                    // The hierarchy save may succeed before the optional page
                    // write fails. Preserve its identity for the next attempt.
                    if createdScopeID == nil {
                        createdScopeID = try await save(edit)
                    }
                    guard let id = createdScopeID else { throw WorkspaceEditorError.createdScopeMissing }
                    if showPage {
                        let page = try await model.workspaceScopePage(id, context: request.context)
                        guard page.revision == nil else { throw WorkspaceEditorError.existingPage(page.path) }
                        try await model.saveWorkspaceScopePage(markdown, replacing: page, context: request.context)
                    }
                }
                dismiss()
            } catch VaultHierarchyError.staleHierarchy {
                error = "Spaces or Projects changed on disk. Reload the vault before trying again."
            } catch let failure {
                error = failure.localizedDescription
            }
        }
    }
}

private struct SpaceIconPicker: View {
    private struct Choice: Identifiable {
        let name: String
        let symbol: String
        var id: String { symbol }

        init(_ name: String, _ symbol: String) {
            self.name = name
            self.symbol = symbol
        }
    }

    private static let choices: [Choice] = [
        .init("Layers", "square.stack.3d.up"), .init("Book", "book"),
        .init("Camera", "camera"), .init("Computer", "laptopcomputer"),
        .init("Education", "graduationcap"), .init("Work", "briefcase"),
        .init("Tools", "hammer"), .init("Art", "paintbrush"),
        .init("Ideas", "lightbulb"), .init("Home", "house"),
        .init("Health", "heart"), .init("Music", "music.note"),
        .init("Travel", "airplane"), .init("World", "globe"),
        .init("Nature", "leaf"), .init("Energy", "bolt")
    ]

    @Binding var selection: String?

    var body: some View {
        Picker("Icon", selection: $selection) {
            Text("Default").tag(nil as String?)
            if let selection, !Self.choices.contains(where: { $0.symbol == selection }) {
                Text("Current icon").tag(Optional(selection))
            }
            ForEach(Self.choices) { choice in
                Label(choice.name, systemImage: choice.symbol).tag(Optional(choice.symbol))
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("workspace.hierarchy.icon")
    }
}

private enum WorkspaceEditorError: LocalizedError {
    case createdScopeMissing
    case existingPage(String)

    var errorDescription: String? {
        switch self {
        case .createdScopeMissing:
            "The new Space or Project could not be located."
        case .existingPage(let path):
            "Tasks/\(path) already exists. Open Edit Page to review it."
        }
    }
}

private struct WorkspacePageTextEditor: View {
    @Binding var markdown: String
    let label: String

    var body: some View {
        TextEditor(text: $markdown)
            .font(.system(size: 15))
            .scrollContentBackground(.hidden)
            .padding(3)
            .frame(height: 150)
            .background(DesignTokens.workspaceSidebar, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(.white.opacity(0.24))
                    .allowsHitTesting(false)
            }
            .accessibilityLabel(label)
            .accessibilityIdentifier("workspace.markdown.editor")
    }
}

struct WorkspaceMarkdownRequest: Identifiable {
    enum Target {
        case task(UUID, UUID?)
        case scope(UUID)
    }

    let id = UUID()
    let target: Target
    let context: UUID

    var title: String {
        switch target {
        case .task: "Edit Description"
        case .scope: "Edit Page"
        }
    }
}

struct WorkspaceMarkdownEditor: View {
    private enum Draft {
        case task(TaskMarkdownDraft)
        case scope(WorkspaceScopePageDraft, metadata: ScopeMetadata, snapshot: VaultHierarchySnapshot)
    }

    private enum ScopeMetadata {
        case space(SpaceRecord)
        case project(ProjectRecord, parentName: String?)

        init?(id: UUID, hierarchy: VaultHierarchy) {
            if let space = hierarchy.spaces.first(where: { $0.id == id }) {
                self = .space(space)
            } else if let project = hierarchy.projects.first(where: { $0.id == id }) {
                let parent = hierarchy.spaces.first { $0.id == project.spaceID }?.name
                self = .project(project, parentName: parent)
            } else {
                return nil
            }
        }

        var name: String {
            switch self {
            case .space(let space): space.name
            case .project(let project, _): project.name
            }
        }

        var breadcrumb: String {
            switch self {
            case .space(let space): space.name
            case .project(let project, let parent):
                [parent, project.name].compactMap { $0 }.joined(separator: " / ")
            }
        }

        func rename(to name: String) -> WorkspaceHierarchyEdit {
            switch self {
            case .space(let space): .renameSpace(space.id, name)
            case .project(let project, _): .editProject(project.id, name: name, spaceID: project.spaceID)
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @FocusState private var editorFocused: Bool
    let model: AppModel
    let request: WorkspaceMarkdownRequest
    @State private var draft: Draft?
    @State private var name = ""
    @State private var markdown = ""
    @State private var savedScopeMarkdown: String?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text(request.title)
                    .font(WorkspaceTypography.font(21, emphasized: true))
                    .accessibilityAddTraits(.isHeader)
                if case .scope(_, let metadata, _) = draft {
                    Text(metadata.breadcrumb)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            if let draft {
                VStack(alignment: .leading, spacing: 10) {
                    if case .scope = draft {
                        TextField("Name", text: $name)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("workspace.hierarchy.name")
                        Text("Page (Markdown)")
                    }
                    WorkspacePageTextEditor(markdown: $markdown, label: editorLabel)
                        .focused($editorFocused)
                }
                .disabled(busy)
            } else if error == nil {
                ProgressView()
            }
            if let error { Text(error).foregroundStyle(DesignTokens.warning) }
            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(busy)
                Button("Save", action: submit)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!canSave)
            }
        }
        .font(WorkspaceTypography.font(14))
        .controlSize(.regular)
        .padding(24)
        .frame(width: 468)
        .background(DesignTokens.background)
        .interactiveDismissDisabled(busy)
        .task { await load() }
    }

    private var editorLabel: String {
        switch request.target {
        case .task: request.title
        case .scope: "Page (Markdown)"
        }
    }

    private var canSave: Bool {
        guard !busy, let draft else { return false }
        if case .scope = draft {
            return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return true
    }

    private func load() async {
        do {
            switch request.target {
            case .task(let taskID, let subtaskID):
                let loaded = try await model.workspaceMarkdown(taskID: taskID, subtaskID: subtaskID,
                                                               context: request.context)
                markdown = loaded.markdown
                draft = .task(loaded)
            case .scope(let id):
                guard let snapshot = model.taskHierarchySnapshot,
                      let metadata = ScopeMetadata(id: id, hierarchy: snapshot.hierarchy) else {
                    throw VaultHierarchyError.staleHierarchy
                }
                let loaded = try await model.workspaceScopePage(id, context: request.context)
                name = metadata.name
                markdown = loaded.markdown
                draft = .scope(loaded, metadata: metadata, snapshot: snapshot)
            }
            editorFocused = true
        } catch let failure {
            error = failure.localizedDescription
        }
    }

    private func submit() {
        guard canSave, let draft else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                switch draft {
                case .task(let body):
                    try await model.saveWorkspaceMarkdown(markdown, replacing: body, context: request.context)
                case .scope(let page, let metadata, let snapshot):
                    try await savePage(page)
                    let updatedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if updatedName != metadata.name {
                        _ = try await model.editWorkspaceHierarchy(
                            metadata.rename(to: updatedName), replacing: snapshot, context: request.context)
                    }
                }
                dismiss()
            } catch let failure {
                error = savedScopeMarkdown == nil ? failure.localizedDescription : "Page saved. \(failure.localizedDescription)"
            }
        }
    }

    private func savePage(_ page: WorkspaceScopePageDraft) async throws {
        var expected = page
        if let savedScopeMarkdown {
            if savedScopeMarkdown.utf8.elementsEqual(markdown.utf8) { return }
            expected = try await model.workspaceScopePage(page.scopeID, context: request.context)
            guard expected.markdown.utf8.elementsEqual(savedScopeMarkdown.utf8) else {
                throw VaultFolderError.stalePage(expected.path)
            }
        }
        try await model.saveWorkspaceScopePage(markdown, replacing: expected, context: request.context)
        savedScopeMarkdown = markdown
    }
}

struct WorkspaceMarkdownPreview: View {
    let model: AppModel
    let taskID: UUID
    let subtaskID: UUID?
    var headingFont: Font = .headline
    @State private var text: String?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingS) {
            Text("Description").font(headingFont)
            if let error {
                Text(error).foregroundStyle(DesignTokens.warning)
            } else if let text, !text.isEmpty {
                let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
                Text((try? AttributedString(markdown: text, options: options)) ?? AttributedString(text))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("workspace.markdown.preview")
            } else if text != nil {
                Text("No description").foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .task(id: model.workspaceMarkdownRevision) {
            do {
                let loaded = try await model.workspaceMarkdown(taskID: taskID, subtaskID: subtaskID,
                                                               context: model.taskWriteContext)
                guard !Task.isCancelled else { return }
                text = loaded.markdown
                error = nil
            } catch let failure {
                guard !Task.isCancelled else { return }
                error = failure.localizedDescription
            }
        }
    }
}

struct WorkspaceFolderPreviewView: View {
    @Environment(\.dismiss) private var dismiss
    let model: AppModel
    let context: UUID
    @State private var preview: VaultFolderPreview?
    @State private var error: String?
    @State private var applying = false
    @State private var confirmApply = false
    @State private var applied = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingM) {
            Text("Obsidian Folders").font(.headline)
            if applied {
                Text("Vault folders updated.")
            } else if let preview {
                ScrollView {
                    VStack(alignment: .leading, spacing: DesignTokens.spacingM) {
                        if !preview.hasChanges && preview.issues.isEmpty {
                            Text("Your files already match this layout.")
                        }
                        if !preview.pages.isEmpty {
                            Text("Space and Project Pages").font(.headline)
                            ForEach(preview.pages) { page in
                                change(source: page.source, destination: page.destination, wikiLink: page.wikiLink)
                            }
                        }
                        if !preview.tasks.isEmpty {
                            Text("Tasks and Links").font(.headline)
                            ForEach(preview.tasks) { task in
                                change(source: task.source, destination: task.destination, wikiLink: task.wikiLink)
                            }
                        }
                        if !preview.linkUpdates.isEmpty {
                            Text("Existing Links to Update").font(.headline)
                            ForEach(preview.linkUpdates, id: \.self) { path in
                                Text("Tasks/\(path)").foregroundStyle(.secondary)
                            }
                        }
                        if !preview.issues.isEmpty {
                            Text("Needs Review").font(.headline)
                            ForEach(Array(preview.issues.enumerated()), id: \.offset) { _, issue in
                                Text(issue).foregroundStyle(DesignTokens.warning)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                }
                .frame(minHeight: 180, maxHeight: 440)
            } else if error == nil {
                ProgressView()
            }
            if let error { Text(error).foregroundStyle(DesignTokens.warning) }
            HStack {
                Spacer()
                if error != nil && !applied {
                    Button("Refresh Preview") { Task { await loadPreview() } }
                        .disabled(applying)
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(applying)
                if let preview, !applied, preview.hasChanges, preview.issues.isEmpty {
                    Button(applying ? "Applying…" : "Apply Changes…") { confirmApply = true }
                        .disabled(applying)
                }
            }
        }
        .padding(DesignTokens.spacingL)
        .frame(width: 580)
        .interactiveDismissDisabled(applying)
        .confirmationDialog("Organize task files in Obsidian?", isPresented: $confirmApply, titleVisibility: .visible) {
            Button("Apply Changes") { apply() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Focus Tracker will apply the paths and links shown in the preview.")
        }
        .task { await loadPreview() }
    }

    private func loadPreview() async {
        error = nil
        preview = nil
        do {
            preview = try await model.previewWorkspaceFolders(context: context)
        } catch let failure {
            error = failure.localizedDescription
        }
    }

    private func apply() {
        guard let preview, !applying else { return }
        applying = true
        error = nil
        Task {
            defer { applying = false }
            do {
                try await model.applyWorkspaceFolders(preview, context: context)
                applied = true
            } catch let failure {
                error = failure.localizedDescription
            }
        }
    }

    private func change(source: String?, destination: String, wikiLink: String?) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingS) {
            if let source, source != destination {
                Text("Tasks/\(source)").foregroundStyle(.secondary)
            }
            Text(source == nil ? "Create Tasks/\(destination)" : "Tasks/\(destination)")
            if let wikiLink { Text(wikiLink).foregroundStyle(.secondary) }
        }
    }
}
