import XCTest
@testable import FocusTracker

final class ManualSessionStoreTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    override func setUpWithError() throws { try ManualTestVault.copy(to: root) }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    private func store(_ probe: ManualWriteProbe) -> DailyLogStore {
        DailyLogStore(vaultURL: root, fileWriter: AtomicFileWriter(), manualWriteHook: { try probe.observe($0) }, onVaultWrite: { probe.sync() })
    }
    private func file(_ date: Date) -> URL { root.appendingPathComponent("Logs/" + DailyLogDay.fileName(for: date)) }

    func testIdenticalRequestIsOnePhysicalFsyncedTempPublicationAndIndependentSync() async throws {
        let log = try ManualTestVault.log(), probe = ManualWriteProbe(), store = store(ManualWriteProbe())
        _ = store // separate construction must not affect the observed actor
        let observed = self.store(probe)
        let first = try await observed.appendSessionIfAbsent(log, to: log.endedAt)
        let bytes = try Data(contentsOf: file(log.endedAt))
        let again = try await observed.appendSessionIfAbsent(log, to: log.endedAt)
        XCTAssertEqual(first, .appended); XCTAssertEqual(again, .alreadyPresent)
        XCTAssertEqual(probe.counts, [1,1,1]); XCTAssertEqual(probe.payloads, [bytes])
        for temp in probe.temps { XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path)) }
        XCTAssertEqual(try Data(contentsOf: file(log.endedAt)), bytes)
    }
    func testConcurrentStoreCallersSameUUIDAppendOnlyOnce() async throws {
        let log = try ManualTestVault.log(), probe = ManualWriteProbe(), observed = store(probe)
        async let a = observed.appendSessionIfAbsent(log, to: log.endedAt)
        async let b = observed.appendSessionIfAbsent(log, to: log.endedAt)
        let results = try await [a,b]
        XCTAssertEqual(results.filter { $0 == .appended }.count, 1)
        XCTAssertEqual(results.filter { $0 == .alreadyPresent }.count, 1)
        XCTAssertEqual(probe.counts, [1,1,1])
    }
    func testDistinctOverlappingUUIDsAreSeparateOrderedEntriesAndExactTargetCounts() async throws {
        let task = UUID(), other = UUID(), a = try ManualTestVault.log(task: task), b = try ManualTestVault.log(task: task)
        let c = try ManualTestVault.log(task: other), probe = ManualWriteProbe(), observed = store(probe)
        for log in [a,b,c] { _ = try await observed.appendSessionIfAbsent(log, to: log.endedAt) }
        let all = try await observed.readDay(for: a.endedAt), exact = try await observed.sessions(for: task, on: a.endedAt)
        XCTAssertEqual(all.sessions, [a,b,c]); XCTAssertEqual(exact, [a,b]); XCTAssertEqual(exact.reduce(0) { $0 + $1.focusedDuration }, 6)
        let today = try await observed.sessions(for: task, on: ManualTestVault.now)
        XCTAssertTrue(today.isEmpty); XCTAssertEqual(probe.counts, [3,3,3])
    }
    func testSameIDDifferentPayloadAndExternalDuplicateExactConflictsNoWrites() async throws {
        let log = try ManualTestVault.log(), probe = ManualWriteProbe(), observed = store(probe)
        _ = try await observed.appendSessionIfAbsent(log, to: log.endedAt)
        var form = ManualTestVault.form(); form.notes = "different"
        let conflict = try form.makeLog(sessionID: log.sessionID, taskID: log.taskID, now: ManualTestVault.now, timeZone: .current)
        let expected = DailyLogError.sessionIDConflict(sessionID: log.sessionID, day: file(log.endedAt).lastPathComponent)
        do { _ = try await observed.appendSessionIfAbsent(conflict, to: log.endedAt); XCTFail() }
        catch { XCTAssertEqual(error as? DailyLogError, expected) }
        try Data(DailyLogCodec.encodeDay(sessions: [log,log], breaks: [], body: "\nexternal").utf8).write(to: file(log.endedAt))
        let before = try Data(contentsOf: file(log.endedAt))
        do { _ = try await observed.appendSessionIfAbsent(log, to: log.endedAt); XCTFail() }
        catch { XCTAssertEqual(error as? DailyLogError, expected) }
        XCTAssertEqual(probe.counts, [1,1,1]); XCTAssertEqual(try Data(contentsOf: file(log.endedAt)), before)
    }
    func testExternalAppearedChangedDeletedConflictRetainsExternalBytesAndRetryFreshReads() async throws {
        let log = try ManualTestVault.log(), probe = ManualWriteProbe(), observed = store(probe), url = file(ManualTestVault.finish)
        let external = Data(DailyLogCodec.encodeDay(sessions: [], breaks: [], body: "\nExternal body\r\n").utf8)
        probe.setAction { try external.write(to: url) }
        do { _ = try await observed.appendSessionIfAbsent(log, to: log.endedAt); XCTFail() }
        catch { XCTAssertEqual(error as? DailyLogError, .dayChangedExternally(day: url.lastPathComponent)) }
        XCTAssertEqual(try Data(contentsOf: url), external); XCTAssertEqual(probe.counts, [1,1,0])
        probe.setAction { try FileManager.default.removeItem(at: url) }
        do { _ = try await observed.appendSessionIfAbsent(log, to: log.endedAt); XCTFail() }
        catch { XCTAssertEqual(error as? DailyLogError, .dayChangedExternally(day: url.lastPathComponent)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        probe.setAction(nil)
        try external.write(to: url)
        let result = try await observed.appendSessionIfAbsent(log, to: log.endedAt)
        XCTAssertEqual(result, .appended)
        let parsed = try DailyLogCodec.parseDay(String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(parsed.log.sessions, [log]); XCTAssertEqual(parsed.body, "\nExternal body\r\n")
        XCTAssertEqual(probe.counts, [3,3,1])
    }
    func testMalformedUnknownKeyNonUTF8AndDirectoryAreNeverNormalizedToEmpty() async throws {
        let log = try ManualTestVault.log(), probe = ManualWriteProbe(), observed = store(probe), url = file(ManualTestVault.finish)
        for (data, expected) in [(Data("---\nunknown: 1\n---\n".utf8), DailyLogError.unknownKeys(["unknown"])),
                                  (Data([0xff]), .nonUTF8Encoded(url.lastPathComponent))] {
            try data.write(to: url)
            do { _ = try await observed.appendSessionIfAbsent(log, to: log.endedAt); XCTFail() }
            catch { XCTAssertEqual(error as? DailyLogError, expected) }
            XCTAssertEqual(try Data(contentsOf: url), data)
        }
        try FileManager.default.removeItem(at: url); try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        do { _ = try await observed.appendSessionIfAbsent(log, to: log.endedAt); XCTFail() }
        catch { XCTAssertEqual(error as? DailyLogError, .dayPathIsADirectory(url.path)) }
        XCTAssertEqual(probe.counts, [0,0,0])
    }
    func testPhysicalWriteFailureCleansTempAndRetrySameUUIDOnlyOnePublication() async throws {
        let log = try ManualTestVault.log(), probe = ManualWriteProbe(), observed = store(probe)
        let failure = AtomicFileWriterError.posixError(code: .EIO, operation: "manual-test", path: "temp")
        probe.setAction { throw failure }
        do { _ = try await observed.appendSessionIfAbsent(log, to: log.endedAt); XCTFail() }
        catch { XCTAssertEqual(error as? DailyLogError, .writeFailed(failure)) }
        XCTAssertEqual(probe.counts, [1,1,0]); XCTAssertFalse(FileManager.default.fileExists(atPath: file(log.endedAt).path))
        for temp in probe.temps { XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path)) }
        probe.setAction(nil)
        _ = try await observed.appendSessionIfAbsent(log, to: log.endedAt)
        XCTAssertEqual(probe.counts, [2,2,1])
        let day = try await observed.readDay(for: log.endedAt); XCTAssertEqual(day.sessions, [log])
    }
    func testMissingRootNeverRecreatedAndPersistedSessionReadbackNeverReappends() async throws {
        let log = try ManualTestVault.log(), observed = store(ManualWriteProbe())
        _ = try await observed.appendSessionIfAbsent(log, to: log.endedAt)
        let found = try await observed.containsExactSession(log, on: log.endedAt); XCTAssertTrue(found)
        try FileManager.default.removeItem(at: file(log.endedAt))
        let absent = try await observed.containsExactSession(log, on: log.endedAt); XCTAssertFalse(absent)
        try FileManager.default.removeItem(at: root)
        do { _ = try await observed.appendSessionIfAbsent(log, to: log.endedAt); XCTFail() }
        catch { XCTAssertEqual(error as? DailyLogError, .writeFailed(.directoryMissing(path: root.path))) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        try ManualTestVault.copy(to: root) // teardown still removes only a TEMP fixture copy
    }
    func testEndDayIncludingExactMidnightAndCrossMidnightNeverSplit() async throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .current
        let finish = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 2, day: 29, hour: 0, minute: 0, second: 0)))
        var form = ManualTestVault.form(); form.start = finish.addingTimeInterval(-90); form.finish = finish
        let log = try form.makeLog(sessionID: UUID(), taskID: UUID(), now: ManualTestVault.now, timeZone: .current)
        let before = try ManualTestVault.bytes(root.appendingPathComponent("Logs")), observed = store(ManualWriteProbe())
        _ = try await observed.appendSessionIfAbsent(log, to: log.endedAt)
        let after = try ManualTestVault.bytes(root.appendingPathComponent("Logs"))
        XCTAssertEqual(Set(after.keys).subtracting(before.keys), ["2024-02-29.md"])
        let previous = try await observed.sessions(for: log.taskID, on: finish.addingTimeInterval(-1)); XCTAssertTrue(previous.isEmpty)
        let ended = try await observed.sessions(for: log.taskID, on: finish); XCTAssertEqual(ended, [log])
        XCTAssertEqual(log.focusedDuration, 2)
    }

    func testExternalDirectoryReplacingDayAtPublicationIsTypedConflictAndNeverOverwritten() async throws {
        let log = try ManualTestVault.log(), probe = ManualWriteProbe(), observed = store(probe), url = file(ManualTestVault.finish)
        probe.setAction { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }
        do { _ = try await observed.appendSessionIfAbsent(log, to: log.endedAt); XCTFail() }
        catch { XCTAssertEqual(error as? DailyLogError, .dayChangedExternally(day: url.lastPathComponent)) }
        var directory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path, isDirectory: &directory)); XCTAssertTrue(directory.boolValue)
        XCTAssertEqual(probe.counts, [1,1,0])
        for temp in probe.temps { XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path)) }
    }

    func testMalformedAndUnreadableManualDayRetainExactTypedErrorsAndBytes() async throws {
        let log = try ManualTestVault.log(), probe = ManualWriteProbe(), observed = store(probe), url = file(ManualTestVault.finish)
        let malformed = Data("not frontmatter\n".utf8)
        try malformed.write(to: url)
        do { _ = try await observed.appendSessionIfAbsent(log, to: log.endedAt); XCTFail() }
        catch { XCTAssertEqual(error as? DailyLogError, .malformedFrontmatter(.missingOpeningDelimiter)) }
        XCTAssertEqual(try Data(contentsOf: url), malformed)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        let reason: String
        do { _ = try Data(contentsOf: url); XCTFail("TEMP file should be unreadable"); reason = "unexpected read" }
        catch {
            let underlying = error as NSError
            reason = "\(underlying.domain)(\(underlying.code)): \(underlying.localizedDescription)"
        }
        do { _ = try await observed.appendSessionIfAbsent(log, to: log.endedAt); XCTFail() }
        catch { XCTAssertEqual(error as? DailyLogError, .unreadableFile(fileName: url.lastPathComponent, reason: reason)) }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        XCTAssertEqual(try Data(contentsOf: url), malformed); XCTAssertEqual(probe.counts, [0,0,0])
    }

    func testExistingFixtureSessionsBreaksBodyAndUnrelatedDaysRemainUnchanged() async throws {
        let date = try XCTUnwrap(DailyLogDay.date(fromTimestamp: "2026-09-04T12:00:00")), probe = ManualWriteProbe(), observed = store(probe)
        let before = try await observed.readDay(for: date), beforeText = try String(contentsOf: file(date), encoding: .utf8)
        let body = try DailyLogCodec.parseDay(beforeText).body
        let other = root.appendingPathComponent("Unrelated.bin"), unrelated = Data([0,1,2,255])
        try unrelated.write(to: other)
        var form = ManualTestVault.form(); form.finish = date; form.start = date.addingTimeInterval(-150)
        let log = try form.makeLog(sessionID: UUID(), taskID: UUID(), now: ManualTestVault.now, timeZone: .current)
        _ = try await observed.appendSessionIfAbsent(log, to: date)
        let after = try await observed.readDay(for: date)
        XCTAssertFalse(before.sessions.isEmpty); XCTAssertFalse(before.breaks.isEmpty)
        XCTAssertEqual(after.sessions, before.sessions + [log]); XCTAssertEqual(after.breaks, before.breaks)
        XCTAssertEqual(try DailyLogCodec.parseDay(String(contentsOf: file(date), encoding: .utf8)).body, body)
        XCTAssertEqual(try Data(contentsOf: other), unrelated); XCTAssertEqual(probe.counts, [1,1,1])
    }

    func testExistingDayPrepublicationValidExternalSessionSurvivesConflictAndSameUUIDRetryWithCountsTotalsBodyAndPhysicalEvidence() async throws {
        let target = UUID(), requested = try ManualTestVault.log(task: target)
        var baseForm = ManualTestVault.form(); baseForm.start = requested.endedAt.addingTimeInterval(-120)
        var externalForm = ManualTestVault.form(); externalForm.start = requested.endedAt.addingTimeInterval(-90)
        externalForm.notes = "Valid external entry"
        let base = try baseForm.makeLog(sessionID: UUID(), taskID: target, now: ManualTestVault.now, timeZone: .current)
        let added = try externalForm.makeLog(sessionID: UUID(), taskID: target, now: ManualTestVault.now, timeZone: .current)
        let url = file(requested.endedAt), body = "\nExternally retained body\r\n"
        let initial = Data(DailyLogCodec.encodeDay(sessions: [base], breaks: [], body: "\nOriginal body\n").utf8)
        let external = Data(DailyLogCodec.encodeDay(sessions: [base,added], breaks: [], body: body).utf8)
        try initial.write(to: url)
        let taskBytes = try ManualTestVault.bytes(root.appendingPathComponent("Tasks"))
        let probe = ManualWriteProbe(), observed = store(probe)
        probe.setAction { try external.write(to: url, options: .atomic) }
        do { _ = try await observed.appendSessionIfAbsent(requested, to: requested.endedAt); XCTFail() }
        catch { XCTAssertEqual(error as? DailyLogError, .dayChangedExternally(day: url.lastPathComponent)) }
        XCTAssertEqual(try Data(contentsOf: url), external); XCTAssertEqual(probe.counts, [1,1,0])
        let refusedPayload = try DailyLogCodec.parseDay(String(decoding: try XCTUnwrap(probe.payloads.first), as: UTF8.self))
        XCTAssertEqual(refusedPayload.log.sessions, [base,requested], "actual fsynced refused temp predates the external addition")
        probe.setAction(nil)
        let result = try await observed.appendSessionIfAbsent(requested, to: requested.endedAt)
        XCTAssertEqual(result, .appended); XCTAssertEqual(probe.counts, [2,2,1])
        let parsed = try DailyLogCodec.parseDay(String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(parsed.log.sessions, [base,added,requested]); XCTAssertEqual(parsed.body, body)
        let exact = try await observed.sessions(for: target, on: requested.endedAt)
        XCTAssertEqual(exact.count, 3); XCTAssertEqual(exact.reduce(0) { $0 + $1.focusedDuration }, 7)
        XCTAssertEqual(exact.filter { $0.sessionID == requested.sessionID }, [requested])
        XCTAssertEqual(probe.payloads.last, try Data(contentsOf: url))
        XCTAssertEqual(try ManualTestVault.bytes(root.appendingPathComponent("Tasks")), taskBytes)
        for temp in probe.temps { XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path)) }
    }

    @MainActor
    func testNormalDailyLogCodecAndFreshStoreCrossDSTReadbackPreservesAbsoluteEndpointsAndElapsedMinutes() async throws {
        // Process-local TZ only, never host timezone/defaults. The test scheme is
        // serialized; restore Foundation's process cache even on thrown failure.
        let previousTZ = ProcessInfo.processInfo.environment["TZ"], previousZone = TimeZone.current
        defer {
            if let previousTZ { XCTAssertEqual(setenv("TZ", previousTZ, 1), 0) }
            else { XCTAssertEqual(unsetenv("TZ"), 0) }
            tzset(); NSTimeZone.resetSystemTimeZone()
            XCTAssertEqual(TimeZone.current, previousZone)
        }
        XCTAssertEqual(setenv("TZ", "America/New_York", 1), 0)
        tzset(); NSTimeZone.resetSystemTimeZone()
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        XCTAssertEqual(TimeZone.current, zone); XCTAssertEqual(Calendar.current.timeZone, zone)
        for (startText, finishText, minutes, day) in [
            ("2026-11-01T04:30:47Z", "2026-11-01T07:30:47Z", 180, "2026-11-01.md"),
            ("2026-03-08T06:30:47Z", "2026-03-08T07:30:47Z", 60, "2026-03-08.md")] {
            let start = try XCTUnwrap(CompletionInstant.date(from: startText)), finish = try XCTUnwrap(CompletionInstant.date(from: finishText))
            var form = ManualTestVault.form(); form.start = start; form.finish = finish
            let value = try form.makeLog(sessionID: UUID(), taskID: UUID(), now: ManualTestVault.now, timeZone: zone, currentTimeZone: zone)
            let encoded = DailyLogCodec.encodeDay(sessions: [value], breaks: [], body: "\nDST body\r\n")
            let decoded = try XCTUnwrap(DailyLogCodec.parseDay(encoded).log.sessions.first)
            XCTAssertEqual(decoded, value); XCTAssertEqual(decoded.startedAt, start); XCTAssertEqual(decoded.endedAt, finish)
            XCTAssertEqual(decoded.endedAt.timeIntervalSince(decoded.startedAt), Double(minutes * 60)); XCTAssertEqual(decoded.focusedDuration, minutes)
            let probe = ManualWriteProbe(), observed = store(probe)
            let result = try await observed.appendSessionIfAbsent(value, to: finish)
            XCTAssertEqual(result, .appended); XCTAssertEqual(file(finish).lastPathComponent, day)
            let fresh = DailyLogStore(vaultURL: root)
            let persisted = try await fresh.readDay(for: finish)
            XCTAssertEqual(persisted.sessions, [value])
            let saved = try XCTUnwrap(persisted.sessions.first)
            XCTAssertEqual(saved.startedAt, start); XCTAssertEqual(saved.endedAt, finish)
            XCTAssertEqual(saved.endedAt.timeIntervalSince(saved.startedAt), Double(minutes * 60))
            XCTAssertEqual(saved.focusedDuration, minutes); XCTAssertEqual(saved.pausedDuration, 0); XCTAssertEqual(saved.pauseCount, 0)
            XCTAssertEqual(probe.counts, [1,1,1]); XCTAssertEqual(probe.payloads, [try Data(contentsOf: file(finish))])
        }
    }
}
