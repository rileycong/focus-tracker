import XCTest
@testable import FocusTracker

final class CompletionStoreTests: XCTestCase {
    private let event = Date(timeIntervalSince1970: 1_700_000_047)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var vault = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
    private let body = "\nOpaque **body**\r\n---\n🦉\n"
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func hit() { lock.lock(); count += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    }

    override func setUpWithError() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("fixtures/sample-vault")
        try FileManager.default.copyItem(at: fixture, to: vault)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: vault) }
    private func tree(status: TaskStatus = .toDo, at: Date? = nil, children: [SubtaskItem] = []) throws -> TaskItem {
        try TaskItem(title: "Completion proof", categories: [Category(name: "Test")], status: status, completedAt: at, subtasks: children)
    }
    private var file: URL { vault.appendingPathComponent("Tasks/Completion proof.md") }
    private func allBytes(_ folder: String) throws -> [String: Data] {
        let directory = vault.appendingPathComponent(folder)
        return try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    }
    private func loaded(_ counter: Counter? = nil) async -> VaultStore {
        let store = VaultStore(vaultURL: vault, onVaultWrite: { counter?.hit() })
        await store.load(); return store
    }
    private func inventory(_ store: VaultStore, _ id: UUID) async throws -> TaskItem {
        let trees = await store.tasks
        return try XCTUnwrap(trees.first { $0.id == id })
    }
    private func checkDisk(_ store: VaultStore, _ id: UUID) async throws {
        let parsed = try FrontmatterCodec.parseTask(String(contentsOf: file, encoding: .utf8))
        let synced = try await inventory(store, id)
        XCTAssertEqual(parsed, synced)
        XCTAssertEqual(try FrontmatterCodec.split(String(contentsOf: file, encoding: .utf8)).body, body)
    }
    private func error<T>(_ expected: VaultStoreError, _ operation: () async throws -> T) async {
        do { _ = try await operation(); XCTFail("expected \(expected)") }
        catch { XCTAssertEqual(error as? VaultStoreError, expected) }
    }

    func testCompleteBubblesOnePhysicalWriteHookAndZeroLogChanges() async throws {
        let counter = Counter(), store = await loaded()
        let leaf = SubtaskItem(title: "leaf")
        let mid = SubtaskItem(title: "mid", children: [SubtaskItem(title: "inner", children: [leaf])])
        let original = try tree(children: [mid])
        try await store.create(original, body: body)
        let tasksBefore = try allBytes("Tasks"), logs = try allBytes("Logs")
        let counted = await loaded(counter)
        let ids = original.newlyDoneIDs(markingDone: leaf.id)
        let result = try await counted.complete(leaf.id, at: event, now: now)
        XCTAssertEqual(result, .transitioned(ids)); XCTAssertEqual(counter.value, 1)
        XCTAssertEqual(try allBytes("Logs"), logs)
        let tasksAfter = try allBytes("Tasks")
        XCTAssertEqual(tasksBefore.filter { $0.key != file.lastPathComponent }, tasksAfter.filter { $0.key != file.lastPathComponent })
        try await checkDisk(counted, original.id)
    }

    func testAlreadyDoneKnownAndUnknownNoWriteEvenInconsistentAncestors() async throws {
        for stored in [nil, event] {
            let counter = Counter(), store = await loaded()
            let child = SubtaskItem(title: "done", status: .done, completedAt: stored)
            let original = try tree(children: [child])
            try await store.create(original, body: body)
            let counted = await loaded(counter), before = try allBytes("Tasks")
            let result = try await counted.complete(child.id, at: now, now: now)
            XCTAssertEqual(result, .transitioned([])); XCTAssertEqual(counter.value, 0)
            XCTAssertEqual(try allBytes("Tasks"), before)
            try await store.delete(original)
        }
    }

    func testCorrectionUnknownKnownAndCanonicalNoopExactlyOneNode() async throws {
        let counter = Counter(), store = await loaded()
        let child = SubtaskItem(title: "done", status: .done)
        let original = try tree(status: .done, at: event.addingTimeInterval(-100), children: [child])
        try await store.create(original, body: body)
        let counted = await loaded(counter)
        let changed = try await counted.setCompletionDate(child.id, to: event, now: now)
        XCTAssertEqual(changed, .changed(child.id)); XCTAssertEqual(counter.value, 1)
        let unchanged = try await counted.setCompletionDate(child.id, to: event.addingTimeInterval(0.9), now: now)
        XCTAssertEqual(unchanged, .unchanged(child.id)); XCTAssertEqual(counter.value, 1)
        let synced = try await inventory(counted, original.id)
        XCTAssertEqual(synced.completedAt, original.completedAt)
        try await checkDisk(counted, original.id)
    }

    func testCorrectionRefusalUnknownAndDateFailuresWriteNothing() async throws {
        let counter = Counter(), store = await loaded(counter)
        let original = try tree(); try await store.create(original, body: body)
        let before = try allBytes("Tasks"), hits = counter.value
        let result = try await store.setCompletionDate(original.id, to: event, now: now)
        XCTAssertEqual(result, .refusedNotDone(id: original.id, status: .toDo))
        let missing = UUID()
        await error(.unknownTaskID(missing)) { try await store.complete(missing, at: event, now: now) }
        await error(.unknownTaskID(missing)) { try await store.setCompletionDate(missing, to: event, now: now) }
        let future = now.addingTimeInterval(0.01)
        await error(.invalidCompletionDate(reason: .future(field: "completed_at", value: future, now: now))) {
            try await store.complete(original.id, at: future, now: now)
        }
        await error(.invalidCompletionDate(reason: .nonfinite(field: "completed_at", value: "inf"))) {
            try await store.setCompletionDate(original.id, to: Date(timeIntervalSince1970: .infinity), now: now)
        }
        XCTAssertEqual(try allBytes("Tasks"), before); XCTAssertEqual(counter.value, hits)
    }

    func testReopenRootAndNestedRawCRUDClearsOnlySelectedTimestampThenRecomplete() async throws {
        let store = await loaded()
        let child = SubtaskItem(title: "child", status: .done, completedAt: event)
        let original = try tree(status: .done, at: event, children: [child])
        try await store.create(original, body: body)
        let reopened = try await store.setStatus(parentID: original.id, subtaskID: child.id, to: .blocked)
        XCTAssertNil(reopened.subtasks[0].completedAt); XCTAssertEqual(reopened.completedAt, event)
        _ = try await store.complete(child.id, at: now, now: now)
        let rootReopen = try await store.setStatus(original.id, to: .toDo)
        XCTAssertNil(rootReopen.completedAt); XCTAssertEqual(rootReopen.subtasks[0].completedAt, now)
        _ = try await store.complete(original.id, at: now, now: now)
        try await checkDisk(store, original.id)
    }

    func testRawCRUDNeverInfersOrBubblesAndRejectsInconsistentNewTimestamp() async throws {
        let store = await loaded(), child = SubtaskItem(title: "child")
        let original = try tree(children: [child]); try await store.create(original, body: body)
        let updated = try await store.updateSubtask(parentID: original.id, subtaskID: child.id) { $0.status = .done }
        XCTAssertEqual(updated.status, .toDo); XCTAssertNil(updated.subtasks[0].completedAt)
        var invalid = updated; invalid.completedAt = event
        await error(.completionOnNonDone(id: invalid.id, field: "completed_at", value: event, status: .toDo)) {
            try await store.update(invalid)
        }
    }

    func testTaskFormDoneMetadataAndCompletionCombinedOneWrite() async throws {
        let counter = Counter(), store = await loaded()
        let original = try tree(); try await store.create(original, body: body)
        let counted = await loaded(counter)
        var proposal = original; proposal.title = "new title"; proposal.status = .done; proposal.completedAt = event
        let updated = try await counted.saveTaskForm(proposal, expected: original, now: now)
        XCTAssertEqual(updated.title, "new title"); XCTAssertEqual(updated.completedAt, event); XCTAssertEqual(counter.value, 1)
        try await checkDisk(counted, original.id)
    }

    func testSubtaskFormCreateDoneBubblesAtEnteredTimeInOneWrite() async throws {
        let counter = Counter(), store = await loaded()
        let branch = SubtaskItem(title: "branch")
        let original = try tree(children: [branch]); try await store.create(original, body: body)
        let counted = await loaded(counter)
        let child = SubtaskItem(title: "new Done", status: .done, completedAt: event)
        let updated = try await counted.saveSubtaskForm(child, in: original, original: nil, toParentSubtaskID: branch.id, now: now)
        XCTAssertEqual(updated.completedAt, event); XCTAssertEqual(updated.subtasks[0].completedAt, event)
        XCTAssertEqual(updated.subtasks[0].children[0], child); XCTAssertEqual(counter.value, 1)
        try await checkDisk(counted, original.id)
    }

    func testDeepSubtaskFormEditBubblesAndPreservesIdentityChildren() async throws {
        let store = await loaded(), leaf = SubtaskItem(title: "leaf", children: [SubtaskItem(title: "unfinished descendant")])
        let original = try tree(children: [SubtaskItem(title: "mid", children: [leaf])])
        try await store.create(original, body: body)
        var proposal = leaf; proposal.status = .done; proposal.completedAt = event; proposal.children = []
        let updated = try await store.saveSubtaskForm(proposal, in: original, original: leaf, now: now)
        XCTAssertEqual(updated.completedAt, event)
        XCTAssertEqual(updated.subtasks[0].children[0].children, leaf.children)
        try await checkDisk(store, original.id)
    }

    func testStaleCallerTreeDoesNotOverwriteNewerCompletion() async throws {
        let store = await loaded(), original = try tree(); try await store.create(original, body: body)
        _ = try await store.complete(original.id, at: event, now: now)
        let before = try Data(contentsOf: file)
        var stale = original; stale.title = "stale"
        await error(.staleFormSource(id: original.id)) { try await store.saveTaskForm(stale, expected: original, now: now) }
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testExternalByteConflictsCompleteCorrectAndFormThenReloadRetry() async throws {
        for action in 0...2 {
            let store = await loaded(), original = try tree(status: action == 1 ? .done : .toDo, at: action == 1 ? event : nil)
            try await store.create(original, body: body)
            let external = try Data(contentsOf: file) + Data("external\n".utf8)
            try external.write(to: file)
            let expected = VaultStoreError.vaultChangedExternally(id: original.id, fileName: file.lastPathComponent)
            switch action {
            case 0: await error(expected) { try await store.complete(original.id, at: now, now: now) }
            case 1: await error(expected) { try await store.setCompletionDate(original.id, to: now, now: now) }
            default:
                var edited = original; edited.status = .done; edited.completedAt = event
                await error(expected) { try await store.saveTaskForm(edited, expected: original, now: now) }
            }
            XCTAssertEqual(try Data(contentsOf: file), external)
            _ = await store.load()
            if action == 1 { _ = try await store.setCompletionDate(original.id, to: now, now: now) }
            else { _ = try await store.complete(original.id, at: now, now: now) }
            let synced = try await inventory(store, original.id); XCTAssertEqual(synced.completedAt, now)
            try await store.delete(synced)
        }
    }

    func testStructuralMutationsRenameProjectAndReloadPreserveKnownUnknown() async throws {
        let store = await loaded()
        let known = SubtaskItem(title: "known", status: .done, completedAt: event)
        let unknown = SubtaskItem(title: "unknown", status: .done)
        let original = try tree(status: .done, at: event, children: [known, unknown])
        try await store.create(original, body: body)
        _ = try await store.addSubtask(parentID: original.id, subtask: SubtaskItem(title: "unfinished"))
        var current = try await inventory(store, original.id)
        XCTAssertEqual(current.status, .done); XCTAssertEqual(current.completedAt, event)
        _ = try await store.reorderSubtasks(parentID: current.id, siblingIDsInNewOrder: current.subtasks.reversed().map(\.id))
        current = try await inventory(store, original.id)
        let other = try XCTUnwrap(current.subtasks.first { $0.id != known.id && $0.id != unknown.id })
        try await store.deleteSubtask(parentID: current.id, subtaskID: other.id)
        current = try await inventory(store, original.id); current.project = Project(name: "changed")
        _ = try await store.update(current)
        _ = try await store.rename(current, to: "Renamed completion")
        _ = await store.load()
        current = try await inventory(store, original.id)
        XCTAssertEqual(current.completionDate(of: known.id), event); XCTAssertNil(current.completionDate(of: unknown.id))
        XCTAssertEqual(current.completedAt, event); XCTAssertEqual(current.project?.name, "changed")
    }

    func testFutureExternalUnchangedMetadataAndLegacyDoneFormsRemainLossless() async throws {
        let store = await loaded()
        for stored in [nil, try XCTUnwrap(CompletionInstant.date(from: "9999-12-31T23:59:59Z"))] {
            let original = try tree(status: .done, at: stored); try await store.create(original, body: body)
            var form = TaskFormState(task: original); form.notes = "metadata"
            let edited = try form.makeTask(preserving: original)
            let saved = try await store.saveTaskForm(edited, expected: original, now: now)
            XCTAssertEqual(saved.completedAt, stored)
            try await store.delete(saved)
        }
    }

    func testUnchangedTaskAndSubtaskFormsWriteZeroAndStaleChildSourceFails() async throws {
        let store = await loaded(), counter = Counter()
        let child = SubtaskItem(title: "legacy", status: .done)
        let original = try tree(status: .done, children: [child])
        try await store.create(original, body: body)
        let counted = await loaded(counter), before = try allBytes("Tasks")
        _ = try await counted.saveTaskForm(original, expected: original, now: now)
        _ = try await counted.saveSubtaskForm(child, in: original, original: child, now: now)
        XCTAssertEqual(counter.value, 0); XCTAssertEqual(try allBytes("Tasks"), before)
        _ = try await counted.setCompletionDate(child.id, to: event, now: now)
        let after = try allBytes("Tasks")
        await error(.staleFormSource(id: original.id)) {
            try await counted.saveSubtaskForm(child, in: original, original: child, now: now)
        }
        XCTAssertEqual(counter.value, 1); XCTAssertEqual(try allBytes("Tasks"), after)
    }

    func testUnavailableDirectoryFailureNeverMutatesInventoryOrFiresHook() async throws {
        let store = await loaded(), counter = Counter(), original = try tree()
        try await store.create(original, body: body)
        let counted = await loaded(counter)
        let tasks = vault.appendingPathComponent("Tasks", isDirectory: true)
        try FileManager.default.moveItem(at: tasks, to: vault.appendingPathComponent("held-tasks"))
        do { _ = try await counted.complete(original.id, at: event, now: now); XCTFail() }
        catch {
            XCTAssertEqual(error as? VaultStoreError, .writeFailed(.directoryMissing(path: tasks.path(percentEncoded: false))))
        }
        XCTAssertEqual(counter.value, 0)
        let current = try await inventory(counted, original.id); XCTAssertEqual(current, original)
    }

    func testRawSubtaskEditableReconstructionAndOrderingPreserveEveryTimestamp() async throws {
        let store = await loaded()
        let grandchild = SubtaskItem(title: "unknown", status: .done)
        let child = SubtaskItem(title: "known", status: .done, completedAt: event, children: [grandchild])
        let original = try tree(status: .done, at: event, children: [child])
        try await store.create(original, body: body)
        let updated = try await store.updateSubtask(parentID: original.id, subtaskID: child.id) {
            $0.title = "metadata edit"; $0.notes = "retained seconds"; $0.children = []
        }
        XCTAssertEqual(updated.subtasks[0].completedAt, event)
        XCTAssertEqual(updated.subtasks[0].children, [grandchild])
        _ = try await store.applyOrdering(groupUpdates: [original.id: 7])
        let current = try await inventory(store, original.id)
        XCTAssertEqual(current.completedAt, event); XCTAssertEqual(current.subtasks[0].completedAt, event)
        XCTAssertEqual(current.order, 7)
        try await checkDisk(store, original.id)
    }
}
