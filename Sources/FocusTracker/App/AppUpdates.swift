import Combine
import Foundation
import Sparkle

@MainActor
final class AppUpdates: ObservableObject {
    @Published private(set) var canCheck = false
    @Published private(set) var checksAutomatically = false
    @Published private(set) var installsAutomatically = false

    private let controller: SPUStandardUpdaterController

    static var shouldStart: Bool {
        let process = ProcessInfo.processInfo
        return process.environment["XCTestConfigurationFilePath"] == nil
            && !AutoCollapseDemo.isEnabled
            && !BreakExpiryAlarmDemo.isEnabled
            && !process.arguments.contains(ManualSessionDiagnostic.flag)
    }

    init() {
        controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$checksAutomatically)
        updater.publisher(for: \.automaticallyDownloadsUpdates).assign(to: &$installsAutomatically)
    }

    func check() {
        controller.checkForUpdates(nil)
    }

    func setAutomaticChecks(_ enabled: Bool) {
        if !enabled {
            setAutomaticInstalls(false)
        }
        controller.updater.automaticallyChecksForUpdates = enabled
    }

    func setAutomaticInstalls(_ enabled: Bool) {
        controller.updater.automaticallyDownloadsUpdates = enabled
    }
}
