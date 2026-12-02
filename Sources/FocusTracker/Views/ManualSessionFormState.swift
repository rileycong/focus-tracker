import Foundation

/// Untrusted historical input. Unlike the timed form this never fabricates an
/// engine result, and composition is a total, typed operation (#61).
struct ManualSessionFormState: Equatable, Sendable {
    enum Field: String, Equatable, Sendable { case start, finish, now, completed, focus, energy }
    enum ValidationError: Error, Equatable, Sendable {
        case missing(field: Field)
        case nonFinite(field: Field, value: String)
        case outOfRange(field: Field, value: String)
        case fractionalSeconds(field: Field, value: String)
        case timeZoneChanged(expected: String, current: String)
        case invalidWallTime(field: Field, value: String, timeZone: String)
        case ambiguousLogTime(field: Field, value: String, timeZone: String)
        case unsupportedLogTime(field: Field, value: String, timeZone: String)
        case finishNotAfterStart(start: Date, finish: Date)
        case future(field: Field, value: Date, now: Date)
        case belowMinimum(seconds: Double, minimum: Int)
        case ratingOutOfRange(field: Field, value: Int)
    }

    var start: Date?
    var finish: Date?
    var completed: Bool?
    var focus: Int?
    var energy: Int?
    var notes = ""

    func makeLog(sessionID: UUID, taskID: UUID, now: Date,
                 timeZone: TimeZone, currentTimeZone: TimeZone = .current) throws(ValidationError) -> FocusSessionLog {
        guard let start else { throw ValidationError.missing(field: .start) }
        guard let finish else { throw ValidationError.missing(field: .finish) }
        for (field, date) in [(Field.start, start), (.finish, finish), (.now, now)] {
            let value = date.timeIntervalSince1970
            guard value.isFinite else { throw ValidationError.nonFinite(field: field, value: String(value)) }
            // Gregorian 0001-01-01 ... 9999-12-31; bound before any Calendar/Int operation.
            guard (-62_135_596_800..<253_402_300_800).contains(value) else {
                throw ValidationError.outOfRange(field: field, value: String(value))
            }
        }
        for (field, date) in [(Field.start, start), (.finish, finish)] {
            let seconds = date.timeIntervalSince1970
            guard seconds.rounded(.towardZero) == seconds else {
                throw ValidationError.fractionalSeconds(field: field, value: String(seconds))
            }
        }
        guard timeZone == currentTimeZone else {
            throw ValidationError.timeZoneChanged(expected: timeZone.identifier, current: currentTimeZone.identifier)
        }
        for (field, date) in [(Field.start, start), (.finish, finish)] {
            let stamp = DailyLogDay.timestampString(from: date, timeZone: timeZone)
            // #61 corrective amendment 2026-11-20: the baseline codec's FIRST
            // premise was false. Reject BOTH occurrences, not just whichever
            // the unchanged Foundation decoder happens not to roundtrip.
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let wall = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            let resolutions = Self.strictWallResolutions(wall, near: date, timeZone: timeZone)
            if let first = resolutions.first, let last = resolutions.last, first != last {
                throw ValidationError.ambiguousLogTime(field: field, value: stamp, timeZone: timeZone.identifier)
            }
            guard DailyLogDay.date(fromTimestamp: stamp, timeZone: timeZone) == date else {
                throw ValidationError.unsupportedLogTime(field: field, value: stamp, timeZone: timeZone.identifier)
            }
        }
        guard finish > start else { throw ValidationError.finishNotAfterStart(start: start, finish: finish) }
        for (field, date) in [(Field.start, start), (.finish, finish)] where date > now {
            throw ValidationError.future(field: field, value: date, now: now)
        }
        let seconds = finish.timeIntervalSince(start)
        guard seconds >= 60 else { throw ValidationError.belowMinimum(seconds: seconds, minimum: 60) }
        guard let completed else { throw ValidationError.missing(field: .completed) }
        guard let focus else { throw ValidationError.missing(field: .focus) }
        guard (1...5).contains(focus) else { throw ValidationError.ratingOutOfRange(field: .focus, value: focus) }
        guard let energy else { throw ValidationError.missing(field: .energy) }
        guard (1...5).contains(energy) else { throw ValidationError.ratingOutOfRange(field: .energy, value: energy) }
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return FocusSessionLog(sessionID: sessionID, taskID: taskID, startedAt: start, endedAt: finish,
            focusedDuration: Int((seconds / 60).rounded(.toNearestOrAwayFromZero)), pauseCount: 0,
            pausedDuration: 0, focusRating: focus, energyRating: energy, taskCompleted: completed,
            notes: trimmed.isEmpty ? nil : trimmed)
    }

    static func resolve(_ wall: DateComponents, field: Field, timeZone: TimeZone) throws -> Date {
        do {
            let first = try CompletionDateSelection.resolve(wall, timeZone: timeZone)
            return strictWallResolutions(wall, near: first, timeZone: timeZone).first ?? first
        }
        catch { throw ValidationError.invalidWallTime(field: field, value: wall.description, timeZone: timeZone.identifier) }
    }

    /// Strict FIRST and LAST resolution of IDENTICAL Gregorian components.
    /// Foundation nextDate(.first/.last) alone returns the same occurrence for
    /// Lord Howe's 30-minute rollback on macOS 26.6.2. Enumerate nearby effective
    /// offsets too, then retain only exact component matches. No assumption of
    /// a 3600-second transition; this never changes the legacy log decoder.
    static func strictWallResolutions(_ wall: DateComponents, near date: Date, timeZone: TimeZone) -> [Date] {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        var utc = Calendar(identifier: .gregorian); utc.timeZone = .gmt
        guard let base = utc.date(from: wall),
              utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: base) == wall else { return [] }
        var matches: Set<Date> = []
        for policy in [Calendar.RepeatedTimePolicy.first, .last] {
            if let resolved = calendar.nextDate(after: date.addingTimeInterval(-3 * 86400), matching: wall,
                matchingPolicy: .strict, repeatedTimePolicy: policy, direction: .forward),
               calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: resolved) == wall {
                matches.insert(resolved)
            }
        }
        let offsets = Set(stride(from: -72, through: 72, by: 6).map {
            timeZone.secondsFromGMT(for: date.addingTimeInterval(Double($0) * 3600))
        })
        for offset in offsets {
            let candidate = base.addingTimeInterval(-Double(offset))
            if calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: candidate) == wall { matches.insert(candidate) }
        }
        return matches.sorted()
    }

    static func errorMessage(_ error: ValidationError) -> String {
        if case .ambiguousLogTime(let field, _, let zone) = error {
            let name = field == .start ? "Start" : "Finish"
            return "\(name) time occurs twice in \(zone) because the clocks move back. Choose a \(name.lowercased()) time outside the repeated clock interval. Nothing was saved."
        }
        return String(describing: error)
    }
}
