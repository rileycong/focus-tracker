import XCTest
import AppKit
@testable import FocusTracker

/// Tests for the #33 `ExpiryAlarmController` state machine (issue #33): the
/// alarm state transitions (start → alarming with an immediate beep;
/// idempotent start; stop → silenced, timer invalidated, observer removed),
/// the focus-back watch (didBecomeActive while alarming → stop + exactly
/// one focus-back delivery; ignored when not alarming), and the callback
/// surface that drives `AppModel.isExpiryAlarmActive`. AppKit is never
/// touched: the beep is a counting closure and the focus-back signal is
/// posted by the tests themselves (selector-based observers deliver
/// synchronously on the posting thread — deterministic, no run-loop spins).
@MainActor
final class ExpiryAlarmControllerTests: XCTestCase {

    // MARK: - Test doubles

    private final class BeepCounter {
        var count = 0
    }

    private final class PlayerSpy: ExpiryAlarmPlaying {
        var playCount = 0
        var stopCount = 0
        var shouldFail = false

        func play() throws {
            playCount += 1
            if shouldFail { throw ExpiryAlarmPlayerError.playbackFailed }
        }

        func stop() { stopCount += 1 }
    }

    /// Records `onStateChange` deliveries in order.
    private final class StateLog {
        private(set) var values: [Bool] = []
        func record(_ value: Bool) { values.append(value) }
    }

    // MARK: - Fixture access

    private var beeps: BeepCounter!
    private var player: PlayerSpy!
    private var stateLog: StateLog!
    private var focusBackCount = 0
    private var controller: ExpiryAlarmController!
    private var cadence: ManualAlarmCadence!

    override func tearDownWithError() throws {
        // No armed alarm may outlive a test (the deinit safety net would
        // catch it, but an explicit stop keeps the run loop clean).
        controller?.stop()
        controller = nil
        try super.tearDownWithError()
    }

    private func makeController() -> ExpiryAlarmController {
        let counter = BeepCounter()
        let player = PlayerSpy()
        let log = StateLog()
        beeps = counter
        self.player = player
        stateLog = log
        focusBackCount = 0
        let cadence = ManualAlarmCadence()
        self.cadence = cadence
        let alarm = ExpiryAlarmController(
            player: player,
            fallbackBeep: { counter.count += 1 },
            isAppActive: { false }, cadence: cadence)
        alarm.onStateChange = { log.record($0) }
        alarm.onFocusBack = { [weak self] in self?.focusBackCount += 1 }
        controller = alarm
        return alarm
    }

    private func postDidBecomeActive() {
        NotificationCenter.default.post(
            name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    // MARK: - Start

    func testStartActivatesAlarmAndBeepsImmediately() {
        let alarm = makeController()
        XCTAssertFalse(alarm.isAlarming)
        XCTAssertEqual(player.playCount, 0)

        alarm.start()

        XCTAssertTrue(alarm.isAlarming, "start → alarming")
        XCTAssertEqual(player.playCount, 1, "the first media beep is immediate")
        XCTAssertEqual(beeps.count, 0, "successful media playback needs no fallback")
        XCTAssertEqual(stateLog.values, [true], "shake flag on")
        XCTAssertEqual(cadence.intervals, [1.0])
        XCTAssertEqual(cadence.activeCount, 1)
    }

    func testStartIsIdempotentWhileAlarming() {
        let alarm = makeController()
        alarm.start()
        alarm.start()
        alarm.start()

        XCTAssertTrue(alarm.isAlarming)
        XCTAssertEqual(player.playCount, 1, "no beep restarts on repeated starts")
        XCTAssertEqual(stateLog.values, [true], "no repeated state flips")
    }

    // MARK: - Stop

    func testStopDeactivatesAndSilencesFocusBack() {
        let alarm = makeController()
        alarm.start()
        alarm.stop()

        XCTAssertFalse(alarm.isAlarming, "stop → not alarming")
        XCTAssertEqual(stateLog.values, [true, false], "shake flag off")
        XCTAssertEqual(player.playCount, 1, "stop invalidates the beep timer")
        XCTAssertEqual(player.stopCount, 1, "stop silences the retained player")
        // The observer is removed on stop: a later activation is ignored.
        postDidBecomeActive()
        XCTAssertEqual(focusBackCount, 0, "no focus-back after stop")
        XCTAssertEqual(player.playCount, 1, "no beep from the ignored activation")
    }

    func testStopIsIdempotentWhenNotAlarming() {
        let alarm = makeController()
        alarm.stop()
        alarm.start()
        alarm.stop()
        alarm.stop()

        XCTAssertFalse(alarm.isAlarming)
        XCTAssertEqual(stateLog.values, [true, false], "exactly one flip pair")
    }

    func testDeinitStopsOwnedPlayer() {
        let player = PlayerSpy()
        let cadence = ManualAlarmCadence()
        weak var weakAlarm: ExpiryAlarmController?
        autoreleasepool {
            var alarm: ExpiryAlarmController? = ExpiryAlarmController(
                player: player, fallbackBeep: {}, isAppActive: { false }, cadence: cadence)
            weakAlarm = alarm
            alarm?.start()
            alarm = nil
        }

        XCTAssertNil(weakAlarm, "timer and observer must not retain the controller")
        XCTAssertEqual(player.stopCount, 1, "deinit explicitly silences playback")
        XCTAssertEqual(cadence.cancelCount, 1)
        cadence.fire()
        postDidBecomeActive()
        XCTAssertEqual(player.playCount, 1)
    }

    // MARK: - Focus back

    func testFocusBackWhileAlarmingStopsAndDeliversFocusBackOnce() {
        let alarm = makeController()
        alarm.start()
        player.playCount = 0  // isolate the post-start window

        postDidBecomeActive()

        XCTAssertFalse(alarm.isAlarming, "focus-back stops the alarm")
        XCTAssertEqual(stateLog.values, [true, false], "shake flag off")
        XCTAssertEqual(focusBackCount, 1, "exactly one focus-back delivery")
        XCTAssertEqual(player.playCount, 0, "no further beeps after focus-back")

        // A second activation (no new alarm) delivers nothing.
        postDidBecomeActive()
        XCTAssertEqual(focusBackCount, 1)
    }

    func testFocusBackIgnoredWhenNotAlarming() {
        let alarm = makeController()
        postDidBecomeActive()

        XCTAssertFalse(alarm.isAlarming)
        XCTAssertEqual(focusBackCount, 0, "no alarm → no focus-back signal")
        XCTAssertEqual(stateLog.values, [])
    }

    func testPlaybackFailureFallsBackOnEveryCadencePulse() {
        let alarm = makeController()
        player.shouldFail = true

        alarm.start(policy: .explicitAcknowledgment)
        postDidBecomeActive()
        cadence.fire()

        XCTAssertEqual(player.playCount, 2, "immediate + one deterministic repeat")
        XCTAssertEqual(beeps.count, 2, "every failed media play uses system fallback")
        XCTAssertTrue(alarm.isAlarming)
        XCTAssertEqual(alarm.activePolicy, .explicitAcknowledgment)
        XCTAssertEqual(focusBackCount, 0)
        alarm.stop()
        cadence.fire()
        XCTAssertEqual(player.playCount, 2)
        XCTAssertEqual(beeps.count, 2)
    }

    func testSuccessfulCadenceRepeatReusesPlayerWithoutFallback() {
        let alarm = makeController()
        alarm.start()

        cadence.fire()
        cadence.fire()

        XCTAssertEqual(player.playCount, 3, "immediate + two repeats")
        XCTAssertEqual(beeps.count, 0)
    }

    func testExplicitPolicyIgnoresActivationAndCannotBeReplacedWhileActive() {
        let alarm = makeController()
        alarm.start(policy: .explicitAcknowledgment)
        alarm.start()
        postDidBecomeActive()
        postDidBecomeActive()
        cadence.fire()
        cadence.fire()
        XCTAssertEqual(alarm.activePolicy, .explicitAcknowledgment)
        XCTAssertTrue(alarm.isAlarming)
        XCTAssertEqual(player.playCount, 3)
        XCTAssertEqual(player.stopCount, 0)
        XCTAssertEqual(focusBackCount, 0)
        XCTAssertEqual(cadence.intervals, [1])
        XCTAssertEqual(cadence.activeCount, 1)
        XCTAssertEqual(stateLog.values, [true])
        alarm.stop()
        XCTAssertNil(alarm.activePolicy)
        XCTAssertEqual(cadence.cancelCount, 1)
        XCTAssertEqual(cadence.activeCount, 0)
        cadence.fire()
        XCTAssertEqual(player.playCount, 3)
        alarm.start()
        alarm.start(policy: .explicitAcknowledgment)
        XCTAssertEqual(alarm.activePolicy, .onFocusBack)
        cadence.fire(0) // canceled delivery must not pulse into the new lifecycle
        XCTAssertEqual(player.playCount, 4)
        cadence.fire(1)
        XCTAssertEqual(player.playCount, 5)
        postDidBecomeActive()
        postDidBecomeActive()
        cadence.fire(1)
        XCTAssertEqual(player.playCount, 5)
        XCTAssertEqual(player.stopCount, 2)
        XCTAssertEqual(focusBackCount, 1)
        XCTAssertEqual(cadence.cancelCount, 2)
        XCTAssertEqual(cadence.intervals, [1, 1])
        XCTAssertEqual(stateLog.values, [true, false, true, false])
    }
}
