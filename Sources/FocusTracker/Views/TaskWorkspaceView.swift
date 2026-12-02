import SwiftUI
import UniformTypeIdentifiers

struct TaskWorkspaceView: View {
    let model: AppModel
    let navigation: TaskWorkspaceNavigation
    let shortcutsBlocked: Bool
    let newTask: () -> Void
    let startSession: () -> Void
    let taskActions: (OutlineRowID) -> [AppKeyboardCommand: () -> Void]
    let editHierarchy: (WorkspaceHierarchyRequest.Kind, TaskWorkspaceCatalog) -> Void
    let moveProject: (ProjectRecord, UUID) -> Void
    let reorderByDrop: (UUID, OutlineRowID) -> Void
    let inlineEditor: (TaskWorkspaceMetrics) -> AnyView?

    private enum Area: Hashable { case sidebar, collection, detail, search }
    private static let keypadEnter = KeyEquivalent("\u{3}")
    private static let navigationKeys: Set<KeyEquivalent> = [
        .upArrow, .downArrow, .leftArrow, .rightArrow, .return, keypadEnter
    ]
    private struct SidebarOccurrence: Hashable {
        let scope: TaskPresentationScope
        var pinned = false
    }

    @FocusState private var focus: Area?
    @State private var sidebarHighlight: SidebarOccurrence?
    @State private var layoutKeyCode: UInt16?
    @AppStorage("workspace.pinsByVault") private var storedPins = Data()

    private var pinKey: String? { model.vaultURL?.standardizedFileURL.path }
    private var pinStore: [String: [TaskPresentationScope]] {
        (try? JSONDecoder().decode([String: [TaskPresentationScope]].self, from: storedPins)) ?? [:]
    }
    private var pins: [TaskPresentationScope] { pinKey.flatMap { pinStore[$0] } ?? [] }

    var body: some View {
        let catalog = TaskWorkspaceCatalog(tasks: model.tasks, hierarchy: model.taskHierarchy)
        let available = scopeIDs(in: catalog)
        let scope = available.contains(navigation.scope) ? navigation.scope : .all
        GeometryReader { frame in
            let metrics = TaskWorkspaceMetrics(width: frame.size.width)
            let editor = inlineEditor(metrics)
            HStack(spacing: 0) {
                if !metrics.compact {
                    sidebar(catalog, scope: scope, metrics: metrics)
                        .frame(width: metrics.sidebarWidth)
                        .disabled(editor != nil)
                    Divider()
                }
                VStack(spacing: 0) {
                    if metrics.compact {
                        compactNavigation(catalog, scope: scope, metrics: metrics)
                            .disabled(editor != nil)
                        Divider()
                    }
                    if model.taskHierarchyUnavailable {
                        Label("Could not load Spaces and Projects.", systemImage: "exclamationmark.triangle")
                            .font(metrics.supporting)
                            .foregroundStyle(DesignTokens.warning)
                            .padding(metrics.lineGap)
                    }
                    let detail = navigation.detail
                    let item = detail?.item(in: model.tasks)
                    ZStack {
                        collection(catalog, scope: scope, metrics: metrics)
                            .id(scope)
                            .opacity(item == nil ? 1 : 0)
                            .allowsHitTesting(item == nil)
                            .accessibilityHidden(item != nil)
                        if let editor {
                            editor
                        } else if let detail, let item {
                            detailView(item, target: detail, catalog: catalog, metrics: metrics)
                                .id(detail)
                                .focusable()
                                .focused($focus, equals: .detail)
                                .focusEffectDisabled()
                        }
                    }
                }
                .background(DesignTokens.background)
            }
            .onChange(of: metrics.compact) { _, _ in
                if focus == .sidebar { focus = .collection }
            }
        }
        .foregroundStyle(.primary)
        .tint(.gray)
        .background {
            WindowKeyMonitor(events: [.keyDown, .keyUp, .flagsChanged]) { event in
                handleLayoutKey(event, scope: scope)
            }
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            layoutKeyCode = nil
        }
        .task {
            if focus == nil { focus = navigation.detail == nil ? .collection : .detail }
        }
        .onChange(of: available, initial: true) { _, scopes in
            if !scopes.contains(navigation.scope) { selectScope(.all) }
        }
        .onChange(of: focus, initial: true) { _, area in
            layoutKeyCode = nil
            navigation.collectionOwnsFocus = area == .collection
        }
        .onChange(of: navigation.sidebarFocusRequest) { _, _ in
            restoreFocus(.sidebar)
        }
        .onChange(of: navigation.collectionFocusRequest) { _, _ in
            restoreFocus(navigation.detail == nil ? .collection : .detail)
        }
        .onChange(of: model.tasks) { _, tasks in
            let previous = navigation.detail
            navigation.detailPath.removeAll { $0.item(in: tasks) == nil }
            if let previous, previous != navigation.detail {
                restoreFocus(navigation.detail == nil ? .collection : .detail)
            }
        }
        .onKeyPress(.escape) {
            guard !shortcutsBlocked, navigation.detail != nil else { return .ignored }
            back()
            return .handled
        }
        .onKeyPress(keys: [.leftArrow]) { press in
            guard !shortcutsBlocked, navigation.detail != nil, press.modifiers == .command else { return .ignored }
            back()
            return .handled
        }
    }

    private func restoreFocus(_ area: Area) {
        focus = nil
        DispatchQueue.main.async { focus = area }
    }

    private func handleLayoutKey(_ event: NSEvent, scope: TaskPresentationScope) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard !shortcutsBlocked, navigation.detail == nil, focus == .collection || focus == .sidebar,
              !(event.window?.firstResponder is NSTextView) else {
            layoutKeyCode = nil
            return false
        }
        if event.type == .keyUp {
            if event.keyCode == layoutKeyCode { layoutKeyCode = nil }
            return false
        }
        guard modifiers == .command else {
            layoutKeyCode = nil
            return false
        }
        guard event.type == .keyDown else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "v":
            if !event.isARepeat { layoutKeyCode = event.keyCode }
            return true
        case "l", "b":
            guard layoutKeyCode != nil else { return false }
            if !event.isARepeat {
                navigation.display[scope].layout = event.charactersIgnoringModifiers?.lowercased() == "l" ? .list : .board
            }
            return true
        default:
            return false
        }
    }

    // Use a responder beside the scroll view so AppKit's scroll navigation
    // cannot claim the arrow keys before the selected task or scope does.
    private func navigationTarget(_ area: Area, label: String,
                                  handle: @escaping (KeyPress) -> KeyPress.Result) -> some View {
        Color.clear
            .frame(width: 1, height: 1)
            .focusable()
            .focused($focus, equals: area)
            .focusEffectDisabled()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .onKeyPress(keys: Self.navigationKeys, phases: [.down, .repeat], action: handle)
    }

    private func scopeIDs(in catalog: TaskWorkspaceCatalog) -> [TaskPresentationScope] {
        [.all] + catalog.spaces.map { .space($0.id) } + catalog.projects.map { .project($0.id) }
    }

    private func title(for scope: TaskPresentationScope, in catalog: TaskWorkspaceCatalog) -> String {
        switch scope {
        case .all: "All Tasks"
        case .space(let id): catalog.spaces.first { $0.id == id }?.name ?? "Space"
        case .project(let id): catalog.projectNames[id] ?? "Project"
        case .unassigned: "No Project"
        }
    }

    private func selectScope(_ scope: TaskPresentationScope) {
        navigation.navigate(to: scope)
        restoreFocus(.collection)
    }

    private func togglePin(_ scope: TaskPresentationScope) {
        guard scope != .all, scope != .unassigned, let pinKey else { return }
        var store = pinStore
        var entries = store[pinKey, default: []]
        if entries.contains(scope) { entries.removeAll { $0 == scope } }
        else { entries.append(scope) }
        store[pinKey] = entries
        if let data = try? JSONEncoder().encode(store) { storedPins = data }
    }

    private func sidebar(_ catalog: TaskWorkspaceCatalog, scope: TaskPresentationScope,
                         metrics: TaskWorkspaceMetrics) -> some View {
        let pinned = visiblePins(catalog)
        let standalone = catalog.projects.filter { $0.spaceID == nil }
        let entries = sidebarEntries(catalog)
        return VStack(alignment: .leading, spacing: metrics.headerGap) {
            sidebarScroll(catalog, scope: scope, metrics: metrics, pinned: pinned,
                          standalone: standalone, entries: entries)
            if let vault = model.vaultURL?.lastPathComponent {
                Label(vault, systemImage: "circle.dotted")
                    .font(metrics.supporting)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.leading, metrics.itemGap)
                    .help("Current vault")
            }
        }
        .padding(metrics.sidebarInset)
        .background(DesignTokens.workspaceSidebar)
    }

    private func sidebarScroll(_ catalog: TaskWorkspaceCatalog, scope: TaskPresentationScope,
                               metrics: TaskWorkspaceMetrics, pinned: [TaskPresentationScope],
                               standalone: [ProjectRecord], entries: [SidebarOccurrence]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: metrics.lineGap) {
                    sidebarRow(.init(scope: .all), selected: scope, catalog: catalog, metrics: metrics)
                    if !pinned.isEmpty {
                        sidebarHeading("Pinned", metrics: metrics)
                            .padding(.top, metrics.sectionGap)
                            .padding(.bottom, metrics.lineGap)
                        ForEach(pinned, id: \.self) {
                            sidebarRow(.init(scope: $0, pinned: true), selected: scope, catalog: catalog, metrics: metrics)
                        }
                    }
                    HStack {
                        sidebarHeading("Spaces", metrics: metrics)
                        Spacer()
                        hierarchyMenu(catalog: catalog, scope: scope, metrics: metrics, iconOnly: true)
                    }
                    .padding(.top, metrics.sectionGap)
                    .padding(.bottom, metrics.lineGap)
                    ForEach(catalog.spaces) { space in
                        sidebarRow(.init(scope: .space(space.id)), selected: scope, catalog: catalog, metrics: metrics)
                        if !navigation.collapsedSpaces.contains(space.id) {
                            ForEach(catalog.projects.filter { $0.spaceID == space.id }) { project in
                                sidebarRow(.init(scope: .project(project.id)), selected: scope, catalog: catalog, metrics: metrics)
                                    .padding(.leading, metrics.indent)
                            }
                        }
                    }
                    if !standalone.isEmpty {
                        sidebarHeading("Projects", metrics: metrics)
                        ForEach(standalone) { project in
                            sidebarRow(.init(scope: .project(project.id)), selected: scope, catalog: catalog, metrics: metrics)
                        }
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                navigationTarget(.sidebar, label: "Workspace sidebar") { press in
                    handleSidebarKey(press, entries: entries, catalog: catalog)
                }
            }
            .onChange(of: entries, initial: true) { _, rows in
                if !rows.contains(where: { $0 == sidebarHighlight }) {
                    sidebarHighlight = rows.first { $0.scope == scope } ?? rows.first
                }
            }
            .onChange(of: focus) { _, area in
                if area == .sidebar, let sidebarHighlight { proxy.scrollTo(sidebarHighlight) }
            }
            .onChange(of: sidebarHighlight) { _, entry in
                if let entry { proxy.scrollTo(entry) }
            }
        }
    }

    private func handleSidebarKey(_ press: KeyPress, entries: [SidebarOccurrence],
                                  catalog: TaskWorkspaceCatalog) -> KeyPress.Result {
        guard !shortcutsBlocked, focus == .sidebar,
              press.modifiers.intersection([.command, .shift, .option, .control]).isEmpty,
              let index = entries.firstIndex(where: { $0 == sidebarHighlight }) else { return .ignored }
        let entry = entries[index]
        switch press.key {
        case .return, Self.keypadEnter: selectScope(entry.scope)
        case .upArrow, .downArrow:
            let next = index + (press.key == .upArrow ? -1 : 1)
            if entries.indices.contains(next) { sidebarHighlight = entries[next] }
        case .leftArrow:
            if !entry.pinned, case .space(let id) = entry.scope { navigation.collapsedSpaces.insert(id) }
            if !entry.pinned, case .project(let id) = entry.scope,
               let parent = catalog.projects.first(where: { $0.id == id })?.spaceID {
                sidebarHighlight = SidebarOccurrence(scope: .space(parent))
            }
        case .rightArrow:
            if !entry.pinned, case .space(let id) = entry.scope,
               navigation.collapsedSpaces.remove(id) == nil,
               let project = catalog.projects.first(where: { $0.spaceID == id }) {
                sidebarHighlight = SidebarOccurrence(scope: .project(project.id))
            }
        default: return .ignored
        }
        return .handled
    }

    private func sidebarHeading(_ title: String, metrics: TaskWorkspaceMetrics) -> some View {
        Text(title).font(metrics.supportingEmphasized)
            .foregroundStyle(.secondary)
            .padding(.leading, metrics.itemGap)
            .accessibilityAddTraits(.isHeader)
    }

    private func sidebarRow(_ entry: SidebarOccurrence, selected: TaskPresentationScope,
                            catalog: TaskWorkspaceCatalog, metrics: TaskWorkspaceMetrics) -> some View {
        let title = title(for: entry.scope, in: catalog)
        let selected = entry.scope == selected && (entry.pinned || !pins.contains(selected))
        let keyboardSelected = focus == .sidebar && sidebarHighlight == entry
        let icon: String
        if entry.pinned {
            icon = "pin"
        } else {
            icon = switch entry.scope {
            case .all: "square.grid.2x2"
            case .space(let id): spaceSymbol(for: id, in: catalog)
            case .project: "folder"
            case .unassigned: "tray"
            }
        }

        return HStack(spacing: 0) {
            Button {
                sidebarHighlight = entry
                selectScope(entry.scope)
            } label: {
                HStack(spacing: metrics.itemGap) {
                    Image(systemName: icon).foregroundStyle(.secondary)
                        .frame(width: metrics.taskSize + 3)
                    Text(title)
                        .font(WorkspaceTypography.font(metrics.taskSize, emphasized: selected))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, metrics.itemGap)
                .frame(minHeight: metrics.sidebarRow)
                .background(selected ? DesignTokens.workspaceSelection : .clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .leading) {
                    if selected {
                        Capsule().fill(DesignTokens.focusRing).frame(width: 3, height: metrics.taskSize)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
                .modifier(WorkspaceQuietHover())
                .modifier(WorkspaceNavigationHighlight(active: keyboardSelected))
            }
            .buttonStyle(.plain)
            .focusable(false)
            .accessibilityLabel(title)
            .accessibilityAddTraits(keyboardSelected || (focus != .sidebar && selected) ? .isSelected : [])
            .accessibilityIdentifier(entry.pinned ? "workspace.pinned.\(title)" : "workspace.scope.\(title)")
            if !entry.pinned, case .space(let id) = entry.scope {
                Button {
                    if navigation.collapsedSpaces.remove(id) == nil { navigation.collapsedSpaces.insert(id) }
                } label: {
                    Image(systemName: navigation.collapsedSpaces.contains(id) ? "chevron.right" : "chevron.down")
                        .font(.system(size: metrics.smallSymbolSize, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: metrics.rowInset + 13, height: metrics.sidebarRow)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityLabel(navigation.collapsedSpaces.contains(id) ? "Expand \(title)" : "Collapse \(title)")
            }
        }
        .id(entry)
        .contextMenu {
            if entry.scope != .all {
                scopeEditAction(entry.scope, catalog: catalog)
                Button(pins.contains(entry.scope) ? "Unpin" : "Pin") { togglePin(entry.scope) }
                scopeDeletionAction(entry.scope, catalog: catalog)
                    .disabled(model.taskHierarchySnapshot == nil || shortcutsBlocked)
            }
        }
    }

    private func visiblePins(_ catalog: TaskWorkspaceCatalog) -> [TaskPresentationScope] {
        pins.filter { scopeIDs(in: catalog).contains($0) }
    }

    private func sidebarEntries(_ catalog: TaskWorkspaceCatalog) -> [SidebarOccurrence] {
        [SidebarOccurrence(scope: .all)] +
        visiblePins(catalog).map { SidebarOccurrence(scope: $0, pinned: true) } +
        catalog.spaces.flatMap { space in
            [SidebarOccurrence(scope: .space(space.id))] +
            (navigation.collapsedSpaces.contains(space.id) ? [] :
                catalog.projects.filter { $0.spaceID == space.id }.map { SidebarOccurrence(scope: .project($0.id)) })
        } + catalog.projects.filter { $0.spaceID == nil }.map { SidebarOccurrence(scope: .project($0.id)) }
    }

    private func compactNavigation(_ catalog: TaskWorkspaceCatalog, scope: TaskPresentationScope,
                                   metrics: TaskWorkspaceMetrics) -> some View {
        let entries = sidebarEntries(catalog)
        let shown = focus == .sidebar ? sidebarHighlight?.scope ?? scope : scope
        return HStack {
            Menu {
                Button("All Tasks") { selectScope(.all) }
                if !visiblePins(catalog).isEmpty {
                    Section("Pinned") {
                        ForEach(visiblePins(catalog), id: \.self) { pin in
                            Button(title(for: pin, in: catalog)) { selectScope(pin) }
                        }
                    }
                }
                ForEach(catalog.spaces) { space in
                    Button {
                        selectScope(.space(space.id))
                    } label: {
                        Label(space.name, systemImage: spaceSymbol(for: space.id, in: catalog))
                    }
                    ForEach(catalog.projects.filter { $0.spaceID == space.id }) { project in
                        Button("\(space.name) / \(project.name)") { selectScope(.project(project.id)) }
                    }
                }
                ForEach(catalog.projects.filter { $0.spaceID == nil }) { project in
                    Button(project.name) { selectScope(.project(project.id)) }
                }
            } label: {
                Label { menuTitle(title(for: shown, in: catalog), metrics: metrics) } icon: {
                    if case .space(let id) = shown {
                        Image(systemName: spaceSymbol(for: id, in: catalog))
                    } else {
                        Image(systemName: "sidebar.left")
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .padding(.horizontal, 4)
            .modifier(WorkspaceNavigationHighlight(active: focus == .sidebar))
            .accessibilityLabel("Navigate workspace")
            Spacer()
            hierarchyMenu(catalog: catalog, scope: scope, metrics: metrics, iconOnly: true)
        }
        .overlay(alignment: .topLeading) {
            navigationTarget(.sidebar, label: "Workspace sidebar") { press in
                handleSidebarKey(press, entries: entries, catalog: catalog)
            }
        }
        .onChange(of: entries, initial: true) { _, rows in
            if !rows.contains(where: { $0 == sidebarHighlight }) {
                sidebarHighlight = rows.first { $0.scope == scope } ?? rows.first
            }
        }
        .padding(.horizontal, metrics.inset)
        .padding(.vertical, metrics.itemGap)
        .background(DesignTokens.workspaceSidebar)
    }

    private func spaceSymbol(for id: UUID, in catalog: TaskWorkspaceCatalog) -> String {
        if let icon = catalog.spaces.first(where: { $0.id == id })?.icon,
           NSImage(systemSymbolName: icon, accessibilityDescription: nil) != nil {
            return icon
        }
        return catalog.spaces.first?.id == id ? "square.stack.3d.up" : "leaf"
    }

    private func hierarchyMenu(catalog: TaskWorkspaceCatalog, scope: TaskPresentationScope,
                               metrics: TaskWorkspaceMetrics, iconOnly: Bool) -> some View {
        Menu {
            Button("New Space") { editHierarchy(.newSpace, catalog) }
            Button("New Project") {
                let parent: UUID?
                switch scope {
                case .space(let id): parent = id
                case .project(let id): parent = catalog.projects.first { $0.id == id }?.spaceID
                default: parent = nil
                }
                editHierarchy(.newProject(parent), catalog)
            }
            .disabled(catalog.spaces.isEmpty)
            scopeEditAction(scope, catalog: catalog)
            if case .space(let id) = scope, let space = catalog.spaces.first(where: { $0.id == id }) {
                Button("Edit Page") { editHierarchy(.page(space.id), catalog) }
            }
            if case .project(let id) = scope, model.taskHierarchy.projects.contains(where: { $0.id == id }) {
                Button("Edit Page") { editHierarchy(.page(id), catalog) }
            }
            if scope != .all {
                Button(pins.contains(scope) ? "Unpin" : "Pin") { togglePin(scope) }
                scopeDeletionAction(scope, catalog: catalog)
            }
            Divider()
            Button("Preview Vault Folders") { editHierarchy(.folderPreview, catalog) }
        } label: {
            if iconOnly {
                Image(systemName: "plus")
                    .font(.system(size: metrics.smallSymbolSize, weight: .semibold))
                    .frame(width: 20, height: 18)
            } else {
                menuTitle("Manage", metrics: metrics)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(iconOnly ? .hidden : .visible)
        .fixedSize()
        .frame(width: iconOnly ? metrics.rowInset + 13 : nil)
        .accessibilityLabel("Manage")
        .help("Manage Spaces and Projects")
        .disabled(model.taskHierarchySnapshot == nil)
        .accessibilityIdentifier("workspace.hierarchy.manage")
    }

    private func scopeEditAction(_ scope: TaskPresentationScope, catalog: TaskWorkspaceCatalog) -> some View {
        Group {
            switch scope {
            case .space(let id):
                if let space = catalog.spaces.first(where: { $0.id == id }) {
                    Button("Edit Space") { editHierarchy(.editSpace(space), catalog) }
                }
            case .project(let id):
                if let project = catalog.projects.first(where: { $0.id == id }) {
                    Button("Edit Project") { editHierarchy(.editProject(project), catalog) }
                }
            default:
                EmptyView()
            }
        }
        .disabled(model.taskHierarchySnapshot == nil || shortcutsBlocked)
    }


    @ViewBuilder
    private func scopeDeletionAction(_ scope: TaskPresentationScope, catalog: TaskWorkspaceCatalog) -> some View {
        switch scope {
        case .space(let id):
            if let space = catalog.spaces.first(where: { $0.id == id }) {
                Button("Delete Space…", role: .destructive) { editHierarchy(.deleteSpace(space), catalog) }
            }
        case .project(let id):
            if let project = catalog.projects.first(where: { $0.id == id }) {
                Button("Delete Project…", role: .destructive) { editHierarchy(.deleteProject(project), catalog) }
            }
        default:
            EmptyView()
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<TaskPresentationState, Value>,
                                scope: TaskPresentationScope) -> Binding<Value> {
        Binding(get: { navigation.display[scope][keyPath: keyPath] },
                set: { navigation.display[scope][keyPath: keyPath] = $0 })
    }

    private func collection(_ catalog: TaskWorkspaceCatalog, scope: TaskPresentationScope,
                            metrics: TaskWorkspaceMetrics) -> some View {
        let state = navigation.display[scope]
        let groups = TaskPresentation.groups(
            tasks: model.tasks, membershipByTaskID: catalog.membershipByTaskID,
            projectNames: catalog.projectNames, rootOrder: model.taskHierarchy.rootOrder, scope: scope, state: state,
            now: .now, calendar: .current)
        let board = state.layout == .board
        let collection = WorkspaceCollection(
            groups: groups, board: board, collapsedGroups: board ? [] : state.collapsedGroups,
            collapsedBranches: board ? [] : navigation.collapsedBranches)
        return VStack(spacing: 0) {
            header(catalog, scope: scope, metrics: metrics)
            Divider()
            ScrollViewReader { proxy in
                collectionBody(collection, catalog: catalog, scope: scope, state: state, metrics: metrics)
                    .overlay(alignment: .topLeading) {
                        navigationTarget(.collection, label: state.layout == .board ? "Task board" : "Task list") { press in
                            handleCollectionKey(press, collection: collection)
                        }
                    }
                    .onChange(of: collection.selectableLines.map(\.id), initial: true) { _, _ in
                        navigation.highlighted = collection.nearest(to: navigation.highlighted)
                    }
                    .onChange(of: navigation.highlighted) { _, selected in
                        if focus == .collection, let selected { proxy.scrollTo(selected) }
                    }
                    .onChange(of: focus) { _, area in
                        if area == .collection, navigation.detail == nil, let selected = navigation.highlighted {
                            proxy.scrollTo(selected)
                        }
                    }
            }
        }
    }

    private func handleCollectionKey(_ press: KeyPress, collection: WorkspaceCollection) -> KeyPress.Result {
        guard focus == .collection, !shortcutsBlocked, navigation.detail == nil,
              press.modifiers.intersection([.command, .shift, .option, .control]).isEmpty,
              let selected = collection.nearest(to: navigation.highlighted) else { return .ignored }
        if press.key == .return || press.key == Self.keypadEnter {
            open(selected.target)
        } else if case .expand(_, let expanding) = collection.move(press.key, from: selected) {
            if expanding { navigation.collapsedBranches.remove(selected) }
            else { navigation.collapsedBranches.insert(selected) }
        } else if let next = collection.next(press.key, from: selected) {
            navigation.highlighted = next
        }
        return .handled
    }

    private func header(_ catalog: TaskWorkspaceCatalog, scope: TaskPresentationScope,
                        metrics: TaskWorkspaceMetrics) -> some View {
        VStack(alignment: .leading, spacing: metrics.headerGap) {
            if case .project(let id) = scope, let parent = catalog.projects.first(where: { $0.id == id })?.spaceID {
                Button { selectScope(.space(parent)) } label: {
                    Label(title(for: .space(parent), in: catalog), systemImage: "chevron.left")
                        .font(metrics.supporting)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            HStack(spacing: metrics.controlGap) {
                Text(title(for: scope, in: catalog)).font(metrics.title).accessibilityAddTraits(.isHeader)
                Spacer()
                scopeHeaderActions(scope, catalog: catalog, metrics: metrics)
            }
            if case .space(let id) = scope {
                ScrollView(.horizontal) {
                    HStack(spacing: metrics.itemGap) {
                        ForEach(catalog.projects.filter { $0.spaceID == id }) { project in
                            Button { selectScope(.project(project.id)) } label: {
                                Label(project.name, systemImage: "folder").font(metrics.supporting)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                .scrollIndicators(.never)
            }
            if metrics.contentWidth >= 760 {
                HStack(spacing: metrics.controlGap) {
                    searchAndDisplay(scope: scope, metrics: metrics)
                    Spacer(minLength: metrics.controlGap)
                    headerActions(metrics)
                }
            } else {
                headerActions(metrics)
                searchAndDisplay(scope: scope, metrics: metrics)
            }
        }
        .font(metrics.supporting)
        .padding(.horizontal, metrics.inset)
        .padding(.top, metrics.sectionGap)
        .padding(.bottom, metrics.headerGap)
        .frame(maxWidth: metrics.contentMaximum)
        .frame(maxWidth: .infinity, alignment: navigation.display[scope].layout == .board ? .leading : .center)
        .controlSize(metrics.nativeControlSize)
        .disabled(navigation.detail != nil)
    }

    @ViewBuilder
    private func scopeHeaderActions(_ scope: TaskPresentationScope, catalog: TaskWorkspaceCatalog,
                                    metrics: TaskWorkspaceMetrics) -> some View {
        if scope != .all {
            scopeEditAction(scope, catalog: catalog)
                .font(metrics.supporting)
                .buttonStyle(.bordered)
                .fixedSize()
            if canEditScopePage(scope) {
                Button {
                    switch scope {
                    case .space(let id), .project(let id): editHierarchy(.page(id), catalog)
                    default: break
                    }
                } label: {
                    Label("Edit Page", systemImage: "doc.text").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Edit the Space or Project page")
            }
            let pinned = pins.contains(scope)
            Button { togglePin(scope) } label: {
                Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin")
                    .font(metrics.supporting)
            }
            .foregroundStyle(.secondary)
            .buttonStyle(.borderless)
            .fixedSize()
            .accessibilityLabel("\(pinned ? "Unpin" : "Pin") \(title(for: scope, in: catalog))")
            if case .project(let id) = scope,
               let project = catalog.projects.first(where: { $0.id == id }),
               catalog.spaces.contains(where: { $0.id != project.spaceID }) {
                Menu {
                    ForEach(catalog.spaces.filter { $0.id != project.spaceID }) { space in
                        Button(space.name) { moveProject(project, space.id) }
                    }
                } label: {
                    menuTitle("Move to Space", metrics: metrics)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
    }

    private func canEditScopePage(_ scope: TaskPresentationScope) -> Bool {
        guard model.taskHierarchySnapshot != nil else { return false }
        switch scope {
        case .space: return true
        case .project(let id): return model.taskHierarchy.projects.contains { $0.id == id }
        default: return false
        }
    }

    private func headerActions(_ metrics: TaskWorkspaceMetrics) -> some View {
        HStack(spacing: metrics.controlGap) {
            Button(action: newTask) {
                Label("New Task", systemImage: "plus").font(metrics.formControl)
            }
            .buttonStyle(.bordered)
            Button(action: startSession) {
                Label {
                    Text("Start Session")
                } icon: {
                    Image(systemName: "play.fill")
                        .font(.system(size: metrics.smallSymbolSize))
                        .foregroundStyle(DesignTokens.focusRing)
                }
            }
            .buttonStyle(WorkspaceFocusActionStyle(metrics: metrics))
        }
        .fixedSize(horizontal: true, vertical: false)
        .disabled(shortcutsBlocked)
    }

    private func searchAndDisplay(scope: TaskPresentationScope, metrics: TaskWorkspaceMetrics) -> some View {
        HStack(spacing: metrics.controlGap) {
            HStack(spacing: metrics.itemGap) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search tasks", text: binding(\.search, scope: scope))
                    .font(metrics.supporting)
                    .textFieldStyle(.plain)
                    .focused($focus, equals: .search)
                    .onSubmit { restoreFocus(.collection) }
                    .accessibilityIdentifier("workspace.search")
                if !navigation.display[scope].search.isEmpty {
                    Button {
                        navigation.display[scope].search = ""
                    } label: {
                        Label("Clear search", systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, metrics.rowInset)
            .frame(height: metrics.controlHeight)
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(.white.opacity(focus == .search ? 0.72 : 0.39))
                    .allowsHitTesting(false)
            }
            .frame(maxWidth: metrics.searchWidth)
            filterMenu(scope: scope, metrics: metrics)
            displayMenu(scope: scope, metrics: metrics)
        }
    }

    private func menuTitle(_ value: String, metrics: TaskWorkspaceMetrics) -> Text {
        var title = AttributedString(value)
        title.font = metrics.supporting
        return Text(title)
    }

    private func filterMenu(scope: TaskPresentationScope, metrics: TaskWorkspaceMetrics) -> some View {
        Menu {
            Section("Status") {
                ForEach(TaskStatus.allCases, id: \.self) { status in
                    Toggle(status.rawValue, isOn: filter(status, keyPath: \.statuses, scope: scope))
                }
            }
            Section("Priority") {
                ForEach(Priority.allCases, id: \.self) { priority in
                    Toggle(priority.rawValue.capitalized, isOn: filter(Optional(priority), keyPath: \.priorities, scope: scope))
                }
                Toggle("No Priority", isOn: filter(nil, keyPath: \.priorities, scope: scope))
            }
            Section("Deadline") {
                ForEach(TaskPresentationDeadline.allCases, id: \.self) { deadline in
                    Toggle(deadlineTitle(deadline), isOn: filter(deadline, keyPath: \.deadlines, scope: scope))
                }
            }
            Button("Clear Filters") {
                navigation.display[scope].clearFilters()
            }
        } label: {
            let filtered = navigation.display[scope].hasFilters
            Label {
                menuTitle(filtered ? "Filtered" : "Filter", metrics: metrics)
            } icon: {
                Image(systemName: filtered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func filter<T: Hashable>(_ item: T, keyPath: WritableKeyPath<TaskPresentationState, Set<T>>,
                                     scope: TaskPresentationScope) -> Binding<Bool> {
        Binding(get: { navigation.display[scope][keyPath: keyPath].contains(item) }, set: { enabled in
            if enabled { navigation.display[scope][keyPath: keyPath].insert(item) }
            else { navigation.display[scope][keyPath: keyPath].remove(item) }
        })
    }

    private func displayMenu(scope: TaskPresentationScope, metrics: TaskWorkspaceMetrics) -> some View {
        Menu {
            Picker("Layout", selection: binding(\.layout, scope: scope)) {
                Text("List").tag(TaskPresentationLayout.list)
                Text("Board").tag(TaskPresentationLayout.board)
            }.pickerStyle(.inline)
            Picker("Default Layout", selection: Binding(
                get: { navigation.display.defaultLayout },
                set: { navigation.setDefaultLayout($0, in: scope) }
            )) {
                Text("List by Default").tag(TaskPresentationLayout.list)
                Text("Board by Default").tag(TaskPresentationLayout.board)
            }
            .pickerStyle(.menu)
            Divider()
            if navigation.display[scope].layout == .list {
                Picker("Group by", selection: binding(\.grouping, scope: scope)) {
                    Text("Status").tag(TaskPresentationGrouping.status)
                    Text("Project").tag(TaskPresentationGrouping.project)
                    Text("Priority").tag(TaskPresentationGrouping.priority)
                    Text("Deadline").tag(TaskPresentationGrouping.deadline)
                    Text("Task Tree").tag(TaskPresentationGrouping.ungrouped)
                }
            } else {
                Picker("Lanes", selection: binding(\.wrapBoard, scope: scope)) {
                    Text("Side by side").tag(false)
                    Text("Wrap").tag(true)
                }
            }
            Toggle("Show Completed and Dropped", isOn: binding(\.showCompleted, scope: scope))
            Picker("Order siblings", selection: binding(\.order, scope: scope)) {
                Text("Manual").tag(TaskPresentationOrder.manual)
                Text("Title A–Z").tag(TaskPresentationOrder.title)
                Text("Priority").tag(TaskPresentationOrder.priority)
                Text("Deadline").tag(TaskPresentationOrder.deadline)
            }
        } label: {
            Label {
                menuTitle("Display", metrics: metrics)
            } icon: {
                Image(systemName: "slider.horizontal.3")
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    @ViewBuilder
    private func collectionBody(_ collection: WorkspaceCollection, catalog: TaskWorkspaceCatalog,
                                scope: TaskPresentationScope, state: TaskPresentationState,
                                metrics: TaskWorkspaceMetrics) -> some View {
        if collection.sections.allSatisfy({ $0.count == 0 }) {
            emptyCollection(catalog: catalog, scope: scope, state: state, metrics: metrics)
        } else if state.layout == .list {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: metrics.sectionGap) {
                    ForEach(collection.sections) { section in
                        VStack(alignment: .leading, spacing: 0) {
                            if section.id != .ungrouped {
                                Button {
                                    if navigation.display[scope].collapsedGroups.remove(section.id) == nil {
                                        navigation.display[scope].collapsedGroups.insert(section.id)
                                    }
                                } label: {
                                    groupHeading(section, catalog: catalog, metrics: metrics)
                                        .padding(.horizontal, metrics.rowInset)
                                        .padding(.vertical, metrics.rowVerticalInset)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .focusable(false)
                                .accessibilityLabel(groupTitle(section.id, catalog: catalog))
                                .accessibilityValue(state.collapsedGroups.contains(section.id) ? "Collapsed" : "Expanded")
                            }
                            ForEach(section.lines) { line in
                                Divider().padding(.leading, metrics.rowInset)
                                row(line, board: false, scope: scope, catalog: catalog, metrics: metrics)
                            }
                        }
                    }
                }
                .padding(.horizontal, metrics.inset)
                .padding(.vertical, metrics.sectionGap)
                .frame(maxWidth: metrics.contentMaximum)
                .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("workspace.list")
        } else if state.wrapBoard {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: metrics.boardLaneWidth - 8), spacing: metrics.boardLaneGap,
                                             alignment: .topLeading)],
                          alignment: .leading, spacing: metrics.sectionGap) {
                    ForEach(collection.sections) { lane($0, catalog: catalog, scope: scope, metrics: metrics) }
                }
                .padding(.horizontal, metrics.inset)
                .padding(.vertical, metrics.sectionGap)
                .frame(maxWidth: metrics.contentMaximum, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("workspace.board")
        } else {
            ScrollView([.horizontal, .vertical]) {
                HStack(alignment: .top, spacing: metrics.boardLaneGap) {
                    ForEach(collection.sections) { section in
                        lane(section, catalog: catalog, scope: scope, metrics: metrics)
                            .frame(width: metrics.boardLaneWidth)
                    }
                }
                .padding(.horizontal, metrics.inset)
                .padding(.vertical, metrics.sectionGap)
            }
            .accessibilityIdentifier("workspace.board")
        }
    }

    private func emptyCollection(catalog: TaskWorkspaceCatalog, scope: TaskPresentationScope,
                                 state: TaskPresentationState, metrics: TaskWorkspaceMetrics) -> some View {
        let hasTasks = model.tasks.contains {
            (catalog.membershipByTaskID[$0.id] ?? .unresolved).isIn(scope)
        }
        let hasSearch = !state.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Group {
            if !hasTasks {
                ContentUnavailableView("No tasks yet", systemImage: "tray")
            } else if hasSearch || state.hasFilters {
                ContentUnavailableView {
                    Label("No matching tasks", systemImage: "magnifyingglass")
                } actions: {
                    Button("Clear Search and Filters") {
                        navigation.display[scope].search = ""
                        navigation.display[scope].clearFilters()
                    }
                    .buttonStyle(.bordered)
                    .disabled(shortcutsBlocked)
                }
            } else {
                ContentUnavailableView {
                    Label("No active tasks", systemImage: "checkmark.circle")
                } actions: {
                    Button("Show Completed and Dropped") {
                        navigation.display[scope].showCompleted = true
                    }
                    .buttonStyle(.bordered)
                    .disabled(shortcutsBlocked)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, metrics.sectionGap)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func lane(_ section: WorkspaceCollection.Section, catalog: TaskWorkspaceCatalog,
                      scope: TaskPresentationScope, metrics: TaskWorkspaceMetrics) -> some View {
        VStack(alignment: .leading, spacing: metrics.boardHeadingGap) {
            groupHeading(section, catalog: catalog, metrics: metrics)
                .padding(.horizontal, metrics.boardCardInset)
            if section.lines.isEmpty {
                Text("No tasks").font(metrics.supporting)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, metrics.boardCardInset)
                    .padding(.vertical, metrics.boardCardVerticalInset)
            } else {
                VStack(alignment: .leading, spacing: metrics.boardCardGap) {
                    ForEach(section.boardGroups) { group in
                        if group.root.row.isContextOnly {
                            let placement = boardPlacement(for: group.root.row.rootTaskID, scope: scope, catalog: catalog)
                            VStack(alignment: .leading, spacing: metrics.boardGroupHeadingGap) {
                                boardParentHeading(group.root, placement: placement, metrics: metrics)
                                VStack(alignment: .leading, spacing: metrics.boardCardGap) {
                                    ForEach(group.contents) { line in
                                        if line.row.isContextOnly {
                                            boardParentHeading(line, metrics: metrics)
                                        } else {
                                            row(line, board: true, scope: scope, catalog: catalog, metrics: metrics,
                                                placementInHeading: placement != nil)
                                                .overlay(alignment: .top) {
                                                    if group.branchSeparators.contains(line.id) {
                                                        Rectangle()
                                                            .fill(DesignTokens.divider)
                                                            .frame(height: 1)
                                                            .offset(y: -metrics.boardCardGap / 2)
                                                            .allowsHitTesting(false)
                                                            .accessibilityHidden(true)
                                                    }
                                                }
                                        }
                                    }
                                }
                                .padding(.leading, metrics.boardBranchIndent)
                                .overlay(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 1)
                                        .fill(DesignTokens.divider)
                                        .frame(width: 1)
                                        .allowsHitTesting(false)
                                        .accessibilityHidden(true)
                                }
                            }
                            .padding(.bottom, metrics.lineGap)
                        } else {
                            row(group.root, board: true, scope: scope, catalog: catalog, metrics: metrics)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func boardParentHeading(_ line: WorkspaceCollection.Line, placement: String? = nil,
                                    metrics: TaskWorkspaceMetrics) -> some View {
        Button { open(line.id.target) } label: {
            HStack(spacing: metrics.itemGap) {
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: metrics.smallSymbolSize))
                    .accessibilityHidden(true)
                Text(line.row.title)
                    .font(metrics.boardMetadataFont.weight(.semibold))
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                if let placement {
                    placementText(placement, font: metrics.boardMetadataFont)
                        .frame(maxWidth: metrics.boardLaneWidth * 0.4, alignment: .trailing)
                }
            }
            .padding(.horizontal, metrics.boardCardInset)
            .frame(minHeight: 24)
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel(line.row.title)
        .accessibilityValue(placement ?? "")
        .accessibilityIdentifier("workspace.context.\(line.row.id.uuidString)")
        .help([line.row.title, placement].compactMap { $0 }.joined(separator: " · "))
        .id(line.id)
    }

    private func groupHeading(_ section: WorkspaceCollection.Section, catalog: TaskWorkspaceCatalog,
                              metrics: TaskWorkspaceMetrics) -> some View {
        HStack(spacing: metrics.itemGap) {
            if case .status(let status) = section.id { statusIcon(status) }
            Text(groupTitle(section.id, catalog: catalog)).font(metrics.heading)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Text(section.count.formatted()).font(metrics.supporting).monospacedDigit().foregroundStyle(.secondary)
        }
        .font(.system(size: metrics.headingSize))
    }

    private func groupTitle(_ id: TaskPresentationGroupID, catalog: TaskWorkspaceCatalog) -> String {
        switch id {
        case .project(let id): catalog.projectNames[id] ?? "Unknown Project"
        case .noProject: "No Project"
        case .unresolvedMembership: "Unresolved placement"
        case .status(let status): status.rawValue
        case .priority(let priority): priority?.rawValue.capitalized ?? "No Priority"
        case .deadline(.overdue): "Overdue"
        case .deadline(.today): "Today"
        case .deadline(.thisWeek): "This Week"
        case .deadline(.later): "Later"
        case .deadline(.none): "No Deadline"
        case .ungrouped: "Tasks"
        }
    }


    private func deadlineTitle(_ deadline: TaskPresentationDeadline) -> String {
        switch deadline {
        case .overdue: "Overdue"
        case .today: "Today"
        case .thisWeek: "This Week"
        case .later: "Later"
        case .none: "No Deadline"
        }
    }

    private func statusIcon(_ status: TaskStatus) -> some View {
        let appearance = DesignTokens.workspaceStatus(status)
        return Image(systemName: appearance.symbol)
            .foregroundStyle(appearance.tint)
            .accessibilityHidden(true)
    }

    private func row(_ line: WorkspaceCollection.Line, board: Bool, scope: TaskPresentationScope,
                     catalog: TaskWorkspaceCatalog, metrics: TaskWorkspaceMetrics,
                     placementInHeading: Bool = false) -> some View {
        let selected = navigation.highlighted == line.id && focus == .collection
        let collapsed = navigation.collapsedBranches.contains(line.id)
        let context = line.row.isContextOnly
        let caption = rowCaption(line.row, board: board, scope: scope, catalog: catalog,
                                 placementInHeading: placementInHeading)
        let placement = scope == .all && !context ? catalog.placementLabel(for: line.row.rootTaskID) : nil
        let boardScope = board ? boardPlacement(for: line.row.rootTaskID, scope: scope, catalog: catalog) : nil
        let visiblePlacement = board ? (placementInHeading || scope != .all ? nil : boardScope) : placement
        let parentTitle = board ? line.row.parentTitle : nil
        let boardContext = parentTitle.map { "Subtask of \($0)" }
        let accessibilityContext = [placement ?? (placementInHeading ? boardScope : nil),
                                    boardContext, board && !caption.isEmpty ? caption : nil]
            .compactMap { $0 }.joined(separator: ", ")
        let placementBelowTitle = board || metrics.compact
        let display = navigation.display[scope]
        let canDrag = navigation.detail == nil && !shortcutsBlocked && !context && display.order == .manual
            && display.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && display.statuses.isEmpty && display.priorities.isEmpty && display.deadlines.isEmpty
            && (board || display.grouping == .status || display.grouping == .ungrouped)
        return HStack(alignment: board ? .top : .center, spacing: metrics.itemGap) {
            if !board && !line.row.children.isEmpty {
                Button {
                    if navigation.collapsedBranches.remove(line.id) == nil { navigation.collapsedBranches.insert(line.id) }
                } label: {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: metrics.smallSymbolSize)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityLabel(collapsed ? "Expand children" : "Collapse children")
            } else if line.depth > 0 && !board && !context {
                Image(systemName: "arrow.turn.down.right").font(.system(size: metrics.smallSymbolSize))
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            Button {
                navigation.highlighted = line.id
                open(line.id.target)
            } label: {
                HStack(alignment: board ? .top : .center, spacing: metrics.itemGap) {
                    if context {
                        Image(systemName: "arrow.turn.down.right")
                            .frame(width: metrics.taskSize + 2).accessibilityHidden(true)
                    } else {
                        statusIcon(line.row.status).frame(width: metrics.taskSize + 2)
                    }
                    VStack(alignment: .leading, spacing: board ? metrics.boardTitleGap : metrics.lineGap) {
                        Text(line.row.title).font(metrics.task)
                            .foregroundStyle(context ? Color.secondary : Color.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        if (placementBelowTitle && visiblePlacement != nil) || !caption.isEmpty {
                            VStack(alignment: .leading, spacing: board ? metrics.boardMetadataGap : metrics.lineGap) {
                                if placementBelowTitle, let visiblePlacement {
                                    placementText(visiblePlacement, tooltip: accessibilityContext,
                                                  font: board ? metrics.boardMetadataFont
                                                              : WorkspaceTypography.font(metrics.smallSymbolSize))
                                }
                                if !caption.isEmpty {
                                    Text(caption)
                                        .font(board ? metrics.boardMetadataFont : metrics.supporting)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .layoutPriority(placement != nil && !placementBelowTitle ? 1 : 0)
                    Spacer(minLength: 0)
                    if !placementBelowTitle, let placement {
                        placementText(placement, font: WorkspaceTypography.font(metrics.smallSymbolSize))
                            .frame(maxWidth: min(260, metrics.contentWidth * 0.28), alignment: .trailing)
                    }
                    if !placementBelowTitle, !context, line.row.priority != nil || placement != nil {
                        Text(line.row.priority?.rawValue.capitalized ?? "")
                            .frame(width: metrics.priorityWidth, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .accessibilityLabel("\(line.row.title), \(line.row.status.rawValue)")
            .accessibilityValue(accessibilityContext)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("\(context ? "workspace.context" : "workspace.task").\(line.row.id.uuidString)")
        }
        .font(metrics.supporting)
        .foregroundStyle(.secondary)
        .padding(.horizontal, board ? metrics.boardCardInset : metrics.rowInset)
        .padding(.vertical, board ? metrics.boardCardVerticalInset : metrics.rowVerticalInset)
        .padding(.leading, board ? 0 : CGFloat(min(line.depth, 6)) * metrics.indent)
        .frame(minHeight: metrics.row)
        .fixedSize(horizontal: false, vertical: board)
        .background(board ? DesignTokens.workspaceCard : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .modifier(WorkspaceQuietHover())
        .modifier(WorkspaceNavigationHighlight(active: selected))
        .id(line.id)
        .modifier(WorkspaceRowDrag(enabled: canDrag, target: line.id.target, reorder: reorderByDrop))
        .contextMenu {
            if !context { commands(for: line.id.target) }
        }
    }

    private func boardPlacement(for root: UUID, scope: TaskPresentationScope, catalog: TaskWorkspaceCatalog) -> String? {
        switch scope {
        case .all:
            return catalog.placementLabel(for: root, includeParentSpace: false)
        case .space:
            if case .project(let id, _) = catalog.membershipByTaskID[root] { return catalog.projectNames[id] }
            return nil
        case .project, .unassigned: return nil
        }
    }

    private func placementText(_ placement: String, tooltip: String? = nil, font: Font) -> some View {
        Text(placement)
            .font(font)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(tooltip ?? placement)
    }

    private func rowCaption(_ row: TaskPresentationRow, board: Bool, scope: TaskPresentationScope,
                            catalog: TaskWorkspaceCatalog, placementInHeading: Bool) -> String {
        guard !row.isContextOnly else { return "" }
        var values: [String] = []
        if !placementInHeading, case .space = scope, case .project(let id, _) = catalog.membershipByTaskID[row.rootTaskID],
           let name = catalog.projectNames[id] {
            values.append(name)
        }
        if board, let priority = row.priority { values.append("\(priority.rawValue.capitalized) priority") }
        if let deadline = row.deadline { values.append("Due \(deadline.formatted(.dateTime.month(.abbreviated).day()))") }
        return values.joined(separator: " · ")
    }

    @ViewBuilder
    private func commands(for target: OutlineRowID) -> some View {
        let actions = taskActions(target)
        ForEach([AppKeyboardCommand.edit, .addSubtask, .startSelectedSession, .logPastSession,
                 .complete, .moveUp, .moveDown, .delete]) { command in
            if let action = actions[command] { Button(contextTitle(command, target: target), action: action) }
        }
    }

    private func contextTitle(_ command: AppKeyboardCommand, target: OutlineRowID) -> String {
        switch command {
        case .edit:
            guard let (_, chain) = target.item(in: model.tasks) else { return command.title }
            return chain.isEmpty ? "Edit Task…" : "Edit Subtask…"
        case .complete:
            guard let (task, chain) = target.item(in: model.tasks) else { return command.title }
            return (chain.last?.status ?? task.status) == .done ? "Edit Completion Date…" : "Complete Task…"
        case .moveUp: return "Move Up"
        case .moveDown: return "Move Down"
        default: return command.title
        }
    }

    private func open(_ target: OutlineRowID) {
        guard target.item(in: model.tasks) != nil else { return }
        navigation.open(target)
        restoreFocus(.detail)
    }

    private func back() {
        navigation.back()
        restoreFocus(navigation.detail == nil ? .collection : .detail)
    }

    private func detailView(_ item: (TaskItem, [SubtaskItem]), target: OutlineRowID,
                            catalog: TaskWorkspaceCatalog, metrics: TaskWorkspaceMetrics) -> some View {
        let (task, chain) = item
        let subtask = chain.last
        let status = subtask?.status ?? task.status
        let priority = subtask == nil ? task.priority : subtask?.priority
        let effort = subtask == nil ? task.effort : subtask?.effort
        let deadline = subtask == nil ? task.deadline : subtask?.deadline
        let completedAt = subtask == nil ? task.completedAt : subtask?.completedAt
        let notes = subtask == nil ? task.notes : subtask?.notes
        let children = subtask?.children ?? (subtask == nil ? task.subtasks : [])
        let actions = taskActions(target)
        return VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack { backButton; Spacer(); detailActions(target, actions: actions, metrics: metrics) }
                VStack(alignment: .leading, spacing: metrics.lineGap) {
                    backButton
                    detailActions(target, actions: actions, metrics: metrics)
                }
            }
            .font(metrics.supporting)
            .padding(.horizontal, metrics.inset)
            .padding(.vertical, metrics.headerGap)
            .controlSize(metrics.nativeControlSize)
            .frame(maxWidth: metrics.detailWidth)
            .frame(maxWidth: .infinity)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: metrics.sectionGap) {
                    if !chain.isEmpty {
                        ScrollView(.horizontal) {
                            HStack(spacing: metrics.itemGap) {
                                Button(task.title) { open(.task(task.id)) }.buttonStyle(.link)
                                ForEach(chain.dropLast()) { ancestor in
                                    Image(systemName: "chevron.right").accessibilityHidden(true)
                                    Button(ancestor.title) { open(.subtask(taskID: task.id, id: ancestor.id)) }
                                        .buttonStyle(.link)
                                }
                                Image(systemName: "chevron.right").accessibilityHidden(true)
                            }
                            .fixedSize()
                        }
                        .scrollIndicators(.never)
                        .foregroundStyle(.secondary)
                        .font(metrics.supporting)
                    }
                    Text(subtask?.title ?? task.title).font(metrics.title).accessibilityAddTraits(.isHeader)
                    VStack(alignment: .leading, spacing: metrics.lineGap + 2) {
                        HStack {
                            statusIcon(status)
                            Text(status.rawValue)
                            if let priority { Label(priority.rawValue.capitalized, systemImage: "flag") }
                            if let effort { Label("Effort \(effort.rawValue)", systemImage: "gauge.with.dots.needle.33percent") }
                            if let deadline { Label(deadline.formatted(date: .abbreviated, time: .omitted), systemImage: "calendar") }
                        }
                        .foregroundStyle(.secondary)
                        if status == .done {
                            if let completedAt {
                                Text("Completed \(completedAt.formatted(date: .abbreviated, time: .shortened))")
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("Completion time not recorded").foregroundStyle(.secondary)
                            }
                        }
                        if subtask == nil {
                            Button("Move Task") { moveTask(task.id, catalog: catalog) }
                                .disabled(model.taskHierarchySnapshot == nil)
                        }
                    }
                    .font(metrics.supporting)
                    Divider()
                    WorkspaceMarkdownPreview(model: model, taskID: task.id, subtaskID: subtask?.id,
                                             headingFont: metrics.heading).id(target)
                    if let notes, !notes.isEmpty {
                        Text("Legacy Notes").font(metrics.heading)
                        Text(notes).textSelection(.enabled)
                    }
                    Divider()
                    HStack {
                        Text("Subtasks").font(metrics.heading)
                        Spacer()
                        if let add = actions[.addSubtask] {
                            Button(action: add) {
                                Label("Add Subtask", systemImage: "plus").font(metrics.supporting)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    ForEach(children) { child in
                        let childTarget = OutlineRowID.subtask(taskID: task.id, id: child.id)
                        HStack {
                            Button {
                                open(childTarget)
                            } label: {
                                HStack { statusIcon(child.status); Text(child.title); Spacer() }
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .font(metrics.task)
                        .contentShape(Rectangle())
                        .modifier(WorkspaceRowDrag(enabled: !shortcutsBlocked && children.count > 1,
                                                   target: childTarget, reorder: reorderByDrop))
                        .contextMenu { commands(for: childTarget) }
                    }
                }
                .padding(metrics.inset)
                .frame(maxWidth: metrics.detailWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .accessibilityIdentifier("workspace.detail")
    }

    private var backButton: some View {
        Button(action: back) { Label("Back", systemImage: "chevron.left") }
            .accessibilityIdentifier("workspace.back")
    }

    private func detailActions(_ target: OutlineRowID, actions: [AppKeyboardCommand: () -> Void],
                               metrics: TaskWorkspaceMetrics) -> some View {
        HStack {
            Menu("Actions") { commands(for: target) }.fixedSize()
            if let edit = actions[.edit] {
                Button(action: edit) { Label("Edit", systemImage: "pencil") }
                    .buttonStyle(.borderless)
            }
            Button { actions[.startSelectedSession]?() } label: {
                Label {
                    Text("Start Focus")
                } icon: {
                    Image(systemName: "play.fill")
                        .font(.system(size: metrics.smallSymbolSize))
                        .foregroundStyle(actions[.startSelectedSession] == nil ? Color.secondary : DesignTokens.focusRing)
                }
            }
            .buttonStyle(WorkspaceFocusActionStyle(metrics: metrics))
            .disabled(actions[.startSelectedSession] == nil)
        }
    }

    private func moveTask(_ id: UUID, catalog: TaskWorkspaceCatalog) {
        let selection: WorkspacePlacement?
        switch catalog.membershipByTaskID[id] {
        case .project(let id, _): selection = .project(id)
        case .space(let id): selection = .space(id)
        case .unassigned: selection = .unassigned
        case .unresolved, nil: selection = nil
        }
        editHierarchy(.placement(taskID: id, selection: selection), catalog)
    }
}

private struct WorkspaceRowDrag: ViewModifier {
    let enabled: Bool
    let target: OutlineRowID
    let reorder: (UUID, OutlineRowID) -> Void

    func body(content: Content) -> some View {
        if enabled, let id = target.itemID {
            content
                .onDrag { NSItemProvider(object: id.uuidString as NSString) }
                .onDrop(of: [.text], delegate: RowDropDelegate(destinationIndex: 0) { moved, _ in
                    reorder(moved, target)
                })
        } else {
            content
        }
    }
}
