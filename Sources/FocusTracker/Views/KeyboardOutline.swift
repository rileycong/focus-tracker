import SwiftUI

enum OutlineRowID: Hashable {
    case project(String)
    case status(String, TaskStatus)
    case task(UUID)
    case subtask(taskID: UUID, id: UUID)

    var itemID: UUID? {
        switch self {
        case .task(let id), .subtask(_, let id): id
        case .project, .status: nil
        }
    }

    /// Match the vault's first-hit lookup for commands that accept a bare UUID.
    static func vaultTarget(_ id: UUID, in tasks: [TaskItem]) -> OutlineRowID? {
        for task in tasks {
            if task.id == id { return .task(id) }
            if task.chain(to: id) != nil { return .subtask(taskID: task.id, id: id) }
        }
        return nil
    }

    func canStartWorkspaceFocus(in tasks: [TaskItem]) -> Bool {
        guard let itemID, Self.vaultTarget(itemID, in: tasks) == self,
              let (task, chain) = item(in: tasks) else { return false }
        guard let target = chain.last else { return SessionStartPicker.isEligible(task.status) }
        return SessionStartPicker.isEligible(
            target.status, ancestorStatuses: [task.status] + chain.dropLast().map(\.status))
    }

    /// Existing files can have duplicate subtask IDs. Scoped commands can
    /// still address a subtask that has a unique ID within its own file.
    func item(in tasks: [TaskItem]) -> (TaskItem, [SubtaskItem])? {
        switch self {
        case .task(let id):
            return tasks.first(where: { $0.id == id }).map { ($0, []) }
        case .subtask(let taskID, let id):
            guard let task = tasks.first(where: { $0.id == taskID }),
                  let chain = task.chain(to: id) else { return nil }
            guard !task.duplicateSubtaskIDs.contains(id) else { return nil }
            return (task, chain)
        case .project, .status:
            return nil
        }
    }
}

extension TaskItem {
    var duplicateSubtaskIDs: Set<UUID> {
        var seen: Set<UUID> = []
        var duplicates: Set<UUID> = []
        var pending = subtasks
        while let subtask = pending.popLast() {
            if !seen.insert(subtask.id).inserted { duplicates.insert(subtask.id) }
            pending.append(contentsOf: subtask.children)
        }
        return duplicates
    }
}

struct OutlineRow: Equatable {
    let id: OutlineRowID
    let parent: OutlineRowID?
    var isExpanded: Bool?
}

struct KeyboardOutline {
    enum Move: Equatable {
        case select(OutlineRowID)
        case expand(OutlineRowID, Bool)
    }

    let rows: [OutlineRow]

    func move(_ key: KeyEquivalent, from selection: OutlineRowID?) -> Move? {
        guard let selection, let index = rows.firstIndex(where: { $0.id == selection }) else {
            guard key == .downArrow || key == .upArrow else { return nil }
            return (key == .downArrow ? rows.first : rows.last).map { .select($0.id) }
        }
        let row = rows[index]
        switch key {
        case .downArrow, .upArrow:
            let next = index + (key == .downArrow ? 1 : -1)
            return rows.indices.contains(next) ? .select(rows[next].id) : nil
        case .rightArrow:
            if row.isExpanded == false { return .expand(row.id, true) }
            let next = index + 1
            guard rows.indices.contains(next), rows[next].parent == row.id else { return nil }
            return .select(rows[next].id)
        case .leftArrow:
            if row.isExpanded == true { return .expand(row.id, false) }
            return row.parent.map(Move.select)
        default:
            return nil
        }
    }
}

extension View {
    func outlineSelection(_ id: OutlineRowID, selection: OutlineRowID?, focused: Bool) -> some View {
        let selected = selection == id
        return self
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: DesignTokens.cornerRadius)
                        .fill(focused ? Color.accentColor.opacity(0.34) : Color.secondary.opacity(0.18))
                }
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            .id(id)
    }

    func outlineKeyboard(
        focused: FocusState<Bool>.Binding,
        move: @escaping (KeyEquivalent) -> Void
    ) -> some View {
        focusable()
            .focused(focused)
            .focusEffectDisabled()
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow],
                        phases: [.down, .repeat]) { press in
                let modifiers = press.modifiers.intersection([.command, .shift, .option, .control])
                guard modifiers.isEmpty else { return .ignored }
                move(press.key)
                return .handled
            }
            .defaultFocus(focused, true)
    }
}
