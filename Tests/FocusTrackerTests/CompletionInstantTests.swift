import XCTest
@testable import FocusTracker

final class CompletionInstantTests: XCTestCase {
    private func date(_ text: String) throws -> Date { try XCTUnwrap(CompletionInstant.date(from: text)) }

    func testStrictValidOffsetsCanonicalizeAcrossMidnightAndLeapDay() throws {
        let cases = [
            ("2024-03-01T00:17:43+05:45", "2024-02-29T18:32:43Z"),
            ("2024-02-29T23:47:12-03:30", "2024-03-01T03:17:12Z"),
            ("0001-01-01T00:00:00Z", "0001-01-01T00:00:00Z"),
            ("9999-12-31T23:59:59Z", "9999-12-31T23:59:59Z")
        ]
        for (input, output) in cases {
            XCTAssertEqual(CompletionInstant.string(from: try date(input)), output, input)
        }
    }

    func testStrictInvalidShapeCalendarAndOffset() {
        for text in ["", "2026-11-18", "2026-11-18T04:32:00", "2026-11-18 04:32:00Z",
                     "2026-11-18T04:32Z", "2026-11-18T04:32:00.1Z", "2026-11-18T04:32:00Z\n",
                     "2026-02-29T00:00:00Z", "2024-02-30T00:00:00Z", "2024-13-01T00:00:00Z",
                     "2024-01-01T24:00:00Z", "2024-01-01T00:60:00Z", "2024-01-01T00:00:60Z",
                     "0000-01-01T00:00:00Z", "2024-01-01T00:00:00+24:00", "2024-01-01T00:00:00+00:60",
                     "2024-01-01T00:00:00+0100", "2024-01-01T00:00:00z", "2024-01-01T00:00:00Zjunk"] {
            XCTAssertNil(CompletionInstant.date(from: text), text)
        }
    }

    func testValidationPrecedenceNonfiniteRangeFutureBeforeFlooring() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000.5)
        for value in [Double.nan, .infinity, -.infinity] {
            XCTAssertThrowsError(try CompletionInstant.validate(Date(timeIntervalSince1970: value), now: now)) {
                XCTAssertEqual($0 as? CompletionInstant.ValidationError, .nonfinite(field: "completed_at", value: String(value)))
            }
        }
        for value in [-62_135_596_801.0, 253_402_300_800.0] {
            XCTAssertThrowsError(try CompletionInstant.validate(Date(timeIntervalSince1970: value), now: now)) {
                XCTAssertEqual($0 as? CompletionInstant.ValidationError, .outOfRange(field: "completed_at", value: String(value)))
            }
        }
        let future = now.addingTimeInterval(0.001)
        XCTAssertThrowsError(try CompletionInstant.validate(future, now: now)) {
            XCTAssertEqual($0 as? CompletionInstant.ValidationError, .future(field: "completed_at", value: future, now: now))
        }
        XCTAssertEqual(try CompletionInstant.validate(now, now: now), Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(try CompletionInstant.validate(Date(timeIntervalSince1970: -0.1)), Date(timeIntervalSince1970: -1))
    }

    func testFormattingInvalidRuntimeDatesNeverTraps() {
        for value in [Double.nan, .infinity, -.infinity, -62_135_596_801, 253_402_300_800] {
            XCTAssertNil(CompletionInstant.string(from: Date(timeIntervalSince1970: value)))
        }
    }

    func testZoneChangeNeverChangesPersistedInstantIncludingRepeatedHour() throws {
        let later = try date("2026-11-01T01:30:47-05:00")
        let earlier = try date("2026-11-01T01:30:47-04:00")
        XCTAssertEqual(later.timeIntervalSince(earlier), 3600)
        XCTAssertEqual(CompletionInstant.string(from: later), "2026-11-01T06:30:47Z")
        for identifier in ["America/New_York", "Asia/Kathmandu", "Pacific/Auckland"] {
            let zone = try XCTUnwrap(TimeZone(identifier: identifier))
            XCTAssertTrue(CompletionDisplay.zone(zone, at: later).contains(identifier))
            XCTAssertEqual(CompletionInstant.string(from: later), "2026-11-01T06:30:47Z")
        }
    }
}
