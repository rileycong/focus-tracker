import SwiftUI

/// The Focus Tracker task interface and its vault-backed actions.
struct TasksView: View {
    static let completionNoticeDuration: Duration = .seconds(3)
    private let model: AppModel
    private let workspace: TaskWorkspaceNavigation
    private let keyboardBindings: AppKeyboardBindings
    @State private var workspaceHierarchyRequest: WorkspaceHierarchyRequest?
    /// The #16 form presentation: nil = closed; non-nil shows the sheet
    /// (create, or edit of a specific task).
    @State private var formRequest: TaskFormRequest?
    @State private var completionRequest: CompletionRequest?
    @State private var inlineEdit: InlineEdit?
    /// The #17 subtask form presentation: nil = closed; non-nil shows the
    /// sheet (a create under a given parent, or the edit of a subtask).
    @State private var subtaskFormRequest: SubtaskFormRequest?
    /// The #19 session-start sheet presentation: nil = closed; non-nil
    /// shows the sheet, pre-selecting the row it was opened from — or,
    /// with no row hand-off, the #34 last-session target (composed at
    /// the sheet call below; eligibility is filtered by the sheet).
    @State private var sessionStartRequest: SessionStartRequest?
    /// The #17 delete path's error surface: the subtask confirmation dialog
    /// has no form to surface a store error inline, so a failed delete is
    /// reported here (the inventory is untouched on failure — nothing is
    /// silently lost, PRD §18).
    @State private var deleteErrorMessage: String?
    /// Issue #51: the task-delete counterpart of `deleteErrorMessage` — a
    /// failed or refused `deleteTask` surfaces here (the refusal line names
    /// the running session; store failures report their own message).
    @State private var taskDeleteErrorMessage: String?
    @State private var pendingDelete: DeleteRequest?
    /// The #18 reorder error surface: any `reorderTasks`/`reorderSubtasks`
    /// failure — `.vaultChangedExternally`, `.orderingBatchIncomplete`,
    /// `.reorderNotExactPermutation`, `.writeFailed`, `.noVaultConfigured`, …
    /// — surfaces here as a non-blocking alert (consistent with the #17
    /// delete-error surface) with a Reload action calling `reloadVault()`.
    /// Success never touches it; the store guarantees nothing is lost on a
    /// failure (PRD §18), so this is a report, not a recovery requirement.
    @State private var reorderErrorMessage: String?
    @State private var queuedMoves: [MoveRequest] = []
    @State private var isReordering = false
    @State private var manualOpenError: String?

    private enum InlineEdit {
        case task(TaskFormRequest)
        case subtask(SubtaskFormRequest)
    }

    private var otherModalPresented: Bool {
        inlineEdit != nil || formRequest != nil || subtaskFormRequest != nil || completionRequest != nil
            || sessionStartRequest != nil || pendingDelete != nil
            || deleteErrorMessage != nil || taskDeleteErrorMessage != nil
            || reorderErrorMessage != nil || manualOpenError != nil
            || workspaceHierarchyRequest != nil
    }

    init(model: AppModel, workspace: TaskWorkspaceNavigation, keyboardBindings: AppKeyboardBindings) {
        self.model = model
        self.workspace = workspace
        self.keyboardBindings = keyboardBindings

    }

    private var inventory: some View {
        Group {
            switch model.vaultState {
            case .opening:
                // Issue #53 (the launch-flash fix): the pre-load placeholder
                // for a CONFIGURED vault — the first rendered frame(s) while
                // `bootstrap()`'s pull → import → reload sequence is still
                // running. Never onboarding (that is the flash this arm
                // replaces); resolves to loaded/degraded through the same
                // `reloadVault()` state write. The `degradedView` minimal
                // token idiom, no sync-status text (#49 do-not-shows).
                VStack(spacing: DesignTokens.spacingS) {
                    ProgressView()
                    Text("Opening vault…")
                        .font(DesignTokens.annotationFont)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .notConfigured:
                // Issue #26: the real onboarding screen replaces the #15
                // placeholder (Create New Vault default + Choose Existing
                // Vault with the pinned pre-check/consent flow).
                OnboardingView(model: model)
            case .vaultMissing(let path):
                degradedView(
                    title: "Vault folder not found",
                    detail: "The saved vault is unavailable. The path is kept — choose a vault to continue.",
                    path: path)
            case .tasksDirectoryMissing(let path):
                degradedView(
                    title: "Tasks folder not found",
                    detail: "The vault exists but has no Tasks/ folder. The path is kept — choose a vault to continue.",
                    path: path)
            case .loaded:
                loadedView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DesignTokens.background)
        .onChange(of: otherModalPresented, initial: true) { wasPresented, presented in
            model.isTaskModalPresented = presented
            if wasPresented && !presented { workspace.collectionFocusRequest &+= 1 }
        }
        .onChange(of: model.manualSessionRequest?.id) { _, id in
            if id == nil { workspace.collectionFocusRequest &+= 1 }
        }
        .onKeyPress(phases: .down) { press in
            let modifiers = press.modifiers.intersection([.command, .shift, .option, .control])
            let binding = AppKeyBinding(key: press.key, modifiers)
            guard canRunTaskCommands, keyboardBindings.binding(for: .focusWorkspaceSidebar) == binding else {
                return .ignored
            }
            workspace.sidebarFocusRequest &+= 1
            return .handled
        }
        .focusedSceneValue(\.appKeyboardActions, keyboardActions)
    }

    var body: some View {
        inventoryWithForms
        .alert(
            "Could not delete subtask",
            isPresented: Binding(
                get: { deleteErrorMessage != nil },
                set: { if !$0 { deleteErrorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteErrorMessage ?? "")
        }
        .alert(
            "Could not delete task",
            isPresented: Binding(
                get: { taskDeleteErrorMessage != nil },
                set: { if !$0 { taskDeleteErrorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(taskDeleteErrorMessage ?? "")
        }
        .confirmationDialog(
            pendingDelete?.confirmationTitle ?? "",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                guard let request = pendingDelete else { return }
                pendingDelete = nil
                Task { await delete(request) }
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("Deleted tasks stay recoverable in your GitHub backup.")
        }
        .alert(
            "Could not reorder",
            isPresented: Binding(
                get: { reorderErrorMessage != nil },
                set: { if !$0 { reorderErrorMessage = nil } })
        ) {
            Button("Reload") {
                reorderErrorMessage = nil
                Task { await model.reloadVault() }
            }
            Button("OK", role: .cancel) {
                reorderErrorMessage = nil
            }
        } message: {
            Text(reorderErrorMessage ?? "")
        }
    }

    private var inventoryWithForms: some View {
        inventory
        .sheet(item: Binding(get: { model.manualSessionRequest }, set: { value in
            if value == nil, let request = model.manualSessionRequest { _ = model.cancelManualSession(request.id) }
        })) { request in
            ManualSessionSheet(model: model, request: request)
        }
        .alert("Could not open Log Past Session", isPresented: Binding(
            get: { manualOpenError != nil }, set: { if !$0 { manualOpenError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(manualOpenError ?? "") }
        .sheet(item: $sessionStartRequest) { request in
            SessionStartView(
                tasks: model.tasks,
                catalog: TaskWorkspaceCatalog(tasks: model.tasks, hierarchy: model.taskHierarchy),
                knownCategoryNames: TaskFormState.knownCategoryNames(in: model.tasks),
                    // Issue #34: the manual entry point pre-selects
                    // the last session's target when the request carries
                    // no row hand-off (the sheet filters eligibility
                    // either way).
                    preselectedTargetID: request.preselectedTargetID
                        ?? model.lastSessionTargetID,
                onStart: { taskID, duration in
                    try await model.startSession(taskID: taskID, duration: duration)
                },
                onStartAdHoc: { title, categoryNames, duration in
                    try await model.startAdHocSession(
                        title: title, categoryNames: categoryNames, duration: duration)
                })
        }
        .sheet(item: $completionRequest) { request in
            CompletionDateSheet(request: request) { date in
                if let row = request.expectedRow {
                    guard OutlineRowID.vaultTarget(request.targetID, in: model.tasks) == row,
                          row.item(in: model.tasks) != nil else {
                        throw VaultStoreError.staleFormSource(id: request.targetID)
                    }
                }
                try await model.saveCompletion(request.targetID, at: date,
                    correcting: request.correcting, context: request.context)
            }
        }
        .sheet(item: $formRequest) { taskEditor($0) }
        .sheet(item: $subtaskFormRequest) { subtaskEditor($0) }
        .sheet(item: $workspaceHierarchyRequest) { request in
            WorkspaceHierarchyEditor(model: model, request: request) { edit in
                let id = try await model.editWorkspaceHierarchy(edit, replacing: request.snapshot, context: request.context)
                if let id {
                    switch edit {
                    case .createSpace: workspace.navigate(to: .space(id))
                    case .createProject(_, let spaceID):
                        workspace.collapsedSpaces.remove(spaceID)
                        workspace.navigate(to: .project(id))
                    default: break
                    }
                }
                return id
            }
        }
    }

    // MARK: - Loaded (the actual task inventory)

    private var loadedView: some View {
        let taskView = TaskWorkspaceView(model: model, navigation: workspace, shortcutsBlocked: !canRunTaskCommands,
                                         newTask: openNewTask, startSession: openStartSession,
                                         taskActions: actions(for:), editHierarchy: editWorkspaceHierarchy,
                                         moveProject: moveProject, reorderByDrop: reorderByDrop,
                                         inlineEditor: { metrics in inlineEditor(metrics) })
        return taskView.id(model.taskWriteContext)
            .safeAreaInset(edge: .top, spacing: 0) {
            if let notice = model.manualSessionNotice {
                Text(notice).padding(DesignTokens.spacingM)
                    .accessibilityIdentifier("manual.saved")
                    .task(id: notice) {
                        do { try await Task.sleep(for: Self.completionNoticeDuration) }
                        catch { return }
                        model.dismissManualSessionNotice()
                    }
            }
            if let notice = model.completionNotice {
                completionNoticeBanner(notice)
            }
        }
    }

    /// The transient completion notice (issue #32): names the task whose
    /// whole tree just moved into the Done group. Auto-expires after a few
    /// seconds (the `.task` timer below — cancelled when the view leaves);
    /// the ✕ button (and the next notice) dismiss it immediately through
    /// `AppModel.dismissCompletionNotice()`.
    private func completionNoticeBanner(_ notice: AppModel.CompletionNotice) -> some View {
        HStack(spacing: DesignTokens.spacingS) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(DesignTokens.statusColor(.done))
            VStack(alignment: .leading, spacing: DesignTokens.spacingXS) {
                Text("Task “\(notice.taskTitle)” moved to Done")
                    .font(DesignTokens.bodyFont)
                Text("Use Display to show the Done group.")
                    .font(DesignTokens.annotationFont)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: DesignTokens.spacingS)
            Button {
                model.dismissCompletionNotice()
            } label: {
                Image(systemName: "xmark")
                    .font(DesignTokens.annotationFont)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(DesignTokens.spacingM)
        .background(DesignTokens.chipBackground)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.panelCornerRadius))
        .task(id: notice) {
            do {
                try await Task.sleep(for: Self.completionNoticeDuration)
            } catch {
                return
            }
            model.dismissCompletionNotice()
        }
    }

    // MARK: - App states

    /// Degraded vault states (`vaultMissing` / `tasksDirectoryMissing`),
    /// per the #14 contract: the stored path is shown and retained — never
    /// silently cleared — and re-selection is offered.
    private func degradedView(title: String, detail: String, path: URL) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: DesignTokens.spacingS) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DesignTokens.warning)
                VStack(alignment: .leading, spacing: DesignTokens.spacingXS) {
                    Text(title)
                        .font(DesignTokens.sheetHeaderFont)
                    Text(path.path(percentEncoded: false))
                        .font(DesignTokens.annotationFont)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Text(detail)
                        .font(DesignTokens.annotationFont)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Choose vault…", action: chooseVault)
                    .buttonStyle(.bordered)
            }
            .padding(DesignTokens.spacingM)
            .background(DesignTokens.bannerBackground)
            Spacer()
        }
    }

    // MARK: - Task deletion (issue #51)

    /// Runs the confirmed task deletion through `AppModel.deleteTask`.
    /// A running-session refusal surfaces as its own line (the session,
    /// not a crash — nothing was written); store failures surface their
    /// own message. Either way the inventory is untouched on failure.
    private func performTaskDelete(_ task: TaskItem) async {
        do {
            try await model.deleteTask(task)
        } catch AppModel.TaskWriteError.refusedWhileSessionActive {
            taskDeleteErrorMessage =
                "A focus session is running on this task. End the session before deleting it."
        } catch {
            taskDeleteErrorMessage = error.localizedDescription
        }
    }

    private enum DeleteRequest {
        case task(TaskItem)
        case subtask(UUID, SubtaskItem)

        var confirmationTitle: String {
            let title: String
            let count: Int
            switch self {
            case .task(let task):
                title = task.title
                count = TasksGrouping.descendantCount(of: task)
            case .subtask(_, let subtask):
                title = subtask.title
                count = TasksGrouping.descendantCount(of: subtask)
            }
            return count > 0 ? "Delete “\(title)” and its \(count) subtasks?" : "Delete “\(title)”?"
        }
    }

    private func delete(_ request: DeleteRequest) async {
        switch request {
        case .task(let task):
            await performTaskDelete(task)
        case .subtask(let taskID, let subtask):
            do {
                guard OutlineRowID.subtask(taskID: taskID, id: subtask.id).item(in: model.tasks) != nil else {
                    throw VaultStoreError.staleFormSource(id: subtask.id)
                }
                try await model.deleteSubtask(parentID: taskID, subtaskID: subtask.id)
            } catch {
                deleteErrorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Subtask form entries (issues #17 + #18)

    private func openManual(_ id: UUID) {
        Task {
            let result = await model.openManualSession(taskID: id)
            if case .opened = result { return }
            manualOpenError = String(describing: result)
        }
    }

    private func addSubtask(taskID: UUID, parentSubtaskID: UUID?) {
        subtaskFormRequest = SubtaskFormRequest(
            mode: .create(parentTaskID: taskID, toParentSubtaskID: parentSubtaskID),
            context: model.taskWriteContext, expectedTree: model.tasks.first { $0.id == taskID })
    }

    private func editSubtask(taskID: UUID, subtask: SubtaskItem) {
        subtaskFormRequest = SubtaskFormRequest(
            mode: .edit(parentTaskID: taskID, subtask: subtask),
            context: model.taskWriteContext, expectedTree: model.tasks.first { $0.id == taskID })
    }

    // MARK: - Keyboard navigation and commands

    private struct SelectedItem {
        let row: OutlineRowID
        let task: TaskItem
        let chain: [SubtaskItem]

        var subtask: SubtaskItem? { chain.last }
        var id: UUID { subtask?.id ?? task.id }
        var parentSubtask: SubtaskItem? { chain.dropLast().last }
        var canStart: Bool {
            task.status.isPlanningEligible && chain.allSatisfy { $0.status.isPlanningEligible }
        }
    }

    private var selectedItem: SelectedItem? {
        workspace.commandSelection.flatMap(item(for:))
    }

    private func item(for row: OutlineRowID) -> SelectedItem? {
        guard let (task, chain) = row.item(in: model.tasks) else { return nil }
        return SelectedItem(row: row, task: task, chain: chain)
    }

    private var canRunTaskCommands: Bool {
        guard case .loaded = model.vaultState, case .tasksView = model.appPhase else { return false }
        return !otherModalPresented && model.manualSessionRequest == nil
    }

    private func openNewTask() {
        guard canRunTaskCommands else { return }
        var request = TaskFormRequest(mode: .create, context: model.taskWriteContext)
        let catalog = TaskWorkspaceCatalog(tasks: model.tasks, hierarchy: model.taskHierarchy)
        switch workspace.scope {
        case .space(let id):
            request.workspacePlacementLabel = catalog.spaces.first { $0.id == id }?.name
        case .project(let id):
            request.workspacePlacementLabel = catalog.projectNames[id]
        default: break
        }
        if request.workspacePlacementLabel != nil { request.workspaceScope = workspace.scope }
        formRequest = request
    }

    private func openStartSession() {
        guard canRunTaskCommands else { return }
        sessionStartRequest = SessionStartRequest(preselectedTargetID: nil)
    }

    private var keyboardActions: [AppKeyboardCommand: () -> Void] {
        guard canRunTaskCommands else { return [:] }
        var actions: [AppKeyboardCommand: () -> Void] = [
            .newTask: openNewTask,
            .startSession: openStartSession
        ]
        if let item = selectedItem {
            actions.merge(self.actions(for: item.row)) { _, action in action }
            if workspace.detail == nil, case .status(let lane) = workspace.highlighted?.group,
               lane != (item.subtask?.status ?? item.task.status) {
                actions.removeValue(forKey: .moveUp)
                actions.removeValue(forKey: .moveDown)
            }
        }
        return actions
    }

    private func actions(for row: OutlineRowID) -> [AppKeyboardCommand: () -> Void] {
        guard canRunTaskCommands, let item = item(for: row) else { return [:] }
        var actions: [AppKeyboardCommand: () -> Void] = [:]
        actions[.addSubtask] = { addSubtask(taskID: item.task.id, parentSubtaskID: item.subtask?.id) }
        actions[.edit] = { editWorkspaceTask(row) }
        if OutlineRowID.vaultTarget(item.id, in: model.tasks) == item.row {
            if item.canStart {
                actions[.startSelectedSession] = { startWorkspaceTask(row) }
            }
            if model.manualSessionOpenRefusal == nil {
                actions[.logPastSession] = { openManual(item.id) }
            }
            actions[.complete] = {
                completionRequest = CompletionRequest(
                    targetID: item.id, title: item.subtask?.title ?? item.task.title,
                    correcting: (item.subtask?.status ?? item.task.status) == .done,
                    storedDate: item.subtask == nil ? item.task.completedAt : item.subtask?.completedAt,
                    context: model.taskWriteContext, expectedRow: item.row)
            }
        }
        actions[.delete] = {
            if let subtask = item.subtask { pendingDelete = .subtask(item.task.id, subtask) }
            else { pendingDelete = .task(item.task) }
        }
        actions[.moveUp] = moveAction(for: item, up: true)
        actions[.moveDown] = moveAction(for: item, up: false)
        return actions
    }

    private enum MoveDestination {
        case step(up: Bool)
        case row(UUID)
    }

    private struct MoveRequest {
        let row: OutlineRowID
        let destination: MoveDestination
        let scope: TaskPresentationScope
        let detail: OutlineRowID?
        let context: UUID
    }

    private enum MovePlan {
        case tasks([UUID])
        case subtasks(taskID: UUID, parentID: UUID?, order: [UUID])
    }

    private func moveAction(for item: SelectedItem, up: Bool) -> (() -> Void)? {
        let request = MoveRequest(row: item.row, destination: .step(up: up), scope: workspace.scope,
                                  detail: workspace.detail, context: model.taskWriteContext)
        guard plan(for: request, item: item) != nil else { return nil }
        return { enqueueMove(request) }
    }

    private func reorderByDrop(_ sourceID: UUID, onto target: OutlineRowID) {
        guard canRunTaskCommands, let targetID = target.itemID, sourceID != targetID,
              let source = OutlineRowID.vaultTarget(sourceID, in: model.tasks),
              let item = item(for: source), OutlineRowID.vaultTarget(targetID, in: model.tasks) == target else { return }
        let request = MoveRequest(row: source, destination: .row(targetID), scope: workspace.scope,
                                  detail: workspace.detail, context: model.taskWriteContext)
        guard plan(for: request, item: item) != nil else { return }
        enqueueMove(request)
    }

    private func enqueueMove(_ request: MoveRequest) {
        queuedMoves.append(request)
        guard !isReordering else { return }
        isReordering = true
        Task {
            defer { isReordering = false }
            while !queuedMoves.isEmpty {
                let next = queuedMoves.removeFirst()
                guard next.context == model.taskWriteContext, next.scope == workspace.scope,
                      next.detail == workspace.detail, canRunTaskCommands,
                      let item = item(for: next.row), let plan = plan(for: next, item: item) else { continue }
                // Resolve each arrow against the inventory returned by the
                // previous write. Repeated presses never reuse the same swap.
                do {
                    switch plan {
                    case .tasks(let order):
                        try await model.reorderWorkspaceRoots(order, context: next.context)
                    case .subtasks(let taskID, let parentID, let order):
                        try await model.reorderSubtasks(parentID: taskID, parentSubtaskID: parentID,
                                                        siblingIDsInNewOrder: order)
                    }
                } catch {
                    queuedMoves.removeAll()
                    reorderErrorMessage = error.localizedDescription
                }
            }
        }
    }

    private func plan(for request: MoveRequest, item: SelectedItem) -> MovePlan? {
        guard OutlineRowID.vaultTarget(item.id, in: model.tasks) == item.row else { return nil }
        let display = workspace.display[request.scope]
        let detailSubtask = request.detail != nil && item.subtask != nil
        if !detailSubtask {
            guard display.order == .manual, display.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  display.statuses.isEmpty, display.priorities.isEmpty, display.deadlines.isEmpty,
                  display.layout == .board || display.grouping == .status || display.grouping == .ungrouped
            else { return nil }
        }
        let visibleBoardTargets = request.detail == nil && display.layout == .board
            ? boardCardTargets(in: request.scope, display: display) : nil
        if let subtask = item.subtask {
            let parent = item.parentSubtask
            let siblings = parent?.children ?? item.task.subtasks
            let ids = siblings.map(\.id)
            let groupedByStatus = display.layout == .board || display.grouping == .status
            let statuses = TasksGrouping.statuses(showCompleted: display.showCompleted)
            let eligible = detailSubtask ? ids : siblings.filter {
                statuses.contains($0.status) && (!groupedByStatus || $0.status == subtask.status)
                    && (visibleBoardTargets?.contains(.subtask(taskID: item.task.id, id: $0.id)) ?? true)
            }.map(\.id)
            guard let order = scopedMove(item.id, destination: request.destination, full: ids, visible: eligible) else { return nil }
            return .subtasks(taskID: item.task.id, parentID: parent?.id, order: order)
        }

        guard model.taskHierarchySnapshot != nil else { return nil }
        let roots = TaskPresentation.manualOrder(model.tasks, rootOrder: model.taskHierarchy.rootOrder)
        let catalog = TaskWorkspaceCatalog(tasks: model.tasks, hierarchy: model.taskHierarchy)
        let groupedByStatus = display.layout == .board || display.grouping == .status
        let statuses = TasksGrouping.statuses(showCompleted: display.showCompleted)
        let eligible = roots.filter {
            catalog.membershipByTaskID[$0.id]?.isIn(request.scope) == true
                && statuses.contains($0.status) && (!groupedByStatus || $0.status == item.task.status)
                && (visibleBoardTargets?.contains(.task($0.id)) ?? true)
        }.map(\.id)
        guard let order = scopedMove(item.id, destination: request.destination, full: roots.map(\.id), visible: eligible) else { return nil }
        return .tasks(order)
    }

    private func boardCardTargets(in scope: TaskPresentationScope,
                                  display: TaskPresentationState) -> Set<OutlineRowID> {
        let catalog = TaskWorkspaceCatalog(tasks: model.tasks, hierarchy: model.taskHierarchy)
        let groups = TaskPresentation.groups(
            tasks: model.tasks, membershipByTaskID: catalog.membershipByTaskID,
            rootOrder: model.taskHierarchy.rootOrder, scope: scope, state: display, now: .now, calendar: .current)
        let collection = WorkspaceCollection(groups: groups, board: true, collapsedGroups: [], collapsedBranches: [])
        return Set(collection.selectableLines.map { $0.id.target })
    }

    private func scopedMove(_ id: UUID, destination: MoveDestination, full: [UUID], visible: [UUID]) -> [UUID]? {
        let reordered: [UUID]?
        switch destination {
        case .step(let up):
            reordered = up ? ReorderArithmetic.swapUp(id, in: visible) : ReorderArithmetic.swapDown(id, in: visible)
        case .row(let target):
            guard let index = visible.firstIndex(of: target) else { return nil }
            reordered = ReorderArithmetic.newOrder(moving: id, to: index, in: visible)
        }
        guard let ordered = reordered, ordered != visible else { return nil }
        let replacement = Dictionary(zip(visible, ordered), uniquingKeysWith: { first, _ in first })
        return full.map { replacement[$0] ?? $0 }
    }

    private func moveProject(_ project: ProjectRecord, to spaceID: UUID) {
        guard canRunTaskCommands, let snapshot = model.taskHierarchySnapshot else { return }
        let context = model.taskWriteContext
        Task {
            do {
                try await model.editWorkspaceHierarchy(.editProject(project.id, name: project.name, spaceID: spaceID),
                                                       replacing: snapshot, context: context)
                workspace.collapsedSpaces.remove(spaceID)
            } catch {
                reorderErrorMessage = error.localizedDescription
            }
        }
    }

    private func editWorkspaceHierarchy(_ kind: WorkspaceHierarchyRequest.Kind, _ catalog: TaskWorkspaceCatalog) {
        guard !otherModalPresented, model.manualSessionRequest == nil,
              let snapshot = model.taskHierarchySnapshot else { return }
        workspaceHierarchyRequest = WorkspaceHierarchyRequest(
            kind: kind, catalog: catalog, snapshot: snapshot, context: model.taskWriteContext)
    }

    private func inlineEditor(_ metrics: TaskWorkspaceMetrics) -> AnyView? {
        let presentation = TaskEditorPresentation.inline(metrics: metrics, onClose: { inlineEdit = nil })
        switch inlineEdit {
        case .task(let request): return AnyView(taskEditor(request, presentation: presentation).id(request.id))
        case .subtask(let request): return AnyView(subtaskEditor(request, presentation: presentation).id(request.id))
        case nil: return nil
        }
    }

    private func taskEditor(_ request: TaskFormRequest, presentation: TaskEditorPresentation = .sheet) -> some View {
        let catalog = TaskWorkspaceCatalog(tasks: model.tasks, hierarchy: model.taskHierarchy)
        let loadMarkdown: (() async throws -> TaskMarkdownDraft)?
        if case .edit(let task) = request.mode {
            let context = request.context ?? model.taskWriteContext
            loadMarkdown = { try await model.workspaceMarkdown(taskID: task.id, subtaskID: nil, context: context) }
        } else {
            loadMarkdown = nil
        }
        return TaskFormView(
            mode: request.mode,
            knownCategoryNames: TaskFormState.knownCategoryNames(in: model.tasks),
            knownProjectNames: TaskFormState.knownProjectNames(in: model.tasks),
            workspacePlacementLabel: request.workspacePlacementLabel,
            catalog: catalog, scope: request.workspaceScope, presentation: presentation,
            loadMarkdown: loadMarkdown
        ) { task, scope, markdown in
            switch request.mode {
            case .create:
                if let scope, scope != .all {
                    try await model.createScopedTask(task, scope: scope, context: request.context, markdown: markdown)
                } else {
                    try await model.createTask(task, context: request.context, markdown: markdown)
                }
            case .edit(let original):
                try await model.updateTask(task, expected: original, context: request.context, markdown: markdown)
            }
        }
    }

    private func subtaskEditor(_ request: SubtaskFormRequest,
                               presentation: TaskEditorPresentation = .sheet) -> some View {
        let loadMarkdown: (() async throws -> TaskMarkdownDraft)?
        if case .edit(let taskID, let subtask) = request.mode {
            let context = request.context ?? model.taskWriteContext
            loadMarkdown = { try await model.workspaceMarkdown(taskID: taskID, subtaskID: subtask.id, context: context) }
        } else {
            loadMarkdown = nil
        }
        let parentTitle: String?
        switch request.mode {
        case .edit: parentTitle = request.expectedTree?.title
        case .create(_, let parentID):
            parentTitle = parentID.flatMap { request.expectedTree?.chain(to: $0)?.last?.title } ?? request.expectedTree?.title
        }
        return SubtaskFormView(request: request, parentTitle: parentTitle, presentation: presentation,
                               loadMarkdown: loadMarkdown) { subtask, markdown in
            guard let expected = request.expectedTree, let context = request.context else {
                throw VaultStoreError.staleFormSource(id: subtask.id)
            }
            switch request.mode {
            case .create(_, let parentID):
                try await model.saveSubtaskForm(subtask, expected: expected, original: nil,
                                               toParentSubtaskID: parentID, context: context, markdown: markdown)
            case .edit(_, let original):
                try await model.saveSubtaskForm(subtask, expected: expected, original: original,
                                               context: context, markdown: markdown)
            }
        }
    }

    private func editWorkspaceTask(_ row: OutlineRowID) {
        guard canRunTaskCommands, let (task, chain) = row.item(in: model.tasks) else { return }
        if let subtask = chain.last {
            inlineEdit = .subtask(SubtaskFormRequest(mode: .edit(parentTaskID: task.id, subtask: subtask),
                                                    context: model.taskWriteContext, expectedTree: task))
        } else {
            let catalog = TaskWorkspaceCatalog(tasks: model.tasks, hierarchy: model.taskHierarchy)
            var request = TaskFormRequest(mode: .edit(task), context: model.taskWriteContext)
            switch catalog.membershipByTaskID[task.id] {
            case .project(let id, _): request.workspacePlacementLabel = catalog.projectNames[id]
            case .space(let id): request.workspacePlacementLabel = catalog.spaces.first { $0.id == id }?.name
            default: request.workspacePlacementLabel = "No Project"
            }
            inlineEdit = .task(request)
        }
        workspace.open(row)
    }

    private func startWorkspaceTask(_ row: OutlineRowID) {
        guard !otherModalPresented, model.manualSessionRequest == nil,
              let id = row.itemID, row.canStartWorkspaceFocus(in: model.tasks) else { return }
        sessionStartRequest = SessionStartRequest(preselectedTargetID: id)
    }

    // MARK: - Vault picker

    /// Opens the folder picker and applies the chosen path through
    /// `AppModel.setVaultPath(to:)` (the #14 write path — refusing while a
    /// session is active is surfaced by the model itself; the timer flows
    /// that can activate a session are #19+).
    private func chooseVault() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.message = "Choose the vault folder that contains Tasks/ and Logs/."
        panel.prompt = "Choose vault"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.setVaultPath(to: url) }
    }
}
