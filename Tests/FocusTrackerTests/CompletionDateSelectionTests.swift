import XCTest
@testable import FocusTracker

final class CompletionDateSelectionTests: XCTestCase {
    private func date(_ text: String) throws -> Date { try XCTUnwrap(CompletionInstant.date(from: text)) }
    private func zone(_ name: String) throws -> TimeZone { try XCTUnwrap(TimeZone(identifier: name)) }

    func testNativeDayEditIntoNewYorkRepeatedHourChoosesFirstNotNativeRetainedOffset() throws {
        // Exact QA counterexample: Nov 2 01:30:47 EST -> native day Down ->
        // Nov 1 01:30:47, but NSDatePicker supplies the SECOND 06:30:47Z.
        let previous = try date("2026-11-02T06:30:47Z")
        let nativeProposal = try date("2026-11-01T06:30:47Z")
        let chosen = try CompletionDateSelection.applyingNativeEdit(nativeProposal, replacing: previous,
                                                                   timeZone: zone("America/New_York"))
        XCTAssertEqual(chosen, try date("2026-11-01T05:30:47Z"))
        XCTAssertNotEqual(chosen, nativeProposal, "direct forwarding is the rejected implementation")
    }

    func testUntouchedStoredLaterOccurrenceAndRedundantNativeAssignmentPreserveExactHistory() throws {
        let stored = try date("2026-11-01T06:30:47Z").addingTimeInterval(0.375)
        let chosen = try CompletionDateSelection.applyingNativeEdit(stored, replacing: stored,
                                                                   timeZone: zone("America/New_York"))
        XCTAssertEqual(chosen, stored)
        let task = try TaskItem(title: "history", categories: [Category(name: "Test")], status: .done, completedAt: stored)
        XCTAssertEqual(try TaskFormState(task: task).makeTask(preserving: task).completedAt, stored)
        let child = SubtaskItem(title: "history", status: .done, completedAt: stored)
        XCTAssertEqual(SubtaskFormState(subtask: child).makeSubtask(preserving: child).completedAt, stored)
    }

    func testNewRepeatedMinuteEditPreservesSecondsAndFractionWhileChoosingFirst() throws {
        let nativeProposal = try date("2026-11-01T06:31:47Z").addingTimeInterval(0.375)
        let previous = try date("2026-11-01T06:30:47Z").addingTimeInterval(0.375)
        XCTAssertEqual(try CompletionDateSelection.applyingNativeEdit(nativeProposal, replacing: previous,
            timeZone: zone("America/New_York")), try date("2026-11-01T05:31:47Z").addingTimeInterval(0.375))
    }

    func testLordHoweHalfHourFallbackIsNotAssumedToBeOneHour() throws {
        let nativeProposal = try date("2026-04-04T15:15:47Z") // Apr 5 01:45:47 +10:30 (second)
        let previous = try date("2026-04-05T15:15:47Z")
        let first = try CompletionDateSelection.applyingNativeEdit(nativeProposal, replacing: previous,
                                                                  timeZone: zone("Australia/Lord_Howe"))
        XCTAssertEqual(first, try date("2026-04-04T14:45:47Z")) // +11:00, thirty minutes earlier
        XCTAssertEqual(nativeProposal.timeIntervalSince(first), 1800)
        XCTAssertEqual(try CompletionDateSelection.applyingNativeEdit(nativeProposal, replacing: nativeProposal,
            timeZone: zone("Australia/Lord_Howe")), nativeProposal)
    }

    func testNonWholeHourZonesAndCrossMidnightKeepUnambiguousInstantExactly() throws {
        for name in ["Asia/Kathmandu", "Asia/Kolkata", "Pacific/Chatham"] {
            let proposed = try date("2024-02-29T19:01:47Z").addingTimeInterval(0.375)
            let previous = proposed.addingTimeInterval(86400)
            XCTAssertEqual(try CompletionDateSelection.applyingNativeEdit(proposed, replacing: previous,
                timeZone: zone(name)), proposed, name)
        }
    }

    func testSpringForwardGapAndImpossibleCalendarDateAreExactTypedErrorsNotRollovers() throws {
        let timeZone = try zone("America/New_York")
        for wall in [DateComponents(year: 2026, month: 3, day: 8, hour: 2, minute: 30, second: 47),
                     DateComponents(year: 2026, month: 2, day: 30, hour: 1, minute: 30, second: 47)] {
            XCTAssertThrowsError(try CompletionDateSelection.resolve(wall, timeZone: timeZone)) {
                XCTAssertEqual($0 as? CompletionDateSelection.ValidationError,
                    .invalidWallTime(field: "completed_at", value: wall.description, timeZone: "America/New_York"))
            }
        }
    }

    func testRealInstantsImmediatelyAroundSpringGapRemainUnchanged() throws {
        for value in ["2026-03-08T06:59:47Z", "2026-03-08T07:00:47Z"] {
            let proposed = try date(value)
            XCTAssertEqual(try CompletionDateSelection.applyingNativeEdit(proposed,
                replacing: proposed.addingTimeInterval(86400), timeZone: zone("America/New_York")), proposed)
        }
    }

    func testInvalidRuntimeProposalIsTypedBeforeAnyCalendarConversion() throws {
        XCTAssertThrowsError(try CompletionDateSelection.applyingNativeEdit(Date(timeIntervalSince1970: .nan),
            replacing: nil, timeZone: zone("America/New_York"))) {
            XCTAssertEqual($0 as? CompletionInstant.ValidationError, .nonfinite(field: "completed_at", value: "nan"))
        }
    }
}
