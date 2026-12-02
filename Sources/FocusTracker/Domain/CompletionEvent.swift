import Foundation

/// Pure, timestamp-aware authority. Completion is an event, correction is a
/// separate intent. Neither loading nor retrying can invent historical evidence.
public enum CompletionEvent {
    public enum Outcome: Equatable, Sendable {
        case applied(tree: TaskItem, statusIDs: Set<UUID>, timestampIDs: Set<UUID>)
        case invalidDate(CompletionInstant.ValidationError)
        case unknownID(UUID)
        case refusedNotDone(id: UUID, status: TaskStatus)
    }

    public enum CorrectionOutcome: Equatable, Sendable {
        case changed(UUID)
        case unchanged(UUID)
        case refusedNotDone(id: UUID, status: TaskStatus)
    }

    public static func complete(_ id: UUID, in tree: TaskItem, at date: Date, now: Date) -> Outcome {
        decide(id, in: tree, at: date, now: now, correction: false)
    }

    public static func correct(_ id: UUID, in tree: TaskItem, to date: Date, now: Date) -> Outcome {
        decide(id, in: tree, at: date, now: now, correction: true)
    }

    private static func decide(
        _ id: UUID, in tree: TaskItem, at date: Date, now: Date, correction: Bool
    ) -> Outcome {
        let canonical: Date
        do { canonical = try CompletionInstant.validate(date, now: now) }
        catch let reason as CompletionInstant.ValidationError { return .invalidDate(reason) }
        catch { return .invalidDate(.outOfRange(field: "completed_at", value: String(describing: date))) }
        guard let status = tree.status(of: id) else { return .unknownID(id) }
        if correction {
            guard status == .done else { return .refusedNotDone(id: id, status: status) }
            let changed: Set<UUID> = tree.completionDate(of: id) == canonical ? [] : [id]
            return .applied(tree: tree.applyingCompletion(canonical, to: changed), statusIDs: [], timestampIDs: changed)
        }
        let changed = tree.newlyDoneIDs(markingDone: id)
        let timestampIDs = Set(changed.filter { tree.completionDate(of: $0) != canonical })
        return .applied(tree: tree.applyingCompletion(canonical, to: changed), statusIDs: changed, timestampIDs: timestampIDs)
    }
}

extension TaskItem {
    public func status(of id: UUID) -> TaskStatus? {
        id == self.id ? status : chain(to: id)?.last?.status
    }

    public func completionDate(of id: UUID) -> Date? {
        id == self.id ? completedAt : chain(to: id)?.last?.completedAt
    }

    func applyingCompletion(_ date: Date, to ids: Set<UUID>) -> TaskItem {
        var result = self
        if ids.contains(id) { result.status = .done; result.completedAt = date }
        result.subtasks = subtasks.applyingCompletion(date, to: ids)
        return result
    }
}

extension Array where Element == SubtaskItem {
    func applyingCompletion(_ date: Date, to ids: Set<UUID>) -> [SubtaskItem] {
        map { node in
            var result = node
            if ids.contains(node.id) { result.status = .done; result.completedAt = date }
            result.children = node.children.applyingCompletion(date, to: ids)
            return result
        }
    }
}
