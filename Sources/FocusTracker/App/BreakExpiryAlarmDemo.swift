import AppKit
import Foundation

/// #60 opt-in native diagnostic. Configuration is chosen BEFORE AppModel exists.
/// The driver supplies a temporary fixture COPY, never the configured vault.
@MainActor
enum BreakExpiryAlarmDemo {
    static let launchArgument = "-breakExpiryAlarmDemo"
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains(launchArgument) }
    struct Configuration {
        let settings: AppSettings
        let persistence: URL
        let alarm: ExpiryAlarmController
    }
    enum DiagnosticError: Error, Equatable {
        case invalidTemporaryPath(field: String, value: String)
        case missingArgument(field: String)
        case unknownCommand(value: String)
    }
    private static var file: FileHandle?
    private static var commandURL: URL?
    private static var started = false
    private static var lastCommand = ""
    private static var model: AppModel?
    private static var alarm: ExpiryAlarmController?
    private static var root: URL?
    private static var suite: String?
    private static var plays = 0

    private static func argument(_ name: String) throws -> String {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: name), i + 1 < args.count else {
            throw DiagnosticError.missingArgument(field: name)
        }
        return args[i + 1]
    }
    private static func temporaryURL(_ name: String) throws -> URL {
        let value = try argument(name)
        return try validatedTemporaryURL(field: name, value: value)
    }
    static func validatedTemporaryURL(field: String, value: String) throws -> URL {
        let url = URL(fileURLWithPath: value).resolvingSymlinksInPath().standardizedFileURL
        // LaunchServices gives GUI processes an app-specific child of the
        // user's Darwin temp directory. confstr supplies the shared canonical
        // root also used by the external driver, without hardcoded user paths.
        let size = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        var buffer = [CChar](repeating: 0, count: max(1, size))
        confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        let darwinTemp = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        // Foundation can shorten an EXISTING /private/var directory to /var,
        // but keep /private on a not-yet-created leaf. Normalize that Darwin
        // alias on BOTH sides after symlink resolution.
        func normalized(_ path: String) -> String {
            path.hasPrefix("/private/var/") ? String(path.dropFirst("/private".count)) : path
        }
        let temp = normalized(URL(fileURLWithPath: darwinTemp).resolvingSymlinksInPath().path)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !darwinTemp.isEmpty, value.hasPrefix("/"), normalized(url.path).hasPrefix("/" + temp + "/") else {
            throw DiagnosticError.invalidTemporaryPath(field: field, value: value)
        }
        return url
    }

    static func configurationIfRequested() throws -> Configuration? {
        guard isEnabled else { return nil }
        // Invalid arguments throw before any model exists; the shell exits
        // instead of ever falling through to real defaults/recovery.
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BreakExpiryAlarmDemo-\(UUID().uuidString)")
        self.root = root
        let suite = "BreakExpiryAlarmDemo.\(UUID().uuidString)"
        self.suite = suite
        var settings = try AppSettings(suiteName: suite)
        settings.vaultSyncEnabled = false
        let alarm = ExpiryAlarmController() // real media player + common Timer
        self.alarm = alarm
        alarm.onDiagnosticEvent = { event in
            if event == .mediaPlayed { plays += 1 }
            log("audio \(event)")
        }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let logURL = try temporaryURL("-breakExpiryAlarmDemoLog")
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            file = try FileHandle(forWritingTo: logURL)
            commandURL = try temporaryURL("-breakExpiryAlarmDemoCommands")
            let fixture = try temporaryURL("-breakExpiryAlarmDemoVault")
            let vault = root.appendingPathComponent("vault")
            try FileManager.default.copyItem(at: fixture, to: vault)
            settings.vaultPath = vault.path
            log("isolated-before-model sync=false recovery=\(root.path) vault=\(vault.path)")
        } catch {
            log("BLOCKER configuration \(error)")
            throw error
        }
        return Configuration(settings: settings, persistence: root.appendingPathComponent("recovery"), alarm: alarm)
    }

    static func runIfNeeded(model: AppModel) async {
        guard isEnabled, !started else { return }
        started = true
        self.model = model
        log("ready model=\(ObjectIdentifier(model)) init=\(AppModel.initializationCount) bootstrap=\(AppModel.bootstrapCount)")
        while !Task.isCancelled {
            if let commandURL,
               let command = try? String(contentsOf: commandURL, encoding: .utf8),
               command != lastCommand {
                lastCommand = command
                let action = command.trimmingCharacters(in: .whitespacesAndNewlines)
                    .split(separator: " ").last.map(String.init) ?? ""
                do {
                    switch action {
                    case "full", "mini":
                        guard !model.isBreakActive, !model.isSessionActive else {
                            log("BLOCKER active lifecycle command=\(action)"); break
                        }
                        model.cancelSessionStart()
                        try model.takeBreak(duration: 2)
                        if action == "mini" { model.collapseToMiniBreak() }
                        plays = 0
                    case "checkpoint": break
                    default: throw DiagnosticError.unknownCommand(value: action)
                    }
                    await checkpoint("command \(command)")
                } catch { log("BLOCKER command=\(command) error=\(error)") }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private static func checkpoint(_ label: String) async {
        guard let model, let vault = model.vaultURL else { log("BLOCKER missing demo model/vault"); return }
        do {
            let day = try await DailyLogStore(vaultURL: vault).readDay(for: Date())
            log("\(label) logIDs=\(day.breaks.map(\.breakID)) logCount=\(day.breaks.count)")
        } catch { log("BLOCKER readLog error=\(error)") }
    }

    /// Delegate calls this AFTER its real synchronous alarm cleanup. The
    /// log records state without ending a break or appending a record.
    static func didCleanUpForTermination() {
        guard isEnabled else { return }
        log("quit-cleanup")
        if let suite { UserDefaults().removePersistentDomain(forName: suite) }
        // Artifacts/vault stay in temp for independent parse-back inspection.
    }

    private static func log(_ event: String) {
        let windows = NSApp?.windows.filter { $0.isVisible }.map {
            "#\($0.windowNumber):frame=\($0.frame):style=\($0.styleMask.rawValue):level=\($0.level.rawValue):miniaturized=\($0.isMiniaturized)"
        }.joined(separator: ",") ?? ""
        let state = model.map {
            "phase=\($0.appPhase) mini=\($0.isMiniBreakActive) live=\($0.isBreakActive) alarm=\($0.isExpiryAlarmActive) session=\($0.isSessionActive)"
        } ?? "before-model"
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(event) active=\(NSApp?.isActive ?? false) policy=\(String(describing: alarm?.activePolicy)) plays=\(plays) \(state) windows=[\(windows)]\n"
        try? file?.write(contentsOf: Data(line.utf8))
        FileHandle.standardOutput.write(Data(line.utf8))
    }
}
