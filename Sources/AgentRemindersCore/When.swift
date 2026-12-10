import Foundation

/// `--in` and `--at` (§4.2): nothing else is guessed, no natural language.
public enum When {
    public static let minDuration: TimeInterval = 60, maxDuration: TimeInterval = 366 * 86_400

    public struct Invalid: Error, Equatable, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// `<n><unit>` with units m h d w, combinable (`3d`, `90m`, `1d12h`); 1 minute … 366 days.
    public static func duration(_ text: String) throws -> TimeInterval {
        let units: [Character: TimeInterval] = ["m": 60, "h": 3600, "d": 86_400, "w": 7 * 86_400]
        let parts = text.lowercased().matches(of: #/(\d{1,6})([mhdw])/#)
        guard !parts.isEmpty, parts.map({ String($0.0) }).joined() == text.lowercased() else {
            throw Invalid(message: "--in takes a duration like 90m, 3h, 2d, 1w or 1d12h, not '\(text)'")
        }
        let seconds = parts.reduce(0.0) { $0 + Double($1.1)! * units[Character(String($1.2))]! }
        guard (minDuration...maxDuration).contains(seconds) else { throw Invalid(message: "--in must be between 1 minute and 366 days") }
        return seconds
    }

    /// `YYYY-MM-DD HH:MM` (local), `YYYY-MM-DD` (09:00 local), `HH:MM` (the next occurrence), or ISO 8601 with an offset.
    /// A time not after `now` is refused.
    public static func date(_ text: String, now: Date, calendar: Calendar = .current) throws -> Date {
        let bad = Invalid(message: "--at takes YYYY-MM-DD HH:MM, YYYY-MM-DD, HH:MM or an ISO 8601 time with an offset, not '\(text)'")
        let raw = text.trimmingCharacters(in: .whitespaces)
        var date: Date?
        if let m = raw.wholeMatch(of: #/(\d{4})-(\d{2})-(\d{2})(?:[ T](\d{2}):(\d{2}))?/#) {
            date = local(year: Int(m.1)!, month: Int(m.2)!, day: Int(m.3)!, hour: m.4.map { Int($0)! } ?? 9, minute: m.5.map { Int($0)! } ?? 0,
                         calendar: calendar)
        } else if let m = raw.wholeMatch(of: #/(\d{1,2}):(\d{2})/#) {
            guard let hour = Int(m.1), let minute = Int(m.2), hour < 24, minute < 60 else { throw bad }
            date = calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute), matchingPolicy: .nextTime)
        } else {
            let iso = ISO8601DateFormatter()
            date = iso.date(from: raw) ?? {
                iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                return iso.date(from: raw)
            }()
        }
        guard let date else { throw bad }
        guard date > now else { throw Invalid(message: "--at \(text) is in the past") }
        return date
    }

    /// nil when the fields are no real date (2026-02-30).
    static func local(year: Int, month: Int, day: Int, hour: Int, minute: Int, calendar: Calendar) -> Date? {
        let parts = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
        guard hour < 24, minute < 60, let date = calendar.date(from: parts) else { return nil }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        return back.year == year && back.month == month && back.day == day ? date : nil
    }

    /// "2d 23h", "5h 10m", "45m"; "now" when it is not in the future. Rounded to the minute.
    public static func firesIn(_ date: Date, now: Date) -> String {
        let minutes = Int((date.timeIntervalSince(now) / 60).rounded())
        guard minutes > 0 else { return "now" }
        let (d, h, m) = (minutes / 1440, minutes % 1440 / 60, minutes % 60)
        if d > 0 { return h > 0 ? "\(d)d \(h)h" : "\(d)d" }
        if h > 0 { return m > 0 ? "\(h)h \(m)m" : "\(h)h" }
        return "\(m)m"
    }
}

/// Snooze choices and the editor's quick times, and the short date label every list uses.
public enum Remind {
    public enum Option: String, CaseIterable, Codable, Sendable {
        case minutes10, hour1, hours3, tomorrow, days3, week

        /// The Snooze menu, in order; also Settings › General › Default snooze.
        public static let snooze: [Option] = [.minutes10, .hour1, .hours3, .tomorrow]
        /// The editor's quick buttons.
        public static let quick: [Option] = [.hour1, .tomorrow, .days3, .week]

        public var title: String {
            switch self {
            case .minutes10: "10 Minutes"
            case .hour1: "1 Hour"
            case .hours3: "3 Hours"
            case .tomorrow: "Tomorrow at 9:00"
            case .days3: "In 3 Days"
            case .week: "Next Week"
            }
        }

        /// Tomorrow, In 3 Days and Next Week are 9:00 on that day (calendar days: right across DST changes).
        public func date(from now: Date, calendar: Calendar = .current) -> Date {
            func nine(_ days: Int) -> Date {
                calendar.date(bySettingHour: 9, minute: 0, second: 0, of: calendar.date(byAdding: .day, value: days, to: now) ?? now)
                    ?? now.addingTimeInterval(Double(days) * 86_400)
            }
            return switch self {
            case .minutes10: now.addingTimeInterval(600)
            case .hour1: now.addingTimeInterval(3600)
            case .hours3: now.addingTimeInterval(3 * 3600)
            case .tomorrow: nine(1)
            case .days3: nine(3)
            case .week: nine(7)
            }
        }
    }

    /// "Today, 3:00 PM", "Tomorrow, 9:00 AM", "Mon, 9:00 AM" (within 7 days), "Nov 24, 9:00 AM".
    public static func label(_ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let time = date.formatted(style.hour().minute())
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return "Today, \(time)"
        case 1: return "Tomorrow, \(time)"
        case 2..<7: style = style.weekday(.abbreviated)
        default: style = style.month(.abbreviated).day()
        }
        return "\(date.formatted(style)), \(time)"
    }
}
