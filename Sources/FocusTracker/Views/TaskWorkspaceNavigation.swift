import SwiftUI

@MainActor
@Observable
final class TaskWorkspaceNavigation {
    private let settings: AppSettings?
    var sidebarFocusRequest = 0
    var collectionFocusRequest = 0
    var scope: TaskPresentationScope = .all
    var display: TaskPresentationStateByScope
    var collapsedSpaces: Set<UUID> = []
    var collapsedBranches: Set<WorkspaceOccurrence> = []
    var highlighted: WorkspaceOccurrence?
    var collectionOwnsFocus = false
    var detailPath: [OutlineRowID] = []

    var detail: OutlineRowID? { detailPath.last }
    var selection: OutlineRowID? { detail ?? highlighted?.target }
    var commandSelection: OutlineRowID? { detail ?? (collectionOwnsFocus ? highlighted?.target : nil) }

    init(settings: AppSettings? = nil) {
        self.settings = settings
        display = TaskPresentationStateByScope(defaultLayout: settings?.defaultTaskLayout ?? .list)
    }

    func setDefaultLayout(_ layout: TaskPresentationLayout, in scope: TaskPresentationScope) {
        settings?.defaultTaskLayout = layout
        display.defaultLayout = layout
        display.useDefaultLayout(in: scope)
    }

    func reset() {
        scope = .all
        display = TaskPresentationStateByScope(defaultLayout: display.defaultLayout)
        collapsedSpaces = []
        collapsedBranches = []
        highlighted = nil
        detailPath = []
    }

    func navigate(to scope: TaskPresentationScope) {
        if self.scope != scope { highlighted = nil }
        self.scope = scope
        detailPath = []
    }

    func open(_ row: OutlineRowID) {
        if row != detail { detailPath.append(row) }
    }

    func back() {
        if !detailPath.isEmpty { detailPath.removeLast() }
    }
}

struct WorkspaceOccurrence: Hashable {
    let group: TaskPresentationGroupID
    let target: OutlineRowID
    // A legacy tree can contain duplicate IDs. Paths keep rendering stable
    // while the normal task lookup rejects commands on ambiguous IDs.
    let position: [Int]
}

struct WorkspaceCollection {
    struct Line: Identifiable {
        let id: WorkspaceOccurrence
        let parent: WorkspaceOccurrence?
        let row: TaskPresentationRow

        var depth: Int { id.position.count - 1 }
    }

    struct Section: Identifiable {
        let id: TaskPresentationGroupID
        let count: Int
        let lines: [Line]

        var boardGroups: [BoardGroup] {
            let siblingCounts = Dictionary(grouping: lines, by: \.parent).mapValues(\.count)
            var groups: [BoardGroup] = []
            for line in lines {
                if line.parent == nil {
                    groups.append(BoardGroup(root: line))
                } else if !line.row.isContextOnly || siblingCounts[line.parent, default: 0] > 1 {
                    if let index = groups.indices.last { groups[index].append(line) }
                }
            }
            return groups
        }
    }

    struct BoardGroup: Identifiable {
        let root: Line
        var contents: [Line] = []
        var branchSeparators: Set<WorkspaceOccurrence> = []
        var id: WorkspaceOccurrence { root.id }

        mutating func append(_ line: Line) {
            if !line.row.isContextOnly, let previous = contents.last,
               let heading = contents.last(where: {
                   $0.row.isContextOnly && previous.id.position.starts(with: $0.id.position)
               }),
               !line.id.position.starts(with: heading.id.position) {
                branchSeparators.insert(line.id)
            }
            contents.append(line)
        }
    }

    let sections: [Section]
    var lines: [Line] { sections.flatMap(\.lines) }
    private let board: Bool
    var selectableLines: [Line] { selectable(lines) }

    init(groups: [TaskPresentationGroup], board: Bool, collapsedGroups: Set<TaskPresentationGroupID>,
         collapsedBranches: Set<WorkspaceOccurrence>) {
        self.board = board
        func flatten(_ rows: [TaskPresentationRow], group: TaskPresentationGroupID,
                     parent: WorkspaceOccurrence?) -> [Line] {
            rows.enumerated().flatMap { (index, row) -> [Line] in
                let target: OutlineRowID = row.parentID == nil ? .task(row.rootTaskID)
                    : .subtask(taskID: row.rootTaskID, id: row.id)
                let occurrence = WorkspaceOccurrence(
                    group: group, target: target, position: (parent?.position ?? []) + [index])
                let line = Line(id: occurrence, parent: parent, row: row)
                if collapsedBranches.contains(occurrence) { return [line] }
                return [line] + flatten(row.children, group: group, parent: occurrence)
            }
        }
        sections = groups.map { group in
            Section(id: group.id, count: group.count,
                    lines: collapsedGroups.contains(group.id) ? [] : flatten(group.rows, group: group.id, parent: nil))
        }
    }

    func nearest(to selection: WorkspaceOccurrence?) -> WorkspaceOccurrence? {
        let lines = selectableLines
        if let selection {
            if lines.contains(where: { $0.id == selection }) { return selection }
            let equivalent = lines.filter { $0.id.target == selection.target }
            if let line = equivalent.first(where: { $0.id.group == selection.group })
                ?? equivalent.first(where: { !$0.row.isContextOnly })
                ?? equivalent.first { return line.id }
        }
        return lines.first?.id
    }

    func move(_ key: KeyEquivalent, from selection: WorkspaceOccurrence?) -> KeyboardOutline.Move? {
        // Task list navigation uses the same branch and sibling behavior as
        // the classic outline. The caller applies the move to the occurrence.
        guard let selection, let line = lines.first(where: { $0.id == selection }) else { return nil }
        if !board && key == .leftArrow && !line.row.children.isEmpty
            && lines.contains(where: { $0.parent == selection }) {
            return .expand(selection.target, false)
        }
        if !board && key == .rightArrow && !line.row.children.isEmpty
            && !lines.contains(where: { $0.parent == selection }) {
            return .expand(selection.target, true)
        }
        return nil
    }

    func next(_ key: KeyEquivalent, from selection: WorkspaceOccurrence) -> WorkspaceOccurrence? {
        let lines = selectableLines
        guard let index = lines.firstIndex(where: { $0.id == selection }) else { return nil }
        if key == .leftArrow || key == .rightArrow {
            if !board {
                return key == .leftArrow ? lines[index].parent : lines.first { $0.parent == selection }?.id
            }
            guard let lane = sections.firstIndex(where: { $0.id == selection.group }),
                  let position = selectable(sections[lane].lines).firstIndex(where: { $0.id == selection })
            else { return nil }
            let candidates = key == .leftArrow ? Array(sections.prefix(lane).reversed()) : Array(sections.dropFirst(lane + 1))
            guard let nextLane = candidates.lazy.map({ selectable($0.lines) }).first(where: { !$0.isEmpty })
            else { return nil }
            return nextLane[min(position, nextLane.count - 1)].id
        }

        let sequence = board ? lines.filter { $0.id.group == selection.group } : lines
        guard let position = sequence.firstIndex(where: { $0.id == selection }) else { return nil }
        let adjacent = position + (key == .upArrow ? -1 : 1)
        return sequence.indices.contains(adjacent) ? sequence[adjacent].id : nil
    }

    private func selectable(_ lines: [Line]) -> [Line] {
        board ? lines.filter { !$0.row.isContextOnly } : lines
    }
}
