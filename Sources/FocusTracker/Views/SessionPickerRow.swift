import SwiftUI

struct SessionPickerRow: Identifiable {
    let outline: OutlineRow
    let title: String
    var status: TaskStatus?
    var target: SessionStartTarget?
    var count: Int?

    var id: OutlineRowID { outline.id }

    var indent: CGFloat {
        switch id {
        case .project: 0
        case .status: DesignTokens.pickerStatusIndent
        case .task, .subtask: DesignTokens.pickerTaskIndent(depth: target?.depth ?? 0)
        }
    }

    var font: Font {
        switch id {
        case .project: WorkspaceTypography.font(14, emphasized: true)
        case .status: WorkspaceTypography.font(12, emphasized: true)
        case .task, .subtask: WorkspaceTypography.font(target?.isTask == true ? 15 : 14)
        }
    }

    static func visibleRows(
        in tasks: [TaskItem], query: String, collapsed: Set<OutlineRowID>,
        catalog: TaskWorkspaceCatalog? = nil
    ) -> [SessionPickerRow] {
        let eligible = SessionStartPicker.eligibleTargets(in: tasks)
        let targets = Dictionary(eligible.map { ($0.outlineID, $0) }, uniquingKeysWith: { first, _ in first })
        let inventory = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let roots = eligible.filter(\.isTask)
        let sections = catalog.map { workspaceSections(roots, catalog: $0) } ?? SessionStartPicker.sections(from: roots).map {
            Section(key: TasksGrouping.projectCollapseKey($0.project), title: $0.displayName, groups: $0.groups)
        }
        var rows: [SessionPickerRow] = []

        func visibleTree(_ id: OutlineRowID, children: [SubtaskItem], duplicates: Set<UUID>) -> TargetTree? {
            guard let target = targets[id] else { return nil }
            let matchingChildren = children.compactMap { child -> TargetTree? in
                guard !duplicates.contains(child.id) else { return nil }
                return visibleTree(.subtask(taskID: target.parentTaskID, id: child.id),
                                   children: child.children, duplicates: duplicates)
            }
            guard !matchingChildren.isEmpty || SessionStartPicker.matches(target, query: query) else { return nil }
            return TargetTree(target: target, children: matchingChildren)
        }

        func appendTree(_ tree: TargetTree, parent: OutlineRowID) {
            let target = tree.target
            let id = target.outlineID
            let expanded = !collapsed.contains(id)
            rows.append(SessionPickerRow(
                outline: OutlineRow(id: id, parent: parent, isExpanded: tree.children.isEmpty ? nil : expanded),
                title: target.title, status: target.status, target: target))
            if expanded {
                for child in tree.children { appendTree(child, parent: id) }
            }
        }

        for section in sections {
            // Group roots by status and retain their children under the same root,
            // even when a child's status differs from its parent's.
            let groups = section.groups.compactMap { group -> (status: TaskStatus, trees: [TargetTree])? in
                let trees = group.targets.compactMap { root -> TargetTree? in
                    guard let task = inventory[root.id] else { return nil }
                    return visibleTree(root.outlineID, children: task.subtasks,
                                       duplicates: task.duplicateSubtaskIDs)
                }
                return trees.isEmpty ? nil : (group.status, trees)
            }
            guard !groups.isEmpty else { continue }
            let projectKey = section.key
            let project = OutlineRowID.project(projectKey)
            let projectExpanded = !collapsed.contains(project)
            rows.append(SessionPickerRow(
                outline: OutlineRow(id: project, parent: nil, isExpanded: projectExpanded),
                title: section.title,
                count: groups.reduce(0) { $0 + $1.trees.reduce(0) { $0 + $1.count } }))
            guard projectExpanded else { continue }

            for group in groups {
                let status = OutlineRowID.status(projectKey, group.status)
                let statusExpanded = !collapsed.contains(status)
                rows.append(SessionPickerRow(
                    outline: OutlineRow(id: status, parent: project, isExpanded: statusExpanded),
                    title: group.status.rawValue, status: group.status,
                    count: group.trees.reduce(0) { $0 + $1.count }))
                if statusExpanded {
                    for tree in group.trees { appendTree(tree, parent: status) }
                }
            }
        }
        return rows
    }

    private struct Section {
        let key: String
        let title: String
        let groups: [SessionStartGroup]
    }

    private static func workspaceSections(_ roots: [SessionStartTarget], catalog: TaskWorkspaceCatalog) -> [Section] {
        let spaces = Dictionary(uniqueKeysWithValues: catalog.spaces.map { ($0.id, $0.name) })
        var titles: [String: String] = [:]
        var grouped: [String: [SessionStartTarget]] = [:]
        let unassigned = "workspace:unassigned"
        for root in roots {
            let key: String
            let title: String
            switch catalog.membershipByTaskID[root.id] {
            case .space(let id):
                key = "workspace:space:\(id.uuidString)"
                title = spaces[id] ?? "Space"
            case .project(let id, let spaceID):
                key = "workspace:project:\(id.uuidString)"
                let project = catalog.projectNames[id] ?? "Project"
                title = (spaceID.flatMap { spaces[$0] }).map { "\($0) / \(project)" } ?? project
            case .unassigned, .unresolved, nil:
                key = unassigned
                title = "No Project"
            }
            titles[key] = title
            grouped[key, default: []].append(root)
        }
        return grouped.compactMap { key, targets -> Section? in
            guard let title = titles[key] else { return nil }
            let groups = SessionStartPicker.eligibleStatuses.compactMap { status -> SessionStartGroup? in
                let matching = targets.filter { $0.status == status }
                return matching.isEmpty ? nil : SessionStartGroup(status: status, targets: matching)
            }
            return Section(key: key, title: title, groups: groups)
        }
        .sorted { first, second in
            if first.key == unassigned { return false }
            if second.key == unassigned { return true }
            return (first.title, first.key) < (second.title, second.key)
        }
    }

    private struct TargetTree {
        let target: SessionStartTarget
        let children: [TargetTree]
        var count: Int { 1 + children.reduce(0) { $0 + $1.count } }
    }
}


extension SessionStartTarget {
    var outlineID: OutlineRowID {
        isTask ? .task(id) : .subtask(taskID: parentTaskID, id: id)
    }
}
