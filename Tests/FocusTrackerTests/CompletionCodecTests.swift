import XCTest
@testable import FocusTracker

final class CompletionCodecTests: XCTestCase {
    private func yaml(_ value: String?, status: TaskStatus = .done, depth: Int = 0) -> String {
        func mapping(_ level: Int) -> String {
            var text = "id: \(UUID().uuidString)\ntitle: node\nstatus: \(status.rawValue)\n"
            if level == 0 { text += "categories: [Test]\n" }
            if level == depth, let value { text += "completed_at: \(value)\n" }
            if level < depth {
                let child = mapping(level + 1).split(separator: "\n", omittingEmptySubsequences: false)
                text += "subtasks:\n  - " + child.joined(separator: "\n    ") + "\n"
            }
            return text
        }
        return mapping(0)
    }

    func testMissingExplicitNullAndKnownAtRootAndThreeLevels() throws {
        for depth in [0, 3] {
            for value in [nil, "null", "~", "", "\"2026-11-18T04:32:47Z\"", "2026-11-18T10:17:47+05:45"] {
                let task = try FrontmatterCodec.decodeTask(frontmatter: yaml(value, depth: depth))
                let text = try FrontmatterCodec.encode(task: task, body: "\nOpaque\r\n---\nbody 🦉\n")
                XCTAssertEqual(try FrontmatterCodec.parseTask(text), task)
                if value?.contains("2026") == true {
                    XCTAssertTrue(text.contains("completed_at: \"2026-11-18T04:32:47Z\""))
                    XCTAssertTrue(text.contains("status: Done\n" + String(repeating: " ", count: depth * 4) + "completed_at:"))
                } else { XCTAssertFalse(text.contains("completed_at:")) }
                XCTAssertEqual(try FrontmatterCodec.split(text).body, "\nOpaque\r\n---\nbody 🦉\n")
            }
        }
    }

    func testMalformedDatesExactTypedFieldValueAtRootAndDepthThree() {
        for depth in [0, 3] {
            for value in ["", "garbage", "2026-11-18", "2026-11-18T04:32:00", "2026-02-29T04:32:00Z",
                          "2026-11-18T04:32:60Z", "2026-11-18T04:32:00+24:00", "2026-11-18T04:32:00Zjunk"] {
                XCTAssertThrowsError(try FrontmatterCodec.decodeTask(frontmatter: yaml("\"\(value)\"", depth: depth))) {
                    XCTAssertEqual($0 as? FrontmatterError, .invalidDate(field: "completed_at", value: value))
                }
            }
        }
    }

    func testWrongTypesExactAtRootAndDepthThree() {
        for depth in [0, 3] {
            for (value, summary) in [("true", "true"), ("42", "42"), ("1.5", "1.5"), ("[]", "[0 items]"), ("{}", "{mapping}")] {
                XCTAssertThrowsError(try FrontmatterCodec.decodeTask(frontmatter: yaml(value, depth: depth))) {
                    XCTAssertEqual($0 as? FrontmatterError,
                        .wrongType(field: "completed_at", value: summary, expected: "offset-bearing full-second ISO 8601 string"))
                }
            }
        }
    }

    func testEveryNonDoneStatusWithTimestampIsInvalidNotSilentlyDropped() {
        let value = "2026-11-18T04:32:00Z"
        for depth in [0, 3] {
            for status in TaskStatus.allCases where status != .done {
                XCTAssertThrowsError(try FrontmatterCodec.decodeTask(frontmatter: yaml("\"\(value)\"", status: status, depth: depth))) {
                    XCTAssertEqual($0 as? FrontmatterError, .inconsistentStatus(field: "completed_at", value: value, status: status))
                }
            }
        }
    }

    func testFutureExternalTimestampLoadsWithoutConsultingClock() throws {
        let tree = try FrontmatterCodec.decodeTask(frontmatter: yaml("\"9999-12-31T23:59:59Z\"", depth: 3))
        XCTAssertTrue(try FrontmatterCodec.encode(task: tree, body: "").contains("9999-12-31T23:59:59Z"))
    }

    func testUnknownKeysStillRejected() {
        XCTAssertThrowsError(try FrontmatterCodec.decodeTask(frontmatter: yaml(nil) + "not_completed_at: nope\n")) {
            XCTAssertEqual($0 as? FrontmatterError, .unknownKeys(["not_completed_at"]))
        }
    }

    func testEncoderRejectsInvalidRuntimeDatesAndStatusBeforeFormatting() throws {
        for depth in [0, 3] {
            for value in [Double.nan, .infinity, -.infinity, 253_402_300_800] {
                var tree = try FrontmatterCodec.decodeTask(frontmatter: yaml(nil, depth: depth))
                func invalid(_ nodes: [SubtaskItem], level: Int) -> [SubtaskItem] {
                    nodes.map { node in
                        var copy = node
                        if level == depth { copy.completedAt = Date(timeIntervalSince1970: value) }
                        else { copy.children = invalid(copy.children, level: level + 1) }
                        return copy
                    }
                }
                if depth == 0 { tree.completedAt = Date(timeIntervalSince1970: value) }
                else { tree.subtasks = invalid(tree.subtasks, level: 1) }
                let reason: CompletionInstant.ValidationError = value.isFinite
                    ? .outOfRange(field: "completed_at", value: String(value))
                    : .nonfinite(field: "completed_at", value: String(value))
                XCTAssertThrowsError(try FrontmatterCodec.encode(task: tree, body: "")) {
                    XCTAssertEqual($0 as? CompletionInstant.ValidationError, reason)
                }
            }
        }
        var invalid = try FrontmatterCodec.decodeTask(frontmatter: yaml(nil, status: .blocked))
        invalid.completedAt = try XCTUnwrap(CompletionInstant.date(from: "2026-11-18T04:32:47Z"))
        XCTAssertThrowsError(try FrontmatterCodec.encode(task: invalid, body: "")) {
            XCTAssertEqual($0 as? FrontmatterError, .inconsistentStatus(field: "completed_at", value: "2026-11-18T04:32:47Z", status: .blocked))
        }
    }
}
