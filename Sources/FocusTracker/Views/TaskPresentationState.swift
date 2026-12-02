import Foundation

enum TaskPresentationScope: Hashable, Codable, Sendable {
    case all
    case space(UUID)
    case project(UUID)
    case unassigned
}

/// Resolved placement of a top-level task. Every node in its tree shares it.
enum TaskPresentationMembership: Equatable, Sendable {
    case unassigned
    case space(UUID)
    case project(id: UUID, spaceID: UUID?)
    case unresolved

    func isIn(_ scope: TaskPresentationScope) -> Bool {
        switch (self, scope) {
        case (_, .all), (.unassigned, .unassigned): true
        case (.space(let actual), .space(let requested)),
             (.project(let actual, _), .project(let requested)): actual == requested
        case (.project(_, let actual), .space(let requested)): actual == requested
        default: false
        }
    }

    var projectGroup: TaskPresentationGroupID {
        switch self {
        case .project(let id, _): .project(id)
        case .unresolved: .unresolvedMembership
        case .space, .unassigned: .noProject
        }
    }
}

enum TaskPresentationLayout: String, Sendable {
    case list, board
}

enum TaskPresentationGrouping: CaseIterable, Sendable {
    case project, status, priority, deadline, ungrouped
}

enum TaskPresentationOrder: CaseIterable, Sendable {
    case title
    case manual, priority, deadline
}

enum TaskPresentationDeadline: CaseIterable, Hashable, Sendable {
    case overdue, today, thisWeek, later, none

    init(_ deadline: Date?, now: Date, calendar: Calendar) {
        guard let deadline else {
            self = .none
            return
        }
        if TasksGrouping.isOverdue(deadline: deadline, now: now) {
            self = .overdue
        } else if calendar.isDate(deadline, inSameDayAs: now) {
            self = .today
        } else if let week = calendar.dateInterval(of: .weekOfYear, for: now), deadline < week.end {
            self = .thisWeek
        } else {
            self = .later
        }
    }
}

enum TaskPresentationGroupID: Hashable, Sendable {
    case project(UUID)
    case noProject
    case unresolvedMembership
    case status(TaskStatus)
    case priority(Priority?)
    case deadline(TaskPresentationDeadline)
    case ungrouped
}

struct TaskPresentationState: Equatable, Sendable {
    var layout: TaskPresentationLayout = .list
    var grouping: TaskPresentationGrouping = .status
    var order: TaskPresentationOrder = .manual
    var search = ""
    var showCompleted = false
    var wrapBoard = true
    var statuses: Set<TaskStatus> = []
    var priorities: Set<Priority?> = []
    var deadlines: Set<TaskPresentationDeadline> = []
    var collapsedGroups: Set<TaskPresentationGroupID> = []

    var hasFilters: Bool {
        !statuses.isEmpty || !priorities.isEmpty || !deadlines.isEmpty
    }

    mutating func clearFilters() {
        statuses.removeAll()
        priorities.removeAll()
        deadlines.removeAll()
    }
}

/// Session-local state. The host owns a fresh store for each vault context.
struct TaskPresentationStateByScope: Sendable {
    var defaultLayout: TaskPresentationLayout = .list
    private var states: [TaskPresentationScope: TaskPresentationState] = [:]
    private var layouts: [TaskPresentationScope: TaskPresentationLayout] = [:]

    init(defaultLayout: TaskPresentationLayout = .list) {
        self.defaultLayout = defaultLayout
    }

    subscript(scope: TaskPresentationScope) -> TaskPresentationState {
        get {
            var state = states[scope, default: TaskPresentationState()]
            state.layout = layouts[scope] ?? defaultLayout
            return state
        }
        set {
            if newValue.layout != (layouts[scope] ?? defaultLayout) {
                layouts[scope] = newValue.layout == defaultLayout ? nil : newValue.layout
            }
            states[scope] = newValue
        }
    }

    mutating func useDefaultLayout(in scope: TaskPresentationScope) {
        layouts.removeValue(forKey: scope)
    }
}
