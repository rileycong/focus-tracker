import XCTest
@testable import FocusTracker

@MainActor
final class AppModelCompletionTests: XCTestCase {
    private let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
    private let suite = "CompletionApp-\(UUID().uuidString)"
    private let event = Date(timeIntervalSince1970: 1_700_000_047)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var vault: URL { root.appendingPathComponent("vault") }
    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("fixtures/sample-vault")
        try FileManager.default.copyItem(at: fixture, to: vault)
    }
    override func tearDownWithError() throws {
        UserDefaults().removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: root)
    }
    private func model(configured: Bool = true) async throws -> AppModel {
        var settings = try AppSettings(suiteName: suite)
        if configured { settings.vaultPath = vault.path }
        let model = AppModel(settings: settings, persistenceDirectory: root.appendingPathComponent("support"))
        await model.bootstrap()
        return model
    }
    private func task(_ status: TaskStatus = .toDo, at: Date? = nil, children: [SubtaskItem] = []) throws -> TaskItem {
        try TaskItem(title: "App completion", categories: [Category(name: "Test")], status: status, completedAt: at, subtasks: children)
    }
    private func bytes(_ folder: String) throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(at: vault.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            .map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    }

    func testHistoricalCompleteAPIAndSeparateCorrectionNeverTouchLogsOrSessionRoute() async throws {
        let model = try await model()
        let original = try task(); try await model.createTask(original)
        let logs = try bytes("Logs"), phase = model.appPhase
        let outcome = try await model.completeTask(original.id, at: event, now: now)
        XCTAssertEqual(outcome, .transitioned([original.id]))
        XCTAssertEqual(model.tasks.first { $0.id == original.id }?.completedAt, event)
        XCTAssertEqual(model.appPhase, phase); XCTAssertEqual(try bytes("Logs"), logs)
        XCTAssertEqual(model.completionNotice?.taskTitle, original.title)
        let retry = try await model.completeTask(original.id, at: now, now: now)
        XCTAssertEqual(retry, .transitioned([]))
        XCTAssertEqual(model.tasks.first { $0.id == original.id }?.completedAt, event)
        let correction = try await model.setCompletionDate(original.id, to: now, now: now)
        XCTAssertEqual(correction, .changed(original.id))
        XCTAssertEqual(model.tasks.first { $0.id == original.id }?.completedAt, now)
        XCTAssertEqual(model.appPhase, phase); XCTAssertEqual(try bytes("Logs"), logs)
    }

    func testNoVaultCompleteAndCorrectionExactError() async throws {
        let model = try await model(configured: false), id = UUID()
        do { _ = try await model.completeTask(id, at: event, now: now); XCTFail() }
        catch { XCTAssertEqual(error as? AppModel.TaskWriteError, .noVaultConfigured) }
        do { _ = try await model.setCompletionDate(id, to: event, now: now); XCTFail() }
        catch { XCTAssertEqual(error as? AppModel.TaskWriteError, .noVaultConfigured) }
    }

    func testVaultSwitchFailsClosedForCompletionAndMetadataFormsEvenMatchingUUID() async throws {
        let model = try await model(), original = try task()
        try await model.createTask(original)
        let context = model.taskWriteContext
        let other = root.appendingPathComponent("other")
        try FileManager.default.copyItem(at: vault, to: other)
        _ = await model.setVaultPath(to: other)
        let current = model.taskWriteContext
        XCTAssertNotEqual(context, current)
        let file = other.appendingPathComponent("Tasks/App completion.md"), before = try Data(contentsOf: file)
        do { try await model.saveCompletion(original.id, at: event, correcting: false, context: context, now: now); XCTFail() }
        catch { XCTAssertEqual(error as? AppModel.TaskWriteError, .contextChanged(expected: context, current: current)) }
        do { _ = try await model.updateTask(original, expected: original, context: context, now: now); XCTFail() }
        catch { XCTAssertEqual(error as? AppModel.TaskWriteError, .contextChanged(expected: context, current: current)) }
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertEqual(model.tasks.first { $0.id == original.id }?.status, .toDo)
    }

    func testCorrectionSheetRefusesTargetReopenedWhileOpen() async throws {
        let model = try await model(), original = try task(.done, at: event)
        try await model.createTask(original, now: now)
        var reopened = original; reopened.status = .blocked; reopened.completedAt = nil
        try await model.updateTask(reopened, expected: original, now: now)
        let before = try bytes("Tasks")
        do { try await model.saveCompletion(original.id, at: now, correcting: true, context: model.taskWriteContext, now: now); XCTFail() }
        catch { XCTAssertEqual(error as? AppModel.TaskWriteError, .completionCorrectionRefused(id: original.id, status: .blocked)) }
        XCTAssertEqual(try bytes("Tasks"), before)
    }

    func testAppCreateDoneAndDeepSubtaskAPIEntryPointsShareEventRule() async throws {
        let model = try await model()
        let created = try await model.createTask(task(.done, at: event), now: now)
        XCTAssertEqual(created.completedAt, event)
        let parent = try task(children: [SubtaskItem(title: "branch")])
        // Different title so the raw create filename collision policy is exercised.
        var titled = parent; titled.title = "App parent"
        try await model.createTask(titled)
        let child = SubtaskItem(title: "Done new", status: .done, completedAt: event)
        let added = try await model.addSubtask(parentID: titled.id, subtask: child, toParentSubtaskID: titled.subtasks[0].id)
        XCTAssertEqual(added.completedAt, event); XCTAssertEqual(added.subtasks[0].completedAt, event)
    }
}
