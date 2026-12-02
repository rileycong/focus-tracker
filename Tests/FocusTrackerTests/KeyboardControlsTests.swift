import SwiftUI
import XCTest
@testable import FocusTracker

final class KeyboardControlsTests: XCTestCase {
    func testOutlineMovesThroughVisibleRowsAndOpensBeforeEntering() {
        let parent = OutlineRowID.project("work")
        let child = OutlineRowID.status("work", .toDo)
        let closed = KeyboardOutline(rows: [.init(id: parent, parent: nil, isExpanded: false)])
        XCTAssertEqual(closed.move(.downArrow, from: nil), .select(parent))
        XCTAssertEqual(closed.move(.rightArrow, from: parent), .expand(parent, true))
        XCTAssertNil(closed.move(.downArrow, from: parent))

        let open = KeyboardOutline(rows: [
            .init(id: parent, parent: nil, isExpanded: true),
            .init(id: child, parent: parent, isExpanded: nil)
        ])
        XCTAssertEqual(open.move(.rightArrow, from: parent), .select(child))
        XCTAssertEqual(open.move(.upArrow, from: child), .select(parent))
        XCTAssertEqual(open.move(.leftArrow, from: child), .select(parent))
        XCTAssertEqual(open.move(.leftArrow, from: parent), .expand(parent, false))
        XCTAssertNil(open.move(.upArrow, from: parent))
    }

    func testPickerKeepsMixedStatusChildWithItsParentAndFiltersBlockedTrees() throws {
        let inner = SubtaskItem(title: "Find me", status: .inProgress)
        let hidden = SubtaskItem(title: "Find me too", status: .toDo)
        let blocked = SubtaskItem(title: "Blocked branch", status: .blocked, children: [hidden])
        let task = try TaskItem(title: "Root", categories: [Category(name: "Work")],
                                status: .toDo, subtasks: [inner, blocked])
        let rootID = OutlineRowID.task(task.id)
        let childID = OutlineRowID.subtask(taskID: task.id, id: inner.id)
        let rows = SessionPickerRow.visibleRows(in: [task], query: "Find me", collapsed: [])
        XCTAssertEqual(rows.compactMap { $0.target?.id }, [task.id, inner.id])
        XCTAssertEqual(rows.last?.outline.parent, rootID)
        XCTAssertEqual(KeyboardOutline(rows: rows.map(\.outline)).move(.rightArrow, from: rootID),
                       .select(childID))
        let closed = SessionPickerRow.visibleRows(in: [task], query: "Find me", collapsed: [rootID])
        XCTAssertEqual(closed.compactMap { $0.target?.id }, [task.id])
    }

    func testPickerUsesCurrentSpaceAndProjectPathsWhileKeepingEligibleSubtasks() throws {
        let space = SpaceRecord(name: "Studio")
        let project = ProjectRecord(name: "Current Project", spaceID: space.id)
        let child = SubtaskItem(title: "Prepare notes", status: .inProgress)
        let category = Category(name: "Work")
        let projectTask = try TaskItem(title: "Roadmap", categories: [category],
                                       project: Project(name: "Legacy Project"), subtasks: [child])
        let spaceTask = try TaskItem(title: "Order supplies", categories: [category])
        let unassignedTask = try TaskItem(title: "Check receipt", categories: [category])
        let tasks = [projectTask, spaceTask, unassignedTask]
        let catalog = TaskWorkspaceCatalog(tasks: tasks, hierarchy: VaultHierarchy(
            spaces: [space], projects: [project], placements: [
                TaskPlacementRecord(taskID: projectTask.id, projectID: project.id),
                TaskPlacementRecord(taskID: spaceTask.id, spaceID: space.id)
            ]))
        let rows = SessionPickerRow.visibleRows(in: tasks, query: "", collapsed: [], catalog: catalog)
        let headings = rows.compactMap { row -> String? in
            if case .project = row.id { return row.title }
            return nil
        }
        XCTAssertEqual(headings, ["Studio", "Studio / Current Project", "No Project"])
        let matches = SessionPickerRow.visibleRows(in: tasks, query: "Prepare", collapsed: [], catalog: catalog)
        XCTAssertEqual(matches.compactMap { $0.target?.id }, [projectTask.id, child.id])
    }

    func testMatchingSubtaskIDsKeepSeparateOwnersAndExposeLegacyLookupWinner() throws {
        let sharedID = UUID()
        let firstChild = SubtaskItem(id: sharedID, title: "First child", status: .toDo)
        let secondChild = SubtaskItem(id: sharedID, title: "Second child", status: .toDo)
        let category = Category(name: "Work")
        let first = try TaskItem(title: "First", categories: [category], subtasks: [firstChild])
        let second = try TaskItem(title: "Second", categories: [category], subtasks: [secondChild])
        let tasks = [first, second]
        let firstRow = OutlineRowID.subtask(taskID: first.id, id: sharedID)
        let secondRow = OutlineRowID.subtask(taskID: second.id, id: sharedID)

        XCTAssertEqual(OutlineRowID.vaultTarget(sharedID, in: tasks), firstRow)
        XCTAssertEqual(secondRow.item(in: tasks)?.1.last?.title, secondChild.title)
        let rows = SessionPickerRow.visibleRows(in: tasks, query: "", collapsed: [])
        XCTAssertEqual(rows.filter { $0.id == firstRow }.map(\.title), [firstChild.title])
        XCTAssertEqual(rows.filter { $0.id == secondRow }.map(\.title), [secondChild.title])

        let ambiguous = try TaskItem(title: "Ambiguous", categories: [category],
                                     subtasks: [firstChild, secondChild])
        let ambiguousRow = OutlineRowID.subtask(taskID: ambiguous.id, id: sharedID)
        XCTAssertNil(ambiguousRow.item(in: [ambiguous]))
        XCTAssertFalse(SessionPickerRow.visibleRows(in: [ambiguous], query: "", collapsed: [])
            .contains { $0.id == ambiguousRow })
    }

    @MainActor
    func testBindingsRejectConflictsAndPersistClearAndResetAcrossInstances() throws {
        let suiteName = "KeyboardControlsTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let bindings = AppKeyboardBindings(defaults: defaults)
        let newTask = try XCTUnwrap(bindings.binding(for: .newTask))
        let custom = AppKeyBinding("k", [.command, .shift])

        XCTAssertEqual(bindings.assign(newTask, to: .edit), "⌘N is already assigned to New Task…")
        XCTAssertNotNil(bindings.assign(.init("q"), to: .edit))
        XCTAssertNil(bindings.assign(custom, to: .edit))
        XCTAssertNil(bindings.assign(nil, to: .newTask))

        let reloaded = AppKeyboardBindings(defaults: defaults)
        XCTAssertEqual(reloaded.binding(for: .edit), custom)
        XCTAssertNil(reloaded.binding(for: .newTask))
        XCTAssertNil(reloaded.assign(newTask, to: .edit))
        XCTAssertEqual(reloaded.reset(.newTask), "⌘N is already assigned to Edit Selected Item…")
        reloaded.resetAll()
        XCTAssertEqual(AppKeyboardBindings(defaults: defaults).binding(for: .newTask), newTask)
        XCTAssertEqual(reloaded.binding(for: .edit), AppKeyboardCommand.edit.defaultBinding)
    }
}
