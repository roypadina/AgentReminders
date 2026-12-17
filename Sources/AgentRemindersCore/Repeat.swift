import Foundation

/// How a reminder repeats: `--every <n>h|d|w` or `--cron "<5 fields>"`, ended by `--until <when>` and/or `--times <n>`.
/// The series starts at the reminder's first due time (`--from`, `--at` or `--in`; with `--cron`, its first match at or after).
public struct Repeat: Codable, Equatable, Sendable {
    public enum Unit: String, Codable, Sendable { case h, d, w }
    public enum Rule: Equatable, Sendable {
        /// Hours are fixed; days and weeks keep the wall-clock time across DST.
        case every(Int, Unit)
        case cron(Cron)
    }

    public var rule: Rule
    /// No occurrence after this.
    public var until: Date?
    /// Occurrences still to come after this one (`--times n` sets n − 1); nil = no limit.
    public var left: Int?

    public static let maxCount = 999, maxTimes = 9_999

    public init(_ rule: Rule, until: Date? = nil, left: Int? = nil) { (self.rule, self.until, self.left) = (rule, until, left) }

    enum CodingKeys: String, CodingKey { case count, unit, cron, until, left }

    /// Anything can write the file: a bad count, cron or limit throws (`Reminder` then drops the repeat, never the reminder).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let text = try c.decodeIfPresent(String.self, forKey: .cron) {
            rule = .cron(try Cron(text))
        } else {
            let count = try c.decode(Int.self, forKey: .count)
            guard (1...Self.maxCount).contains(count) else {
                throw DecodingError.dataCorruptedError(forKey: .count, in: c, debugDescription: "a repeat count must be 1 to \(Self.maxCount)")
            }
            rule = .every(count, try c.decode(Unit.self, forKey: .unit))
        }
        until = try c.decodeIfPresent(Date.self, forKey: .until)
        left = try c.decodeIfPresent(Int.self, forKey: .left)
        if let left, left < 0 { throw DecodingError.dataCorruptedError(forKey: .left, in: c, debugDescription: "left must not be negative") }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch rule {
        case let .every(count, unit): try c.encode(count, forKey: .count); try c.encode(unit, forKey: .unit)
        case let .cron(cron): try c.encode(cron.text, forKey: .cron)
        }
        try c.encodeIfPresent(until, forKey: .until)
        try c.encodeIfPresent(left, forKey: .left)
    }

    /// `--every`: "1d", "12h", "2w"; one unit, 1 to 999.
    public static func every(_ text: String) throws -> Rule {
        guard let m = text.lowercased().wholeMatch(of: #/(\d{1,3})([hdw])/#), let count = Int(m.1), (1...maxCount).contains(count) else {
            throw When.Invalid(message: "--every takes a number and h, d or w, like 12h, 1d or 1w, not '\(text)'")
        }
        return .every(count, Unit(rawValue: String(m.2))!)
    }

    /// "every day", "every 12 hours", "cron 0 9 * * 1-5".
    public var title: String {
        switch rule {
        case let .every(count, unit):
            let name = ["h": "hour", "d": "day", "w": "week"][unit.rawValue]!
            return count == 1 ? "every \(name)" : "every \(count) \(name)s"
        case let .cron(cron): return "cron \(cron.text)"
        }
    }

    /// The `--every` or `--cron` text.
    public var everyText: String? { if case let .every(count, unit) = rule { "\(count)\(unit.rawValue)" } else { nil } }
    public var cronText: String? { if case let .cron(cron) = rule { cron.text } else { nil } }

    // MARK: Slots

    /// The first slot of the series through `base` that is after both `base` and `now`, within `until`; nil = none.
    public func next(after base: Date, now: Date, calendar: Calendar = .current) -> Date? {
        let slot: Date?
        switch rule {
        case .every: slot = everyNext(after: base, now: now, calendar: calendar)
        case let .cron(cron): slot = cron.next(after: max(base, now), calendar: calendar)
        }
        return slot.flatMap { s in until.map { s <= $0 } ?? true ? s : nil }
    }

    /// The latest slot after `base` and not after `now` (nor `until`); nil = none. The fire a missed occurrence moves to.
    public func latest(after base: Date, notAfter now: Date, calendar: Calendar = .current) -> Date? {
        let end = until.map { min($0, now) } ?? now
        switch rule {
        case let .every(count, unit):
            guard let next = everyNext(after: base, now: end, calendar: calendar), let last = step(base, -1, from: next, count: count, unit: unit, calendar: calendar),
                  last > base else { return nil }
            return last
        case let .cron(cron):
            return cron.previous(notAfter: end, calendar: calendar).flatMap { $0 > base ? $0 : nil }
        }
    }

    /// `base` moved by `k` steps from `from` (itself a slot of `base`'s series).
    func step(_ base: Date, _ k: Int, from: Date, count: Int, unit: Unit, calendar: Calendar) -> Date? {
        if unit == .h { return from.addingTimeInterval(Double(k * count) * 3600) }
        // From `base`, not `from`: adding days to a slot that DST moved would keep the moved time.
        let days = calendar.dateComponents([.day], from: base, to: from).day ?? 0
        return calendar.date(byAdding: .day, value: days + k * count * (unit == .w ? 7 : 1), to: base)
    }

    func everyNext(after base: Date, now: Date, calendar: Calendar) -> Date? {
        guard case let .every(count, unit) = rule else { return nil }
        let size = Double(count) * (unit == .h ? 3600 : unit == .d ? 86_400 : 7 * 86_400)
        // Jump close (a day can be 23 or 25 hours), then step: a long sleep costs a few steps, not one per slot.
        let jump = max(1, Int(now.timeIntervalSince(base) / size) - 1)
        guard var slot = step(base, jump, from: base, count: count, unit: unit, calendar: calendar) else { return nil }
        var steps = 0
        while slot <= now {
            guard let moved = step(base, 1, from: slot, count: count, unit: unit, calendar: calendar), moved > slot, steps < 10 else { return nil }
            (slot, steps) = (moved, steps + 1)
        }
        return slot
    }
}

/// A standard 5-field cron schedule: minute hour day-of-month month day-of-week. Each field: `*`, a number, a range `a-b`,
/// a list `a,b`, a step `*/n` or `a-b/n`; month and weekday names (jan, mon); weekday 0 or 7 = Sunday. When both
/// day-of-month and day-of-week are restricted, a day matching either matches (as in cron). Macros: @hourly, @daily,
/// @midnight, @weekly, @monthly, @yearly, @annually. Local time; a time DST skips does not fire that day.
public struct Cron: Equatable, Sendable {
    public let text: String
    let minutes, hours, days, months, weekdays: Set<Int>
    let anyDay, anyWeekday: Bool

    static let macros = ["@hourly": "0 * * * *", "@daily": "0 0 * * *", "@midnight": "0 0 * * *", "@weekly": "0 0 * * 0",
                         "@monthly": "0 0 1 * *", "@yearly": "0 0 1 1 *", "@annually": "0 0 1 1 *"]
    static let monthNames = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    static let dayNames = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    public init(_ raw: String) throws {
        let given = raw.trimmingCharacters(in: .whitespaces).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let text = Self.macros[given.lowercased()] ?? given
        let f = text.lowercased().split(separator: " ").map(String.init)
        guard f.count == 5 else {
            throw When.Invalid(message: "--cron takes 5 fields (minute hour day month weekday), like \"0 9 * * 1-5\", or @daily, not '\(raw)'")
        }
        self.text = given.hasPrefix("@") ? given.lowercased() : given
        minutes = try Self.field(f[0], 0...59, "minute")
        hours = try Self.field(f[1], 0...23, "hour")
        days = try Self.field(f[2], 1...31, "day of month")
        months = try Self.field(f[3], 1...12, "month", names: Self.monthNames, offset: 1)
        weekdays = Set(try Self.field(f[4], 0...7, "weekday", names: Self.dayNames, offset: 0).map { $0 % 7 })
        (anyDay, anyWeekday) = (f[2].hasPrefix("*"), f[4].hasPrefix("*"))
    }

    static func field(_ text: String, _ range: ClosedRange<Int>, _ name: String, names: [String] = [], offset: Int = 0) throws -> Set<Int> {
        let bad = When.Invalid(message: "--cron: the \(name) field '\(text)' is not valid (\(range.lowerBound)-\(range.upperBound))")
        func value(_ s: Substring) throws -> Int {
            if let n = Int(s), range.contains(n) { return n }
            if let i = names.firstIndex(of: String(s)) { return i + offset }
            throw bad
        }
        var set = Set<Int>()
        for item in text.split(separator: ",", omittingEmptySubsequences: false) {
            let parts = item.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            var step = 1
            if parts.count == 2 { guard let s = Int(parts[1]), s > 0 else { throw bad }; step = s }
            let span = parts[0]
            let (low, high): (Int, Int)
            if span == "*" {
                (low, high) = (range.lowerBound, range.upperBound)
            } else if let dash = span.firstIndex(of: "-") {
                (low, high) = (try value(span[..<dash]), try value(span[span.index(after: dash)...]))
                guard low <= high else { throw bad }
            } else {
                low = try value(span)
                high = parts.count == 2 ? range.upperBound : low  // "5/15": from 5 on
            }
            set.formUnion(stride(from: low, through: high, by: step))
        }
        return set
    }

    func matches(day: Int, month: Int, weekday: Int) -> Bool {
        guard months.contains(month) else { return false }
        let d = days.contains(day), w = weekdays.contains(weekday)
        // As cron: a field starting with * ("*", "*/2") only narrows; two restricted fields widen each other.
        return anyDay || anyWeekday ? d && w : d || w
    }

    /// The first match strictly after `date` (to the minute), within 8 years; nil = never (e.g. "0 0 30 2 *").
    public func next(after date: Date, calendar: Calendar = .current) -> Date? {
        search(from: date, forward: true, calendar: calendar) { $0 > date }
    }

    /// The last match not after `date`, within 8 years back.
    public func previous(notAfter date: Date, calendar: Calendar = .current) -> Date? {
        search(from: date, forward: false, calendar: calendar) { $0 <= date }
    }

    func search(from date: Date, forward: Bool, calendar: Calendar, accept: (Date) -> Bool) -> Date? {
        let hourList = forward ? hours.sorted() : hours.sorted(by: >), minuteList = forward ? minutes.sorted() : minutes.sorted(by: >)
        let start = calendar.startOfDay(for: date)
        for index in 0...(8 * 366) {
            let offset = forward ? index : -index
            guard let day = calendar.date(byAdding: .day, value: offset, to: start) else { return nil }
            let c = calendar.dateComponents([.year, .month, .day, .weekday], from: day)
            guard let y = c.year, let m = c.month, let d = c.day, let wd = c.weekday, matches(day: d, month: m, weekday: wd - 1) else { continue }
            for h in hourList {
                for mi in minuteList {
                    let parts = DateComponents(year: y, month: m, day: d, hour: h, minute: mi)
                    // A time DST skips does not exist: the calendar would move it, so it is skipped.
                    guard let at = calendar.date(from: parts), accept(at),
                          calendar.dateComponents([.day, .hour, .minute], from: at) == DateComponents(day: d, hour: h, minute: mi) else { continue }
                    return at
                }
            }
        }
        return nil
    }
}
