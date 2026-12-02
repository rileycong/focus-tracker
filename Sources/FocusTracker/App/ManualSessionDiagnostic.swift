import Foundation

/// Opt-in writer-fault/physical-boundary diagnostic ONLY. Native controls still
/// open/edit/submit the production form; this never injects a form or Save.
/// Configuration is verified before AppModel/bootstrap, and rejects non-TEMP
/// vault/settings/support. With no flag it performs no I/O or settings changes.
enum ManualSessionDiagnostic {
    static let flag = "-manualSessionDemo"
    struct Configuration {
        let settings: AppSettings
        let persistence: URL
        let tasks: VaultStore
        let logs: DailyLogStore
    }
    enum Failure: Error, Equatable { case invalid(field: String, value: String) }
    static func configurationIfRequested() throws -> Configuration? {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains(flag) else { return nil }
        func temporary(_ key: String) throws -> URL {
            guard let index = args.firstIndex(of: key), args.indices.contains(index + 1) else {
                throw Failure.invalid(field: key, value: "missing")
            }
            let url = URL(fileURLWithPath: args[index + 1]).resolvingSymlinksInPath().standardizedFileURL
            let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path + "/opencode/issue61-native."
            guard url.path.hasPrefix(base), !url.path.contains("..") else { throw Failure.invalid(field: key, value: "outside TEMP evidence") }
            return url
        }
        let vault = try temporary("-manualSessionDemoVault")
        let commands = try temporary("-manualSessionDemoCommands"), evidence = try temporary("-manualSessionDemoLog")
        // Direct executable launches do not reliably resolve the app's domain.
        // Use an explicit TEMP-run suite, stable ONLY across this run's relaunches.
        // The wrapper deletes/proves absence of this suite after stopping the app.
        let suite = "ManualSessionDemo." + vault.deletingLastPathComponent().lastPathComponent
        var settings = try AppSettings(suiteName: suite)
        settings.vaultPath = vault.path
        settings.vaultSyncEnabled = false
        settings.vaultSyncRemote = nil
        let recorder = Recorder(vault: vault, commands: commands, evidence: evidence)
        let tasks = VaultStore(vaultURL: vault, fileWriter: AtomicFileWriter(hook: { try recorder.observe($0, kind: "task") }),
                               onVaultWrite: { recorder.synced("task") })
        let logs = DailyLogStore(vaultURL: vault, fileWriter: AtomicFileWriter(),
            manualWriteHook: { try recorder.observe($0, kind: "log") }, onVaultWrite: { recorder.synced("log") })
        return Configuration(settings: settings, persistence: vault.deletingLastPathComponent().appendingPathComponent("manual-support"), tasks: tasks, logs: logs)
    }

    private final class Recorder: @unchecked Sendable {
        let vault: URL, commands: URL, evidence: URL
        private let lock = NSLock()
        init(vault: URL, commands: URL, evidence: URL) { self.vault = vault; self.commands = commands; self.evidence = evidence }
        private func record(_ value: String) {
            lock.lock(); defer { lock.unlock() }
            do {
                let handle = try FileHandle(forWritingTo: evidence)
                _ = try handle.seekToEnd(); try handle.write(contentsOf: Data((value + "\n").utf8)); try handle.close()
            } catch { FileHandle.standardError.write(Data("Manual diagnostic evidence error: \(error)\n".utf8)) }
        }
        func observe(_ event: AtomicFileWriter.HookEvent, kind: String) throws {
            switch event {
            case .tempCreated: record("\(kind).fsyncedTemp")
            case .beforeRename:
                record("\(kind).publicationAttempt")
                let command = try String(contentsOf: commands, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
                if command == "\(kind)-fail" {
                    throw AtomicFileWriterError.posixError(code: .EIO, operation: "manual-diagnostic-\(kind)", path: evidence.path)
                }
                if kind == "log", command == "task-conflict" {
                    let target = vault.appendingPathComponent("Tasks/Manual native.md")
                    let previous = try Data(contentsOf: target)
                    try (previous + Data("External diagnostic addition\n".utf8)).write(to: target, options: .atomic)
                }
            case .beforeDirectorySync: break
            }
        }
        func synced(_ kind: String) { record("\(kind).syncAfterPublication") }
    }
}
