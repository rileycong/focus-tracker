import XCTest
import AppKit
@testable import FocusTracker

@MainActor
final class BreakExpiryAcknowledgmentTests: XCTestCase {
    final class Clock: FocusSessionClock, @unchecked Sendable {
        var monotonicSeconds: TimeInterval = 0
        var wallClockNow = Date(timeIntervalSince1970: 1_800_000_000)
        func advance(_ seconds: TimeInterval) {
            monotonicSeconds += seconds
            wallClockNow = wallClockNow.addingTimeInterval(seconds)
        }
    }
    final class Player: ExpiryAlarmPlaying {
        var plays = 0
        var stops = 0
        func play() throws { plays += 1 }
        func stop() { stops += 1 }
    }
    final class Focus { var active = true }
    final class Actions: ExpiryAlarmActionScheduling {
        var pending: [@MainActor @Sendable () async -> Void] = []
        var count = 0
        func schedule(_ action: @escaping @MainActor @Sendable () async -> Void) {
            count += 1
            pending.append(action)
        }
        func drain() async {
            let actions = pending
            pending = []
            for action in actions { await action() }
        }
    }
    final class Ticks: ActiveSessionTickScheduler, @unchecked Sendable {
        func schedule(after interval: TimeInterval, _ tick: @escaping @Sendable () -> Void) {}
        func cancel() {}
    }
    struct Rig {
        let model: AppModel
        let clock: Clock
        let player: Player
        let cadence: ManualAlarmCadence
        let focus: Focus
        let actions: Actions
        let alarm: ExpiryAlarmController
        let vault: URL
        let target: UUID
    }
    private var root: URL?
    private var suite: String?
    private var alarm: ExpiryAlarmController?
    override func tearDownWithError() throws {
        alarm?.stop()
        alarm = nil
        if let suite { UserDefaults().removePersistentDomain(forName: suite) }
        if let root { try FileManager.default.removeItem(at: root) }
    }
    private func rig() async throws -> Rig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/sample-vault")
        let vault = root.appendingPathComponent("vault")
        try FileManager.default.copyItem(at: fixture, to: vault)
        let suite = "BreakExpiryAcknowledgmentTests.\(UUID().uuidString)"
        self.suite = suite
        var settings = try AppSettings(suiteName: suite)
        settings.vaultPath = vault.path
        settings.vaultSyncEnabled = false
        let clock = Clock(), player = Player(), cadence = ManualAlarmCadence()
        let focus = Focus(), actions = Actions()
        let alarm = ExpiryAlarmController(player: player, fallbackBeep: {},
                                         isAppActive: { focus.active }, cadence: cadence)
        self.alarm = alarm
        let model = AppModel(settings: settings,
                             persistenceDirectory: root.appendingPathComponent("recovery"),
                             scheduler: Ticks(), sessionClock: clock, expiryAlarm: alarm,
                             expiryAlarmActionScheduler: actions)
        await model.bootstrap()
        let task = try XCTUnwrap(model.tasks.first { $0.status == .inProgress })
        _ = try await model.startSession(taskID: task.id, duration: 60)
        clock.advance(60)
        _ = try model.endSession()
        var form = EndOfSessionFormState()
        form.completedChoice = .no
        form.focusRating = 3
        form.energyRating = 3
        let submission = try await model.submitEndOfSession(form)
        XCTAssertEqual(submission, .success)
        return Rig(model: model, clock: clock, player: player, cadence: cadence,
                   focus: focus, actions: actions, alarm: alarm, vault: vault, target: task.id)
    }
    private func breaks(_ r: Rig, endingAt date: Date? = nil) async throws -> [BreakLog] {
        try await DailyLogStore(vaultURL: r.vault).readDay(for: date ?? r.clock.wallClockNow).breaks
    }
    private func matrix(mini: Bool, active: Bool) async throws {
        let r = try await rig()
        try r.model.takeBreak(duration: 60)
        r.focus.active = active
        if mini { r.model.collapseToMiniBreak() }
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        XCTAssertEqual(r.player.plays, 0)
        r.clock.advance(60)
        for _ in 0..<3 { r.model.evaluateBreakExpiry() }
        XCTAssertEqual(r.alarm.activePolicy, .explicitAcknowledgment)
        XCTAssertEqual(r.player.plays, 1)
        XCTAssertEqual(r.cadence.intervals, [1])
        XCTAssertEqual(r.cadence.activeCount, 1)
        for _ in 0..<3 {
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
            r.alarm.onFocusBack?() // defense-in-depth against a stray delivery
        }
        await r.actions.drain()
        XCTAssertEqual(r.actions.count, 0)
        XCTAssertEqual(r.model.appPhase, .breakActive)
        XCTAssertTrue(r.model.isExpiryAlarmActive)
        XCTAssertTrue(r.model.isBreakActive)
        XCTAssertEqual(r.model.isMiniBreakActive, mini)
        let before = try await breaks(r)
        XCTAssertEqual(before, [])
        for _ in 0..<3 {
            r.model.collapseToMiniBreak()
            r.model.evaluateBreakExpiry()
            r.model.restoreFromMiniBreak()
            r.model.evaluateBreakExpiry()
        }
        if mini { r.model.collapseToMiniBreak() }
        r.cadence.fire()
        r.cadence.fire()
        XCTAssertEqual(r.player.plays, 3)
        XCTAssertEqual(r.cadence.intervals, [1])
        r.clock.advance(100_000)
        let one = Task { @MainActor in await r.model.endBreak() }
        let two = Task { @MainActor in await r.model.endBreak() }
        let outcomes = await [one.value, two.value]
        XCTAssertEqual(outcomes.compactMap { $0 }.count, 1)
        guard case .logged(let log) = outcomes.compactMap({ $0 }).first else {
            return XCTFail("expected exactly one logged outcome: \(outcomes)")
        }
        XCTAssertEqual(log.duration, 1)
        XCTAssertEqual(log.endedAt.timeIntervalSince(log.startedAt), 60)
        let parsed = try await breaks(r, endingAt: log.endedAt)
        XCTAssertEqual(parsed, [log])
        XCTAssertFalse(r.model.isExpiryAlarmActive)
        XCTAssertFalse(r.model.isMiniBreakActive)
        XCTAssertFalse(r.model.isBreakActive)
        XCTAssertFalse(r.model.isSessionActive)
        XCTAssertEqual(r.model.appPhase, .sessionStart)
        XCTAssertEqual(r.model.lastSessionTargetID, r.target)
        r.cadence.fire()
        XCTAssertEqual(r.player.plays, 3)
        XCTAssertEqual(r.player.stops, 1)
        XCTAssertEqual(r.cadence.cancelCount, 1)
        let duplicate = await r.model.endBreak()
        XCTAssertNil(duplicate)
    }
    func testFullFocused() async throws { try await matrix(mini: false, active: true) }
    func testFullBackground() async throws { try await matrix(mini: false, active: false) }
    func testMiniFocused() async throws { try await matrix(mini: true, active: true) }
    func testMiniBackground() async throws { try await matrix(mini: true, active: false) }

    func testSwapsBeforeAtAndAfterTrueExpiryShareOneCadence() async throws {
        let r = try await rig()
        try r.model.takeBreak(duration: 60)
        r.clock.advance(59.5)
        r.model.collapseToMiniBreak()
        r.model.evaluateBreakExpiry()
        r.model.restoreFromMiniBreak()
        r.model.evaluateBreakExpiry()
        XCTAssertEqual(r.player.plays, 0)
        XCTAssertEqual(r.cadence.intervals, [])
        r.clock.advance(0.5)
        r.model.collapseToMiniBreak()
        r.model.evaluateBreakExpiry()
        r.model.restoreFromMiniBreak()
        r.model.evaluateBreakExpiry()
        r.model.collapseToMiniBreak()
        r.clock.advance(500)
        r.model.evaluateBreakExpiry()
        XCTAssertEqual(r.player.plays, 1)
        XCTAssertEqual(r.cadence.intervals, [1])
        XCTAssertEqual(r.cadence.activeCount, 1)
        let before = try await breaks(r)
        XCTAssertEqual(before, [])
        _ = await r.model.endBreak()
        r.cadence.fire()
        XCTAssertEqual(r.player.plays, 1)
    }

    func testFlooredZeroEarlyEndAndAckBeforeWatchNeverStartAudio() async throws {
        let r = try await rig()
        for elapsed in [59.5, 60.0] {
            try r.model.takeBreak(duration: 60)
            r.clock.advance(elapsed)
            XCTAssertEqual(r.model.breakRemainingSeconds, 0)
            XCTAssertEqual(r.model.isBreakExpired, elapsed == 60)
            if elapsed < 60 { r.model.evaluateBreakExpiry() }
            let outcome = await r.model.endBreak()
            guard case .logged(let log) = outcome else { return XCTFail("expected logged") }
            XCTAssertEqual(log.duration, 1)
            r.model.evaluateBreakExpiry()
        }
        XCTAssertEqual(r.player.plays, 0)
        XCTAssertEqual(r.cadence.intervals, [])
    }

    func testQuitCleanupDoesNotLogOrRouteAndFreshBreakThenSessionUsesDefaultPolicy() async throws {
        let r = try await rig()
        try r.model.takeBreak(duration: 60)
        r.model.collapseToMiniBreak()
        r.clock.advance(60)
        r.model.evaluateBreakExpiry()
        let delegate = FocusTrackerAppDelegate()
        var order: [String] = []
        delegate.alarmCleanup = { r.model.stopExpiryAlarmForTermination(); order.append("alarm") }
        delegate.snapshotSave = { order.append("snapshot") }
        delegate.terminationFlush = { order.append("flush") }
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        XCTAssertEqual(order, ["alarm", "snapshot", "flush"])
        XCTAssertFalse(r.model.isExpiryAlarmActive)
        XCTAssertTrue(r.model.isBreakActive)
        XCTAssertTrue(r.model.isMiniBreakActive)
        XCTAssertEqual(r.model.appPhase, .breakActive)
        let before = try await breaks(r)
        XCTAssertEqual(before, [])
        r.model.evaluateBreakExpiry()
        r.cadence.fire()
        XCTAssertEqual(r.player.plays, 1)
        // Simulate a fresh lifecycle after explicit end (quit itself logs nothing).
        _ = await r.model.endBreak()
        try r.model.takeBreak(duration: 60)
        XCTAssertFalse(r.model.isMiniBreakActive)
        r.clock.advance(60)
        r.model.evaluateBreakExpiry()
        r.cadence.fire(0)
        XCTAssertEqual(r.player.plays, 2)
        XCTAssertEqual(r.alarm.activePolicy, .explicitAcknowledgment)
        _ = await r.model.endBreak()
        _ = try await r.model.startSession(taskID: r.target, duration: 60)
        r.focus.active = false
        r.clock.advance(60)
        r.model.evaluateSessionExpiry()
        XCTAssertEqual(r.alarm.activePolicy, .onFocusBack)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        XCTAssertFalse(r.model.isExpiryAlarmActive)
        guard case .endingSession = r.model.appPhase else { return XCTFail("session must auto-end") }
        XCTAssertEqual(r.actions.count, 0)
    }

    func testMidnightDelayedAckUsesExpiryEndDayNotAcknowledgmentDay() async throws {
        let r = try await rig()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: r.clock.wallClockNow)
        r.clock.wallClockNow = today.addingTimeInterval(23 * 3600 + 58 * 60)
        try r.model.takeBreak(duration: 60)
        let expiry = r.clock.wallClockNow.addingTimeInterval(60)
        r.clock.advance(60)
        r.model.evaluateBreakExpiry()
        r.clock.advance(5 * 3600)
        let outcome = await r.model.endBreak()
        guard case .logged(let log) = outcome else { return XCTFail("expected logged") }
        XCTAssertEqual(log.endedAt, expiry)
        XCTAssertEqual(log.duration, 1)
        let originalDay = try await breaks(r, endingAt: expiry)
        let acknowledgmentDay = try await breaks(r)
        XCTAssertEqual(originalDay, [log])
        XCTAssertEqual(acknowledgmentDay, [])
    }

    func testAppendFailureStopsCadenceAndPreservesTypedWarning() async throws {
        let r = try await rig()
        try r.model.takeBreak(duration: 60)
        r.clock.advance(600)
        r.model.evaluateBreakExpiry()
        let logs = r.vault.appendingPathComponent("Logs")
        try FileManager.default.removeItem(at: logs)
        try Data("blocked".utf8).write(to: logs)
        let outcome = await r.model.endBreak()
        guard case .logFailed(let log, let error) = outcome,
              case .directoryCreationFailed(let path, let reason) = error else {
            return XCTFail("expected typed directoryCreationFailed: \(String(describing: outcome))")
        }
        let expectedPath = r.vault.appendingPathComponent("Logs", isDirectory: true).path(percentEncoded: false)
        XCTAssertEqual(error, .directoryCreationFailed(path: expectedPath, reason: reason))
        XCTAssertEqual(path, expectedPath)
        XCTAssertEqual(log.duration, 1)
        XCTAssertEqual(r.model.pendingBreakLogWarning, error.description)
        XCTAssertEqual(r.model.appPhase, .sessionStart)
        XCTAssertFalse(r.model.isExpiryAlarmActive)
        r.cadence.fire()
        XCTAssertEqual(r.player.plays, 1)
        XCTAssertEqual(r.player.stops, 1)
        XCTAssertEqual(r.cadence.cancelCount, 1)
    }
}
