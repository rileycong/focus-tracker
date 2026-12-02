import XCTest
@testable import FocusTracker

final class CompletionEventTests: XCTestCase {
    private let event = Date(timeIntervalSince1970: 1_700_000_000)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func root(_ children: [SubtaskItem] = [], status: TaskStatus = .toDo, at: Date? = nil) throws -> TaskItem {
        try TaskItem(title: "root", categories: [Category(name: "Test")], status: status, completedAt: at, subtasks: children)
    }

    func testLastLeafBubblesThreeLevelsWithExactStatusAndTimestampIDs() throws {
        let leaf = SubtaskItem(title: "leaf")
        let mid = SubtaskItem(title: "mid", children: [leaf])
        let branch = SubtaskItem(title: "branch", children: [mid])
        let tree = try root([branch])
        let ids: Set<UUID> = [tree.id, branch.id, mid.id, leaf.id]
        XCTAssertEqual(CompletionEvent.complete(leaf.id, in: tree, at: event, now: now),
                       .applied(tree: tree.applyingCompletion(event, to: ids), statusIDs: ids, timestampIDs: ids))
    }

    func testEachUnfinishedSiblingBlocksAncestors() throws {
        for status in TaskStatus.allCases where status != .done {
            let leaf = SubtaskItem(title: "leaf")
            let sibling = SubtaskItem(title: "sibling", status: status)
            let mid = SubtaskItem(title: "mid", children: [leaf, sibling])
            let tree = try root([mid])
            XCTAssertEqual(CompletionEvent.complete(leaf.id, in: tree, at: event, now: now),
                           .applied(tree: tree.applyingCompletion(event, to: [leaf.id]), statusIDs: [leaf.id], timestampIDs: [leaf.id]))
        }
    }

    func testEarlierLaterUnknownDoneSiblingsAndAncestorsRetainHistory() throws {
        for stored in [nil, event.addingTimeInterval(-3600), event.addingTimeInterval(3600)] {
            let leaf = SubtaskItem(title: "leaf")
            let sibling = SubtaskItem(title: "sibling", status: .done, completedAt: stored)
            let doneAncestor = SubtaskItem(title: "done ancestor", status: .done, completedAt: stored, children: [leaf, sibling])
            let tree = try root([doneAncestor])
            let ids: Set<UUID> = [leaf.id, tree.id]
            XCTAssertEqual(CompletionEvent.complete(leaf.id, in: tree, at: event, now: now),
                           .applied(tree: tree.applyingCompletion(event, to: ids), statusIDs: ids, timestampIDs: ids))
        }
    }

    func testExplicitRootAndIntermediateCompletionNeverCascadesDown() throws {
        let leaf = SubtaskItem(title: "leaf", status: .blocked)
        let mid = SubtaskItem(title: "mid", children: [leaf])
        let tree = try root([mid])
        for (id, ids) in [(tree.id, Set([tree.id])), (mid.id, Set([tree.id, mid.id]))] {
            XCTAssertEqual(CompletionEvent.complete(id, in: tree, at: event, now: now),
                           .applied(tree: tree.applyingCompletion(event, to: ids), statusIDs: ids, timestampIDs: ids))
        }
    }

    func testAlreadyDoneNeverRepairsOrBackfillsButStillValidatesDate() throws {
        for stored in [nil, event] {
            let child = SubtaskItem(title: "done", status: .done, completedAt: stored)
            let tree = try root([child])
            XCTAssertEqual(CompletionEvent.complete(child.id, in: tree, at: event, now: now),
                           .applied(tree: tree, statusIDs: [], timestampIDs: []))
            let future = now.addingTimeInterval(0.01)
            XCTAssertEqual(CompletionEvent.complete(child.id, in: tree, at: future, now: now),
                           .invalidDate(.future(field: "completed_at", value: future, now: now)))
        }
    }

    func testUnknownIDIsNotEmptySuccess() throws {
        let tree = try root()
        let unknown = UUID()
        XCTAssertEqual(CompletionEvent.complete(unknown, in: tree, at: event, now: now), .unknownID(unknown))
        XCTAssertEqual(CompletionEvent.correct(unknown, in: tree, to: event, now: now), .unknownID(unknown))
    }

    func testPureCompletionAndCorrectionReturnExactNonfiniteAndRangeReasons() throws {
        let tree = try root(status: .done)
        for value in [Double.nan, .infinity, -.infinity, -62_135_596_801, 253_402_300_800] {
            let date = Date(timeIntervalSince1970: value)
            let reason: CompletionInstant.ValidationError = value.isFinite
                ? .outOfRange(field: "completed_at", value: String(value))
                : .nonfinite(field: "completed_at", value: String(value))
            XCTAssertEqual(CompletionEvent.complete(tree.id, in: tree, at: date, now: now), .invalidDate(reason))
            XCTAssertEqual(CompletionEvent.correct(tree.id, in: tree, to: date, now: now), .invalidDate(reason))
        }
        XCTAssertEqual(CompletionEvent.complete(tree.id, in: tree, at: event, now: Date(timeIntervalSince1970: .nan)),
                       .invalidDate(.nonfinite(field: "now", value: "nan")))
    }

    func testCorrectionRecordsUnknownAndChangesOnlySelectedNode() throws {
        for stored in [nil, event.addingTimeInterval(-100)] {
            let child = SubtaskItem(title: "done", status: .done, completedAt: stored)
            let tree = try root([child], status: .done, at: stored)
            XCTAssertEqual(CompletionEvent.correct(child.id, in: tree, to: event, now: now),
                           .applied(tree: tree.applyingCompletion(event, to: [child.id]), statusIDs: [], timestampIDs: [child.id]))
        }
    }

    func testCorrectionSameCanonicalSecondIsNoChange() throws {
        let tree = try root(status: .done, at: event)
        XCTAssertEqual(CompletionEvent.correct(tree.id, in: tree, to: event.addingTimeInterval(0.9), now: now),
                       .applied(tree: tree, statusIDs: [], timestampIDs: []))
    }

    func testCorrectionOnEveryNonDoneStatusRefusedExactly() throws {
        for status in TaskStatus.allCases where status != .done {
            let tree = try root(status: status)
            XCTAssertEqual(CompletionEvent.correct(tree.id, in: tree, to: event, now: now),
                           .refusedNotDone(id: tree.id, status: status))
        }
    }

    func testCodableLegacyAndNewNestedModelsAndHashIncludeTime() throws {
        let tree = try root([SubtaskItem(title: "deep", status: .done, completedAt: event)], status: .done, at: event)
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(TaskItem.self, from: encoder.encode(tree)), tree)
        var legacy = tree; legacy.completedAt = nil; legacy.subtasks[0].completedAt = nil
        XCTAssertEqual(try decoder.decode(TaskItem.self, from: encoder.encode(legacy)), legacy)
        XCTAssertEqual(Set([legacy, tree]).count, 2)
        XCTAssertEqual(Set([legacy.subtasks[0], tree.subtasks[0]]).count, 2)
    }

    func testTaskAndSubtaskFormRoundtripKnownUnknownSecondsAndReopen() throws {
        for stored in [nil, event.addingTimeInterval(47)] {
            let tree = try root([SubtaskItem(title: "child", status: .done, completedAt: stored)], status: .done, at: stored)
            var form = TaskFormState(task: tree)
            XCTAssertEqual(try form.makeTask(preserving: tree), tree)
            var subform = SubtaskFormState(subtask: tree.subtasks[0])
            XCTAssertEqual(subform.makeSubtask(preserving: tree.subtasks[0]), tree.subtasks[0])
            form.title = "edited"; subform.title = "edited"
            XCTAssertEqual(try form.makeTask(preserving: tree).completedAt, stored)
            XCTAssertEqual(subform.makeSubtask(preserving: tree.subtasks[0]).completedAt, stored)
            form.status = .blocked; subform.status = .dropped
            XCTAssertNil(try form.makeTask(preserving: tree).completedAt)
            XCTAssertNil(subform.makeSubtask(preserving: tree.subtasks[0]).completedAt)
            XCTAssertEqual(tree.completedAt, stored) // discarded form has no model side effects
        }
    }
}
