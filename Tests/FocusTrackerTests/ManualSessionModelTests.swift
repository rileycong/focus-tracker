import XCTest
@testable import FocusTracker

@MainActor
final class ManualSessionModelTests: XCTestCase {
    final class Clock: FocusSessionClock, @unchecked Sendable {
        var monotonicSeconds: TimeInterval = 0
        var wallClockNow = ManualTestVault.now
        func advance(_ value: Double) { monotonicSeconds += value; wallClockNow = wallClockNow.addingTimeInterval(value) }
    }
    final class Ticks: ActiveSessionTickScheduler, @unchecked Sendable {
        func schedule(after interval: TimeInterval, _ tick: @escaping @Sendable () -> Void) {}
        func cancel() {}
    }
    final class Gate: @unchecked Sendable {
        private let lock = NSLock(), semaphore = DispatchSemaphore(value: 0)
        private var enteredValue = false
        var entered: Bool { lock.lock(); defer { lock.unlock() }; return enteredValue }
        func wait() { lock.lock(); enteredValue = true; lock.unlock(); semaphore.wait() }
        func release() { semaphore.signal() }
    }
    struct Rig {
        let model: AppModel, task: TaskItem, taskProbe: ManualWriteProbe, logProbe: ManualWriteProbe
        let clock: Clock
    }
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let suite = "ManualSessionModel.\(UUID().uuidString)"
    private var taskFile: URL { root.appendingPathComponent("Tasks/Manual target.md") }
    override func setUpWithError() throws { try ManualTestVault.copy(to: root) }
    override func tearDownWithError() throws {
        UserDefaults().removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: root)
    }
    private func rig(status: TaskStatus = .toDo, completedAt: Date? = nil, deep: Bool = false) async throws -> Rig {
        let task = try TaskItem(title: "Manual target", categories: [Category(name: "Test")], status: status, completedAt: completedAt,
            subtasks: deep ? [SubtaskItem(title: "ancestor", children: [SubtaskItem(title: "leaf")])] : [])
        let seed = VaultStore(vaultURL: root); _ = await seed.load(); try await seed.create(task, body: "\nOpaque model proof\r\n")
        let tp = ManualWriteProbe(), lp = ManualWriteProbe(), clock = Clock()
        var settings = try AppSettings(suiteName: suite); settings.vaultPath = root.path; settings.vaultSyncEnabled = false
        let model = AppModel(settings: settings, persistenceDirectory: root.appendingPathComponent("support"), scheduler: Ticks(), sessionClock: clock)
        try model.installManualSessionDiagnosticStores(
            tasks: VaultStore(vaultURL: root, fileWriter: AtomicFileWriter(hook: { try tp.observe($0) }), onVaultWrite: { tp.sync() }),
            logs: DailyLogStore(vaultURL: root, fileWriter: AtomicFileWriter(), manualWriteHook: { try lp.observe($0) }, onVaultWrite: { lp.sync() }))
        await model.bootstrap()
        return Rig(model: model, task: task, taskProbe: tp, logProbe: lp, clock: clock)
    }
    private func open(_ rig: Rig, target: UUID? = nil) async throws -> ManualSessionRequest {
        let result = await rig.model.openManualSession(taskID: target ?? rig.task.id)
        guard case .opened(let request) = result else { XCTFail("\(result)"); throw ManualSessionRefusal.vaultUnavailable }
        return request
    }
    private func logs(_ rig: Rig, target: UUID? = nil) async throws -> [FocusSessionLog] {
        try await XCTUnwrap(rig.model.dailyLogStore).sessions(for: target ?? rig.task.id, on: ManualTestVault.finish)
    }
    func testEveryStatusNoPreservesAllTaskBytesAndSessionState() async throws {
        let rig = try await rig(), model = rig.model
        for status in [TaskStatus.toDo, .inProgress, .blocked, .dropped, .done] {
            let current = try XCTUnwrap(model.tasks.first { $0.id == rig.task.id })
            var edit = current; edit.status = status
            _ = try await model.updateTask(edit, expected: current, now: ManualTestVault.now)
            let before = try Data(contentsOf: taskFile), phase = model.appPhase
            let request = try await open(rig)
            let result = await model.submitManualSession(request.id, form: ManualTestVault.form(), now: ManualTestVault.now)
            XCTAssertEqual(result, .saved(sessionID: request.sessionID, focusedMinutes: 3))
            XCTAssertEqual(try Data(contentsOf: taskFile), before); XCTAssertEqual(model.appPhase, phase)
            XCTAssertEqual(model.sessionState, .idle); XCTAssertNil(model.lastSessionTargetID); XCTAssertNil(model.sessionNumberToday)
            XCTAssertEqual(model.manualSessionNotice, "Session saved — 3 min focused")
        }
        let saved = try await logs(rig); XCTAssertEqual(saved.count, 5); XCTAssertTrue(saved.allSatisfy { !$0.taskCompleted })
        XCTAssertEqual(rig.logProbe.counts, [5,5,5])
    }
    func testDeepYesUsesExactFinishOneOwningWriteAndLogFirst() async throws {
        let rig = try await rig(deep: true), leaf = rig.task.subtasks[0].children[0], request = try await open(rig, target: rig.task.subtasks[0].children[0].id)
        let day = root.appendingPathComponent("Logs/" + DailyLogDay.fileName(for: ManualTestVault.finish))
        rig.taskProbe.setAction {
            let parsed = try DailyLogCodec.parseDay(String(contentsOf: day, encoding: .utf8))
            guard parsed.log.sessions.contains(where: { $0.sessionID == request.sessionID }) else { throw ManualSessionRefusal.persistedSessionChanged(id: request.sessionID) }
        }
        let result = await rig.model.submitManualSession(request.id, form: ManualTestVault.form(yes: true), now: ManualTestVault.now)
        XCTAssertEqual(result, .saved(sessionID: request.sessionID, focusedMinutes: 3))
        let saved = try XCTUnwrap(rig.model.tasks.first { $0.id == rig.task.id })
        for id in [saved.id, saved.subtasks[0].id, leaf.id] { XCTAssertEqual(saved.status(of: id), .done); XCTAssertEqual(saved.completionDate(of: id), ManualTestVault.finish) }
        XCTAssertEqual(rig.taskProbe.counts, [1,1,1]); XCTAssertEqual(rig.logProbe.counts, [1,1,1])
        XCTAssertEqual(try FrontmatterCodec.split(String(contentsOf: taskFile, encoding: .utf8)).body, "\nOpaque model proof\r\n")
        let parentLogs = try await logs(rig), leafLogs = try await logs(rig, target: leaf.id)
        XCTAssertTrue(parentLogs.isEmpty); XCTAssertEqual(leafLogs.count, 1); XCTAssertTrue(try XCTUnwrap(leafLogs.first).taskCompleted)
    }
    func testDoneYesKnownAndUnknownNeverCorrectsOrBackfillsNoPhysicalTaskWrite() async throws {
        let rig = try await rig(status: .done, completedAt: ManualTestVault.finish.addingTimeInterval(-1000))
        let before = try Data(contentsOf: taskFile), request = try await open(rig)
        _ = await rig.model.submitManualSession(request.id, form: ManualTestVault.form(yes: true), now: ManualTestVault.now)
        XCTAssertEqual(try Data(contentsOf: taskFile), before); XCTAssertEqual(rig.taskProbe.counts, [0,0,0])
        // Legacy unknown is introduced through a TEMP external edit + deliberate reload.
        let text = try String(contentsOf: taskFile, encoding: .utf8)
        let stripped = text.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.hasPrefix("completed_at:") }.joined(separator: "\n")
        try Data(stripped.utf8).write(to: taskFile); await rig.model.reloadVault()
        let unknown = try Data(contentsOf: taskFile), next = try await open(rig)
        _ = await rig.model.submitManualSession(next.id, form: ManualTestVault.form(yes: true), now: ManualTestVault.now)
        XCTAssertEqual(try Data(contentsOf: taskFile), unknown); XCTAssertEqual(rig.taskProbe.counts, [0,0,0])
        let saved = try await logs(rig); XCTAssertEqual(saved.count, 2); XCTAssertTrue(saved.allSatisfy(\.taskCompleted))
    }
    func testCancelEditedDraftAndOldTokenCannotTouchNewSheetOrFiles() async throws {
        let rig = try await rig(), request = try await open(rig), tasks = try ManualTestVault.bytes(root.appendingPathComponent("Tasks")), days = try ManualTestVault.bytes(root.appendingPathComponent("Logs"))
        XCTAssertEqual(rig.model.cancelManualSession(request.id), .cancelled)
        let next = try await open(rig); XCTAssertNotEqual(next.sessionID, request.sessionID)
        let late = await rig.model.submitManualSession(request.id, form: ManualTestVault.form(yes: true), now: ManualTestVault.now)
        XCTAssertEqual(late, .refused(.staleRequest(id: request.id)))
        XCTAssertEqual(rig.model.cancelManualSession(request.id), .refused(.staleRequest(id: request.id)))
        XCTAssertEqual(rig.model.manualSessionRequest, next)
        _ = rig.model.cancelManualSession(next.id)
        XCTAssertEqual(try ManualTestVault.bytes(root.appendingPathComponent("Tasks")), tasks)
        XCTAssertEqual(try ManualTestVault.bytes(root.appendingPathComponent("Logs")), days)
        XCTAssertEqual(rig.taskProbe.counts, [0,0,0]); XCTAssertEqual(rig.logProbe.counts, [0,0,0])
    }
    func testAppendPhysicalFailureEditableRetryRetainsUUIDAndZeroTaskWritesUntilLogSuccess() async throws {
        let rig = try await rig(), request = try await open(rig)
        let failure = AtomicFileWriterError.posixError(code: .EIO, operation: "log-failure", path: "test")
        rig.logProbe.setAction { throw failure }
        let failed = await rig.model.submitManualSession(request.id, form: ManualTestVault.form(yes: true), now: ManualTestVault.now)
        XCTAssertEqual(failed, .logAppendFailed(.writeFailed(failure)))
        XCTAssertFalse(rig.model.manualSessionLogSaved); XCTAssertEqual(rig.taskProbe.counts, [0,0,0])
        rig.logProbe.setAction(nil)
        var edited = ManualTestVault.form(); edited.notes = "retained editable retry"
        let result = await rig.model.submitManualSession(request.id, form: edited, now: ManualTestVault.now)
        XCTAssertEqual(result, .saved(sessionID: request.sessionID, focusedMinutes: 3))
        let saved = try await logs(rig); XCTAssertEqual(saved.map(\.sessionID), [request.sessionID]); XCTAssertEqual(saved.first?.notes, edited.notes)
        XCTAssertEqual(rig.logProbe.counts, [2,2,1]); XCTAssertEqual(rig.taskProbe.counts, [0,0,0])
    }
    func testPostLogTaskWriteFailureFrozenRetryNeverReappends() async throws {
        let rig = try await rig(), request = try await open(rig)
        let failure = AtomicFileWriterError.posixError(code: .EIO, operation: "task-failure", path: "test")
        rig.taskProbe.setAction { throw failure }
        let failed = await rig.model.submitManualSession(request.id, form: ManualTestVault.form(yes: true), now: ManualTestVault.now)
        XCTAssertEqual(failed, .completionFailedAfterLog(sessionID: request.sessionID, error: .task(.writeFailed(failure))))
        XCTAssertTrue(rig.model.manualSessionLogSaved)
        XCTAssertEqual(rig.model.cancelManualSession(request.id), .refused(.persistedSessionChanged(id: request.sessionID)))
        rig.taskProbe.setAction(nil)
        // Invalid/new fields MUST be ignored after append; frozen original payload wins.
        let result = await rig.model.submitManualSession(request.id, form: ManualSessionFormState(), now: ManualTestVault.now)
        XCTAssertEqual(result, .saved(sessionID: request.sessionID, focusedMinutes: 3))
        XCTAssertEqual(rig.logProbe.counts, [1,1,1]); XCTAssertEqual(rig.taskProbe.counts, [2,2,1])
        let saved = try await logs(rig); XCTAssertEqual(saved.count, 1); XCTAssertTrue(try XCTUnwrap(saved.first).taskCompleted)
    }
    func testExternalTaskEditDuringLogPublicationYieldsPartialThenExplicitReloadRetryPreservesEdit() async throws {
        let rig = try await rig(), request = try await open(rig), file = taskFile
        let external = try Data(contentsOf: file) + Data("External addition\n".utf8)
        rig.logProbe.setAction { try external.write(to: file) }
        let failed = await rig.model.submitManualSession(request.id, form: ManualTestVault.form(yes: true), now: ManualTestVault.now)
        XCTAssertEqual(failed, .completionFailedAfterLog(sessionID: request.sessionID,
            error: .task(.vaultChangedExternally(id: rig.task.id, fileName: file.lastPathComponent))))
        XCTAssertEqual(rig.taskProbe.counts, [0,0,0]); XCTAssertEqual(try Data(contentsOf: file), external)
        let reload = await rig.model.reloadManualSessionTarget(request.id)
        XCTAssertEqual(reload, .reloaded(title: rig.task.title, status: .toDo))
        let result = await rig.model.submitManualSession(request.id, form: ManualSessionFormState(), now: ManualTestVault.now)
        XCTAssertEqual(result, .saved(sessionID: request.sessionID, focusedMinutes: 3))
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("External addition"))
        XCTAssertEqual(rig.logProbe.counts, [1,1,1]); XCTAssertEqual(rig.taskProbe.counts, [1,1,1])
    }
    func testPartialCloseKeepsLogNoDeferredRetryAfterRelaunch() async throws {
        let rig = try await rig(), request = try await open(rig)
        rig.taskProbe.setAction { throw AtomicFileWriterError.directoryMissing(path: "injected") }
        _ = await rig.model.submitManualSession(request.id, form: ManualTestVault.form(yes: true), now: ManualTestVault.now)
        let logBytes = try ManualTestVault.bytes(root.appendingPathComponent("Logs"))
        XCTAssertEqual(rig.model.closeManualSession(request.id), .closedKeepingSession(sessionID: request.sessionID))
        let late = await rig.model.submitManualSession(request.id, form: ManualTestVault.form(), now: ManualTestVault.now)
        XCTAssertEqual(late, .refused(.staleRequest(id: request.id)))
        let reopened = AppModel(settings: try AppSettings(suiteName: suite), persistenceDirectory: root.appendingPathComponent("support"), scheduler: Ticks())
        await reopened.bootstrap()
        XCTAssertEqual(reopened.tasks.first { $0.id == rig.task.id }?.status, .toDo); XCTAssertNil(reopened.manualSessionRequest)
        XCTAssertEqual(try ManualTestVault.bytes(root.appendingPathComponent("Logs")), logBytes)
        XCTAssertEqual(rig.logProbe.counts, [1,1,1])
    }
    func testRemovedFrozenLogRefusesCompletionRetryNeverRecreatesIt() async throws {
        let rig = try await rig(), request = try await open(rig)
        rig.taskProbe.setAction { throw AtomicFileWriterError.directoryMissing(path: "injected") }
        _ = await rig.model.submitManualSession(request.id, form: ManualTestVault.form(yes: true), now: ManualTestVault.now)
        let day = root.appendingPathComponent("Logs/" + DailyLogDay.fileName(for: ManualTestVault.finish))
        try FileManager.default.removeItem(at: day); rig.taskProbe.setAction(nil)
        let result = await rig.model.submitManualSession(request.id, form: ManualTestVault.form(), now: ManualTestVault.now)
        XCTAssertEqual(result, .completionFailedAfterLog(sessionID: request.sessionID, error: .refused(.persistedSessionChanged(id: request.sessionID))))
        XCTAssertFalse(FileManager.default.fileExists(atPath: day.path)); XCTAssertEqual(rig.logProbe.counts, [1,1,1])
        XCTAssertEqual(rig.taskProbe.counts, [1,1,0])
    }
    func testConcurrentSaveBusyAndCancelBusyThenCachedSuccessCannotCompleteReopenedTask() async throws {
        let rig = try await rig(), request = try await open(rig), gate = Gate()
        rig.logProbe.setAction { gate.wait() }
        let first = Task { await rig.model.submitManualSession(request.id, form: ManualTestVault.form(yes: true), now: ManualTestVault.now) }
        while !gate.entered { await Task.yield() }
        let second = await rig.model.submitManualSession(request.id, form: ManualTestVault.form(), now: ManualTestVault.now)
        XCTAssertEqual(second, .refused(.busy)); XCTAssertEqual(rig.model.cancelManualSession(request.id), .refused(.busy))
        XCTAssertEqual(rig.model.closeManualSession(request.id), .refused(.busy))
        gate.release(); let success = await first.value
        XCTAssertEqual(success, .saved(sessionID: request.sessionID, focusedMinutes: 3))
        let done = try XCTUnwrap(rig.model.tasks.first { $0.id == rig.task.id }); var reopened = done; reopened.status = .toDo; reopened.completedAt = nil
        _ = try await rig.model.updateTask(reopened, expected: done, now: ManualTestVault.now)
        let before = try Data(contentsOf: taskFile), counts = rig.taskProbe.counts
        let cached = await rig.model.submitManualSession(request.id, form: ManualSessionFormState(), now: ManualTestVault.now)
        XCTAssertEqual(cached, success); XCTAssertEqual(try Data(contentsOf: taskFile), before)
        XCTAssertEqual(rig.taskProbe.counts, counts); XCTAssertEqual(rig.logProbe.counts, [1,1,1])
    }
    func testStaleInMemoryTreeAndExternalBytesRefuseBeforeAnyAppend() async throws {
        let rig = try await rig(), request = try await open(rig)
        var changed = rig.task; changed.title = "New title"
        _ = try await rig.model.updateTask(changed, expected: rig.task)
        let result = await rig.model.submitManualSession(request.id, form: ManualTestVault.form(), now: ManualTestVault.now)
        XCTAssertEqual(result, .refused(.staleTask(id: rig.task.id))); XCTAssertEqual(rig.logProbe.counts, [0,0,0])
        _ = rig.model.cancelManualSession(request.id)
        let next = try await open(rig), external = try Data(contentsOf: taskFile) + Data("external\n".utf8)
        try external.write(to: taskFile)
        let conflict = await rig.model.submitManualSession(next.id, form: ManualTestVault.form(), now: ManualTestVault.now)
        XCTAssertEqual(conflict, .targetFailed(.task(.vaultChangedExternally(id: rig.task.id, fileName: taskFile.lastPathComponent))))
        XCTAssertEqual(rig.logProbe.counts, [0,0,0]); XCTAssertEqual(try Data(contentsOf: taskFile), external)
    }
    func testManualBlocksAllStartAndVaultAPIsWithoutStateOrDiskMutation() async throws {
        let rig = try await rig(), request = try await open(rig), context = rig.model.taskWriteContext
        let start = try await rig.model.startSession(taskID: rig.task.id), adhoc = try await rig.model.startAdHocSession(title: "No", categoryNames: ["Test"])
        XCTAssertEqual(start, .refused(.manualSessionUnresolved)); XCTAssertEqual(adhoc, .refused(.manualSessionUnresolved))
        do { try rig.model.takeBreak(); XCTFail() } catch { XCTAssertEqual(error as? ManualSessionRefusal, .busy) }
        let other = root.appendingPathComponent("must-not-exist")
        let path = await rig.model.setVaultPath(to: other)
        let create = try await rig.model.createVault(parentURL: root, name: "must-not-exist")
        let select = try await rig.model.selectExistingVault(at: other, scaffoldMissingWithConsent: true)
        XCTAssertEqual(path, .refusedWhileManualSessionUnresolved); XCTAssertEqual(create, .refusedWhileManualSessionUnresolved)
        XCTAssertEqual(select, .refusedWhileManualSessionUnresolved); XCTAssertFalse(FileManager.default.fileExists(atPath: other.path))
        XCTAssertFalse(rig.model.isVaultSwitcherEnabled); rig.model.requestVaultSwitch(); XCTAssertFalse(rig.model.isVaultSwitcherRequested)
        XCTAssertEqual(rig.model.taskWriteContext, context); XCTAssertEqual(rig.model.manualSessionRequest, request)
        let another = await rig.model.openManualSession(taskID: UUID()); XCTAssertEqual(another, .refused(.busy))
        XCTAssertEqual(rig.taskProbe.counts, [0,0,0]); XCTAssertEqual(rig.logProbe.counts, [0,0,0])
    }
    func testRunningPausedEndModalBreakMiniExpiredRecoveryAndWrongPhaseRefuseOpen() async throws {
        let rig = try await rig(), model = rig.model
        model.requestSyncSheet()
        let sync = await model.openManualSession(taskID: rig.task.id); XCTAssertEqual(sync, .refused(.wrongPhase))
        model.clearSyncSheetRequest()
        model.isTaskModalPresented = true
        let modal = await model.openManualSession(taskID: rig.task.id); XCTAssertEqual(modal, .refused(.wrongPhase))
        model.isTaskModalPresented = false
        _ = try await model.startSession(taskID: rig.task.id, duration: 60)
        let running = await model.openManualSession(taskID: rig.task.id); XCTAssertEqual(running, .refused(.sessionActive))
        try model.pauseSession()
        let paused = await model.openManualSession(taskID: rig.task.id); XCTAssertEqual(paused, .refused(.sessionActive))
        _ = model.beginEndSessionConfirmation()
        let confirm = await model.openManualSession(taskID: rig.task.id); XCTAssertEqual(confirm, .refused(.sessionActive))
        model.cancelEndSessionConfirmation(); _ = try model.endSession()
        let ending = await model.openManualSession(taskID: rig.task.id); XCTAssertEqual(ending, .refused(.endingUnresolved))
        try model.takeBreak(duration: 60)
        for mini in [false,true] {
            if mini { _ = model.collapseToMiniBreak() }
            rig.clock.advance(61)
            let refusal = await model.openManualSession(taskID: rig.task.id); XCTAssertEqual(refusal, .refused(.breakActive))
        }
        _ = await model.endBreak()
        let picker = await model.openManualSession(taskID: rig.task.id); XCTAssertEqual(picker, .refused(.wrongPhase))
        model.cancelSessionStart()
        _ = try await model.startSession(taskID: rig.task.id)
        let recovered = AppModel(settings: try AppSettings(suiteName: suite), persistenceDirectory: root.appendingPathComponent("support"), scheduler: Ticks())
        await recovered.bootstrap()
        let recovery = await recovered.openManualSession(taskID: rig.task.id); XCTAssertEqual(recovery, .refused(.recoveryUnresolved))
        _ = recovered.discardPendingSession()
    }
    func testUnknownUnconfiguredOpeningDegradedAndTimezoneRefusalsBeforeValidation() async throws {
        let rig = try await rig(), unknown = UUID()
        let absent = await rig.model.openManualSession(taskID: unknown); XCTAssertEqual(absent, .refused(.unknownTarget(id: unknown)))
        let request = try await open(rig), other = try XCTUnwrap(TimeZone(identifier: "Pacific/Kiritimati"))
        let zone = await rig.model.submitManualSession(request.id, form: ManualSessionFormState(), now: ManualTestVault.now, timeZone: other)
        XCTAssertEqual(zone, .refused(.timeZoneChanged(expected: request.timeZone.identifier, current: other.identifier)))
        _ = rig.model.cancelManualSession(request.id)
        let fresh = AppModel(settings: try AppSettings(suiteName: suite), persistenceDirectory: root.appendingPathComponent("empty-support"), scheduler: Ticks())
        let opening = await fresh.openManualSession(taskID: rig.task.id); XCTAssertEqual(opening, .refused(.vaultUnavailable))
        try FileManager.default.removeItem(at: root.appendingPathComponent("Tasks")); await rig.model.reloadVault()
        let degraded = await rig.model.openManualSession(taskID: rig.task.id); XCTAssertEqual(degraded, .refused(.vaultUnavailable))
        let emptySuite = "\(suite).empty"; defer { UserDefaults().removePersistentDomain(forName: emptySuite) }
        let empty = AppModel(settings: try AppSettings(suiteName: emptySuite), scheduler: Ticks())
        let unconfigured = await empty.openManualSession(taskID: rig.task.id); XCTAssertEqual(unconfigured, .refused(.vaultUnavailable))
        XCTAssertEqual(rig.logProbe.counts, [0,0,0])
    }

    func testReplacedRootWithIdenticalUUIDAndBytesRefusesBeforeLogAndDoesNotRedirectReload() async throws {
        let rig = try await rig(), request = try await open(rig)
        let old = root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.moveItem(at: root, to: old)
        defer {
            do { try FileManager.default.removeItem(at: old) }
            catch { XCTFail("TEMP cleanup failed: \(error)") }
        }
        try FileManager.default.copyItem(at: old, to: root)
        let before = try ManualTestVault.bytes(root.appendingPathComponent("Logs"))
        let expected = VaultStoreError.vaultChangedExternally(id: rig.task.id, fileName: taskFile.lastPathComponent)
        let result = await rig.model.submitManualSession(request.id, form: ManualTestVault.form(), now: ManualTestVault.now)
        XCTAssertEqual(result, .targetFailed(.task(expected)))
        let reload = await rig.model.reloadManualSessionTarget(request.id)
        XCTAssertEqual(reload, .targetFailed(.task(expected)))
        XCTAssertEqual(try ManualTestVault.bytes(root.appendingPathComponent("Logs")), before)
        XCTAssertEqual(rig.logProbe.counts, [0,0,0]); XCTAssertEqual(rig.taskProbe.counts, [0,0,0])
    }

    func testDeletedTargetBeforeAppendAndAfterAppendOnlyCloseNeverRecreates() async throws {
        let rig = try await rig(), request = try await open(rig), bytes = try Data(contentsOf: taskFile)
        try FileManager.default.removeItem(at: taskFile); await rig.model.reloadVault()
        let result = await rig.model.submitManualSession(request.id, form: ManualTestVault.form(), now: ManualTestVault.now)
        XCTAssertEqual(result, .refused(.unknownTarget(id: rig.task.id))); XCTAssertEqual(rig.logProbe.counts, [0,0,0])
        _ = rig.model.cancelManualSession(request.id)
        try bytes.write(to: taskFile); await rig.model.reloadVault()
        let next = try await open(rig), file = taskFile
        rig.logProbe.setAction { try FileManager.default.removeItem(at: file) }
        let partial = await rig.model.submitManualSession(next.id, form: ManualTestVault.form(yes: true), now: ManualTestVault.now)
        XCTAssertEqual(partial, .completionFailedAfterLog(sessionID: next.sessionID,
            error: .task(.vaultChangedExternally(id: rig.task.id, fileName: file.lastPathComponent))))
        let reload = await rig.model.reloadManualSessionTarget(next.id)
        XCTAssertEqual(reload, .refused(.unknownTarget(id: rig.task.id))); XCTAssertFalse(rig.model.manualCompletionTargetAvailable)
        XCTAssertEqual(rig.model.closeManualSession(next.id), .closedKeepingSession(sessionID: next.sessionID))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path)); XCTAssertEqual(rig.logProbe.counts, [1,1,1])
    }

    func testInvalidCompletionOnRetryPreservesExactTypedReasonAndFrozenEntry() async throws {
        let rig = try await rig(), request = try await open(rig)
        rig.taskProbe.setAction { throw AtomicFileWriterError.directoryMissing(path: "injected") }
        _ = await rig.model.submitManualSession(request.id, form: ManualTestVault.form(yes: true), now: ManualTestVault.now)
        rig.taskProbe.setAction(nil)
        let pastNow = ManualTestVault.finish.addingTimeInterval(-1)
        let result = await rig.model.submitManualSession(request.id, form: ManualSessionFormState(), now: pastNow)
        XCTAssertEqual(result, .completionFailedAfterLog(sessionID: request.sessionID, error: .task(.invalidCompletionDate(
            reason: .future(field: "completed_at", value: ManualTestVault.finish, now: pastNow)))))
        XCTAssertEqual(rig.logProbe.counts, [1,1,1]); XCTAssertEqual(rig.taskProbe.counts, [1,1,0])
        let saved = try await logs(rig); XCTAssertEqual(saved.count, 1)
    }

    func testModifiedFrozenEntryAndDuplicateEntryRefuseRetryNoPhysicalAppend() async throws {
        let rig = try await rig(), request = try await open(rig)
        rig.taskProbe.setAction { throw AtomicFileWriterError.directoryMissing(path: "injected") }
        _ = await rig.model.submitManualSession(request.id, form: ManualTestVault.form(yes: true), now: ManualTestVault.now)
        rig.taskProbe.setAction(nil)
        let saved = try await logs(rig), original = try XCTUnwrap(saved.first)
        let day = root.appendingPathComponent("Logs/" + DailyLogDay.fileName(for: ManualTestVault.finish))
        for entries in [[original, original], []] {
            try Data(DailyLogCodec.encodeDay(sessions: entries, breaks: [], body: "external unchanged").utf8).write(to: day)
            let result = await rig.model.submitManualSession(request.id, form: ManualSessionFormState(), now: ManualTestVault.now)
            XCTAssertEqual(result, .completionFailedAfterLog(sessionID: request.sessionID,
                error: .refused(.persistedSessionChanged(id: request.sessionID))))
            XCTAssertEqual(rig.logProbe.counts, [1,1,1])
        }
    }

    func testOneSameUUIDChangedFrozenPayloadRefusesCompletionRetryPreservingExternalBytesAndAllPhysicalCounts() async throws {
        let rig = try await rig(), request = try await open(rig)
        let failure = AtomicFileWriterError.directoryMissing(path: "injected after log")
        rig.taskProbe.setAction { throw failure }
        let partial = await rig.model.submitManualSession(request.id, form: ManualTestVault.form(yes: true), now: ManualTestVault.now)
        XCTAssertEqual(partial, .completionFailedAfterLog(sessionID: request.sessionID, error: .task(.writeFailed(failure))))
        rig.taskProbe.setAction(nil)
        let before = try await logs(rig), original = try XCTUnwrap(before.first)
        XCTAssertEqual(before.count, 1)
        let changed = FocusSessionLog(sessionID: original.sessionID, taskID: original.taskID,
            startedAt: original.startedAt, endedAt: original.endedAt, focusedDuration: original.focusedDuration,
            pauseCount: original.pauseCount, pausedDuration: original.pausedDuration, focusRating: 5,
            energyRating: original.energyRating, taskCompleted: original.taskCompleted, notes: "External single-entry edit")
        XCTAssertEqual(changed.sessionID, request.sessionID); XCTAssertNotEqual(changed, original)
        let external = Data(DailyLogCodec.encodeDay(sessions: [changed], breaks: [], body: "\nExternal body survives\r\n").utf8)
        let day = root.appendingPathComponent("Logs/" + DailyLogDay.fileName(for: original.endedAt))
        try external.write(to: day)
        let taskBytes = try Data(contentsOf: taskFile), logCounts = rig.logProbe.counts, taskCounts = rig.taskProbe.counts
        XCTAssertEqual(logCounts, [1,1,1]); XCTAssertEqual(taskCounts, [1,1,0])
        let result = await rig.model.submitManualSession(request.id, form: ManualSessionFormState(), now: ManualTestVault.now)
        XCTAssertEqual(result, .completionFailedAfterLog(sessionID: request.sessionID,
            error: .refused(.persistedSessionChanged(id: request.sessionID))))
        XCTAssertEqual(try Data(contentsOf: day), external); XCTAssertEqual(try Data(contentsOf: taskFile), taskBytes)
        XCTAssertEqual(rig.logProbe.counts, logCounts); XCTAssertEqual(rig.taskProbe.counts, taskCounts)
        let current = try await logs(rig); XCTAssertEqual(current, [changed])
        XCTAssertTrue(rig.model.manualSessionLogSaved); XCTAssertEqual(rig.model.manualSessionRequest?.sessionID, request.sessionID)
    }

    func testValidationRefusalsAreZeroPhysicalWritesAndSameDayManualCountsForNextTimer() async throws {
        let rig = try await rig(), request = try await open(rig)
        let result = await rig.model.submitManualSession(request.id, form: ManualSessionFormState(), now: ManualTestVault.now)
        XCTAssertEqual(result, .validationFailed(.missing(field: .start)))
        XCTAssertEqual(rig.logProbe.counts, [0,0,0]); XCTAssertEqual(rig.taskProbe.counts, [0,0,0])
        var form = ManualTestVault.form(); form.start = ManualTestVault.now.addingTimeInterval(-150); form.finish = ManualTestVault.now
        _ = await rig.model.submitManualSession(request.id, form: form, now: ManualTestVault.now)
        let saved = try await XCTUnwrap(rig.model.dailyLogStore).sessions(for: rig.task.id, on: ManualTestVault.now)
        XCTAssertEqual(TimerDisplay.sessionNumber(fromSessions: saved), 2)
        _ = try await rig.model.startSession(taskID: rig.task.id)
        XCTAssertEqual(rig.model.lastSessionTargetID, rig.task.id)
        XCTAssertEqual(rig.logProbe.counts, [1,1,1])
    }

    func testCanceledRequestFollowedBySameUUIDVaultSwitchStaysStaleAndNeverWritesNewVault() async throws {
        let rig = try await rig(), request = try await open(rig)
        _ = rig.model.cancelManualSession(request.id)
        let other = root.appendingPathComponent("other")
        try ManualTestVault.copy(to: other)
        let seed = VaultStore(vaultURL: other); _ = await seed.load(); try await seed.create(rig.task)
        let change = await rig.model.setVaultPath(to: other); XCTAssertEqual(change, .changed)
        XCTAssertNotEqual(rig.model.taskWriteContext, request.context)
        let before = try ManualTestVault.bytes(other.appendingPathComponent("Logs"))
        let late = await rig.model.submitManualSession(request.id, form: ManualTestVault.form(yes: true), now: ManualTestVault.now)
        XCTAssertEqual(late, .refused(.staleRequest(id: request.id)))
        XCTAssertEqual(try ManualTestVault.bytes(other.appendingPathComponent("Logs")), before)
        XCTAssertEqual(rig.logProbe.counts, [0,0,0])
    }

    func testProductionRequestContextDecisionEqualUnequalReversedAndImmutable() throws {
        // CTX-1–CTX-4: production request-context validator unit evidence;
        // public guard/stale-token integration stays in the existing tests.
        // This does NOT manufacture or claim a live public generation switch.
        let first = try XCTUnwrap(UUID(uuidString: "61000000-0000-0000-0000-000000000101"))
        let second = try XCTUnwrap(UUID(uuidString: "61000000-0000-0000-0000-000000000102"))
        let id = try XCTUnwrap(UUID(uuidString: "61000000-0000-0000-0000-000000000103"))
        let session = try XCTUnwrap(UUID(uuidString: "61000000-0000-0000-0000-000000000104"))
        let target = try XCTUnwrap(UUID(uuidString: "61000000-0000-0000-0000-000000000105"))
        let request = ManualSessionRequest(id: id, sessionID: session, targetID: target,
            title: "Immutable context target", path: "Owner › Immutable context target", context: first, timeZone: .gmt)
        let original = request
        XCTAssertNil(request.contextRefusal(current: first))
        XCTAssertEqual(request.contextRefusal(current: second),
            ManualSessionRefusal.contextChanged(expected: first, current: second))
        XCTAssertEqual(request, original)
        let reversed = ManualSessionRequest(id: id, sessionID: session, targetID: target,
            title: request.title, path: request.path, context: second, timeZone: request.timeZone)
        let reversedOriginal = reversed
        XCTAssertNil(reversed.contextRefusal(current: second))
        XCTAssertEqual(reversed.contextRefusal(current: first),
            ManualSessionRefusal.contextChanged(expected: second, current: first))
        XCTAssertEqual(reversed, reversedOriginal); XCTAssertEqual(request, original)
    }
}
