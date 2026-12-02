import XCTest
@testable import FocusTracker

final class CompletionPhysicalWriteTests: XCTestCase {
    private let vault = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
    private let event = Date(timeIntervalSince1970: 1_700_000_047)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let body = "\nOpaque physical-writer proof.\r\n"
    private var file: URL { vault.appendingPathComponent("Tasks/Physical completion.md") }

    /// Counts the EXISTING writer's physical temp-written/fsynced and pre-rename
    /// boundaries, independently from the store's successful-sync callback.
    private final class Spy: @unchecked Sendable {
        private let lock = NSLock()
        private var temps: [URL] = []
        private var payloads: [Data] = []
        private var renames = 0
        private var syncs = 0
        let refuseRename: Bool
        init(refuseRename: Bool = false) { self.refuseRename = refuseRename }
        func observe(_ event: AtomicFileWriter.HookEvent) throws {
            lock.lock(); defer { lock.unlock() }
            switch event {
            case .tempCreated(let url):
                // Read the real fully written/fsynced temporary file at the
                // existing physical boundary, not a store-notification counter.
                payloads.append(try Data(contentsOf: url))
                temps.append(url)
            case .beforeRename:
                renames += 1
                if refuseRename {
                    throw AtomicFileWriterError.posixError(code: .EIO, operation: "completion-spy-before-rename", path: "test-writer")
                }
            case .beforeDirectorySync: break
            }
        }
        func synced() { lock.lock(); syncs += 1; lock.unlock() }
        var counts: [Int] { lock.lock(); defer { lock.unlock() }; return [temps.count, renames, syncs] }
        var tempURLs: [URL] { lock.lock(); defer { lock.unlock() }; return temps }
        var tempPayloads: [Data] { lock.lock(); defer { lock.unlock() }; return payloads }
    }

    override func setUpWithError() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("fixtures/sample-vault")
        try FileManager.default.copyItem(at: fixture, to: vault)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: vault) }

    private func seed(status: TaskStatus = .toDo, at: Date? = nil, includeLeaf: Bool = true) async throws -> TaskItem {
        let leaf = SubtaskItem(title: "leaf")
        let tree = try TaskItem(title: "Physical completion", categories: [Category(name: "Test")],
            status: status, completedAt: at, subtasks: [SubtaskItem(title: "branch", children: includeLeaf ? [leaf] : [])])
        let store = VaultStore(vaultURL: vault)
        _ = await store.load(); try await store.create(tree, body: body)
        return tree
    }
    private func observed(_ spy: Spy) async -> VaultStore {
        let writer = AtomicFileWriter(hook: { try spy.observe($0) })
        let store = VaultStore(vaultURL: vault, fileWriter: writer, onVaultWrite: { spy.synced() })
        _ = await store.load(); return store
    }
    private func assertPublished(_ spy: Spy, tree: TaskItem, store: VaultStore) async throws {
        XCTAssertEqual(spy.counts, [1, 1, 1], "one physical fsynced temp, one rename, independently one sync callback")
        for temp in spy.tempURLs {
            XCTAssertEqual(temp.deletingLastPathComponent(), file.deletingLastPathComponent())
            XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path), "published temp is gone")
        }
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertEqual(spy.tempPayloads, [try Data(contentsOf: file)], "the ONE physical temp payload was published")
        XCTAssertEqual(try FrontmatterCodec.split(text).body, body)
        let current = await store.tasks.first { $0.id == tree.id }
        XCTAssertEqual(try FrontmatterCodec.parseTask(text), current)
    }

    func testRecursiveCompleteIsOneIndependentPhysicalWriterOperationNotJustOneSyncHook() async throws {
        let tree = try await seed(), spy = Spy()
        let measured = await observed(spy), leaf = tree.subtasks[0].children[0]
        let result = try await measured.complete(leaf.id, at: event, now: now)
        XCTAssertEqual(result, .transitioned([tree.id, tree.subtasks[0].id, leaf.id]))
        try await assertPublished(spy, tree: tree, store: measured)
    }

    func testCorrectionOnePhysicalWriteAndCanonicalNoopZeroAdditionalOperations() async throws {
        let tree = try await seed(status: .done), spy = Spy()
        let store = await observed(spy)
        let outcome = try await store.setCompletionDate(tree.id, to: event, now: now)
        XCTAssertEqual(outcome, .changed(tree.id))
        try await assertPublished(spy, tree: tree, store: store)
        let before = try Data(contentsOf: file)
        let noop = try await store.setCompletionDate(tree.id, to: event.addingTimeInterval(0.9), now: now)
        XCTAssertEqual(noop, .unchanged(tree.id)); XCTAssertEqual(spy.counts, [1, 1, 1])
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testTaskFormAndSubtaskCreateDoneAreEachOnePhysicalWrite() async throws {
        let tree = try await seed(includeLeaf: false), taskSpy = Spy()
        let taskStore = await observed(taskSpy)
        var proposed = tree; proposed.status = .done; proposed.completedAt = event; proposed.notes = "one transaction"
        let saved = try await taskStore.saveTaskForm(proposed, expected: tree, now: now)
        try await assertPublished(taskSpy, tree: tree, store: taskStore)
        let childSpy = Spy()
        let measured = await observed(childSpy)
        let childEvent = event.addingTimeInterval(-100)
        let done = SubtaskItem(title: "created Done", status: .done, completedAt: childEvent)
        let updated = try await measured.saveSubtaskForm(done, in: saved, original: nil, toParentSubtaskID: tree.subtasks[0].id, now: now)
        XCTAssertEqual(updated.subtasks[0].completedAt, childEvent)
        XCTAssertEqual(updated.completedAt, event)
        try await assertPublished(childSpy, tree: tree, store: measured)
    }

    func testNoopRefusalAndInvalidInputNeverReachPhysicalWriterOrSync() async throws {
        let tree = try await seed(status: .done, at: event), spy = Spy()
        let store = await observed(spy), before = try Data(contentsOf: file)
        _ = try await store.complete(tree.id, at: now, now: now)
        _ = try await store.saveTaskForm(tree, expected: tree, now: now)
        let leaf = tree.subtasks[0].children[0]
        let refused = try await store.setCompletionDate(leaf.id, to: event, now: now)
        XCTAssertEqual(refused, .refusedNotDone(id: leaf.id, status: .toDo))
        let future = now.addingTimeInterval(0.1)
        do { _ = try await store.complete(tree.id, at: future, now: now); XCTFail() }
        catch { XCTAssertEqual(error as? VaultStoreError, .invalidCompletionDate(reason: .future(field: "completed_at", value: future, now: now))) }
        XCTAssertEqual(spy.counts, [0, 0, 0]); XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testExternalConflictForCompleteCorrectAndFormNeverReachesPhysicalWriter() async throws {
        let tree = try await seed(status: .done, at: event), spy = Spy()
        let store = await observed(spy)
        let external = try Data(contentsOf: file) + Data("external\n".utf8)
        try external.write(to: file)
        let expected = VaultStoreError.vaultChangedExternally(id: tree.id, fileName: file.lastPathComponent)
        for action in 0...2 {
            do {
                switch action {
                case 0: _ = try await store.complete(tree.subtasks[0].children[0].id, at: now, now: now)
                case 1: _ = try await store.setCompletionDate(tree.id, to: now, now: now)
                default:
                    var edit = tree; edit.notes = "stale form"
                    _ = try await store.saveTaskForm(edit, expected: tree, now: now)
                }
                XCTFail()
            } catch { XCTAssertEqual(error as? VaultStoreError, expected) }
        }
        XCTAssertEqual(spy.counts, [0, 0, 0]); XCTAssertEqual(try Data(contentsOf: file), external)
    }

    func testInjectedPhysicalPublishFailureCleansTempAndPreservesInventoryWithoutSync() async throws {
        let tree = try await seed(), spy = Spy(refuseRename: true)
        let store = await observed(spy), before = try Data(contentsOf: file)
        do { _ = try await store.complete(tree.id, at: event, now: now); XCTFail() }
        catch {
            XCTAssertEqual(error as? VaultStoreError, .writeFailed(.posixError(code: .EIO,
                operation: "completion-spy-before-rename", path: "test-writer")))
        }
        XCTAssertEqual(spy.counts, [1, 1, 0]) // physically written temp, refused publication, NO sync
        XCTAssertEqual(try Data(contentsOf: file), before)
        for url in spy.tempURLs { XCTAssertFalse(FileManager.default.fileExists(atPath: url.path)) }
        let current = await store.tasks.first { $0.id == tree.id }
        XCTAssertEqual(current, tree)
    }
}
