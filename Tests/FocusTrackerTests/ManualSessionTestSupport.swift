import XCTest
@testable import FocusTracker

final class ManualWriteProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var tempPayloads: [Data] = []
    private var tempURLs: [URL] = []
    private var publications = 0
    private var syncs = 0
    private var action: (@Sendable () throws -> Void)?
    func setAction(_ action: (@Sendable () throws -> Void)?) { lock.lock(); self.action = action; lock.unlock() }
    func observe(_ event: AtomicFileWriter.HookEvent) throws {
        lock.lock()
        switch event {
        case .tempCreated(let url):
            do { tempPayloads.append(try Data(contentsOf: url)); tempURLs.append(url) }
            catch { lock.unlock(); throw error }
        case .beforeRename: publications += 1
        case .beforeDirectorySync: break
        }
        let action = self.action
        lock.unlock()
        if case .beforeRename = event { try action?() }
    }
    func sync() { lock.lock(); syncs += 1; lock.unlock() }
    var counts: [Int] { lock.lock(); defer { lock.unlock() }; return [tempPayloads.count, publications, syncs] }
    var payloads: [Data] { lock.lock(); defer { lock.unlock() }; return tempPayloads }
    var temps: [URL] { lock.lock(); defer { lock.unlock() }; return tempURLs }
}

enum ManualTestVault {
    static func copy(to root: URL) throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("fixtures/sample-vault")
        try FileManager.default.copyItem(at: fixture, to: root)
    }
    static func bytes(_ folder: URL) throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    }
    static let finish = Date(timeIntervalSince1970: 1_700_000_197)
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static func form(yes: Bool = false) -> ManualSessionFormState {
        ManualSessionFormState(start: finish.addingTimeInterval(-150), finish: finish, completed: yes, focus: 3, energy: 4, notes: " historical note ")
    }
    static func log(id: UUID = UUID(), task: UUID = UUID()) throws -> FocusSessionLog {
        try form().makeLog(sessionID: id, taskID: task, now: now, timeZone: .current)
    }
}
