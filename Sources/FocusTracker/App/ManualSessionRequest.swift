import Foundation

struct ManualSessionRequest: Identifiable, Equatable, Sendable {
    let id: UUID
    let sessionID: UUID
    let targetID: UUID
    let title: String
    let path: String
    let context: UUID
    let timeZone: TimeZone

    /// CTX-1: the actual production generation decision, not a test-only model
    /// override. Lifecycle/store/tree guards remain owned by AppModel.
    func contextRefusal(current: UUID) -> ManualSessionRefusal? {
        context == current ? nil : .contextChanged(expected: context, current: current)
    }
}

enum ManualSessionRefusal: Error, Equatable, Sendable {
    case busy
    case staleRequest(id: UUID)
    case sessionActive
    case endingUnresolved
    case breakActive
    case recoveryUnresolved
    case wrongPhase
    case vaultUnavailable
    case contextChanged(expected: UUID, current: UUID)
    case staleTask(id: UUID)
    case unknownTarget(id: UUID)
    case timeZoneChanged(expected: String, current: String)
    case persistedSessionChanged(id: UUID)
}

enum ManualSessionFailure: Error, Equatable, Sendable {
    case refused(ManualSessionRefusal)
    case task(VaultStoreError)
    case log(DailyLogError)
    case unexpected(operation: String, value: String)
}

enum ManualSessionOutcome: Equatable, Sendable {
    case opened(ManualSessionRequest)
    case cancelled
    case closedKeepingSession(sessionID: UUID)
    case reloaded(title: String, status: TaskStatus)
    case saved(sessionID: UUID, focusedMinutes: Int)
    case refused(ManualSessionRefusal)
    case validationFailed(ManualSessionFormState.ValidationError)
    case targetFailed(ManualSessionFailure)
    case logAppendFailed(DailyLogError)
    case completionFailedAfterLog(sessionID: UUID, error: ManualSessionFailure)
}

/// The actors are pinned for this request's entire lifetime. Never redirected
/// through the current store after an await. No durable journal/transaction claim.
struct ManualSessionOperation {
    let request: ManualSessionRequest
    let store: VaultStore
    let logs: DailyLogStore
    var expected: TaskItem
    var rootIdentity: String?
    var log: FocusSessionLog?
    var appended = false
}
