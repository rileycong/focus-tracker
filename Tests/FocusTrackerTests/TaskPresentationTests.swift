import SwiftUI
import XCTest
@testable import FocusTracker

final class TaskPresentationTests: XCTestCase {
    func testScopedTitleSearchPreservesOnlyMatchingBranchesAndOriginalIDs() throws {
        let space = UUID()
        let projectID = UUID()
        let leaf = SubtaskItem(title: "Café receipt")
        let towardLeaf = SubtaskItem(title: "Expenses", children: [leaf, SubtaskItem(title: "Other")])
        let projectTask = try task("Trip", children: [towardLeaf, SubtaskItem(title: "Packing")])
        let directTask = try task("Cafe inventory")
        let outside = try task("Cafe reservation")
        let notesOnly = try task("Archive", notes: "Café receipt")
        let memberships: [UUID: TaskPresentationMembership] = [
            projectTask.id: .project(id: projectID, spaceID: space),
            directTask.id: .space(space), outside.id: .unassigned, notesOnly.id: .space(space),
        ]
        var state = TaskPresentationState()
        state.grouping = .ungrouped
        state.search = "  CAFE\n"
        let tasks = [projectTask, directTask, outside, notesOnly]
        let groups = project(tasks, memberships, scope: .space(space), state: state)
        let group = try XCTUnwrap(groups.first)
        XCTAssertEqual(group.count, 2)
        XCTAssertEqual(group.rows.map(\.id), [projectTask.id, directTask.id])
        let root = try XCTUnwrap(group.rows.first)
        let ancestor = try XCTUnwrap(root.children.first)
        let match = try XCTUnwrap(ancestor.children.first)
        XCTAssertTrue(root.isContextOnly)
        XCTAssertTrue(ancestor.isContextOnly)
        XCTAssertFalse(match.isContextOnly)
        XCTAssertEqual(root.children.map(\.id), [towardLeaf.id])
        XCTAssertEqual(ancestor.children.map(\.id), [leaf.id])
        XCTAssertEqual(match.rootTaskID, projectTask.id)
        XCTAssertEqual(match.parentID, towardLeaf.id)
        XCTAssertEqual(project(tasks, memberships, scope: .project(projectID), state: state)
            .first?.rows.map(\.id), [projectTask.id])
        XCTAssertEqual(project(tasks, memberships, scope: .unassigned, state: state)
            .first?.rows.map(\.id), [outside.id])

        state.search = "Trip"
        let matchingParent = try XCTUnwrap(project(tasks, memberships, state: state).first?.rows.first)
        XCTAssertFalse(matchingParent.isContextOnly)
        XCTAssertTrue(matchingParent.children.isEmpty)
    }

    func testInvalidOrMissingPlacementStaysDiscoverableOnlyInAllTasks() throws {
        let space = UUID()
        let projectID = UUID()
        let projected = try task("Assigned")
        let direct = try task("Direct")
        let unassigned = try task("Unassigned")
        let legacy = try task("Legacy", legacyProject: Project(name: "Same project"))
        let unresolved = try task("Malformed", children: [SubtaskItem(title: "Still visible")])
        let memberships: [UUID: TaskPresentationMembership] = [
            projected.id: .project(id: projectID, spaceID: space), direct.id: .space(space),
            unassigned.id: .unassigned, unresolved.id: .unresolved,
        ]
        var state = TaskPresentationState()
        state.grouping = .project
        let tasks = [projected, direct, unassigned, legacy, unresolved]
        let groups = project(tasks, memberships, names: [projectID: "Same project"], state: state)
        XCTAssertEqual(groups.map(\.id), [.project(projectID), .noProject, .unresolvedMembership])
        XCTAssertEqual(groups.map(\.count), [1, 2, 3])
        XCTAssertEqual(groups.last?.rows.map(\.id), [legacy.id, unresolved.id])
        XCTAssertEqual(project(tasks, memberships, scope: .space(space), state: state)
            .flatMap(\.rows).map(\.id), [projected.id, direct.id])
        XCTAssertEqual(project(tasks, memberships, scope: .unassigned, state: state)
            .flatMap(\.rows).map(\.id), [unassigned.id])
    }

    func testProjectGroupingUsesStableIDsAndOrdersByDisplayName() throws {
        let firstID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))
        let secondID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2))
        let space = UUID()
        let first = try task("First")
        let second = try task("Second")
        let memberships: [UUID: TaskPresentationMembership] = [
            first.id: .project(id: firstID, spaceID: space),
            second.id: .project(id: secondID, spaceID: space),
        ]
        var state = TaskPresentationState()
        state.grouping = .project
        XCTAssertEqual(project([second, first], memberships, names: [firstID: "Plan", secondID: "Plan"],
                               state: state).map(\.id), [.project(firstID), .project(secondID)])
        XCTAssertEqual(project([second, first], memberships, names: [firstID: "Work", secondID: "Home"],
                               state: state).map(\.id), [.project(secondID), .project(firstID)])
    }

    func testBoardUsesDeepestMatchingCardsAndListKeepsTheContextTree() throws {
        let leaf = SubtaskItem(title: "Leaf", status: .blocked)
        let child = SubtaskItem(title: "Child", status: .inProgress, children: [leaf])
        let root = try task("Root", children: [child])
        var state = TaskPresentationState()
        state.layout = .board
        state.grouping = .priority
        let lanes = project([root], state: state)
        XCTAssertEqual(lanes.map(\.id), [.status(.toDo), .status(.inProgress), .status(.blocked)])
        XCTAssertEqual(lanes.map(\.count), [0, 0, 1])
        let boardRoot = try XCTUnwrap(lanes.last?.rows.first)
        let boardParent = try XCTUnwrap(boardRoot.children.first)
        let blockedLeaf = try XCTUnwrap(boardParent.children.first)
        XCTAssertEqual(boardRoot.id, root.id)
        XCTAssertEqual(boardParent.id, child.id)
        XCTAssertTrue(boardRoot.isContextOnly)
        XCTAssertTrue(boardParent.isContextOnly)
        XCTAssertEqual(blockedLeaf.id, leaf.id)
        XCTAssertEqual(blockedLeaf.rootTaskID, root.id)
        XCTAssertEqual(blockedLeaf.parentID, child.id)
        XCTAssertEqual(blockedLeaf.parentTitle, "Child")
        XCTAssertFalse(blockedLeaf.isContextOnly)
        XCTAssertTrue(blockedLeaf.children.isEmpty)
        let board = WorkspaceCollection(groups: lanes, board: true, collapsedGroups: [], collapsedBranches: [])
        let block = try XCTUnwrap(board.sections.last?.boardGroups.first)
        XCTAssertEqual(block.root.row.id, root.id)
        XCTAssertEqual(block.contents.map(\.row.id), [leaf.id])

        let direct = SubtaskItem(title: "Outside the branch", status: .blocked)
        let mixed = try task("Mixed", children: [child, direct])
        let mixedBoard = WorkspaceCollection(
            groups: project([mixed], state: state), board: true, collapsedGroups: [], collapsedBranches: [])
        let mixedBlock = try XCTUnwrap(mixedBoard.sections.last?.boardGroups.first)
        XCTAssertEqual(mixedBlock.contents.map(\.row.id), [child.id, leaf.id, direct.id])
        XCTAssertEqual(mixedBlock.branchSeparators, [try XCTUnwrap(mixedBlock.contents.last?.id)])

        state.statuses = [.blocked]
        XCTAssertEqual(project([root], state: state).map(\.count), [0, 0, 1])
        state.statuses = []
        state.search = "Root"
        XCTAssertEqual(project([root], state: state).flatMap(\.rows).map(\.id), [root.id])
        state.search = ""
        state.layout = .list
        state.grouping = .status
        let blockedRoot = try XCTUnwrap(project([root], state: state).last?.rows.first)
        let blockedChild = try XCTUnwrap(blockedRoot.children.first)
        XCTAssertEqual([blockedRoot.id, blockedChild.id, blockedChild.children.first?.id],
                       [root.id, child.id, leaf.id])
        XCTAssertTrue(blockedRoot.isContextOnly)
        XCTAssertTrue(blockedChild.isContextOnly)
    }

    func testCompletedTreesAreHiddenUntilRevealedAndChildrenKeepTheirOwnStatus() throws {
        let activeChild = SubtaskItem(title: "Still active", status: .inProgress)
        let doneRoot = try task("Done parent", status: .done, children: [activeChild])
        let activeGrandchild = SubtaskItem(title: "Active grandchild")
        let doneChild = SubtaskItem(title: "Done child", status: .done, children: [activeGrandchild])
        let activeRoot = try task("Active parent", children: [doneChild])
        var state = boardState()
        let activeLanes = project([doneRoot, activeRoot], state: state)
        XCTAssertEqual(activeLanes.map(\.count), [1, 0, 0])
        XCTAssertEqual(activeLanes.first?.rows.first?.children.first?.children.first?.id, activeGrandchild.id)
        XCTAssertEqual(project([doneRoot], state: state).map(\.count), [0, 0, 0])

        state.showCompleted = true
        let allLanes = project([doneRoot, activeRoot], state: state)
        XCTAssertEqual(allLanes.map(\.id), [.status(.toDo), .status(.inProgress), .status(.blocked),
                                            .status(.done), .status(.dropped)])
        XCTAssertEqual(allLanes.map(\.count), [1, 1, 0, 0, 0])
        XCTAssertTrue(try XCTUnwrap(allLanes[1].rows.first).isContextOnly)
        XCTAssertEqual(allLanes[1].rows.first?.children.first?.id, activeChild.id)
        XCTAssertEqual(allLanes[1].rows.first?.children.first?.parentTitle, doneRoot.title)

        let finished = SubtaskItem(title: "Finished", status: .done)
        let fallback = try task("Waiting for next step", children: [finished])
        state.showCompleted = false
        XCTAssertEqual(project([fallback], state: state).flatMap(\.rows).map(\.id), [fallback.id])
        state.showCompleted = true
        let doneGroup = try XCTUnwrap(project([fallback], state: state).first { $0.id == .status(.done) })
        XCTAssertEqual(doneGroup.rows.first?.children.first?.id, finished.id)
        XCTAssertTrue(try XCTUnwrap(doneGroup.rows.first).isContextOnly)
    }

    func testManualOrderUsesLegacyBucketSlotsAndChildInventoryOrder() throws {
        let legacy = Project(name: "Work")
        let firstChild = SubtaskItem(title: "First")
        let secondChild = SubtaskItem(title: "Second", priority: .high)
        let unordered = try task("Unordered", legacyProject: legacy)
        let otherBucket = try task("Other", status: .blocked, legacyProject: legacy, order: -100)
        let tie1 = try task("Tie 1", legacyProject: legacy, order: -2)
        let tie2 = try task("Tie 2", legacyProject: legacy, order: -2, children: [firstChild, secondChild])
        let last = try task("Last", legacyProject: legacy, order: .max)
        var state = TaskPresentationState()
        state.grouping = .ungrouped
        let group = try XCTUnwrap(project([unordered, otherBucket, tie1, tie2, last], state: state).first)
        XCTAssertEqual(group.rows.map(\.id), [tie1.id, otherBucket.id, tie2.id, unordered.id, last.id])
        XCTAssertEqual(group.rows[2].children.map(\.id), [firstChild.id, secondChild.id])
    }

    func testPriorityAndDeadlineOrderingUseManualTieBreakAndSortSiblings() throws {
        let date = Date(timeIntervalSince1970: 2_000_000_000)
        let low = SubtaskItem(title: "Low", priority: .low, deadline: date)
        let high = SubtaskItem(title: "High", priority: .high)
        let noPriority = try task("None", order: 1)
        let a = try task("A", priority: .high, deadline: date, order: 3)
        let b = try task("B", priority: .high, deadline: date, order: 2, children: [low, high])
        let beyondSentinel = try task("Later", priority: .low, deadline: .distantFuture.addingTimeInterval(1))
        let tasks = [a, noPriority, b, beyondSentinel]
        var state = TaskPresentationState()
        state.grouping = .ungrouped
        state.order = .priority
        let priority = try XCTUnwrap(project(tasks, state: state).first)
        XCTAssertEqual(priority.rows.map(\.id), [b.id, a.id, beyondSentinel.id, noPriority.id])
        XCTAssertEqual(priority.rows.first?.children.map(\.id), [high.id, low.id])

        state.order = .deadline
        let deadline = try XCTUnwrap(project(tasks, state: state).first)
        XCTAssertEqual(deadline.rows.map(\.id), [b.id, a.id, beyondSentinel.id, noPriority.id])
        XCTAssertEqual(deadline.rows.first?.children.map(\.id), [low.id, high.id])
    }

    func testDeadlineGroupingAndCombinedFiltersUseCurrentCalendarAndOwnMetadata() throws {
        let cal = calendar
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 12)))
        let week = try XCTUnwrap(cal.dateInterval(of: .weekOfYear, for: now))
        let weekChild = SubtaskItem(title: "Due this week", priority: .high,
                                    deadline: now.addingTimeInterval(86_400))
        let today = try task("Due now", priority: .medium, deadline: now, children: [weekChild])
        let overdue = try task("Due earlier today", priority: .low, deadline: now.addingTimeInterval(-1))
        let later = try task("Next week", deadline: week.end)
        let undated = try task("None")
        let tasks = [undated, later, today, overdue]
        var state = TaskPresentationState()
        state.grouping = .deadline
        let groups = project(tasks, state: state, now: now)
        XCTAssertEqual(groups.map(\.id), [.deadline(.overdue), .deadline(.today),
                                          .deadline(.thisWeek), .deadline(.later), .deadline(.none)])
        XCTAssertEqual(groups.map(\.count), [1, 1, 1, 1, 1])
        XCTAssertEqual(groups[2].rows.first?.isContextOnly, true)

        state.grouping = .priority
        XCTAssertEqual(project(tasks, state: state, now: now).map(\.id),
                       [.priority(.high), .priority(.medium), .priority(.low), .priority(nil)])
        state.search = "due"
        state.priorities = [.high, nil]
        state.deadlines = [.thisWeek]
        let filtered = try XCTUnwrap(project(tasks, state: state, now: now).first)
        XCTAssertEqual(filtered.id, .priority(.high))
        XCTAssertEqual(filtered.count, 1)
        XCTAssertEqual(filtered.rows.first?.children.map(\.id), [weekChild.id])
    }

    func testDisplayStateIsIndependentPerScopeIncludingSameUUIDInDifferentKinds() {
        let id = UUID()
        var states = TaskPresentationStateByScope()
        states[.project(id)].layout = .board
        states[.project(id)].order = .deadline
        states[.project(id)].search = "review"
        states[.project(id)].collapsedGroups.insert(.status(.blocked))
        states[.space(id)].grouping = .project

        XCTAssertEqual(states[.project(id)].layout, .board)
        XCTAssertEqual(states[.project(id)].order, .deadline)
        XCTAssertEqual(states[.project(id)].search, "review")
        XCTAssertEqual(states[.project(id)].collapsedGroups, [.status(.blocked)])
        XCTAssertEqual(states[.space(id)].grouping, .project)
        XCTAssertEqual(states[.space(id)].search, "")
        XCTAssertEqual(states[.all], TaskPresentationState())
        XCTAssertEqual(states[.unassigned], TaskPresentationState())
    }

    @MainActor
    func testDefaultLayoutPersistsAndRespectsPerScopeChoices() throws {
        let suite = "FocusTracker.layout-test.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let navigation = TaskWorkspaceNavigation(settings: settings)
        let project = TaskPresentationScope.project(UUID())
        let other = TaskPresentationScope.space(UUID())
        navigation.display[project].search = "keep this search"
        navigation.display[other].layout = .board

        navigation.setDefaultLayout(.board, in: .all)
        XCTAssertEqual(navigation.display[project].layout, .board)
        XCTAssertEqual(navigation.display[project].search, "keep this search")
        XCTAssertEqual(TaskWorkspaceNavigation(settings: settings).display[.all].layout, .board)

        navigation.display[project].layout = .list
        navigation.setDefaultLayout(.board, in: .all)
        XCTAssertEqual(navigation.display[project].layout, .list)
        navigation.setDefaultLayout(.board, in: project)
        XCTAssertEqual(navigation.display[project].layout, .board)
        navigation.reset()
        XCTAssertEqual(navigation.display[.all].layout, .board)
    }

    @MainActor
    func testWorkspaceKeyboardSelectionUsesVisibleOccurrencesAndDetailBackPreservesScope() throws {
        let child = SubtaskItem(title: "Child", status: .blocked)
        let secondChild = SubtaskItem(title: "Another child", status: .blocked)
        let parent = try task("Parent", children: [child, secondChild])
        let standalone = try task("Standalone")
        var display = TaskPresentationState()
        display.layout = .board
        let groups = project([parent, standalone], state: display, now: .now)
        let collection = WorkspaceCollection(groups: groups, board: true, collapsedGroups: [], collapsedBranches: [])
        let first = try XCTUnwrap(collection.nearest(to: nil))
        XCTAssertEqual(first.target, .task(standalone.id))
        let nextLane = try XCTUnwrap(collection.next(.rightArrow, from: first))
        XCTAssertEqual(nextLane.group, .status(.blocked))
        let blockedSection = try XCTUnwrap(collection.sections.first { $0.id == .status(.blocked) })
        let childRow = try XCTUnwrap(blockedSection.lines.last)
        XCTAssertEqual(nextLane.target, .subtask(taskID: parent.id, id: child.id))
        XCTAssertEqual(childRow.id.target, .subtask(taskID: parent.id, id: secondChild.id))
        XCTAssertTrue(try XCTUnwrap(blockedSection.lines.first).row.isContextOnly)
        XCTAssertEqual(collection.nearest(to: blockedSection.lines.first?.id), first)
        XCTAssertEqual(collection.next(.downArrow, from: nextLane), childRow.id)

        let navigation = TaskWorkspaceNavigation()
        let scope = TaskPresentationScope.project(UUID())
        navigation.navigate(to: scope)
        navigation.display[scope] = display
        navigation.highlighted = first
        navigation.open(first.target)
        navigation.open(childRow.id.target)
        navigation.back()
        XCTAssertEqual(navigation.detail, first.target)
        navigation.back()
        XCTAssertEqual(navigation.selection, first.target)
        XCTAssertEqual(navigation.scope, scope)
        XCTAssertEqual(navigation.display[scope].layout, .board)
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }

    private func task(
        _ title: String,
        status: TaskStatus = .toDo,
        legacyProject: Project? = nil,
        priority: Priority? = nil,
        deadline: Date? = nil,
        notes: String? = nil,
        order: Int? = nil,
        children: [SubtaskItem] = []
    ) throws -> TaskItem {
        try TaskItem(title: title, categories: [Category(name: "Test")], status: status,
                     project: legacyProject, priority: priority, deadline: deadline, notes: notes,
                     order: order, subtasks: children)
    }

    private func project(
        _ tasks: [TaskItem],
        _ memberships: [UUID: TaskPresentationMembership] = [:],
        names: [UUID: String] = [:],
        scope: TaskPresentationScope = .all,
        state: TaskPresentationState,
        now: Date = Date(timeIntervalSince1970: 0)
    ) -> [TaskPresentationGroup] {
        TaskPresentation.groups(tasks: tasks, membershipByTaskID: memberships, projectNames: names,
                                scope: scope, state: state, now: now, calendar: calendar)
    }

    private func boardState() -> TaskPresentationState {
        var state = TaskPresentationState()
        state.layout = .board
        return state
    }
}
