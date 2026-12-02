import Foundation

extension TaskItem {
    /// Raw CRUD does not infer dates or propagate status. Only an explicit reopen
    /// clears old metadata; newly supplied inconsistent fields fail closed.
    func validatingCompletionMetadata(previous: TaskItem?) throws -> TaskItem {
        var result = self
        func checked(_ id: UUID, _ status: TaskStatus, _ date: Date?) throws -> Date? {
            guard let date else { return nil }
            let canonical: Date
            do { canonical = try CompletionInstant.validate(date) }
            catch let reason as CompletionInstant.ValidationError {
                throw VaultStoreError.invalidCompletionDate(reason: reason)
            }
            if status != .done {
                if previous?.status(of: id) == .done, previous?.completionDate(of: id) == date { return nil }
                throw VaultStoreError.completionOnNonDone(id: id, field: "completed_at", value: date, status: status)
            }
            return canonical
        }
        func children(_ nodes: [SubtaskItem]) throws -> [SubtaskItem] {
            try nodes.map { node in
                var copy = node
                copy.completedAt = try checked(node.id, node.status, node.completedAt)
                copy.children = try children(node.children)
                return copy
            }
        }
        result.completedAt = try checked(id, status, completedAt)
        result.subtasks = try children(subtasks)
        return result
    }
}

extension VaultStore {
    /// One combined semantic form mutation, never update(Done) then complete.
    /// expected is the FULL tree captured at presentation, protecting against
    /// in-process changes as well as the existing disk-byte conflict guard.
    @discardableResult
    public func saveTaskForm(_ proposed: TaskItem, expected: TaskItem?, now: Date) throws -> TaskItem {
        try saveTaskForm(proposed, expected: expected, now: now, markdown: nil)
    }

    func saveTaskForm(
        _ proposed: TaskItem, expected: TaskItem?, now: Date, creatingIn scope: VaultFolderLayout.ScopePath? = nil,
        markdown: TaskEditorMarkdown?
    ) throws -> TaskItem {
        guard let expected else {
            var created = proposed
            if created.status == .done {
                created.completedAt = try validatedInput(created.completedAt ?? now, now: now)
            }
            let description: String
            switch markdown {
            case .create(let text):
                var document = try TaskMarkdown(body: "")
                try document.setDescription(text, for: nil)
                description = document.body
            case nil:
                description = ""
            case .edit:
                throw VaultStoreError.staleFormSource(id: proposed.id)
            }
            let body = scope.map { path in
                let link = "\n\(path.wikiLink)\n"
                guard !description.isEmpty else { return link }
                return description.contains(path.wikiLink) ? description : description + "\n" + link
            } ?? description
            return try create(created, body: body, in: scope)
        }
        let current = try formTree(expected)
        guard proposed.id == current.id else { throw VaultStoreError.staleFormSource(id: proposed.id) }
        let updated = try formCompletion(proposed, previous: current, target: current.id, now: now)
        return try saveEditedForm(updated, previous: current, subtaskID: nil, creating: false, markdown: markdown)
    }

    @discardableResult
    public func saveSubtaskForm(
        _ subtask: SubtaskItem, in expected: TaskItem, original: SubtaskItem?,
        toParentSubtaskID: UUID? = nil, now: Date
    ) throws -> TaskItem {
        try saveSubtaskForm(subtask, in: expected, original: original, toParentSubtaskID: toParentSubtaskID,
                            now: now, markdown: nil)
    }

    func saveSubtaskForm(
        _ subtask: SubtaskItem, in expected: TaskItem, original: SubtaskItem?,
        toParentSubtaskID: UUID? = nil, now: Date, markdown: TaskEditorMarkdown?
    ) throws -> TaskItem {
        let current = try formTree(expected)
        var proposed = current
        if let original {
            guard original.id == subtask.id,
                  let edited = current.subtasks.updating(id: original.id, { $0 = subtask }) else {
                throw VaultStoreError.unknownSubtaskID(subtaskID: subtask.id, parentTaskID: current.id)
            }
            proposed.subtasks = edited
        } else {
            guard subtask.id != current.id, current.chain(to: subtask.id) == nil else {
                throw VaultStoreError.duplicateSubtaskIDOnAdd(subtaskID: subtask.id, parentTaskID: current.id)
            }
            if let parentID = toParentSubtaskID {
                guard let appended = current.subtasks.appending(subtask, asLastChildOf: parentID) else {
                    throw VaultStoreError.unknownSubtaskID(subtaskID: parentID, parentTaskID: current.id)
                }
                proposed.subtasks = appended
            } else { proposed.subtasks.append(subtask) }
        }
        let updated = try formCompletion(proposed, previous: current, target: subtask.id, now: now)
        return try saveEditedForm(updated, previous: current, subtaskID: subtask.id,
                                  creating: original == nil, markdown: markdown)
    }

    private func saveEditedForm(
        _ updated: TaskItem, previous: TaskItem, subtaskID: UUID?, creating: Bool, markdown: TaskEditorMarkdown?
    ) throws -> TaskItem {
        if updated == previous {
            if case .edit(let text, let draft) = markdown {
                guard draft.taskID == previous.id, draft.subtaskID == subtaskID else {
                    throw VaultStoreError.staleFormSource(id: previous.id)
                }
                try saveWorkspaceMarkdown(text, replacing: draft)
            }
            return previous
        }
        let body = try formBody(markdown, taskID: previous.id, subtaskID: subtaskID, creating: creating)
        return try update(updated, replacingBody: body)
    }

    private func formTree(_ expected: TaskItem) throws -> TaskItem {
        guard case .task(let current) = lookup(expected.id) else { throw VaultStoreError.unknownTaskID(expected.id) }
        guard current == expected else { throw VaultStoreError.staleFormSource(id: expected.id) }
        return current
    }

    private func validatedInput(_ date: Date, now: Date) throws -> Date {
        do { return try CompletionInstant.validate(date, now: now) }
        catch let reason as CompletionInstant.ValidationError { throw VaultStoreError.invalidCompletionDate(reason: reason) }
    }

    private func formCompletion(_ proposed: TaskItem, previous: TaskItem, target: UUID, now: Date) throws -> TaskItem {
        guard proposed.status(of: target) == .done else { return proposed }
        let entered = proposed.completionDate(of: target)
        if previous.status(of: target) != .done {
            let canonical = try validatedInput(entered ?? now, now: now)
            // Temporarily keep the target unfinished in the DECISION tree so the
            // existing upward-only algorithm sees this event, including a new child.
            let decision = proposed.applying(status: .toDo, to: [target])
            switch CompletionEvent.complete(target, in: decision, at: canonical, now: now) {
            case .applied(let tree, _, _): return tree
            case .invalidDate(let reason): throw VaultStoreError.invalidCompletionDate(reason: reason)
            case .unknownID(let id): throw VaultStoreError.unknownTaskID(id)
            case .refusedNotDone: return proposed
            }
        }
        if entered != previous.completionDate(of: target), let entered {
            return proposed.applyingCompletion(try validatedInput(entered, now: now), to: [target])
        }
        return proposed
    }
}
