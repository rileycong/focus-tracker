import XCTest
@testable import FocusTracker

final class ManualSessionFormTests: XCTestCase {
    typealias Form = ManualSessionFormState
    private let start = Date(timeIntervalSince1970: 1_700_000_047)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let sessionID = UUID(), taskID = UUID()
    private var valid: Form { Form(start: start, finish: start.addingTimeInterval(150), completed: false, focus: 3, energy: 4) }
    private func compose(_ form: Form, now: Date? = nil, zone: TimeZone = .gmt, current: TimeZone = .gmt) throws -> FocusSessionLog {
        try form.makeLog(sessionID: sessionID, taskID: taskID, now: now ?? self.now, timeZone: zone, currentTimeZone: current)
    }
    private func fails(_ form: Form, _ expected: Form.ValidationError, now: Date? = nil,
                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try compose(form, now: now), file: file, line: line) {
            XCTAssertEqual($0 as? Form.ValidationError, expected, file: file, line: line)
        }
    }
    func testExplicitUnsetDefaultsAndMissingPrecedence() {
        var form = Form()
        XCTAssertNil(form.start); XCTAssertNil(form.finish); XCTAssertNil(form.completed)
        XCTAssertNil(form.focus); XCTAssertNil(form.energy); XCTAssertEqual(form.notes, "")
        fails(form, .missing(field: .start))
        form.start = start; fails(form, .missing(field: .finish))
        form.finish = start.addingTimeInterval(90); fails(form, .missing(field: .completed))
        form.completed = false; fails(form, .missing(field: .focus))
        form.focus = 1; fails(form, .missing(field: .energy))
    }
    func testEveryRatingBoundaryExactFieldAndValue() {
        for value in [Int.min, -1, 0, 6, Int.max] {
            var form = valid; form.focus = value; form.energy = value
            fails(form, .ratingOutOfRange(field: .focus, value: value))
            form.focus = 1; fails(form, .ratingOutOfRange(field: .energy, value: value))
        }
    }
    func testFiniteShapePrecedesPrecisionChronologyAndAnswers() {
        for value in [Double.nan, .infinity, -.infinity] {
            var form = Form(start: Date(timeIntervalSince1970: value), finish: start)
            fails(form, .nonFinite(field: .start, value: String(value)))
            form.start = start; form.finish = Date(timeIntervalSince1970: value)
            fails(form, .nonFinite(field: .finish, value: String(value)))
            fails(valid, .nonFinite(field: .now, value: String(value)), now: Date(timeIntervalSince1970: value))
        }
    }
    func testRangeBeforePrecisionAndArithmetic() {
        for value in [-62_135_596_801.0, 253_402_300_800.0] {
            var form = valid; form.start = Date(timeIntervalSince1970: value)
            fails(form, .outOfRange(field: .start, value: String(value)))
            form = valid; form.finish = Date(timeIntervalSince1970: value)
            fails(form, .outOfRange(field: .finish, value: String(value)))
            fails(valid, .outOfRange(field: .now, value: String(value)), now: Date(timeIntervalSince1970: value))
        }
    }
    func testFractionalSecondsRejectedNotFloored() {
        var form = valid; let fractional = start.addingTimeInterval(0.5)
        form.start = fractional
        fails(form, .fractionalSeconds(field: .start, value: String(fractional.timeIntervalSince1970)))
        form = valid; form.finish = fractional
        fails(form, .fractionalSeconds(field: .finish, value: String(fractional.timeIntervalSince1970)))
    }
    func testZoneChangePrecedesOrdering() {
        var form = valid; form.finish = start
        XCTAssertThrowsError(try compose(form, zone: .gmt, current: TimeZone(secondsFromGMT: 3600) ?? .gmt)) {
            XCTAssertEqual($0 as? Form.ValidationError, .timeZoneChanged(expected: "GMT", current: "GMT+0100"))
        }
    }
    func testOrderingBeforeFutureAndMinimum() {
        for offset in [0.0, -1, -60] {
            var form = valid; let finish = start.addingTimeInterval(offset); form.finish = finish
            fails(form, .finishNotAfterStart(start: start, finish: finish), now: start.addingTimeInterval(-600))
        }
    }
    func testFutureStartThenFinishNoGraceOrClamp() {
        fails(valid, .future(field: .start, value: start, now: start.addingTimeInterval(-1)), now: start.addingTimeInterval(-1))
        let finish = start.addingTimeInterval(150)
        fails(valid, .future(field: .finish, value: finish, now: finish.addingTimeInterval(-0.001)), now: finish.addingTimeInterval(-0.001))
    }
    func testMinuteFormulaKeepsExactEndpointsAndZeroPauses() throws {
        for (span, minutes) in [(60,1), (66,1), (89,1), (90,2), (119,2), (120,2), (150,3)] {
            var form = valid; form.finish = start.addingTimeInterval(Double(span))
            let log = try compose(form)
            XCTAssertEqual(log.startedAt, start); XCTAssertEqual(log.endedAt, form.finish)
            XCTAssertEqual(log.focusedDuration, minutes); XCTAssertEqual(log.pausedDuration, 0); XCTAssertEqual(log.pauseCount, 0)
            XCTAssertEqual(log.sessionID, sessionID); XCTAssertEqual(log.taskID, taskID)
            XCTAssertFalse(log.taskCompleted); XCTAssertEqual(log.focusRating, 3); XCTAssertEqual(log.energyRating, 4)
            XCTAssertNil(DailyLogCodec.appendValidationFailure(for: log))
        }
    }
    func testBelowOneMinutePrecedesMissingRequiredChoices() {
        for seconds in [1.0, 59] {
            var form = Form(start: start, finish: start.addingTimeInterval(seconds))
            fails(form, .belowMinimum(seconds: seconds, minimum: 60))
            form.finish = start.addingTimeInterval(60); fails(form, .missing(field: .completed))
        }
    }
    func testNotesAndRatingsNormalSchemaRoundtrip() throws {
        var form = valid; form.notes = " \n honest history \n "; form.completed = true
        let log = try form.makeLog(sessionID: sessionID, taskID: taskID, now: now,
                                  timeZone: .current, currentTimeZone: .current)
        let text = DailyLogCodec.encodeDay(sessions: [log], breaks: [], body: "\nopaque body\r\n")
        let decoded = try DailyLogCodec.parseDay(text)
        XCTAssertEqual(decoded.log.sessions, [log]); XCTAssertEqual(log.notes, "honest history")
        XCTAssertTrue(log.taskCompleted); XCTAssertEqual(decoded.body, "\nopaque body\r\n")
        XCTAssertFalse(text.contains("source:")); XCTAssertFalse(text.contains("manual:"))
        form.notes = " \r\n\t"; XCTAssertNil(try compose(form).notes)
    }
    func testStrictGapImpossibleLeapAndRepeatedWallSelection() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for wall in [DateComponents(year: 2026, month: 3, day: 8, hour: 2, minute: 30, second: 47),
                     DateComponents(year: 2026, month: 2, day: 30, hour: 1, minute: 0, second: 0),
                     DateComponents(year: 2026, month: 1, day: 1, hour: 24, minute: 0, second: 0),
                     DateComponents(year: 2026, month: 1, day: 1, hour: 0, minute: 0, second: 60)] {
            for field in [Form.Field.start, .finish] {
                XCTAssertThrowsError(try Form.resolve(wall, field: field, timeZone: zone)) {
                    XCTAssertEqual($0 as? Form.ValidationError, .invalidWallTime(field: field, value: wall.description, timeZone: zone.identifier))
                }
            }
        }
        let first = try Form.resolve(DateComponents(year: 2026, month: 11, day: 1, hour: 1, minute: 30, second: 47), field: .start, timeZone: zone)
        XCTAssertEqual(CompletionInstant.string(from: first), "2026-11-01T05:30:47Z")
        let later = try XCTUnwrap(CompletionInstant.date(from: "2026-11-01T06:30:47Z"))
        XCTAssertEqual(try CompletionDateSelection.applyingNativeEdit(later, replacing: nil, timeZone: zone), first)
        XCTAssertEqual(try CompletionDateSelection.applyingNativeEdit(later, replacing: later, timeZone: zone), later)
    }
    func testLaterAbsoluteOccurrenceRejectedWithoutNormalizingHistory() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let later = try XCTUnwrap(CompletionInstant.date(from: "2026-11-01T06:30:47Z"))
        var form = valid; form.start = later; form.finish = later.addingTimeInterval(3600)
        XCTAssertThrowsError(try compose(form, zone: zone, current: zone)) {
            // Explicit error-case update per 2026-11-20 corrective amendment;
            // original blocker xcresult preserves the old failure. Rejection stays.
            XCTAssertEqual($0 as? Form.ValidationError, .ambiguousLogTime(field: .start, value: "2026-11-01T01:30:47", timeZone: zone.identifier))
        }
        form.start = later.addingTimeInterval(-7200); form.finish = later
        XCTAssertThrowsError(try compose(form, zone: zone, current: zone)) {
            XCTAssertEqual($0 as? Form.ValidationError, .ambiguousLogTime(field: .finish, value: "2026-11-01T01:30:47", timeZone: zone.identifier))
        }
        XCTAssertEqual(CompletionInstant.string(from: later), "2026-11-01T06:30:47Z")
    }
    func testActualElapsedAcrossDSTAndNonWholeHourLeapDay() throws {
        for (zoneID, first, last, minutes) in [
            ("America/New_York", "2026-11-01T04:30:47Z", "2026-11-01T07:30:47Z", 180),
            ("America/New_York", "2026-03-08T06:30:47Z", "2026-03-08T07:30:47Z", 60),
            ("Asia/Kathmandu", "2024-02-29T17:45:47Z", "2024-02-29T18:45:47Z", 60)] {
            let zone = try XCTUnwrap(TimeZone(identifier: zoneID))
            var form = valid; form.start = try XCTUnwrap(CompletionInstant.date(from: first)); form.finish = try XCTUnwrap(CompletionInstant.date(from: last))
            XCTAssertEqual(try compose(form, zone: zone, current: zone).focusedDuration, minutes)
        }
    }

    func testBothOccurrencesBothFieldsIncludingLordHoweAndPrecedence() throws {
        for (zoneID, firstText, laterText, wall) in [
            ("America/New_York", "2026-11-01T05:30:47Z", "2026-11-01T06:30:47Z", "2026-11-01T01:30:47"),
            ("Australia/Lord_Howe", "2026-04-04T14:45:47Z", "2026-04-04T15:15:47Z", "2026-04-05T01:45:47")] {
            let zone = try XCTUnwrap(TimeZone(identifier: zoneID))
            for text in [firstText, laterText] {
                let instant = try XCTUnwrap(CompletionInstant.date(from: text))
                var form = valid; form.start = instant; form.finish = instant.addingTimeInterval(7200)
                XCTAssertThrowsError(try compose(form, zone: zone, current: zone)) {
                    XCTAssertEqual($0 as? Form.ValidationError, .ambiguousLogTime(field: .start, value: wall, timeZone: zoneID))
                }
                form.start = instant.addingTimeInterval(-7200); form.finish = instant
                XCTAssertThrowsError(try compose(form, zone: zone, current: zone)) {
                    XCTAssertEqual($0 as? Form.ValidationError, .ambiguousLogTime(field: .finish, value: wall, timeZone: zoneID))
                }
                form.start = instant; form.completed = nil; form.finish = instant.addingTimeInterval(-1)
                XCTAssertThrowsError(try compose(form, zone: zone, current: zone)) {
                    XCTAssertEqual($0 as? Form.ValidationError, .ambiguousLogTime(field: .start, value: wall, timeZone: zoneID))
                }
            }
        }
    }

    func testLegacyDecoderAndFormattedTextUnchangedNotNewFirstPolicy() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York")), wall = "2026-11-01T01:30:47"
        let baseline = DateFormatter(); baseline.locale = Locale(identifier: "en_US_POSIX")
        baseline.timeZone = zone; baseline.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"; baseline.isLenient = false
        let parsed = try XCTUnwrap(DailyLogDay.date(fromTimestamp: wall, timeZone: zone))
        XCTAssertEqual(parsed, baseline.date(from: wall)) // preserve platform choice, not across-platform LATER promise
        XCTAssertEqual(DailyLogDay.timestampString(from: parsed, timeZone: zone), wall)
        XCTAssertEqual(ManualSessionFormState.errorMessage(.ambiguousLogTime(field: .start, value: wall, timeZone: zone.identifier)),
            "Start time occurs twice in America/New_York because the clocks move back. Choose a start time outside the repeated clock interval. Nothing was saved.")
    }

    func testActualCodecUnsupportedLogTimeForDatePrecisionLostByUnixConversion() throws {
        // Real Foundation Date inputs, no injected codec/parser. Near the 2001
        // reference epoch, converting to the much larger Unix Double loses a
        // nanosecond even though Date itself still retains it. The normal log
        // codec cannot losslessly persist these instants. Reject, never floor.
        let tinyStart = Date(timeIntervalSinceReferenceDate: 0.000000001)
        let tinyFinish = Date(timeIntervalSinceReferenceDate: 150.000000001)
        for date in [tinyStart, tinyFinish] {
            XCTAssertEqual(date.timeIntervalSince1970.rounded(), date.timeIntervalSince1970)
            XCTAssertNotEqual(Date(timeIntervalSince1970: date.timeIntervalSince1970), date)
        }
        var form = valid; form.start = tinyStart; form.finish = Date(timeIntervalSinceReferenceDate: 150)
        fails(form, .unsupportedLogTime(field: .start, value: "2001-01-01T00:00:00", timeZone: "GMT"))
        XCTAssertEqual(form.start?.timeIntervalSinceReferenceDate, 0.000000001)
        form.start = Date(timeIntervalSinceReferenceDate: 0); form.finish = tinyFinish
        fails(form, .unsupportedLogTime(field: .finish, value: "2001-01-01T00:02:30", timeZone: "GMT"))
        XCTAssertEqual(form.finish?.timeIntervalSinceReferenceDate, 150.000000001)
    }

    func testCompoundValidationPrecedenceMissingShapePrecisionRepresentationAndAnswers() throws {
        let nan = Date(timeIntervalSince1970: .nan)
        let outside = Date(timeIntervalSince1970: 253_402_300_800)
        let fractional = start.addingTimeInterval(0.5)
        var form = valid
        form.start = nil; form.finish = nan
        fails(form, .missing(field: .start))
        form.start = nan; form.finish = nil
        fails(form, .missing(field: .finish))
        form = valid; form.start = outside; form.finish = nan
        fails(form, .outOfRange(field: .start, value: "253402300800.0"))
        form = valid; form.start = fractional; form.finish = nan
        fails(form, .nonFinite(field: .finish, value: String(Double.nan)))
        form.finish = outside
        fails(form, .outOfRange(field: .finish, value: "253402300800.0"))
        form.finish = valid.finish
        fails(form, .nonFinite(field: .now, value: String(Double.nan)), now: nan)
        fails(form, .outOfRange(field: .now, value: "253402300800.0"), now: outside)
        form.finish = fractional.addingTimeInterval(90)
        fails(form, .fractionalSeconds(field: .start, value: String(fractional.timeIntervalSince1970)))
        form.start = start
        fails(form, .fractionalSeconds(field: .finish, value: String(fractional.addingTimeInterval(90).timeIntervalSince1970)))

        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let ambiguous = try XCTUnwrap(CompletionInstant.date(from: "2026-11-01T05:30:47Z"))
        form = valid; form.start = ambiguous; form.finish = ambiguous
        XCTAssertThrowsError(try compose(form, zone: zone, current: .gmt)) {
            XCTAssertEqual($0 as? Form.ValidationError, .timeZoneChanged(expected: zone.identifier, current: "GMT"))
        }
        form.finish = Date(timeIntervalSinceReferenceDate: 0.000000001)
        XCTAssertThrowsError(try compose(form, zone: zone, current: zone)) {
            XCTAssertEqual($0 as? Form.ValidationError, .ambiguousLogTime(field: .start, value: "2026-11-01T01:30:47", timeZone: zone.identifier))
        }
        form.start = Date(timeIntervalSinceReferenceDate: 0.000000001); form.finish = ambiguous
        XCTAssertThrowsError(try compose(form, zone: zone, current: zone)) {
            XCTAssertEqual($0 as? Form.ValidationError, .unsupportedLogTime(field: .start, value: "2000-12-31T19:00:00", timeZone: zone.identifier))
        }

        form = Form(start: start, finish: start)
        fails(form, .finishNotAfterStart(start: start, finish: start), now: start.addingTimeInterval(-1))
        form.finish = start.addingTimeInterval(59)
        fails(form, .future(field: .start, value: start, now: start.addingTimeInterval(-1)), now: start.addingTimeInterval(-1))
        fails(form, .future(field: .finish, value: start.addingTimeInterval(59), now: start), now: start)
        fails(form, .belowMinimum(seconds: 59, minimum: 60))
        form.finish = start.addingTimeInterval(60); form.focus = 0; form.energy = 6
        fails(form, .missing(field: .completed))
        form.completed = false; form.focus = nil
        fails(form, .missing(field: .focus))
        form.focus = 0; form.energy = nil
        fails(form, .ratingOutOfRange(field: .focus, value: 0))
        form.focus = 1
        fails(form, .missing(field: .energy))
    }
}
