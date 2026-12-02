import Foundation

/// A row occurrence within one group. Context rows carry the original identity
/// and metadata, and expose only the branches visible in this group.
struct TaskPresentationRow: Identifiable, Equatable, Sendable {
    let id: UUID
    let rootTaskID: UUID
    let parentID: UUID?
    let parentTitle: String?
    let title: String
    let status: TaskStatus
    let priority: Priority?
    let deadline: Date?
    var isContextOnly: Bool
    var children: [TaskPresentationRow]

    var matchCount: Int {
        children.reduce(isContextOnly ? 0 : 1) { $0 + $1.matchCount }
    }
}

struct TaskPresentationGroup: Identifiable, Equatable, Sendable {
    let id: TaskPresentationGroupID
    let rows: [TaskPresentationRow]

    var count: Int { rows.reduce(0) { $0 + $1.matchCount } }
}

/// Pure List and Board projection. The same snapshot can feed both surfaces.
enum TaskPresentation {
    private static let priorityOrder: [Priority?] = [.high, .medium, .low, nil]

    /// Keep tasks in vault inventory order. The hierarchy adapter supplies
    /// resolved placements and project labels independently of legacy project names.
    static func groups(
        tasks: [TaskItem],
        membershipByTaskID: [UUID: TaskPresentationMembership],
        projectNames: [UUID: String] = [:],
        rootOrder: [UUID] = [],
        scope: TaskPresentationScope,
        state: TaskPresentationState,
        now: Date,
        calendar: Calendar
    ) -> [TaskPresentationGroup] {
        let statuses = TasksGrouping.statuses(showCompleted: state.showCompleted)
        let scoped = manualOrder(tasks, rootOrder: rootOrder).filter {
            (membershipByTaskID[$0.id] ?? .unresolved).isIn(scope) && statuses.contains($0.status)
        }
        let projection = Projection(
            state: state, visibleStatuses: statuses, now: now, calendar: calendar)
        let roots = scoped.map { task in
            TaskPresentationRow(
                id: task.id, rootTaskID: task.id, parentID: nil, parentTitle: nil, title: task.title,
                status: task.status, priority: task.priority, deadline: task.deadline,
                isContextOnly: false,
                children: task.subtasks.map { row($0, root: task.id, parent: task.id, parentTitle: task.title) })
        }

        var rowsByGroup: [TaskPresentationGroupID: [TaskPresentationRow]] = [:]
        for root in ordered(roots, by: state.order) {
            for (group, row) in projection.project(
                root, membership: membershipByTaskID[root.id] ?? .unresolved
            ) {
                rowsByGroup[group, default: []].append(row)
            }
        }
        let keys = projection.groupIDs(present: Set(rowsByGroup.keys), projectNames: projectNames)
        return keys.map { TaskPresentationGroup(id: $0, rows: rowsByGroup[$0] ?? []) }
    }

    private static func row(_ subtask: SubtaskItem, root: UUID, parent: UUID, parentTitle: String) -> TaskPresentationRow {
        TaskPresentationRow(
            id: subtask.id, rootTaskID: root, parentID: parent, parentTitle: parentTitle, title: subtask.title,
            status: subtask.status, priority: subtask.priority, deadline: subtask.deadline,
            isContextOnly: false, children: subtask.children.map {
                row($0, root: root, parent: subtask.id, parentTitle: subtask.title)
            })
    }

    /// Each legacy (project, status) bucket keeps its inventory slots. Fill
    /// those slots with the bucket's TaskOrdering result without comparing
    /// persisted ranks from unrelated buckets.
    static func manualOrder(_ tasks: [TaskItem], rootOrder: [UUID]) -> [TaskItem] {
        let idsByGroup = TaskOrdering.displayOrder(of: tasks)
        let tasksByID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
        var positions: [TaskOrdering.Group: Int] = [:]
        let legacyOrder = tasks.map { task in
            let group = TaskOrdering.Group(project: task.project, status: task.status)
            let position = positions[group, default: 0]
            positions[group] = position + 1
            guard let ids = idsByGroup[group], ids.indices.contains(position),
                let orderedTask = tasksByID[ids[position]]
            else {
                return task
            }
            return orderedTask
        }
        guard !rootOrder.isEmpty else { return legacyOrder }
        let rank = Dictionary(rootOrder.enumerated().map { ($0.element, $0.offset) },
                              uniquingKeysWith: { first, _ in first })
        return legacyOrder.sorted { rank[$0.id, default: Int.max] < rank[$1.id, default: Int.max] }
    }

    private static func priorityRank(_ priority: Priority?) -> Int {
        priorityOrder.firstIndex(of: priority) ?? priorityOrder.count
    }

    /// Swift's stable sort preserves manual order for ties. Children enter
    /// with their persisted sibling order, which is their manual order.
    private static func ordered(
        _ rows: [TaskPresentationRow], by order: TaskPresentationOrder
    ) -> [TaskPresentationRow] {
        switch order {
        case .manual:
            return rows
        case .title:
            return rows.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .priority:
            return rows.sorted { priorityRank($0.priority) < priorityRank($1.priority) }
        case .deadline:
            return rows.sorted { first, second in
                guard let firstDeadline = first.deadline else { return false }
                guard let secondDeadline = second.deadline else { return true }
                return firstDeadline < secondDeadline
            }
        }
    }

    private struct Projection {
        let state: TaskPresentationState
        let visibleStatuses: [TaskStatus]
        let now: Date
        let calendar: Calendar
        let query: String

        init(state: TaskPresentationState, visibleStatuses: [TaskStatus], now: Date, calendar: Calendar) {
            self.state = state
            self.visibleStatuses = visibleStatuses
            self.now = now
            self.calendar = calendar
            self.query = state.search.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        private var grouping: TaskPresentationGrouping {
            state.layout == .board ? .status : state.grouping
        }

        func project(
            _ row: TaskPresentationRow, membership: TaskPresentationMembership
        ) -> [TaskPresentationGroupID: TaskPresentationRow] {
            var childrenByGroup: [TaskPresentationGroupID: [TaskPresentationRow]] = [:]
            for child in ordered(row.children, by: state.order) {
                for (group, occurrence) in project(child, membership: membership) {
                    childrenByGroup[group, default: []].append(occurrence)
                }
            }

            let deadline = TaskPresentationDeadline(row.deadline, now: now, calendar: calendar)
            let showsOwnCard = state.layout != .board || childrenByGroup.isEmpty
            let ownGroup = showsOwnCard && matches(row, deadline: deadline)
                ? key(for: row, membership: membership, deadline: deadline)
                : nil
            if let ownGroup, childrenByGroup[ownGroup] == nil {
                childrenByGroup[ownGroup] = []
            }
            var occurrences: [TaskPresentationGroupID: TaskPresentationRow] = [:]
            for (group, children) in childrenByGroup {
                var occurrence = row
                occurrence.isContextOnly = group != ownGroup
                occurrence.children = children
                occurrences[group] = occurrence
            }
            return occurrences
        }

        private func matches(_ row: TaskPresentationRow, deadline: TaskPresentationDeadline) -> Bool {
            visibleStatuses.contains(row.status)
                && (state.statuses.isEmpty || state.statuses.contains(row.status))
                && (state.priorities.isEmpty || state.priorities.contains(row.priority))
                && (state.deadlines.isEmpty || state.deadlines.contains(deadline))
                && (query.isEmpty || row.title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil)
        }

        private func key(
            for row: TaskPresentationRow, membership: TaskPresentationMembership,
            deadline: TaskPresentationDeadline
        ) -> TaskPresentationGroupID {
            switch grouping {
            case .project: membership.projectGroup
            case .status: .status(row.status)
            case .priority: .priority(row.priority)
            case .deadline: .deadline(deadline)
            case .ungrouped: .ungrouped
            }
        }

        func groupIDs(
            present: Set<TaskPresentationGroupID>, projectNames: [UUID: String]
        ) -> [TaskPresentationGroupID] {
            let candidates: [TaskPresentationGroupID]
            switch grouping {
            case .project:
                let projects = present.compactMap { key -> UUID? in
                    guard case .project(let id) = key else { return nil }
                    return id
                }.sorted { (projectNames[$0] ?? "", $0.uuidString) < (projectNames[$1] ?? "", $1.uuidString) }
                candidates = projects.map(TaskPresentationGroupID.project) + [.noProject, .unresolvedMembership]
            case .status:
                let statuses = visibleStatuses.map(TaskPresentationGroupID.status)
                if state.layout == .board { return statuses }
                candidates = statuses
            case .priority:
                candidates = priorityOrder.map(TaskPresentationGroupID.priority)
            case .deadline:
                candidates = TaskPresentationDeadline.allCases.map(TaskPresentationGroupID.deadline)
            case .ungrouped:
                candidates = [.ungrouped]
            }
            return candidates.filter { present.contains($0) }
        }
    }
}
