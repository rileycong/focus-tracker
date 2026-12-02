import Foundation

/// #59 completion metadata is an absolute second, deliberately NOT DailyLogDay's
/// offset-less session format or DeadlineDay's date-only/noon convention.
public enum CompletionInstant {
    public enum ValidationError: Error, Equatable, Sendable {
        case nonfinite(field: String, value: String)
        case outOfRange(field: String, value: String)
        case future(field: String, value: Date, now: Date)
    }

    // Gregorian 0001-01-01T00:00:00Z .. 9999-12-31T23:59:59Z.
    public static let minimum = Date(timeIntervalSince1970: -62_135_596_800)
    public static let upperBound = Date(timeIntervalSince1970: 253_402_300_800)

    public static func validate(_ date: Date, now: Date? = nil) throws -> Date {
        let value = date.timeIntervalSince1970
        guard value.isFinite else {
            throw ValidationError.nonfinite(field: "completed_at", value: String(value))
        }
        if let now, !now.timeIntervalSince1970.isFinite {
            throw ValidationError.nonfinite(field: "now", value: String(now.timeIntervalSince1970))
        }
        guard date >= minimum, date < upperBound else {
            throw ValidationError.outOfRange(field: "completed_at", value: String(value))
        }
        if let now, now < minimum || now >= upperBound {
            throw ValidationError.outOfRange(field: "now", value: String(now.timeIntervalSince1970))
        }
        // Compare BEFORE flooring; not even a fraction of a future second is allowed.
        if let now, date > now {
            throw ValidationError.future(field: "completed_at", value: date, now: now)
        }
        return Date(timeIntervalSince1970: floor(value))
    }

    public static func string(from date: Date) -> String? {
        guard let canonical = try? validate(date) else { return nil }
        return formatter().string(from: canonical)
    }

    private static func formatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        // Foundation's default Gregorian calendar has a Julian cutover. The
        // schema pins Gregorian years 0001–9999, including before 1582.
        formatter.gregorianStartDate = Date(timeIntervalSince1970: -1_000_000_000_000)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        formatter.isLenient = false
        return formatter
    }

    public static func date(from text: String) -> Date? {
        let pattern = #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-][0-9]{2}:[0-9]{2})$"#
        guard text.range(of: pattern, options: .regularExpression) != nil else { return nil }
        let bytes = Array(text.utf8)
        guard bytes.count == 20 || bytes.count == 25 else { return nil }
        func number(_ range: Range<Int>) -> Int? { Int(String(decoding: bytes[range], as: UTF8.self)) }
        guard let year = number(0..<4), let month = number(5..<7),
              let day = number(8..<10), let hour = number(11..<13),
              let minute = number(14..<16), let second = number(17..<19),
              (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day),
              (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second)
        else { return nil }
        var offset = 0
        if bytes.count != 20 {
            guard let hours = number(20..<22), let minutes = number(23..<25),
                  hours <= 23, minutes <= 59 else { return nil }
            offset = (hours * 3600 + minutes * 60) * (bytes[19] == 45 ? -1 : 1)
        }
        let formatter = formatter()
        let wall = String(text.prefix(19)) + "Z"
        guard let local = formatter.date(from: wall), formatter.string(from: local) == wall else { return nil }
        return try? validate(local.addingTimeInterval(TimeInterval(-offset)))
    }
}
