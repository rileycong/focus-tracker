import Foundation

/// #59 pin 8: a NEW native wall-time edit chooses the first repeated-hour
/// occurrence. Loading/opening/saving an UNTOUCHED stored instant is not an edit.
/// NSDatePicker can retain yesterday's UTC offset while changing its day segment;
/// forwarding that Date directly incorrectly selects the second occurrence.
enum CompletionDateSelection {
    enum ValidationError: Error, Equatable, Sendable {
        case invalidWallTime(field: String, value: String, timeZone: String)
    }

    static func applyingNativeEdit(
        _ proposed: Date, replacing previous: Date?, timeZone: TimeZone
    ) throws -> Date {
        _ = try CompletionInstant.validate(proposed) // finite/range BEFORE calendar APIs
        guard proposed != previous else { return proposed } // never reinterpret history
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let wall = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: proposed)
        let first = try resolve(wall, timeZone: timeZone)
        // Move by the integral offset difference, retaining the original Date's
        // exact seconds/fraction, rather than rebuilding/zeroing a minute field.
        let whole = floor(proposed.timeIntervalSinceReferenceDate)
        return proposed.addingTimeInterval(first.timeIntervalSinceReferenceDate - whole)
    }

    /// Strict, Gregorian wall resolution: gaps/impossible fields are errors, not
    /// nextTime/lenient rollovers; repeated times deliberately select .first.
    static func resolve(_ wall: DateComponents, timeZone: TimeZone) throws -> Date {
        let value = wall.description
        let error = ValidationError.invalidWallTime(field: "completed_at", value: value, timeZone: timeZone.identifier)
        guard let year = wall.year, (1...9999).contains(year),
              let month = wall.month, (1...12).contains(month),
              let day = wall.day, (1...31).contains(day),
              let hour = wall.hour, (0...23).contains(hour),
              let minute = wall.minute, (0...59).contains(minute),
              let second = wall.second, (0...59).contains(second) else { throw error }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        guard let anchor = utc.date(from: DateComponents(year: year, month: month, day: day)) else { throw error }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let matching = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        guard let resolved = calendar.nextDate(after: anchor.addingTimeInterval(-3 * 86400), matching: matching,
            matchingPolicy: .strict, repeatedTimePolicy: .first, direction: .forward),
              calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: resolved) == matching
        else { throw error }
        _ = try CompletionInstant.validate(resolved)
        return resolved
    }
}
