import XCTest
@testable import FocusTracker

@MainActor
final class TaskWorkspaceIntegrationTests: XCTestCase {
    private enum FixtureError: Error { case notLoaded }

    private let fixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("fixtures/sample-vault", isDirectory: true)

    func testBootstrapResolvesCatalogAndFeedsBothLayoutsWithoutTaskWrites() async throws {
        let environment = try makeEnvironment()
        defer { clean(environment) }
        let store = VaultStore(vaultURL: environment.vault)
        let original = try await loadedTasks(from: store)
        let roadmap = try XCTUnwrap(original.first { $0.title == "Plan Q4 roadmap" })
        let passport = try XCTUnwrap(original.first { $0.title == "Renew passport" })
        let reading = try XCTUnwrap(original.first { $0.title == "Read Deep Work" })
        let space = SpaceRecord(name: "Studio")
        let project = ProjectRecord(name: "Roadmap renamed", spaceID: space.id, legacyProjectName: "Work")
        let standalone = ProjectRecord(name: "Reading")
        let oldCatalog = try await store.loadHierarchy()
        let before = try taskBytes(environment.vault)
        _ = try await store.saveHierarchy(
            VaultHierarchy(spaces: [space], projects: [project, standalone], placements: [
                TaskPlacementRecord(taskID: passport.id, spaceID: space.id),
                TaskPlacementRecord(taskID: reading.id, projectID: standalone.id)
            ]), replacing: oldCatalog)

        let model = try await configuredModel(environment)
        let catalog = TaskWorkspaceCatalog(tasks: model.tasks, hierarchy: model.taskHierarchy)
        XCTAssertFalse(model.taskHierarchyUnavailable)
        XCTAssertEqual(catalog.projectNames[project.id], "Roadmap renamed")
        XCTAssertEqual(catalog.membershipByTaskID[roadmap.id], .project(id: project.id, spaceID: space.id))
        XCTAssertEqual(catalog.membershipByTaskID[passport.id], .space(space.id))
        XCTAssertEqual(catalog.membershipByTaskID[reading.id], .project(id: standalone.id, spaceID: nil))
        XCTAssertEqual(catalog.placementLabel(for: roadmap.id), "Studio / Roadmap renamed")
        XCTAssertEqual(catalog.placementLabel(for: roadmap.id, includeParentSpace: false), "Roadmap renamed")
        XCTAssertEqual(catalog.placementLabel(for: passport.id), "Studio")
        XCTAssertEqual(catalog.placementLabel(for: passport.id, includeParentSpace: false), "Studio")
        XCTAssertEqual(catalog.placementLabel(for: reading.id), "Reading")

        let list = groups(model, catalog: catalog, scope: .space(space.id), layout: .list)
        XCTAssertEqual(Set(list.flatMap(\.rows).map(\.rootTaskID)), [roadmap.id, passport.id])
        let board = groups(model, catalog: catalog, scope: .project(project.id), layout: .board)
        let blockedLane = try XCTUnwrap(board.first { $0.id == .status(.blocked) })
        XCTAssertEqual(blockedLane.rows.map(\.rootTaskID), [roadmap.id])
        let blockedChild = try XCTUnwrap(roadmap.subtasks.last?.children.first)
        XCTAssertFalse(OutlineRowID.subtask(taskID: roadmap.id, id: blockedChild.id)
            .canStartWorkspaceFocus(in: model.tasks))
        XCTAssertTrue(OutlineRowID.task(roadmap.id).canStartWorkspaceFocus(in: model.tasks))
        XCTAssertEqual(try taskBytes(environment.vault), before)
    }

    func testReloadResolvesProjectMoveAndKeepsInvalidPlacementOutOfUnassigned() async throws {
        let environment = try makeEnvironment()
        defer { clean(environment) }
        let store = VaultStore(vaultURL: environment.vault)
        let original = try await loadedTasks(from: store)
        let roadmap = try XCTUnwrap(original.first { $0.title == "Plan Q4 roadmap" })
        let passport = try XCTUnwrap(original.first { $0.title == "Renew passport" })
        let first = SpaceRecord(name: "Studio")
        let second = SpaceRecord(name: "Personal")
        var project = ProjectRecord(name: "Work", spaceID: first.id, legacyProjectName: "Work")
        let placements = [TaskPlacementRecord(taskID: passport.id, spaceID: UUID())]
        let previous = try await store.loadHierarchy()
        let hierarchy = VaultHierarchy(spaces: [first, second], projects: [project], placements: placements)
        let current = try await store.saveHierarchy(hierarchy, replacing: previous)
        let model = try await configuredModel(environment)

        project.spaceID = second.id
        var moved = hierarchy
        moved.projects = [project]
        _ = try await store.saveHierarchy(moved, replacing: current)
        await model.reloadVault()
        let catalog = TaskWorkspaceCatalog(tasks: model.tasks, hierarchy: model.taskHierarchy)
        XCTAssertEqual(catalog.membershipByTaskID[roadmap.id], .project(id: project.id, spaceID: second.id))
        XCTAssertEqual(catalog.membershipByTaskID[passport.id], .unresolved)
        XCTAssertEqual(catalog.placementLabel(for: roadmap.id), "Personal / Work")
        XCTAssertNil(catalog.placementLabel(for: passport.id))
        XCTAssertTrue(groups(model, catalog: catalog, scope: .space(first.id), layout: .list).isEmpty)
        XCTAssertEqual(Set(groups(model, catalog: catalog, scope: .space(second.id), layout: .board)
            .flatMap(\.rows).map(\.rootTaskID)), [roadmap.id])
        XCTAssertFalse(groups(model, catalog: catalog, scope: .unassigned, layout: .list)
            .flatMap(\.rows).contains { $0.rootTaskID == passport.id })
        XCTAssertTrue(groups(model, catalog: catalog, scope: .all, layout: .list)
            .flatMap(\.rows).contains { $0.rootTaskID == passport.id })
    }

    func testUnreadableCatalogLeavesLegacyProjectsBrowsableWithStableIDs() async throws {
        let environment = try makeEnvironment()
        defer { clean(environment) }
        let model = try await configuredModel(environment)
        let first = TaskWorkspaceCatalog(tasks: model.tasks, hierarchy: model.taskHierarchy)
        let work = try XCTUnwrap(first.projects.first { $0.name == "Work" })
        let file = environment.vault.appendingPathComponent("Tasks", isDirectory: true)
            .appendingPathComponent(VaultHierarchyFile.fileName)
        try "version: 99\n".write(to: file, atomically: true, encoding: .utf8)
        await model.reloadVault()

        XCTAssertTrue(model.taskHierarchyUnavailable)
        let second = TaskWorkspaceCatalog(tasks: model.tasks, hierarchy: model.taskHierarchy)
        XCTAssertEqual(second.projects.first { $0.name == "Work" }?.id, work.id)
        XCTAssertTrue(groups(model, catalog: second, scope: .project(work.id), layout: .list)
            .flatMap(\.rows).contains { $0.title == "Plan Q4 roadmap" })
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "version: 99\n")
    }

    func testWorkspaceWritesMaterializeLegacyProjectMoveTreeAndPersistPlacement() async throws {
        let environment = try makeEnvironment()
        defer { clean(environment) }
        let model = try await configuredModel(environment)
        let originalBytes = try taskBytes(environment.vault)
        let roadmap = try XCTUnwrap(model.tasks.first { $0.title == "Plan Q4 roadmap" })
        let initial = TaskWorkspaceCatalog(tasks: model.tasks, hierarchy: model.taskHierarchy)
        let work = try XCTUnwrap(initial.projects.first { $0.name == "Work" })
        let context = model.taskWriteContext
        let empty = try XCTUnwrap(model.taskHierarchySnapshot)
        try await model.editWorkspaceHierarchy(.createSpace(" Studio ", icon: "camera"),
                                               replacing: empty, context: context)
        let studio = try XCTUnwrap(model.taskHierarchy.spaces.first)
        XCTAssertEqual(studio.name, "Studio")
        XCTAssertEqual(studio.icon, "camera")
        do {
            try await model.editWorkspaceHierarchy(.createSpace("Stale"), replacing: empty, context: context)
            XCTFail("An old catalog revision should be refused")
        } catch let error as VaultHierarchyError {
            XCTAssertEqual(error, .staleHierarchy)
        }
        let spaceSnapshot = try XCTUnwrap(model.taskHierarchySnapshot)
        try await model.editWorkspaceHierarchy(.createSpace("Personal"), replacing: spaceSnapshot, context: context)
        let personal = try XCTUnwrap(model.taskHierarchy.spaces.last)
        XCTAssertNil(personal.icon)
        let projectSnapshot = try XCTUnwrap(model.taskHierarchySnapshot)
        try await model.editWorkspaceHierarchy(.createProject("Reading", spaceID: personal.id),
                                               replacing: projectSnapshot, context: context)
        let renameSpaceSnapshot = try XCTUnwrap(model.taskHierarchySnapshot)
        try await model.editWorkspaceHierarchy(.renameSpace(studio.id, "Team"),
                                               replacing: renameSpaceSnapshot, context: context)
        XCTAssertEqual(model.taskHierarchy.spaces.first { $0.id == studio.id }?.name, "Team")
        XCTAssertEqual(model.taskHierarchy.spaces.first { $0.id == studio.id }?.icon, "camera")
        let beforeMove = try XCTUnwrap(model.taskHierarchySnapshot)
        try await model.editWorkspaceHierarchy(.editSpace(studio.id, name: "Team", icon: "hammer"),
                                               replacing: beforeMove, context: context)
        let beforeProjectMove = try XCTUnwrap(model.taskHierarchySnapshot)
        try await model.editWorkspaceHierarchy(.editProject(work.id, name: "Roadmap", spaceID: studio.id),
                                               replacing: beforeProjectMove, context: context)
        let materialized = try XCTUnwrap(model.taskHierarchy.projects.first { $0.id == work.id })
        XCTAssertEqual(materialized.legacyProjectName, "Work")
        XCTAssertEqual(materialized.name, "Roadmap")
        XCTAssertEqual(materialized.spaceID, studio.id)
        try await model.renameProject(from: "Work", to: "Roadmap revised")
        let renamed = TaskWorkspaceCatalog(tasks: model.tasks, hierarchy: model.taskHierarchy)
        XCTAssertEqual(renamed.membershipByTaskID[roadmap.id], .project(id: work.id, spaceID: studio.id))
        XCTAssertEqual(renamed.projectNames[work.id], "Roadmap revised")
        let beforePlacement = try XCTUnwrap(model.taskHierarchySnapshot)
        try await model.editWorkspaceHierarchy(.placeTask(roadmap.id, .space(personal.id)),
                                               replacing: beforePlacement, context: context)
        let reopened = try await configuredModel(environment)
        let catalog = TaskWorkspaceCatalog(tasks: reopened.tasks, hierarchy: reopened.taskHierarchy)
        XCTAssertEqual(catalog.membershipByTaskID[roadmap.id], .space(personal.id))
        XCTAssertEqual(catalog.projectNames[work.id], "Roadmap revised")
        XCTAssertEqual(catalog.spaces.first { $0.id == studio.id }?.icon, "hammer")
        XCTAssertEqual(try taskBytes(environment.vault), originalBytes)
    }

    func testWorkspaceMarkdownPersistsAtBothLevelsAndRejectsStaleDraftAfterReload() async throws {
        let environment = try makeEnvironment()
        defer { clean(environment) }
        let model = try await configuredModel(environment)
        let task = try XCTUnwrap(model.tasks.first { $0.title == "Plan Q4 roadmap" })
        let child = try XCTUnwrap(task.subtasks.last?.children.first)
        let file = environment.vault.appendingPathComponent("Tasks/Plan Q4 roadmap.md")
        let original = try FrontmatterCodec.split(String(contentsOf: file, encoding: .utf8))
        let context = model.taskWriteContext
        let root = try await model.workspaceMarkdown(taskID: task.id, subtaskID: nil, context: context)
        XCTAssertEqual(root.markdown, original.body)
        let nested = try await model.workspaceMarkdown(taskID: task.id, subtaskID: child.id, context: context)
        XCTAssertEqual(nested.markdown, "")
        try await model.saveWorkspaceMarkdown("Nested **notes**\n\n- One", replacing: nested, context: context)
        await model.reloadVault()
        do {
            try await model.saveWorkspaceMarkdown("Stale edit", replacing: root, context: context)
            XCTFail("A draft must retain its original revision across a reload")
        } catch let error as VaultStoreError {
            XCTAssertEqual(error, .vaultChangedExternally(id: task.id, fileName: root.fileName))
        }
        let fresh = try await model.workspaceMarkdown(taskID: task.id, subtaskID: nil, context: context)
        XCTAssertEqual(fresh.markdown, original.body)
        try await model.saveWorkspaceMarkdown("Updated parent\n\n---\n\nMore", replacing: fresh, context: context)
        let reopened = try await configuredModel(environment)
        let saved = try await reopened.workspaceMarkdown(taskID: task.id, subtaskID: child.id,
                                                         context: reopened.taskWriteContext)
        XCTAssertEqual(saved.markdown, "Nested **notes**\n\n- One")
        let after = try FrontmatterCodec.split(String(contentsOf: file, encoding: .utf8))
        XCTAssertEqual(after.frontmatter, original.frontmatter)
        XCTAssertTrue(after.body.hasPrefix("Updated parent\n\n---\n\nMore"))
        XCTAssertTrue(after.body.contains(child.id.uuidString))
        XCTAssertEqual(reopened.tasks.first { $0.id == task.id }, task)
        try await reopened.saveWorkspaceMarkdown("", replacing: saved, context: reopened.taskWriteContext)
        let cleared = try FrontmatterCodec.split(String(contentsOf: file, encoding: .utf8))
        XCTAssertEqual(cleared.body, "Updated parent\n\n---\n\nMore")
    }

    func testTaskEditorsPersistMetadataAndDescriptionsTogetherAndRejectStalePair() async throws {
        let environment = try makeEnvironment()
        defer { clean(environment) }
        let model = try await configuredModel(environment)
        let context = model.taskWriteContext
        let task = try TaskItem(title: "Author a note", categories: [Category(name: "Test")])
        try await model.createTask(task, context: context, markdown: .create("# Initial"))
        let initial = try await model.workspaceMarkdown(taskID: task.id, subtaskID: nil, context: context)
        XCTAssertEqual(initial.markdown, "# Initial")

        let child = SubtaskItem(title: "Draft")
        let withChild = try await model.saveSubtaskForm(child, expected: task, original: nil, context: context,
                                                       markdown: .create("Draft *notes*"))
        let fresh = try await model.workspaceMarkdown(taskID: task.id, subtaskID: nil, context: context)
        let file = environment.vault.appendingPathComponent("Tasks/\(fresh.fileName)")
        let preserved = try Data(contentsOf: file)
        var edited = withChild
        edited.title = "Publish a note"

        do {
            try await model.updateTask(edited, expected: withChild, context: context,
                                       markdown: .edit("Stale body", replacing: initial))
            XCTFail("A stale Markdown draft must prevent the metadata write")
        } catch let error as VaultStoreError {
            XCTAssertEqual(error, .vaultChangedExternally(id: task.id, fileName: initial.fileName))
        }
        XCTAssertEqual(try Data(contentsOf: file), preserved)

        try await model.updateTask(edited, expected: withChild, context: context,
                                   markdown: .edit("Published **notes**", replacing: fresh))
        let updated = try XCTUnwrap(model.tasks.first { $0.id == task.id })
        let nestedDraft = try await model.workspaceMarkdown(taskID: task.id, subtaskID: child.id, context: context)
        var editedChild = child
        editedChild.effort = .xl
        try await model.saveSubtaskForm(editedChild, expected: updated, original: child, context: context,
                                        markdown: .edit("Final *notes*", replacing: nestedDraft))
        let reopened = try await configuredModel(environment)
        let readTask = try XCTUnwrap(reopened.tasks.first { $0.id == task.id })
        let rootDescription = try await reopened.workspaceMarkdown(
            taskID: task.id, subtaskID: nil, context: reopened.taskWriteContext)
        let childDescription = try await reopened.workspaceMarkdown(
            taskID: task.id, subtaskID: child.id, context: reopened.taskWriteContext)
        XCTAssertEqual(readTask.title, "Publish a note")
        XCTAssertEqual(readTask.subtasks, [editedChild])
        XCTAssertEqual(rootDescription.markdown, "Published **notes**")
        XCTAssertEqual(childDescription.markdown, "Final *notes*")
    }

    func testNestedVaultTasksLoadAndKeepTheirFolderOnUpdateAndRename() async throws {
        let environment = try makeEnvironment()
        defer { clean(environment) }
        let tasks = environment.vault.appendingPathComponent("Tasks")
        let path = "Studio/Roadmap/Tasks/Plan Q4 roadmap.md"
        let original = tasks.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: tasks.appendingPathComponent("Plan Q4 roadmap.md"), to: original)
        let page = tasks.appendingPathComponent("Studio/Roadmap/Roadmap.md")
        try "# Roadmap\n\nDecisions and project resources.".write(to: page, atomically: true, encoding: .utf8)
        let store = VaultStore(vaultURL: environment.vault)
        let loaded = try await loadedTasks(from: store)
        XCTAssertEqual(loaded.count, 3)
        let task = try XCTUnwrap(loaded.first { $0.title == "Plan Q4 roadmap" })
        XCTAssertFalse(task.subtasks.isEmpty)
        let draft = try await store.workspaceMarkdown(taskID: task.id, subtaskID: nil)
        XCTAssertEqual(draft.fileName, path)
        try await store.saveWorkspaceMarkdown("Project task body", replacing: draft)
        var updated = task
        updated.effort = .xl
        _ = try await store.update(updated)
        _ = try await store.rename(updated, to: "Q4 priorities")
        let renamed = original.deletingLastPathComponent().appendingPathComponent("Q4 priorities.md")
        let saved = try FrontmatterCodec.split(String(contentsOf: renamed, encoding: .utf8))
        XCTAssertEqual(saved.body, "Project task body")
        let reopened = try await loadedTasks(from: VaultStore(vaultURL: environment.vault))
        XCTAssertEqual(reopened.first { $0.id == task.id }?.title, "Q4 priorities")
        XCTAssertEqual(reopened.first { $0.id == task.id }?.effort, .xl)
        XCTAssertEqual(try String(contentsOf: page, encoding: .utf8), "# Roadmap\n\nDecisions and project resources.")

        let nestedRevision = try await store.workspaceMarkdown(taskID: task.id, subtaskID: nil)
        let bytesBefore = try Data(contentsOf: renamed)
        let replacement = environment.root.appendingPathComponent("relocated")
        try FileManager.default.moveItem(at: renamed.deletingLastPathComponent(), to: replacement)
        try FileManager.default.createSymbolicLink(at: renamed.deletingLastPathComponent(), withDestinationURL: replacement)
        do {
            try await store.saveWorkspaceMarkdown("Must be refused", replacing: nestedRevision)
            XCTFail("A symlink must not redirect reads or writes out of the task bucket")
        } catch let error as VaultStoreError {
            XCTAssertEqual(error, .vaultChangedExternally(id: task.id, fileName: "Studio/Roadmap/Tasks/Q4 priorities.md"))
        }
        let external = replacement.appendingPathComponent(renamed.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: external), bytesBefore)
    }

    func testProjectPageEditsPersistAndFollowStableIDAcrossLogicalMove() async throws {
        let environment = try makeEnvironment()
        defer { clean(environment) }
        let model = try await configuredModel(environment)
        let context = model.taskWriteContext
        let empty = try XCTUnwrap(model.taskHierarchySnapshot)
        let createdStudio = try await model.editWorkspaceHierarchy(.createSpace("Studio"), replacing: empty, context: context)
        let studio = try XCTUnwrap(createdStudio)
        let studioDraft = try await model.workspaceScopePage(studio, context: context)
        XCTAssertEqual(studioDraft.path, "Studio/Studio.md")
        XCTAssertNil(studioDraft.revision)
        try await model.saveWorkspaceScopePage("# Studio overview", replacing: studioDraft, context: context)
        let studioSnapshot = try XCTUnwrap(model.taskHierarchySnapshot)
        let createdPersonal = try await model.editWorkspaceHierarchy(.createSpace("Personal"),
                                                                    replacing: studioSnapshot, context: context)
        let personal = try XCTUnwrap(createdPersonal)
        let twoSpaces = try XCTUnwrap(model.taskHierarchySnapshot)
        let createdProject = try await model.editWorkspaceHierarchy(.createProject("Roadmap", spaceID: studio),
                                                                    replacing: twoSpaces, context: context)
        let project = try XCTUnwrap(createdProject)
        let projectURL = environment.vault.appendingPathComponent("Tasks/Studio/Roadmap/Roadmap.md")
        try FileManager.default.createDirectory(at: projectURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("---\r\ncustom: keep me\r\n---\r\n# Existing project\r\n".utf8).write(to: projectURL)
        let draft = try await model.workspaceScopePage(project, context: context)
        XCTAssertEqual(draft.markdown, "# Existing project\r\n")
        try await model.saveWorkspaceScopePage("# Priorities", replacing: draft, context: context)
        let pageBytes = try Data(contentsOf: projectURL)
        let saved = try String(contentsOf: projectURL, encoding: .utf8)
        XCTAssertTrue(saved.contains("custom: keep me\r\n"))
        XCTAssertTrue(saved.contains(project.uuidString))
        let baseline = try XCTUnwrap(model.taskHierarchySnapshot)
        try await model.editWorkspaceHierarchy(.editProject(project, name: "Q4", spaceID: personal),
                                               replacing: baseline, context: context)
        let moved = try await model.workspaceScopePage(project, context: context)
        XCTAssertEqual(moved.path, draft.path)
        XCTAssertEqual(moved.markdown, "# Priorities")
        let preview = try await model.previewWorkspaceFolders(context: context)
        XCTAssertEqual(preview.pages.first { $0.id == project }?.source, "Studio/Roadmap/Roadmap.md")
        XCTAssertEqual(preview.pages.first { $0.id == project }?.destination, "Personal/Q4/Q4.md")
        XCTAssertEqual(try Data(contentsOf: projectURL), pageBytes)
        try Data((saved + "\nWritten in Obsidian").utf8).write(to: projectURL)
        do {
            try await model.saveWorkspaceScopePage("A stale edit", replacing: moved, context: context)
            XCTFail("Page changes made outside the editor must be preserved")
        } catch let error as VaultFolderError {
            XCTAssertEqual(error, .stalePage(draft.path))
        }
    }

    func testWorkspaceFolderPreviewShowsPathsAndLinksWithoutWriting() async throws {
        let environment = try makeEnvironment()
        defer { clean(environment) }
        let store = VaultStore(vaultURL: environment.vault)
        let loaded = try await loadedTasks(from: store)
        let passport = try XCTUnwrap(loaded.first { $0.title == "Renew passport" })
        let studio = SpaceRecord(name: "Studio")
        let roadmap = ProjectRecord(name: "Roadmap", spaceID: studio.id, legacyProjectName: "Work")
        let baseline = try await store.loadHierarchy()
        _ = try await store.saveHierarchy(
            .init(spaces: [studio], projects: [roadmap], placements: [.init(taskID: passport.id, spaceID: studio.id)]),
            replacing: baseline)
        let before = try taskBytes(environment.vault)
        let preview = try await store.previewWorkspaceFolders()
        XCTAssertEqual(Set(preview.pages.map(\.destination)), ["Studio/Studio.md", "Studio/Roadmap/Roadmap.md"])
        let projectTask = try XCTUnwrap(preview.tasks.first { $0.source == "Plan Q4 roadmap.md" })
        XCTAssertEqual(projectTask.destination, "Studio/Roadmap/Tasks/Plan Q4 roadmap.md")
        XCTAssertEqual(projectTask.wikiLink, "[[Tasks/Studio/Roadmap/Roadmap]]")
        XCTAssertEqual(preview.tasks.first { $0.id == passport.id }?.destination, "Studio/Tasks/Renew passport.md")
        XCTAssertFalse(preview.tasks.contains { $0.source == "Read Deep Work.md" })
        XCTAssertEqual(try taskBytes(environment.vault), before)
        let studioURL = environment.vault.appendingPathComponent("Tasks/Studio")
        XCTAssertFalse(FileManager.default.fileExists(atPath: studioURL.path))
        let occupied = studioURL.appendingPathComponent("Roadmap/Tasks/Plan Q4 roadmap.md")
        try FileManager.default.createDirectory(at: occupied.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "A conflicting existing note".write(to: occupied, atomically: true, encoding: .utf8)
        let unassigned = studioURL.appendingPathComponent("Tasks/Read Deep Work.md")
        try FileManager.default.createDirectory(at: unassigned.deletingLastPathComponent(), withIntermediateDirectories: true)
        let flatReading = environment.vault.appendingPathComponent("Tasks/Read Deep Work.md")
        try FileManager.default.moveItem(at: flatReading, to: unassigned)
        let conflict = try await store.previewWorkspaceFolders()
        XCTAssertFalse(conflict.tasks.contains { $0.source == "Studio/Tasks/Read Deep Work.md" })
        XCTAssertTrue(conflict.issues.contains { $0.contains("Studio/Tasks/Read Deep Work.md") })
        XCTAssertFalse(conflict.tasks.contains { $0.id == projectTask.id })
        XCTAssertTrue(conflict.issues.contains { $0.contains("Plan Q4 roadmap.md") })
        XCTAssertEqual(try String(contentsOf: occupied, encoding: .utf8), "A conflicting existing note")
    }

    func testNewTaskKeepsWorkspaceScopeAndFailedCreateRestoresCatalog() async throws {
        let environment = try makeEnvironment()
        defer { clean(environment) }
        let model = try await configuredModel(environment)
        let context = model.taskWriteContext
        let empty = try XCTUnwrap(model.taskHierarchySnapshot)
        let createdSpace = try await model.editWorkspaceHierarchy(.createSpace("Studio"),
                                                                 replacing: empty, context: context)
        let space = try XCTUnwrap(createdSpace)
        let current = try XCTUnwrap(model.taskHierarchySnapshot)
        let createdProject = try await model.editWorkspaceHierarchy(.createProject("Roadmap", spaceID: space),
                                                                   replacing: current, context: context)
        let project = try XCTUnwrap(createdProject)
        let scoped = try TaskItem(title: "Scoped task", categories: [Category(name: "Test")], effort: .xl)
        let direct = try TaskItem(title: "Direct task", categories: [Category(name: "Test")])
        try await model.createScopedTask(scoped, scope: .project(project), context: context)
        try await model.createScopedTask(direct, scope: .space(space), context: context)
        let reopened = try await configuredModel(environment)
        let catalog = TaskWorkspaceCatalog(tasks: reopened.tasks, hierarchy: reopened.taskHierarchy)
        XCTAssertEqual(catalog.membershipByTaskID[scoped.id], .project(id: project, spaceID: space))
        XCTAssertEqual(catalog.membershipByTaskID[direct.id], .space(space))
        XCTAssertEqual(reopened.tasks.first { $0.id == scoped.id }?.effort, .xl)

        let now = Date()
        let invalid = try TaskItem(title: "Future completion", categories: [Category(name: "Test")],
                                   status: .done, completedAt: now.addingTimeInterval(600))
        let store = VaultStore(vaultURL: environment.vault)
        _ = try await loadedTasks(from: store)
        let before = try await store.loadHierarchy()
        do {
            _ = try await store.createScopedTask(invalid, scope: .project(project), now: now)
            XCTFail("Future completion should refuse task creation")
        } catch let error as VaultStoreError {
            guard case .invalidCompletionDate = error else { return XCTFail("Unexpected error: \(error)") }
        }
        let after = try await store.loadHierarchy()
        XCTAssertEqual(after.hierarchy, before.hierarchy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: environment.vault
            .appendingPathComponent("Tasks/Future completion.md").path))
    }

    func testFolderUpgradeOrganizesLegacyProjectsAndPreservesTaskTreeAndLog() async throws {
        let environment = try makeEnvironment()
        defer { clean(environment) }
        let store = VaultStore(vaultURL: environment.vault)
        let tasksURL = environment.vault.appendingPathComponent("Tasks")
        let oldTaskURL = tasksURL.appendingPathComponent("Plan Q4 roadmap.md")
        let newTaskURL = tasksURL.appendingPathComponent("Work/Tasks/Plan Q4 roadmap.md")
        let scopeURL = tasksURL.appendingPathComponent("Work/Work.md")
        let logURL = environment.vault.appendingPathComponent("Logs/2026-09-04.md")
        let originalLog = try Data(contentsOf: logURL)
        let roadmapBytes = try Data(contentsOf: oldTaskURL)
        let roadmap = try FrontmatterCodec.split(String(decoding: roadmapBytes, as: UTF8.self))
        let otherURL = environment.vault.appendingPathComponent("Other.md")
        let oldLink = "[[Tasks/Plan Q4 roadmap#Notes|Roadmap]]"
        try oldLink.write(to: otherURL, atomically: true, encoding: .utf8)
        let unassigned = tasksURL.appendingPathComponent("Read Deep Work.md")
        var unassignedBytes = try Data(contentsOf: unassigned)
        unassignedBytes.append(contentsOf: "\n\(oldLink)\n`\(oldLink)`\n".utf8)
        try unassignedBytes.write(to: unassigned)

        let originalTasks = try await loadedTasks(from: store)
        let preview = try await store.previewWorkspaceFolders()
        XCTAssertTrue(preview.issues.isEmpty)
        XCTAssertTrue(preview.hasChanges)
        XCTAssertTrue(preview.linkUpdates.contains("Read Deep Work.md"))
        XCTAssertEqual(try Data(contentsOf: oldTaskURL), roadmapBytes)
        try await store.applyWorkspaceFolders(preview)

        XCTAssertFalse(FileManager.default.fileExists(atPath: oldTaskURL.path))
        let transformed = try FrontmatterCodec.split(String(contentsOf: newTaskURL, encoding: .utf8))
        XCTAssertEqual(transformed.frontmatter, roadmap.frontmatter)
        XCTAssertTrue(transformed.body.hasPrefix(roadmap.body))
        XCTAssertTrue(transformed.body.contains("[[Tasks/Work/Work]]"))
        XCTAssertEqual(try Data(contentsOf: logURL), originalLog)
        XCTAssertEqual(try String(contentsOf: otherURL, encoding: .utf8), oldLink)
        let unassignedText = try String(contentsOf: unassigned, encoding: .utf8)
        XCTAssertTrue(unassignedText.contains("[[Tasks/Work/Tasks/Plan Q4 roadmap#Notes|Roadmap]]"))
        XCTAssertTrue(unassignedText.contains("`\(oldLink)`"))

        let reopened = VaultStore(vaultURL: environment.vault)
        let reloaded = try await loadedTasks(from: reopened)
        XCTAssertEqual(Set(reloaded.map(\.id)), Set(originalTasks.map(\.id)))
        XCTAssertEqual(reloaded.first { $0.title == "Plan Q4 roadmap" }?.subtasks,
                       originalTasks.first { $0.title == "Plan Q4 roadmap" }?.subtasks)
        let saved = try await reopened.loadHierarchy()
        let project = try XCTUnwrap(saved.hierarchy.projects.first { $0.legacyProjectName == "Work" })
        let page = try WorkspaceScopePage(bytes: Data(contentsOf: scopeURL))
        XCTAssertEqual(page.id, project.id)
        let secondPreview = try await reopened.previewWorkspaceFolders()
        XCTAssertFalse(secondPreview.hasChanges)

        let followUp = try TaskItem(title: "Review migration", categories: [Category(name: "Test")])
        _ = try await reopened.createScopedTask(followUp, scope: .project(project.id), now: .now,
                                                markdown: .create("## Review before release"))
        let followUpURL = tasksURL.appendingPathComponent("Work/Tasks/Review migration.md")
        let followUpBody = try FrontmatterCodec.split(String(contentsOf: followUpURL, encoding: .utf8)).body
        XCTAssertTrue(followUpBody.hasPrefix("## Review before release"))
        XCTAssertTrue(followUpBody.contains("[[Tasks/Work/Work]]"))
        let followUpPreview = try await reopened.previewWorkspaceFolders()
        XCTAssertFalse(followUpPreview.hasChanges)
    }

    func testFolderUpgradeRejectsAnExternallyEditedTaskBeforeWriting() async throws {
        let environment = try makeEnvironment()
        defer { clean(environment) }
        let store = VaultStore(vaultURL: environment.vault)
        let preview = try await store.previewWorkspaceFolders()
        let tasksURL = environment.vault.appendingPathComponent("Tasks")
        let source = tasksURL.appendingPathComponent("Plan Q4 roadmap.md")
        var edited = try Data(contentsOf: source)
        edited.append(contentsOf: "\nExternal edit\n".utf8)
        try edited.write(to: source)
        do {
            try await store.applyWorkspaceFolders(preview)
            XCTFail("A reviewed plan must not overwrite edits made after preview")
        } catch let error as VaultFolderUpgradeError {
            XCTAssertEqual(error, .stalePreview)
        }
        XCTAssertEqual(try Data(contentsOf: source), edited)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tasksURL.appendingPathComponent("Work").path))
    }

    func testInterruptedFolderUpgradeCanContinueFromAFreshPreview() async throws {
        let environment = try makeEnvironment()
        defer { clean(environment) }
        let tasksURL = environment.vault.appendingPathComponent("Tasks")
        let source = tasksURL.appendingPathComponent("Plan Q4 roadmap.md")
        let bytes = try Data(contentsOf: source)
        let failingWriter = AtomicFileWriter { event in
            if case .tempCreated(let temporary) = event,
               temporary.deletingLastPathComponent().standardizedFileURL.path == tasksURL.standardizedFileURL.path {
                throw POSIXError(.EIO)
            }
        }
        let interrupted = VaultStore(vaultURL: environment.vault, fileWriter: failingWriter)
        let preview = try await interrupted.previewWorkspaceFolders()
        do {
            try await interrupted.applyWorkspaceFolders(preview)
            XCTFail("The injected task body write should fail")
        } catch let error as VaultFolderUpgradeError {
            guard case .interrupted = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tasksURL.appendingPathComponent("Work/Work.md").path))

        let resumed = VaultStore(vaultURL: environment.vault)
        let fresh = try await resumed.previewWorkspaceFolders()
        XCTAssertTrue(fresh.issues.isEmpty)
        try await resumed.applyWorkspaceFolders(fresh)
        let completed = try await resumed.previewWorkspaceFolders()
        XCTAssertFalse(completed.hasChanges)
    }

    private struct Environment {
        let root: URL
        let vault: URL
        let suite: String
    }

    private func makeEnvironment() throws -> Environment {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TaskWorkspaceIntegration-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let vault = root.appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.copyItem(at: fixture, to: vault)
        return Environment(root: root, vault: vault, suite: "TaskWorkspaceIntegration-\(UUID())")
    }

    private func clean(_ environment: Environment) {
        try? FileManager.default.removeItem(at: environment.root)
        UserDefaults().removePersistentDomain(forName: environment.suite)
    }

    private func configuredModel(_ environment: Environment) async throws -> AppModel {
        var settings = try AppSettings(suiteName: environment.suite)
        settings.vaultPath = environment.vault.path
        settings.vaultSyncEnabled = false
        let model = AppModel(settings: settings, persistenceDirectory: environment.root.appendingPathComponent("recovery"))
        await model.bootstrap()
        return model
    }

    private func loadedTasks(from store: VaultStore) async throws -> [TaskItem] {
        guard case .loaded(let inventory) = await store.load() else {
            XCTFail("Sample vault could not load")
            throw FixtureError.notLoaded
        }
        return inventory.tasks
    }

    private func taskBytes(_ vault: URL) throws -> [String: Data] {
        let directory = vault.appendingPathComponent("Tasks", isDirectory: true)
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return try Dictionary(uniqueKeysWithValues: urls.filter { $0.pathExtension == "md" }.map {
            ($0.lastPathComponent, try Data(contentsOf: $0))
        })
    }

    private func groups(
        _ model: AppModel, catalog: TaskWorkspaceCatalog, scope: TaskPresentationScope,
        layout: TaskPresentationLayout
    ) -> [TaskPresentationGroup] {
        var state = TaskPresentationState()
        state.layout = layout
        state.showCompleted = true
        return TaskPresentation.groups(tasks: model.tasks, membershipByTaskID: catalog.membershipByTaskID,
                                       projectNames: catalog.projectNames, scope: scope, state: state,
                                       now: Date(), calendar: Calendar(identifier: .gregorian))
    }
}
