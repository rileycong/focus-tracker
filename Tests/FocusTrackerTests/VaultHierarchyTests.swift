import XCTest
@testable import FocusTracker

final class VaultHierarchyTests: XCTestCase {
    private struct ExpectedLoadedVault: Error {}

    private static let sampleVault = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("fixtures/sample-vault", isDirectory: true)

    private var vault: URL!
    private var tasksDirectory: URL { vault.appendingPathComponent("Tasks", isDirectory: true) }
    private var catalog: URL { tasksDirectory.appendingPathComponent(VaultHierarchyFile.fileName) }

    override func setUpWithError() throws {
        vault = FileManager.default.temporaryDirectory
            .appendingPathComponent("VaultHierarchyTests-\(UUID())", isDirectory: true)
        try FileManager.default.copyItem(at: Self.sampleVault, to: vault)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: vault)
    }

    func testCatalogRoundTripsWithoutChangingInventoryTaskBytesOrLogs() async throws {
        let before = try files(in: tasksDirectory)
        let logs = vault.appendingPathComponent("Logs", isDirectory: true)
        let originalLogs = try files(in: logs)
        let counter = VaultStoreSyncHookTests.WriteCounter()
        let store = VaultStore(vaultURL: vault, onVaultWrite: { counter.bump() })
        let originalTasks = try loaded(await store.load())

        let empty = try await store.loadHierarchy()
        XCTAssertEqual(empty.hierarchy, VaultHierarchy())
        _ = try await store.saveHierarchy(empty.hierarchy, replacing: empty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: catalog.path))
        XCTAssertEqual(counter.value, 0)

        let space = SpaceRecord(name: "true")
        let project = ProjectRecord(name: "Roadmap", spaceID: space.id)
        let standalone = ProjectRecord(name: "null", legacyProjectName: "a\r\nb")
        let hierarchy = VaultHierarchy(spaces: [space], projects: [project, standalone])
        let saved = try await store.saveHierarchy(hierarchy, replacing: empty)
        _ = try await store.saveHierarchy(hierarchy, replacing: saved)
        XCTAssertEqual(counter.value, 1)

        let reopened = VaultStore(vaultURL: vault)
        let decoded = try await reopened.loadHierarchy()
        XCTAssertEqual(decoded.hierarchy, hierarchy)
        XCTAssertEqual(decoded.hierarchy.projects.last?.legacyProjectName.map { Data($0.utf8) }, Data("a\r\nb".utf8))
        let reloadedTasks = try loaded(await reopened.load())
        XCTAssertEqual(reloadedTasks, originalTasks)
        var after = try files(in: tasksDirectory)
        XCTAssertNotNil(after.removeValue(forKey: VaultHierarchyFile.fileName))
        XCTAssertEqual(after, before)
        XCTAssertEqual(try files(in: logs), originalLogs)
    }

    func testPreviewGroupsLegacyNamesAndReusesPersistedProvenanceAfterRename() async throws {
        let work = try writeTask("Duplicate project", project: "Work")
        let lower = try writeTask("Different case", project: "work")
        let padded = try writeTask("Whitespace", project: " Work ")
        let blank = try writeTask("Empty scalar", project: "")
        let before = try files(in: tasksDirectory)
        let store = VaultStore(vaultURL: vault)
        let empty = try await store.loadHierarchy()
        let manual = ProjectRecord(name: "Work")
        let snapshot = try await store.saveHierarchy(VaultHierarchy(projects: [manual]), replacing: empty)
        let catalogBeforePreview = try Data(contentsOf: catalog)

        let preview = try await store.previewLegacyProjectMigration()
        let tasks = try loaded(await store.load())
        let roadmap = try XCTUnwrap(tasks.first { $0.title == "Plan Q4 roadmap" })
        let grandchild = try XCTUnwrap(roadmap.subtasks.last?.children.first)
        let unmapped = try XCTUnwrap(tasks.first { $0.title == "Renew passport" })
        let byName = Dictionary(uniqueKeysWithValues: preview.proposedProjects.map { ($0.name, $0) })
        let workProject = try XCTUnwrap(byName["Work"])

        XCTAssertEqual(Set(byName.keys), ["Work", "work", " Work ", ""])
        XCTAssertTrue(preview.proposedProjects.allSatisfy { $0.spaceID == nil })
        XCTAssertEqual(preview.projectIDByTaskID, [
            work.id: workProject.id, roadmap.id: workProject.id,
            lower.id: try XCTUnwrap(byName["work"]).id,
            padded.id: try XCTUnwrap(byName[" Work "]).id,
            blank.id: try XCTUnwrap(byName[""]).id,
        ])
        XCTAssertNil(preview.projectIDByTaskID[grandchild.id])
        XCTAssertNil(preview.projectIDByTaskID[unmapped.id])
        XCTAssertNotEqual(workProject.id, manual.id)
        XCTAssertEqual(try Data(contentsOf: catalog), catalogBeforePreview)
        try await store.validateLegacyProjectMigrationPreview(preview)

        var renamed = workProject
        renamed.name = "Work renamed"
        _ = try await store.saveHierarchy(VaultHierarchy(projects: [manual, renamed]), replacing: snapshot)
        do {
            try await store.validateLegacyProjectMigrationPreview(preview)
            XCTFail("expected the old catalog revision to be stale")
        } catch let error as VaultHierarchyError {
            XCTAssertEqual(error, .staleHierarchy)
        }

        let next = try await VaultStore(vaultURL: vault).previewLegacyProjectMigration()
        XCTAssertEqual(next.projectIDByTaskID[roadmap.id], workProject.id)
        XCTAssertEqual(Set(next.proposedProjects.map(\.name)), ["work", " Work ", ""])
        var after = try files(in: tasksDirectory)
        after.removeValue(forKey: VaultHierarchyFile.fileName)
        XCTAssertEqual(after, before)
    }

    func testPreviewRejectsBodyEditsNewTasksAndMalformedTaskFiles() async throws {
        let store = VaultStore(vaultURL: vault)
        let before = try await store.previewLegacyProjectMigration()
        XCTAssertFalse(FileManager.default.fileExists(atPath: catalog.path))
        let file = tasksDirectory.appendingPathComponent("Plan Q4 roadmap.md")
        var bytes = try Data(contentsOf: file)
        bytes.append(contentsOf: "\n\r\nNew **Markdown**.\r\n".utf8)
        try bytes.write(to: file)

        do {
            try await store.validateLegacyProjectMigrationPreview(before)
            XCTFail("a body-only edit must stale a preview")
        } catch let error as VaultHierarchyError {
            XCTAssertEqual(error, .staleTaskInventory)
        }

        let refreshed = try await store.previewLegacyProjectMigration()
        _ = try writeTask("New task", project: nil)
        do {
            try await store.validateLegacyProjectMigrationPreview(refreshed)
            XCTFail("a new task must stale a preview")
        } catch let error as VaultHierarchyError {
            XCTAssertEqual(error, .staleTaskInventory)
        }

        try Data("no frontmatter".utf8).write(to: tasksDirectory.appendingPathComponent("broken.MD"))
        do {
            _ = try await store.previewLegacyProjectMigration()
            XCTFail("a preview must report skipped Markdown files")
        } catch let error as VaultHierarchyError {
            XCTAssertEqual(error, .incompleteTaskInventory(["broken.MD"]))
        }
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: catalog.path))
    }

    func testPreviewDoesNotRefreshTheTaskWriteBaseline() async throws {
        let store = VaultStore(vaultURL: vault)
        let tasks = try loaded(await store.load())
        var edited = try XCTUnwrap(tasks.first { $0.title == "Plan Q4 roadmap" })
        edited.notes = "Pending local edit"
        let fileName = "Plan Q4 roadmap.md"
        let file = tasksDirectory.appendingPathComponent(fileName)
        var bytes = try Data(contentsOf: file)
        bytes.append(contentsOf: "\nExternal body edit.\n".utf8)
        try bytes.write(to: file)

        let preview = try await store.previewLegacyProjectMigration()
        try await store.validateLegacyProjectMigrationPreview(preview)
        do {
            _ = try await store.update(edited)
            XCTFail("a preview must not bless an external edit for a pending task write")
        } catch let error as VaultStoreError {
            XCTAssertEqual(error, .vaultChangedExternally(id: edited.id, fileName: fileName))
        }
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testSaveRejectsStaleSnapshotsFromAnotherWriterOrVault() async throws {
        let store = VaultStore(vaultURL: vault)
        let other = VaultStore(vaultURL: vault)
        let stale = try await store.loadHierarchy()
        let initiallyAbsent = try await other.loadHierarchy()
        let hierarchy = VaultHierarchy(spaces: [SpaceRecord(name: "External")])
        _ = try await other.saveHierarchy(hierarchy, replacing: initiallyAbsent)
        let bytes = try Data(contentsOf: catalog)
        do {
            _ = try await store.saveHierarchy(VaultHierarchy(spaces: [SpaceRecord(name: "Local")]), replacing: stale)
            XCTFail("a snapshot from before first publication must be stale")
        } catch let error as VaultHierarchyError {
            XCTAssertEqual(error, .staleHierarchy)
        }
        XCTAssertEqual(try Data(contentsOf: catalog), bytes)

        let foreignVault = vault.appendingPathComponent("second-vault", isDirectory: true)
        try FileManager.default.copyItem(at: Self.sampleVault, to: foreignVault)
        let foreign = VaultStore(vaultURL: foreignVault)
        do {
            _ = try await foreign.saveHierarchy(hierarchy, replacing: stale)
            XCTFail("two absent catalogs must still have distinct source locations")
        } catch let error as VaultHierarchyError {
            XCTAssertEqual(error, .staleHierarchy)
        }
    }

    func testPublicationRechecksExternalBytesAndCleansTemporaryFile() async throws {
        let store = VaultStore(vaultURL: vault)
        let empty = try await store.loadHierarchy()
        let original = VaultHierarchy(spaces: [SpaceRecord(name: "Original")])
        let snapshot = try await store.saveHierarchy(original, replacing: empty)
        var editedBytes = try Data(contentsOf: catalog)
        editedBytes.append(0x0a)
        let editingWriter = AtomicFileWriter { [catalog, editedBytes] event in
            if case .beforeRename = event {
                try editedBytes.write(to: catalog)
            }
        }
        let counter = VaultStoreSyncHookTests.WriteCounter()
        let editingStore = VaultStore(vaultURL: vault, fileWriter: editingWriter, onVaultWrite: { counter.bump() })
        let names = try FileManager.default.contentsOfDirectory(atPath: tasksDirectory.path).sorted()

        do {
            _ = try await editingStore.saveHierarchy(VaultHierarchy(), replacing: snapshot)
            XCTFail("a last-moment edit must prevent publication")
        } catch let error as VaultHierarchyError {
            XCTAssertEqual(error, .staleHierarchy)
        }
        XCTAssertEqual(try Data(contentsOf: catalog), editedBytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tasksDirectory.path).sorted(), names)
        XCTAssertEqual(counter.value, 0)
    }

    func testCatalogRejectsUnknownFieldsAndInvalidReferences() async throws {
        let store = VaultStore(vaultURL: vault)
        let empty = try await store.loadHierarchy()
        let space = SpaceRecord(name: "Writing")
        let dangling = ProjectRecord(name: "Dangling", spaceID: space.id)
        do {
            _ = try await store.saveHierarchy(VaultHierarchy(projects: [dangling]), replacing: empty)
            XCTFail("a project cannot reference an absent Space")
        } catch let error as VaultHierarchyError {
            XCTAssertEqual(error, .missingSpace(projectID: dangling.id, spaceID: space.id))
        }
        let duplicate = ProjectRecord(id: space.id, name: "Duplicate")
        do {
            _ = try await store.saveHierarchy(
                VaultHierarchy(spaces: [space], projects: [duplicate]), replacing: empty)
            XCTFail("record UUIDs must be unique")
        } catch let error as VaultHierarchyError {
            XCTAssertEqual(error, .duplicateID(space.id))
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: catalog.path))
        let unexpected = Data("""
        version: 1
        spaces: []
        projects:
        - id: \(dangling.id)
          name: Future
          alias: NEXT
        """.utf8)
        try unexpected.write(to: catalog)
        do {
            _ = try await store.loadHierarchy()
            XCTFail("unknown fields must be surfaced before editing")
        } catch let error as VaultHierarchyError {
            XCTAssertEqual(error, .unexpectedField("alias"))
        }
        XCTAssertEqual(try Data(contentsOf: catalog), unexpected)
        let tasks = try loaded(await store.load())
        XCTAssertEqual(tasks.count, 3)
    }

    func testCatalogRejectsDuplicateFieldsAtBothLevelsAndNewerVersions() async throws {
        let store = VaultStore(vaultURL: vault)
        let id = UUID()
        let invalid: [(String, VaultHierarchyError)] = [
            ("version: 1\nspaces: []\nprojects: []\nprojects: []\n", .duplicateField("projects")),
            ("""
            version: 1
            spaces: []
            projects:
            - id: \(id)
              name: One
              "name": Two
            """, .duplicateField("name")),
            ("version: 2\nnewField: []\n", .unsupportedVersion(2)),
        ]
        for (text, expected) in invalid {
            let bytes = Data(text.utf8)
            try bytes.write(to: catalog)
            do {
                _ = try await store.loadHierarchy()
                XCTFail("catalog should reject \(expected)")
            } catch let error as VaultHierarchyError {
                XCTAssertEqual(error, expected)
            }
            XCTAssertEqual(try Data(contentsOf: catalog), bytes)
        }
    }

    func testCatalogKeepsInboxImportBodyAndLeavesDraftUnassigned() async throws {
        let store = VaultStore(vaultURL: vault)
        let empty = try await store.loadHierarchy()
        _ = try await store.saveHierarchy(VaultHierarchy(spaces: [SpaceRecord(name: "Space")]), replacing: empty)
        let catalogBytes = try Data(contentsOf: catalog)
        let originals = try files(in: tasksDirectory)
        let logs = vault.appendingPathComponent("Logs", isDirectory: true)
        let logBytes = try files(in: logs)

        let inbox = vault.appendingPathComponent("Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: false)
        let draft = inbox.appendingPathComponent("capture.md")
        let body = "## Evidence\n\n[[Plan Q4 roadmap]]\n---\n**résumé**\n"
        try Data(("# Captured task\n" + body).utf8).write(to: draft)

        let result = await InboxImporter().run(in: inbox, through: store)
        XCTAssertEqual(result.importedCount, 1)
        XCTAssertTrue(result.problems.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: draft.path))
        let reloaded = try loaded(await store.load())
        let imported = try XCTUnwrap(reloaded.first { $0.title == "Captured task" })
        XCTAssertNil(imported.project)
        XCTAssertEqual(imported.categories, [Category(name: "Inbox")])
        let createdFiles = try files(in: tasksDirectory).filter { originals[$0.key] == nil }
        XCTAssertEqual(createdFiles.count, 1)
        let created = try XCTUnwrap(createdFiles.values.first)
        let text = try XCTUnwrap(String(data: created, encoding: .utf8))
        XCTAssertEqual(try FrontmatterCodec.parseTask(text).id, imported.id)
        XCTAssertEqual(Data(try FrontmatterCodec.split(text).body.utf8), Data(("\n" + body).utf8))
        let preview = try await store.previewLegacyProjectMigration()
        XCTAssertNil(preview.projectIDByTaskID[imported.id])
        XCTAssertEqual(try Data(contentsOf: catalog), catalogBytes)
        XCTAssertEqual(try files(in: logs), logBytes)
        XCTAssertEqual(try files(in: tasksDirectory).filter { originals[$0.key] != nil }, originals)
    }

    func testDeletingLegacyProjectKeepsItsTaskBytesAndDoesNotRecreateTheProject() async throws {
        let task = try writeTask("Keep legacy task", project: "Legacy deletion fixture")
        let taskURL = tasksDirectory.appendingPathComponent("Keep legacy task.md")
        let before = try Data(contentsOf: taskURL)
        let logs = vault.appendingPathComponent("Logs")
        let logsBefore = try files(in: logs)
        let store = VaultStore(vaultURL: vault)
        let tasks = try loaded(await store.load())
        let snapshot = try await store.loadHierarchy()
        let project = try XCTUnwrap(TaskWorkspaceCatalog(tasks: tasks, hierarchy: snapshot.hierarchy)
            .projects.first { $0.name == "Legacy deletion fixture" })

        let updated = try await store.editWorkspaceHierarchy(.deleteProject(project.id), replacing: snapshot)
        XCTAssertEqual(updated.hierarchy.placements.first { $0.taskID == task.id },
                       TaskPlacementRecord(taskID: task.id))
        let reopened = VaultStore(vaultURL: vault)
        let reloaded = try loaded(await reopened.load())
        let hierarchy = try await reopened.loadHierarchy().hierarchy
        let updatedCatalog = TaskWorkspaceCatalog(tasks: reloaded, hierarchy: hierarchy)
        XCTAssertFalse(updatedCatalog.projects.contains { $0.id == project.id })
        XCTAssertEqual(updatedCatalog.membershipByTaskID[task.id], .unassigned)
        XCTAssertEqual(try Data(contentsOf: taskURL), before)
        XCTAssertEqual(try files(in: logs), logsBefore)
    }

    func testDeletingScopePreservesPagesAndRehomesTaskTrees() async throws {
        let direct = try writeTask("Direct scope task", project: nil)
        let childProjectTask = try writeTask("Retained project task", project: nil)
        let store = VaultStore(vaultURL: vault)
        let space = SpaceRecord(name: "Planning")
        let project = ProjectRecord(name: "Roadmap", spaceID: space.id)
        let retained = ProjectRecord(name: "Retained", spaceID: space.id)
        let hierarchy = VaultHierarchy(spaces: [space], projects: [project, retained], placements: [
            TaskPlacementRecord(taskID: direct.id, projectID: project.id),
            TaskPlacementRecord(taskID: childProjectTask.id, projectID: retained.id)
        ])
        let empty = try await store.loadHierarchy()
        let stored = try await store.saveHierarchy(hierarchy, replacing: empty)
        let page = try await store.workspaceScopePage(project.id)
        try await store.saveWorkspaceScopePage("Project notes", replacing: page)
        let pageURL = tasksDirectory.appendingPathComponent(page.path)
        let bytes = try Data(contentsOf: pageURL)

        let projectDeleted = try await store.editWorkspaceHierarchy(.deleteProject(project.id), replacing: stored)
        XCTAssertEqual(projectDeleted.hierarchy.placements.first { $0.taskID == direct.id },
                       TaskPlacementRecord(taskID: direct.id, spaceID: space.id))
        do {
            _ = try await store.editWorkspaceHierarchy(.deleteSpace(space.id), replacing: stored)
            XCTFail("An out-of-date delete must fail")
        } catch let error as VaultHierarchyError {
            XCTAssertEqual(error, .staleHierarchy)
        }
        let spaceDeleted = try await store.editWorkspaceHierarchy(.deleteSpace(space.id), replacing: projectDeleted)
        XCTAssertEqual(spaceDeleted.hierarchy.spaces, [])
        XCTAssertEqual(spaceDeleted.hierarchy.projects, [ProjectRecord(id: retained.id, name: retained.name)])
        XCTAssertEqual(spaceDeleted.hierarchy.placements.first { $0.taskID == direct.id },
                       TaskPlacementRecord(taskID: direct.id))
        XCTAssertEqual(spaceDeleted.hierarchy.placements.first { $0.taskID == childProjectTask.id },
                       TaskPlacementRecord(taskID: childProjectTask.id, projectID: retained.id))
        XCTAssertEqual(try Data(contentsOf: pageURL), bytes)
    }

    func testManualRootOrderPersistsAcrossProjectsWithoutRewritingTaskFiles() async throws {
        let first = try writeTask("First project task", project: "Project one")
        let second = try writeTask("Second project task", project: "Project two")
        let store = VaultStore(vaultURL: vault)
        let tasks = try loaded(await store.load())
        let snapshot = try await store.loadHierarchy()
        let before = try files(in: tasksDirectory)
        let order = [second.id, first.id] + tasks.map(\.id).filter { $0 != first.id && $0 != second.id }

        try await store.reorderWorkspaceRoots(order, expected: tasks, replacing: snapshot)
        let reopened = VaultStore(vaultURL: vault)
        let reloaded = try loaded(await reopened.load())
        let hierarchy = try await reopened.loadHierarchy().hierarchy
        XCTAssertEqual(hierarchy.rootOrder, order)
        let catalog = TaskWorkspaceCatalog(tasks: reloaded, hierarchy: hierarchy)
        let groups = TaskPresentation.groups(tasks: reloaded, membershipByTaskID: catalog.membershipByTaskID,
                                             rootOrder: hierarchy.rootOrder, scope: .all, state: .init(),
                                             now: .now, calendar: .current)
        XCTAssertEqual(groups.first?.rows.prefix(2).map(\.id), [second.id, first.id])
        XCTAssertEqual(reloaded, tasks)
        var after = try files(in: tasksDirectory)
        XCTAssertNotNil(after.removeValue(forKey: VaultHierarchyFile.fileName))
        XCTAssertEqual(after, before)
    }

    private func files(in directory: URL) throws -> [String: Data] {
        let entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return try Dictionary(uniqueKeysWithValues: entries.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    }

    private func loaded(_ state: VaultStore.LoadState) throws -> [TaskItem] {
        guard case .loaded(let inventory) = state else {
            XCTFail("expected a loaded vault")
            throw ExpectedLoadedVault()
        }
        XCTAssertTrue(inventory.warnings.isEmpty)
        return inventory.tasks
    }

    private func writeTask(_ title: String, project: String?) throws -> TaskItem {
        let task = try TaskItem(
            title: title, categories: [Category(name: "Testing")], project: project.map(Project.init(name:)))
        let text = try FrontmatterCodec.encode(task: task, body: "\n**Body**\n")
        try Data(text.utf8).write(to: tasksDirectory.appendingPathComponent(title + ".md"))
        return task
    }
}
