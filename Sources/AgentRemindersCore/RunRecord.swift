import Foundation

public struct RunRecord: Codable, Equatable, Sendable {
    public enum Result: String, Codable, Sendable {
        case waiting, started, ran, failed, missed, unknown, doubt

        public init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer().decode(String.self)
            self = Self(rawValue: value) ?? .unknown
        }
    }

    public enum Actor: String, Codable, Sendable { case app, user }

    public struct Run: Codable, Equatable, Sendable {
        public let id: UUID
        public let reminder: String
        public let series: String
        public let due: Date?
        public let fire: Date?
        public let at: Date
        public let by: Actor
        public fileprivate(set) var result: Result

        fileprivate init(_ r: Reminder, series: String, by: Actor, result: Result, at: Date) {
            id = UUID()
            reminder = r.id
            self.series = series
            due = RunRecord.wholeSecond(r.dueAt)
            fire = RunRecord.wholeSecond(r.fireAt)
            self.at = RunRecord.wholeSecond(at)
            self.by = by
            self.result = result
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(UUID.self, forKey: .id)
            reminder = try c.decode(String.self, forKey: .reminder)
            series = try c.decode(String.self, forKey: .series)
            due = try c.decodeIfPresent(Date.self, forKey: .due).map(RunRecord.wholeSecond)
            fire = try c.decodeIfPresent(Date.self, forKey: .fire).map(RunRecord.wholeSecond)
            at = try RunRecord.wholeSecond(c.decode(Date.self, forKey: .at))
            by = try c.decode(Actor.self, forKey: .by)
            result = try c.decode(Result.self, forKey: .result)
            guard (due != nil && fire != nil) || (result == .doubt && due == nil && fire == nil) else {
                throw DecodingError.dataCorruptedError(forKey: .due, in: c, debugDescription: "A run needs a planned time and a fire")
            }
        }
    }

    public static let currentVersion = 0
    public private(set) var version = currentVersion
    public private(set) var runs: [Run] = []
    public private(set) var series: [String: String] = [:]

    public init() {}

    private enum CodingKeys: String, CodingKey { case version, runs, series }
    private enum ForeignKeys: String, CodingKey { case reminders }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        let foreign = try decoder.container(keyedBy: ForeignKeys.self)
        guard version == Self.currentVersion, !foreign.contains(.reminders) else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: c, debugDescription: "Not a supported run record")
        }
        runs = try c.decode([Run].self, forKey: .runs)
        series = try c.decode([String: String].self, forKey: .series)
        guard Set(runs.map(\.id)).count == runs.count else {
            throw DecodingError.dataCorruptedError(forKey: .runs, in: c, debugDescription: "Duplicate run id")
        }
    }

    private static func wholeSecond(_ date: Date) -> Date {
        Date(timeIntervalSince1970: TimeInterval(ReminderNotices.seconds(date)))
    }

    private func root(_ id: String) -> String { series[id] ?? id }

    private func matching(_ r: Reminder, except: UUID? = nil) -> [Run] {
        let series = root(r.id)
        return runs.filter { $0.id != except && $0.series == series }
    }

    public func blocks(_ r: Reminder, except: UUID? = nil) -> Bool {
        let entries = matching(r, except: except)
        var clicked = false
        for run in entries.reversed() {
            if run.due == nil, !clicked { return true }
            if let due = run.due, let fire = run.fire, ReminderNotices.sameTime(due, r.dueAt),
               ReminderNotices.sameTime(r.dueAt, r.fireAt) || ReminderNotices.sameTime(fire, r.fireAt) { return true }
            if run.by == .user { clicked = true }
        }
        return interruption(of: r, in: entries) != nil
    }

    public func interruption(of r: Reminder) -> Result? {
        interruption(of: r, in: matching(r))
    }

    private func interruption(of r: Reminder, in entries: [Run]) -> Result? {
        for run in entries.reversed() {
            guard let due = run.due, ReminderNotices.sameTime(due, r.dueAt) else { continue }
            switch run.result {
            case .missed, .unknown: return run.result
            case .ran, .failed: return nil
            case .waiting, .started, .doubt: continue
            }
        }
        return nil
    }

    private func spent(_ run: Run) -> Bool {
        switch run.result {
        case .started, .ran, .failed, .unknown: return true
        case .waiting, .missed, .doubt: return false
        }
    }

    public func isSpent(_ r: Reminder) -> Bool {
        matching(r).contains { run in
            run.due.map { ReminderNotices.sameTime($0, r.dueAt) } == true && spent(run)
        }
    }

    public func spentSlots(of r: Reminder, before end: Date, calendar: Calendar = .current) -> [Date] {
        guard let repeating = r.repeating else { return [] }
        let base = Self.wholeSecond(r.dueAt), end = Self.wholeSecond(end)
        let slots = matching(r).filter(spent).compactMap(\.due)
        return Set(slots).filter { time in
            time > base && time < end &&
                repeating.latest(after: base, notAfter: time, calendar: calendar).map { ReminderNotices.sameTime($0, time) } == true
        }.sorted()
    }

    @discardableResult
    public mutating func begin(_ r: Reminder, by: Actor, result: Result, at: Date) -> UUID {
        let run = Run(r, series: root(r.id), by: by, result: result, at: at)
        runs.append(run)
        return run.id
    }

    public mutating func end(_ id: UUID, _ result: Result?) {
        guard let i = runs.firstIndex(where: { $0.id == id }) else { return }
        if let result { runs[i].result = result } else { runs.remove(at: i) }
    }

    @discardableResult
    public mutating func cutOff(except: Set<UUID>) -> [Run] {
        var cut: [Run] = []
        for i in runs.indices where !except.contains(runs[i].id) {
            switch runs[i].result {
            case .waiting: runs[i].result = .missed
            case .started: runs[i].result = .unknown
            default: continue
            }
            cut.append(runs[i])
        }
        return cut
    }

    public mutating func follow(child: String, parent: String) {
        series[child] = root(parent)
    }

    public mutating func prune(_ reminders: [Reminder], now: Date) {
        let cutoff = Self.wholeSecond(now.addingTimeInterval(-31 * 86_400))
        let bySeries = Dictionary(grouping: reminders) { root($0.id) }
        runs.removeAll { run in
            guard let due = run.due, let fire = run.fire, due < cutoff, fire < cutoff, run.at < cutoff else { return false }
            return !(bySeries[run.series] ?? []).contains {
                ReminderNotices.sameTime($0.dueAt, due) || ($0.repeating != nil && $0.dueAt < due)
            }
        }
        let ids = Set(reminders.map(\.id)).union(runs.map(\.reminder))
        series = series.filter { ids.contains($0.key) }
    }
}
