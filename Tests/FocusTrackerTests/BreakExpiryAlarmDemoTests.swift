import XCTest
@testable import FocusTracker

@MainActor
final class BreakExpiryAlarmDemoTests: XCTestCase {
    func testNoFlagIsInertBeforeConfiguration() throws {
        XCTAssertFalse(BreakExpiryAlarmDemo.isEnabled)
        XCTAssertNil(try BreakExpiryAlarmDemo.configurationIfRequested())
    }
    func testAbsoluteTemporaryFileAcceptedIncludingTrailingDirectorySlash() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("diagnostic.log")
        XCTAssertEqual(try BreakExpiryAlarmDemo.validatedTemporaryURL(field: "log", value: url.path),
                       url.resolvingSymlinksInPath().standardizedFileURL)
        let privatePath = url.path.hasPrefix("/var/") ? "/private" + url.path : url.path
        XCTAssertNoThrow(try BreakExpiryAlarmDemo.validatedTemporaryURL(field: "log", value: privatePath))
    }
    func testOutsideOrRelativePathsFailWithExactFieldAndValue() {
        for value in ["relative.log", "/not-a-temp-vault"] {
            XCTAssertThrowsError(try BreakExpiryAlarmDemo.validatedTemporaryURL(field: "vault", value: value)) {
                XCTAssertEqual($0 as? BreakExpiryAlarmDemo.DiagnosticError,
                               .invalidTemporaryPath(field: "vault", value: value))
            }
        }
    }
}
