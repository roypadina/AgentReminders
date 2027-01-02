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
        public let due: Date?
        public let fire: Date?
        public let at: Date
        public let by: Actor
        public fileprivate(set) var result: Result

        fileprivate var answersDoubt: Bool { by == .user && (result == .ran || result == .failed) }

        fileprivate init(_ r: Reminder, by: Actor, result: Result, at: Date, allTimes: Bool = false) {
            id = UUID()
            reminder = r.id
            due = allTimes ? nil : RunRecord.wholeSecond(r.dueAt)
            fire = allTimes ? nil : RunRecord.wholeSecond(r.fireAt)
            self.at = RunRecord.wholeSecond(at)
            self.by = by
            self.result = result
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(UUID.self, forKey: .id)
            reminder = try c.decode(String.self, forKey: .reminder)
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

    public static let currentVersion = 1
    public private(set) var version = currentVersion
    public private(set) var runs: [Run] = []
    public private(set) var series: [String: String] = [:]

    public init() {}

    private enum CodingKeys: String, CodingKey { case version, runs, series }
    struct ForeignFile: Error {}

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if try decoder.container(keyedBy: OldFile.self).contains(.reminders) { throw ForeignFile() }
        let version = try c.decode(Int.self, forKey: .version)
        if version == 0 { self.version = version; return }
        if version > Self.currentVersion { throw ReminderFile.TooNew(version: version) }
        guard version == Self.currentVersion else {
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

    public func root(_ id: String) -> String { series[id] ?? id }

    private func matching(_ r: Reminder, except: UUID? = nil) -> [Run] {
        let series = root(r.id)
        return runs.filter { $0.id != except && root($0.reminder) == series }
    }

    public func blocks(_ r: Reminder, except: UUID? = nil) -> Bool {
        blocks(r, in: matching(r, except: except))
    }

    public func blockedByDoubt(_ r: Reminder) -> Bool {
        let entries = matching(r)
        return blocks(r, in: entries) && !blocks(r, in: entries.filter { $0.result != .doubt })
    }

    private func blocks(_ r: Reminder, in entries: [Run]) -> Bool {
        var clicked = false
        for run in entries.reversed() {
            if run.due == nil, !clicked { return true }
            if let due = run.due, let fire = run.fire, ReminderNotices.sameTime(due, r.dueAt),
               ReminderNotices.sameTime(fire, r.fireAt) || ReminderNotices.sameTime(r.dueAt, r.fireAt) { return true }
            if run.answersDoubt { clicked = true }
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
        let run = Run(r, by: by, result: result, at: at)
        runs.append(run)
        return run.id
    }

    public mutating func end(_ id: UUID, _ result: Result?) {
        guard let i = runs.firstIndex(where: { $0.id == id }) else { return }
        if let result { runs[i].result = result } else { runs.remove(at: i) }
    }

    /// The queued entry belongs to this exact fire, even after an edit or Undo.
    public func isWaiting(_ id: UUID, for r: Reminder) -> Bool {
        r.status == .scheduled && runs.contains { run in
            run.id == id && run.reminder == r.id && run.result == .waiting &&
                run.due.map { ReminderNotices.sameTime($0, r.dueAt) } == true &&
                run.fire.map { ReminderNotices.sameTime($0, r.fireAt) } == true
        }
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

    mutating func include(_ other: RunRecord) {
        runs += other.runs
    }

    mutating func lost(_ reminders: [Reminder]) {
        runs += reminders.map { Run($0, by: .app, result: .doubt, at: $0.dueAt, allTimes: true) }
    }

    private enum OldFile: String, CodingKey { case reminders }
    private enum OldMarks: String, CodingKey {
        case id, dueAt, snoozedUntil, status, closedAt, closedBy, auto, handledAt, launchedAt, lastRunAt, exitStatus
        case claim, lastRunFor, ranTimes
    }

    /// The old marks are evidence even when the current reminder is open again or has moved.
    public static func movedOver(from data: Data) -> RunRecord {
        (try? ReminderStore.decoder.decode(OldRuns.self, from: data).record) ?? RunRecord()
    }

    private struct OldRuns: Decodable {
        let record: RunRecord
        init(from decoder: Decoder) throws { record = try RunRecord(movingOver: decoder) }
    }

    private init(movingOver decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: OldFile.self)
        guard c.contains(.reminders), try !c.decodeNil(forKey: .reminders) else { return }
        var rows = try c.nestedUnkeyedContainer(forKey: .reminders)
        while !rows.isAtEnd {
            let row = try rows.superDecoder()
            guard let marks = try? row.container(keyedBy: OldMarks.self),
                  let id = try? marks.decode(String.self, forKey: .id),
                  let due = try? marks.decode(Date.self, forKey: .dueAt) else { continue }
            var r = Reminder(id: id, title: "", dueAt: due, createdAt: due, createdBy: "")
            r.snoozedUntil = try? marks.decode(Date.self, forKey: .snoozedUntil)
            r.status = (try? marks.decode(ReminderStatus.self, forKey: .status)) ?? .scheduled
            r.closedAt = try? marks.decode(Date.self, forKey: .closedAt)
            r.closedBy = (try? marks.decode(String.self, forKey: .closedBy)) ?? ""
            r.auto = (try? marks.decode(Bool.self, forKey: .auto)) ?? false
            r.handledAt = try? marks.decode(Date.self, forKey: .handledAt)
            r.launchedAt = try? marks.decode(Date.self, forKey: .launchedAt)
            r.lastRunAt = try? marks.decode(Date.self, forKey: .lastRunAt)
            r.exitStatus = try? marks.decode(Int.self, forKey: .exitStatus)
            var planned = r
            planned.snoozedUntil = nil

            let closedByLaunch = r.status != .scheduled && r.closedBy == "launch"
            if closedByLaunch {
                begin(r, by: .app, result: .ran, at: r.launchedAt ?? r.closedAt ?? due)
            }
            if let time = try? marks.decode(Date.self, forKey: .lastRunFor), time >= due {
                var fire = r
                fire.snoozedUntil = time
                begin(fire, by: .app, result: .ran, at: time)
            }
            if let times = try? marks.decode([Date].self, forKey: .ranTimes) {
                for time in times {
                    var slot = planned
                    slot.dueAt = time
                    begin(slot, by: .app, result: .ran, at: time)
                    if ReminderNotices.sameTime(time, r.fireAt), !ReminderNotices.sameTime(time, due) {
                        begin(r, by: .app, result: .doubt, at: time)
                    }
                }
            }
            for (time, result) in [(r.launchedAt, Result.ran), (r.lastRunAt, (r.exitStatus ?? 0) == 0 ? .ran : .failed)] {
                if let time, time >= due {
                    begin(time >= r.fireAt ? r : planned, by: .app, result: result, at: time)
                }
            }
            let claim = try? marks.decode(String.self, forKey: .claim)
            let claims: [String: Result] = ["running": .started, "waiting": .waiting, "missed": .missed, "unknown": .unknown]
            let oldClaim = claim.flatMap { claims[$0] }
            if let oldClaim {
                begin(r, by: .app, result: oldClaim, at: r.handledAt ?? r.fireAt)
            }
            if (marks.contains(.claim) && oldClaim == nil) ||
                (marks.contains(.lastRunFor) && (try? marks.decode(Date.self, forKey: .lastRunFor)) == nil) ||
                (marks.contains(.ranTimes) && (try? marks.decode([Date].self, forKey: .ranTimes)) == nil) ||
                (!closedByLaunch && r.launchedAt.map { $0 < due } == true) ||
                (r.auto && r.handledAt.map { $0 >= due } == true) {
                begin(planned, by: .app, result: .doubt, at: due)
            }
            if r.auto, r.snoozedUntil != nil, let at = r.handledAt, at >= r.fireAt {
                begin(r, by: .app, result: .doubt, at: at)
            }
        }
    }

    public mutating func follow(child: String, parent: String) {
        series[child] = root(parent)
    }

    public mutating func prune(_ reminders: [Reminder], now: Date) {
        let cutoff = Self.wholeSecond(now.addingTimeInterval(-31 * 86_400))
        let bySeries = Dictionary(grouping: reminders) { root($0.id) }
        // Once a click has answered a doubt, removing the click must not bring it back.
        var clicked: Set<String> = [], answered: Set<UUID> = []
        for run in runs.reversed() {
            let series = root(run.reminder)
            if run.due == nil, clicked.contains(series) { answered.insert(run.id) }
            if run.answersDoubt { clicked.insert(series) }
        }
        runs.removeAll { answered.contains($0.id) }
        let links = series
        runs.removeAll { run in
            guard let due = run.due, let fire = run.fire, due < cutoff, fire < cutoff, run.at < cutoff else { return false }
            return !(bySeries[links[run.reminder] ?? run.reminder] ?? []).contains {
                ReminderNotices.sameTime($0.dueAt, due) || ($0.repeating != nil && $0.dueAt < due)
            }
        }
        let ids = Set(reminders.map(\.id)).union(runs.map(\.reminder))
        series = series.filter { ids.contains($0.key) }
    }
}
