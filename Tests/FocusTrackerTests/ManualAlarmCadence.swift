import Foundation
@testable import FocusTracker

@MainActor
final class ManualAlarmCadence: ExpiryAlarmCadenceScheduling {
    private(set) var intervals: [TimeInterval] = []
    private(set) var callbacks: [@MainActor () -> Void] = []
    private(set) var cancelCount = 0
    private(set) var activeCount = 0
    func schedule(every interval: TimeInterval, _ pulse: @escaping @MainActor () -> Void) {
        intervals.append(interval)
        callbacks.append(pulse)
        activeCount += 1
    }
    func cancel() {
        cancelCount += 1
        activeCount = 0
    }
    func fire(_ index: Int = 0) { callbacks[index]() }
}
