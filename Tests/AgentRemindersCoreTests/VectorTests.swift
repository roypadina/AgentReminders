import Foundation
import XCTest
@testable import AgentRemindersCore

final class VectorTests: XCTestCase {
    private typealias Object = [String: Any]
    private let locale = Locale(identifier: "en_US")
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let utc = "UTC"
    private let session = "example-session-001"
    private let writer = "example-agent"

    private func calendar(_ zone: String = "UTC", locale: Locale = Locale(identifier: "en_US")) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
    private func stamp(_ value: Date) -> String {
        let formatter = ISO8601DateFormatter()
        if value.timeIntervalSince1970.rounded(.towardZero) != value.timeIntervalSince1970 {
            formatter.formatOptions.insert(.withFractionalSeconds)
        }
        return formatter.string(from: value)
    }
    private func at(_ offset: TimeInterval) -> Date { now.addingTimeInterval(offset) }
    private func optional<T>(_ value: T?) -> Any { value.map { $0 as Any } ?? NSNull() }

    private func stored<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: ReminderStore.encoder.encode(value), options: [.fragmentsAllowed])
    }

    private func storedRuns(_ runs: RunRecord) throws -> Object {
        var json = try XCTUnwrap(stored(runs) as? Object)
        let entries = try XCTUnwrap(json["runs"] as? [Object])
        json["runs"] = entries.enumerated().map { i, entry in
            var entry = entry
            entry["id"] = String(format: "00000000-0000-0000-0000-%012d", i + 1)
            return entry
        }
        return json
    }

    private func record(_ name: String, _ input: Object, _ expected: Any, machine: Bool = false) -> Object {
        var result: Object = ["name": name, "input": input, "expected": expected]
        if machine { result["machine"] = true }
        return result
    }

    private func answer(_ body: () throws -> Any) -> Any {
        do { return try body() } catch { return ["error": error.localizedDescription] }
    }

    private func check(_ file: String, _ cases: [Object], home: String? = nil) throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("vectors/\(file).json")
        let json = try JSONSerialization.data(withJSONObject: ["cases": cases],
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        var text = String(decoding: json, as: UTF8.self) + "\n"
        if let home {
            // JSON files stored as strings still have the store encoder's escaped slashes.
            text = text.replacingOccurrences(of: home.replacingOccurrences(of: "/", with: #"\\/"#), with: "{home}")
                .replacingOccurrences(of: home, with: "{home}")
        }
        let generated = Data(text.utf8)
        if ProcessInfo.processInfo.environment["WRITE_VECTORS"] == "1" {
            try generated.write(to: url, options: .atomic)
        } else {
            let checkedIn = try Data(contentsOf: url)
            if checkedIn != generated {
                let before = String(decoding: checkedIn, as: UTF8.self).components(separatedBy: "\n")
                let after = text.components(separatedBy: "\n")
                let line = zip(before, after).enumerated().first {
                    !$0.element.0.utf8.elementsEqual($0.element.1.utf8)
                }?.offset ?? min(before.count, after.count)
                XCTFail("\(file).json differs at line \(line + 1). Review the change with WRITE_VECTORS=1.")
            }
        }
    }

    func testWhen() throws {
        var cases = ["1m", "90m", "3h", "2d", "1w", "1d12h", "2H30M", "1m1m", "000001m", "366d", "52w2d",
                     "0m", "367d", "366d1m", "1000000m", "1", "1s", "1.5h", "-1h", "+1h", " 1h", "1h ",
                     "1h 2m", "tomorrow", "", "1h\n"].map { raw in
            record("duration \(raw.debugDescription)", ["operation": "duration", "text": raw],
                   answer { try When.duration(raw) })
        }
        func add(_ raw: String, from: Date, zone: String) {
            cases.append(record("date \(zone) \(raw.debugDescription) from \(stamp(from))",
                                ["operation": "date", "text": raw, "now": stamp(from), "zone": zone, "locale": locale.identifier],
                                answer { stamp(try When.date(raw, now: from, calendar: calendar(zone))) }))
        }
        for raw in ["2027-02-01", "2027-02-01 14:05", "2027-02-01T14:05", " 2027-02-01 ", "09:00", "9:00", "08:00",
                    "23:59", "2027-02-01T09:00:00Z", "2027-02-01T09:00:00+05:30", "2027-02-01T09:00:00-05:00",
                    "2027-02-01T09:00:00.250Z", "2028-02-29", "2027-02-29", "2027-04-31", "2027-00-01",
                    "2027-13-01", "2027-02-01 24:00", "2027-02-01 00:60", "24:00", "9:0", "09:60", "2027-2-1",
                    "2027-02-01T09:00:00", "2027-01-01", "2027-01-15 08:00", "noon", "", "09:00\n"] {
            add(raw, from: date("2027-01-15T08:00:00Z"), zone: utc)
        }
        let transitions = [
            ("Europe/Berlin", "2026-03-29", "02:30", "2026-03-28T23:30:00Z", "2026-03-29T01:15:00Z"),
            ("Europe/Berlin", "2026-10-25", "02:30", "2026-10-24T23:30:00Z", "2026-10-25T00:40:00Z"),
            ("America/New_York", "2026-03-08", "02:30", "2026-03-08T05:30:00Z", "2026-03-08T07:15:00Z"),
            ("America/New_York", "2026-11-01", "01:30", "2026-11-01T04:30:00Z", "2026-11-01T05:40:00Z"),
        ]
        for (zone, day, time, before, during) in transitions {
            for raw in [day, "\(day) \(time)", time, "\(day) 03:30"] { add(raw, from: date(before), zone: zone) }
            add(time, from: date(during), zone: zone)
        }
        try check("when", cases)
    }

    func testRepeat() throws {
        let base = date("2026-01-01T08:34:45Z")
        var cases: [Object] = []
        func add(_ kind: String, _ raw: String, base: Date, zone: String = "UTC", limit: Date? = nil, left: Int? = nil) {
            let later = base.addingTimeInterval(8 * 86_400 + 8_000)
            let input: Object = ["operation": kind, "text": raw, "base": stamp(base), "now": stamp(later), "zone": zone,
                                 "locale": locale.identifier, "until": optional(limit.map(stamp)), "left": optional(left)]
            let expected = answer {
                let rule = try kind == "cron" ? Repeat.Rule.cron(Cron(raw)) : Repeat.every(raw)
                let series = Repeat(rule, until: limit, left: left)
                let cal = calendar(zone)
                var cursor = base
                let nextFive = (0..<5).map { _ -> Any in
                    guard let next = series.next(after: base, now: cursor, calendar: cal) else { return NSNull() }
                    cursor = next
                    return stamp(next)
                }
                return ["stored": try stored(series), "title": series.title, "nextFive": nextFive,
                        "next": optional(series.next(after: base, now: later, calendar: cal).map(stamp)),
                        "latest": optional(series.latest(after: base, notAfter: later, calendar: cal).map(stamp))]
            }
            let suffix = limit.map { " until \(stamp($0))" } ?? ""
            cases.append(record("\(kind) \(raw.debugDescription) \(zone) \(stamp(base))\(suffix)", input, expected))
        }
        for raw in ["1h", "12h", "1d", "2d", "1w", "2w", "999D", "01h", "0h", "1000d", "30m", "1d12h", " 1w", "", "-1h"] {
            add("every", raw, base: base)
        }
        add("every", "1d", base: base, limit: base.addingTimeInterval(2 * 86_400), left: 2)
        let cron = [
            "* * * * *", "*/15 * * * *", "0 9 * * 1-5", "30 5 * * 0,6", "0 9 1 * MON", "2,13,59 1,14,23 * * *",
            "5-20/4 6-8 * * *", "0 0 15 * *", "0 0 1 JAN,MAR,JUN *", "0 0 29 FEB *", "59 23 31 * *",
            "0 1 * dec-feb *", "0 1 * JAN-MAR MON-FRI", "0 2 * * 7", "0 2 * * SUN", "0 2 * * 0",
            "12 12 * * 2-6/2", "0 0 */3 * *", "0 0 1 2 5", "3 1 31 4 MON", "0 0 31 2 *",
            "0 0 28-31 * 1,5", "0 0 * */2 *", "0 */6 * * *", "0 0 1 */3 *", "0 0 * * */2",
            "01 02 03 04 05", "  0  9   * * fri ", "5\t10\t*\t*\t*", "@hourly", "@daily", "@MIDNIGHT", "@weekly",
            "@monthly", "@yearly", "@annually", "0 0 * sep-nov wed", "4 4 4 4 4", "0 0 * * 5-7", "0 0 1,15 * *",
            "", "@reboot", "0 9 * *", "0 9 * * * *", "60 9 * * *", "0 24 * * *", "0 9 0 * *", "0 9 * 13 *",
            "0 9 * * 8", "0 9 * fob *", "*/0 9 * * *", "20-10 9 * * *", "1,,2 9 * * *", "0 9 * * ?", "1/2 * * * *",
        ]
        for raw in cron { add("cron", raw, base: base) }
        for (zone, start) in [("Europe/Berlin", "2026-03-27T01:30:00Z"), ("Europe/Berlin", "2026-10-23T00:30:00Z"),
                              ("America/New_York", "2026-03-06T07:30:00Z"), ("America/New_York", "2026-10-30T05:30:00Z")] {
            for raw in ["24h", "1d", "1w"] { add("every", raw, base: date(start), zone: zone) }
            for raw in ["30 2 * * *", "30 1 * * *"] { add("cron", raw, base: date(start), zone: zone) }
        }
        try check("repeat", cases)
    }

    func testLabels() throws {
        var cases: [Object] = []
        for localeID in ["en_US", "en_GB"] {
            let language = Locale(identifier: localeID)
            for zone in ["UTC", "Europe/Berlin", "America/New_York"] {
                let start = date("2026-03-07T18:20:00Z")
                let cal = calendar(zone, locale: language)
                let context = ["now": stamp(start), "locale": localeID, "zone": zone]
                for offset in [-86_400, 0, 1800, 86_400, 2 * 86_400, 6 * 86_400, 7 * 86_400, 30 * 86_400] {
                    let target = start.addingTimeInterval(Double(offset))
                    var input = context
                    input["operation"] = "label"
                    input["date"] = stamp(target)
                    cases.append(record("label \(localeID) \(zone) \(offset)", input,
                                        Remind.label(target, now: start, calendar: cal, locale: language)))
                }
                for option in Remind.Option.allCases {
                    var input = context
                    input["operation"] = "option"
                    input["option"] = option.rawValue
                    cases.append(record("option \(localeID) \(zone) \(option.rawValue)", input,
                                        ["title": option.title, "date": stamp(option.date(from: start, calendar: cal))]))
                }
            }
        }
        cases.append(record("option order", ["operation": "optionOrder"],
                            ["snooze": Remind.Option.snooze.map(\.rawValue), "quick": Remind.Option.quick.map(\.rawValue)]))
        for offset in [-60, 0, 1, 29, 30, 60, 89, 90, 3599, 3600, 3660, 86_399, 86_400, 90_060, 604_800, 691_200] {
            cases.append(record("firesIn \(offset)", ["operation": "firesIn", "now": stamp(now), "date": stamp(at(Double(offset)))],
                                When.firesIn(at(Double(offset)), now: now)))
        }
        for seconds in [60, 90, 3599, 3600, 3660, 3601, 86_400, 90_000, 604_800, 691_200] {
            cases.append(record("durationText \(seconds)", ["operation": "durationText", "seconds": seconds],
                                LateRule.durationText(Double(seconds))))
        }
        try check("labels", cases)
    }
}

extension VectorTests {
    private func sample(_ id: String = "abcd0001", offset: TimeInterval = -7200) -> Reminder {
        Reminder(id: id, title: "Check the sample", dueAt: at(offset), createdAt: at(-86_400), createdBy: writer)
    }

    private func withHome(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("reminder-vectors-\(UUID())").resolvingSymlinksInPath()
        let home = root.appendingPathComponent("Users/example")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(home)
    }

    func testReminders() throws {
        try withHome { home in
            var cases: [Object] = []
            let due = sample()
            let future = sample(offset: 3600)
            var sessionReminder = due
            (sessionReminder.action, sessionReminder.cwd, sessionReminder.prompt) = (.new, home.path, "Check this.\n")
            var auto = sessionReminder
            auto.auto = true
            auto.lateRules = try [("10m", "run"), ("20m", "remind"), ("30m", "prompt=Try again"),
                                  ("40m", "command=echo sample"), ("3h", "expire")].map(LateRule.parse)
            let done = try due.closed(.done, by: writer, now: now).get()
            let launched = try auto.launched(sessionID: session, now: now, automatic: true).get()
            let seen = try launched.markedSeen(by: writer, note: "Checking", now: now).get()
            let marked = try seen.markedDone(by: writer, note: nil, now: now).get()
            func add(_ op: String, _ variant: String, _ r: Reminder, _ parameters: Object = [:], _ expected: Any) throws {
                var parameters = parameters
                let runs = parameters.removeValue(forKey: "runs")
                var input: Object = ["operation": op, "reminder": try stored(r), "params": parameters, "now": stamp(now), "home": "{home}"]
                input["runs"] = runs
                cases.append(record("\(op) \(variant)", input, expected))
            }
            func change(_ op: String, _ variant: String, _ r: Reminder, _ parameters: Object = [:],
                        _ result: Result<Reminder, Reminder.Refusal>) throws {
                let expected: Object
                switch result {
                case .success(let output): expected = ["reminder": try stored(output)]
                case .failure(let refusal): expected = ["error": refusal.localizedDescription]
                }
                try add(op, variant, r, parameters, expected)
            }
            for (name, r) in [("due", due), ("upcoming", future), ("done", done), ("handled", auto.applying(auto.lateRules[0]))] {
                var r = r
                if name == "handled" { r.handledAt = now }
                try change("snoozed", name, r, ["until": stamp(at(600))], r.snoozed(until: at(600), now: now))
                for status in [ReminderStatus.done, .dismissed, .expired] {
                    try change("closed", "\(name) \(status.rawValue)", r, ["status": status.rawValue, "by": writer],
                               r.closed(status, by: writer, now: now))
                }
            }
            for (name, r) in [("due", due), ("early", future), ("closed", done), ("launched", launched), ("seen", seen), ("done by agent", marked)] {
                try change("markedSeen", name, r, ["by": writer, "note": "Checking"], r.markedSeen(by: writer, note: "Checking", now: now))
                try change("markedDone", name, r, ["by": writer, "note": NSNull()], r.markedDone(by: writer, note: nil, now: now))
                try change("reopened", name, r, [:], r.reopened())
                for automatic in [false, true] {
                    try change("launched", "\(name) automatic=\(automatic)", r, ["sessionID": session, "automatic": automatic],
                               r.launched(sessionID: session, now: now, automatic: automatic))
                }
                try add("state", name, r, [:], ["state": r.state(now: now).rawValue, "overdue": r.isOverdue(now: now),
                                                "phase": optional(r.agentPhase?.rawValue), "seenThisFire": r.seenThisFire,
                                                "awaitsAgent": r.awaitsAgent(now: now), "wasLaunched": r.wasLaunched])
            }
            for (name, r) in [("scheduled", due), ("closed", done)] {
                for status: Int32 in [0, 1, 143] {
                    let output = r.ranCommand(status: status, startedAt: at(-5), now: now)
                    try add("ranCommand", "\(name) exit \(status)", r, ["status": status, "startedAt": stamp(at(-5))],
                            ["reminder": try stored(output), "logName": optional(output.lastLogName)])
                }
            }
            var failedBefore = sessionReminder
            (failedBefore.lastRunAt, failedBefore.exitStatus) = (at(-300), 1)
            try change("launched", "after a failed command", failedBefore, ["sessionID": session, "automatic": false],
                       failedBefore.launched(sessionID: session, now: now))
            let seenBefore = try sessionReminder.markedSeen(by: writer, note: "Checking", now: now).get()
            for (name, before) in [("seen during the launch", sessionReminder), ("seen before the launch", seenBefore)] {
                try change("launched", name, seenBefore, ["sessionID": session, "automatic": true, "beforeLaunch": try stored(before)],
                           seenBefore.launched(sessionID: session, now: now, automatic: true, before: before))
            }
            func ran(_ r: Reminder, due: Date? = nil, fire: Date? = nil, result: RunRecord.Result = .ran, at time: Date? = nil) -> RunRecord {
                var r = r
                r.dueAt = due ?? r.dueAt
                r.snoozedUntil = fire
                var runs = RunRecord()
                runs.begin(r, by: .user, result: result, at: time ?? now)
                return runs
            }
            for status: Int32 in [0, 1] {
                for (name, start) in [("before its time", due.dueAt.addingTimeInterval(-60)), ("at its time", due.dueAt)] {
                    let runs = ran(due, due: at(-9000))
                    let output = due.ranCommand(status: status, startedAt: start, now: now)
                    try add("ranCommand", "started \(name) exit \(status)", due, ["status": status, "startedAt": stamp(start), "runs": try storedRuns(runs)],
                            ["reminder": try stored(output), "logName": optional(output.lastLogName)])
                }
            }
            let ranEarly = future
            let early = try storedRuns(ran(ranEarly))
            try add("ranCommand", "again before its time, which had its run", ranEarly, ["status": Int32(1), "startedAt": stamp(at(-5)), "runs": early],
                    ["reminder": try stored(ranEarly.ranCommand(status: 1, startedAt: at(-5), now: now)),
                     "logName": optional(ranEarly.ranCommand(status: 1, startedAt: at(-5), now: now).lastLogName)])
            try change("edited", "move a time that had its run", ranEarly, ["patch": ["dueAt": stamp(at(60))], "runs": early], ranEarly.edited(now: now, home: home.path) { $0.dueAt = self.at(60) })
            let launchedEarly = try future.launched(sessionID: session, now: now).get()
            try change("reopened", "launched before its time", launchedEarly, [:], launchedEarly.reopened())
            try change("snoozed", "to the second that has come", due, ["until": stamp(now)], due.snoozed(until: now, now: now))
            let closedEarly = try ranEarly.closed(.dismissed, by: writer, now: now).get()
            try change("reopened", "closed during its early run", closedEarly, ["runs": early], closedEarly.reopened())
            var snoozedInRun = try due.snoozed(until: at(900), now: now).get()
            snoozedInRun = try snoozedInRun.closed(.dismissed, by: writer, now: now).get()
            try change("reopened", "snoozed during its run, then closed", snoozedInRun, ["runs": try storedRuns(ran(due))], snoozedInRun.reopened())
            (snoozedInRun.lastRunAt, snoozedInRun.exitStatus) = (due.dueAt, 1)
            try change("reopened", "failed at its time, snoozed, then closed", snoozedInRun, [:], snoozedInRun.reopened())
            // Moved away from a time that had its run and back, in two edits.
            let movedAway = try ranEarly.edited(now: now, home: home.path) { $0.dueAt = self.at(60) }.get()
            try change("edited", "back to a time that had its run", movedAway, ["patch": ["dueAt": stamp(ranEarly.dueAt)], "runs": early],
                       movedAway.edited(now: now, home: home.path) { $0.dueAt = ranEarly.dueAt })
            var snoozed = try due.snoozed(until: at(900), now: now).get()
            snoozed.handledAt = at(-300)
            for (name, r, target) in [("move snoozed", snoozed, at(3600)), ("move to past", snoozed, at(-1)),
                                       ("same date", snoozed, snoozed.dueAt), ("closed", done, at(3600))] {
                try change("edited", name, r, ["patch": ["dueAt": stamp(target)]], r.edited(now: now, home: home.path) { $0.dueAt = target })
            }
            try change("edited", "empty title", future, ["patch": ["title": ""]], future.edited(now: now, home: home.path) { $0.title = "" })
            for (name, patch) in [
                ("valid", { (_: inout Reminder) in }),
                ("empty title", { $0.title = "" }), ("long title", { $0.title = String(repeating: "x", count: 121) }),
                ("empty prompt", { $0.prompt = " \n " }), ("long prompt", { $0.prompt = String(repeating: "é", count: 16_385) }),
                ("bad cwd", { $0.cwd = "relative" }), ("missing cwd", { $0.cwd = nil }),
                ("invalid resume", { $0.action = .resume; $0.sessionID = "bad/id" }),
                ("missing resume", { $0.action = .resume; $0.sessionID = nil }),
                ("empty command", { $0.action = .command; $0.command = " " }),
                ("invisible command", { $0.action = .command; $0.command = "echo \u{200B}" }),
                ("auto without action", { $0.action = .remind; $0.auto = true }),
                ("incompatible late rules", { $0.action = .remind; $0.lateRules = auto.lateRules }),
            ] as [(String, (inout Reminder) -> Void)] {
                var r = sessionReminder
                r.dueAt = future.dueAt
                patch(&r)
                try add("problems", name, r, [:], r.problems(now: now, home: home.path).map { ["field": $0.field.rawValue, "message": $0.message] })
            }
            try add("problems", "past", due, [:], due.problems(now: now, home: home.path).map { ["field": $0.field.rawValue, "message": $0.message] })
            for allowed in [false, true] {
                for late in [0, 599, 600, 1200, 1800, 2400, 10_799, 10_800] {
                    let lateness = Double(late)
                    let rule = auto.lateRule(lateness: lateness)
                    try add("handling", "\(late) allowed=\(allowed)", auto, ["lateness": late, "allowed": allowed],
                            ["handling": String(describing: auto.handling(lateness: lateness, allowed: allowed)),
                             "rule": try stored(rule), "effective": try stored(auto.applying(rule)),
                             "automatic": auto.runsAutomatically(under: rule)])
                }
            }

            var rolling = sessionReminder
            rolling.repeating = Repeat(.every(1, .h), left: 2)
            rolling.handledAt = at(-7100)
            rolling.seenAt = at(-7000)
            var expiring = auto
            expiring.id = "abcd0002"
            expiring.dueAt = at(-14_400)
            var autos = (0..<7).map { i in
                var r = auto
                r.id = "cafe000\(i)"
                r.dueAt = at(Double(i - 100))
                return r
            }
            autos.reverse()
            let batch = autos + [rolling, expiring, snoozed]
            for (cap, allowed) in [(0, true), (2, true), (5, true), (9, true), (5, false)] {
                var output = batch
                let handled = Reminder.handleDue(&output, now: now, allowed: allowed, maxRuns: cap, calendar: calendar())
                cases.append(record("handleDue cap \(cap) allowed=\(allowed)",
                                    ["operation": "handleDue", "reminders": try stored(batch), "now": stamp(now), "allowed": allowed,
                                     "maxRuns": cap, "zone": utc],
                                    ["reminders": try stored(output), "runs": handled.runs, "skipped": handled.skipped]))
            }
            func handle(_ name: String, _ rows: [Reminder], allowed: Bool, runs: RunRecord) throws {
                var output = rows
                let handled = Reminder.handleDue(&output, now: now, allowed: allowed, calendar: calendar(), runs: runs)
                cases.append(record("handleDue \(name)", ["operation": "handleDue", "reminders": try stored(rows), "now": stamp(now),
                                                          "allowed": allowed, "maxRuns": 5, "zone": utc, "runs": try storedRuns(runs)],
                                    ["reminders": try stored(output), "runs": handled.runs, "skipped": handled.skipped]))
            }
            for (name, start, runDue) in [("ran and failed", at(-7100), at(-7200)), ("ran across its time", at(-7300), at(-7200)),
                                          ("ran for an earlier time", at(-9000), at(-9000))] {
                for left in [2, 0] {
                    var failed = rolling
                    failed.repeating?.left = left
                    (failed.lastRunAt, failed.exitStatus) = (start, 1)
                    try handle("\(name) left \(left)", [failed], allowed: false, runs: ran(failed, due: runDue, result: .failed, at: start))
                }
            }
            var slot = [rolling]
            _ = Reminder.handleDue(&slot, now: now, allowed: false, calendar: calendar())
            var moved = rolling
            moved.auto = true
            try handle("rolls to a time that had its run", [moved], allowed: true, runs: ran(moved, due: slot[0].dueAt))
            try handle("rolls past a later run mark", [moved], allowed: true, runs: ran(moved, fire: slot[0].dueAt.addingTimeInterval(60)))
            try handle("blocked reminder takes no place", batch, allowed: true, runs: ran(autos[6]))
            // Slept through: a slot that had its run uses up a time, the last one stays; off the schedule it is no slot.
            let between = try XCTUnwrap(rolling.repeating?.next(after: rolling.dueAt, now: rolling.dueAt, calendar: calendar()))
            XCTAssertLessThan(between, slot[0].dueAt)
            for (name, time, left) in [("past a time that had its run", between, 2), ("onto the last one, which had its run", between, 0),
                                       ("past a run off the schedule", between.addingTimeInterval(60), 2)] {
                moved.repeating?.left = left
                try handle("rolls \(name)", [moved], allowed: true, runs: ran(moved, due: time))
            }
            var closing = rolling
            closing.status = .done
            closing.repeating?.left = 3
            var series = [closing]
            Reminder.followSeries(&series, now: now, calendar: calendar())
            let next = series[1].dueAt
            for (name, time, left) in [("next time had its run", next, 3), ("past a time that had its run, left 3", between, 3),
                                       ("past a time that had its run, left 1", between, 1)] {
                closing.repeating?.left = left
                let runs = ran(closing, due: time)
                series = [closing]
                Reminder.followSeries(&series, now: now, calendar: calendar(), runs: runs)
                if series.count > 1 { series[1].id = "{id}" }
                cases.append(record("followSeries \(name)", ["operation": "followSeries", "reminders": try stored([closing]),
                                                              "now": stamp(now), "zone": utc, "runs": try storedRuns(runs)], try stored(series)))
            }
            for (status, left, until) in [(ReminderStatus.done, 3, nil), (.done, 0, nil), (.expired, 3, nil),
                                           (.dismissed, 3, nil), (.scheduled, 3, nil), (.done, 3, now)] {
                var old = rolling
                old.status = status
                old.repeating?.left = left
                old.repeating?.until = until
                var output = [old]
                Reminder.followSeries(&output, now: now, calendar: calendar())
                if output.count > 1 { output[1].id = "{id}" }
                cases.append(record("followSeries \(status.rawValue) left \(left) has limit \(until != nil)",
                                    ["operation": "followSeries", "reminders": try stored([old]), "now": stamp(now), "zone": utc],
                                    try stored(output)))
            }
            var dismissed = try due.closed(.dismissed, by: writer, now: now).get()
            for (name, before, after, fresh) in [("seen", [launched], [seen], 120), ("done", [seen], [marked], 120),
                                                  ("dismissed", [due], [dismissed], 120), ("same", [seen], [seen], 120),
                                                  ("new record", [], [marked], 120), ("stale", [launched], [seen], -1)] {
                let marks = Reminder.agentMarks(from: before, to: after, now: now, fresh: Double(fresh))
                cases.append(record("agentMarks \(name)", ["operation": "agentMarks", "before": try stored(before), "after": try stored(after),
                                                           "now": stamp(now), "fresh": fresh], marks.map { ["id": $0.id, "mark": $0.mark.rawValue] }))
            }
            var current = marked.ranCommand(status: 1, startedAt: at(-1), now: now)
            current.handledAt = now
            for (name, before, live) in [("newer current", due, current), ("older current", current, due)] {
                try add("keepingRunState", name, before, ["current": try stored(live)], try stored(before.keepingRunState(of: live)))
            }
            let before = [current, sample("abcd0002")]
            let records: [String: Reminder?] = [due.id: due, "abcd0002": nil, "abcd0003": sample("abcd0003")]
            var swapped = before
            let replaced = Reminder.swap(&swapped, to: records)
            cases.append(record("swap replace, remove, append", ["operation": "swap", "reminders": try stored(before), "records": try stored(records)],
                                ["reminders": try stored(swapped), "replaced": try stored(replaced)]))
            cases.append(record("changes replace, remove, append", ["operation": "changes", "before": try stored(before), "after": try stored(swapped)],
                                try stored(Reminder.changes(from: before, to: swapped))))
            dismissed.id = "abcd0004"
            dismissed.closedAt = at(-Reminder.keepClosed - 1)
            var boundary = done
            boundary.id = "abcd0005"
            boundary.closedAt = at(-Reminder.keepClosed)
            var noClosedDate = done
            noClosedDate.id = "abcd0006"
            noClosedDate.closedAt = nil
            let mixed = [future, dismissed, expiring, snoozed, done, boundary, noClosedDate, sample("abcd0007", offset: expiring.dueAt.timeIntervalSince(now))]
            var pruned = mixed
            Reminder.prune(&pruned, now: now)
            cases.append(record("prune cutoff and no closed date", ["operation": "prune", "reminders": try stored(mixed), "now": stamp(now)], try stored(pruned)))
            cases.append(record("sorted by state, fire, close and stable ties", ["operation": "sorted", "reminders": try stored(mixed), "now": stamp(now)],
                                try stored(Reminder.sorted(mixed, now: now))))
            try check("reminders", cases, home: home.path)
        }
    }
}

extension VectorTests {
    func testFile() throws {
        let old = #"{"id":"abcd0001","title":"  A title\t with spaces ","dueAt":"2027-01-18T08:00:00Z"}"#
        func wrapping(_ extra: String) -> String { #"{"reminders":["# + String(old.dropLast()) + "," + extra + "}]}" }
        let inputs: [(String, Data?)] = [
            ("missing", nil), ("zero bytes", Data()), ("empty object", Data("{}".utf8)),
            ("old reminder", Data(("{\"reminders\":[" + old + "]}").utf8)),
            ("version zero", Data(#"{"version":0,"reminders":[]}"#.utf8)),
            ("null defaults", Data(#"{"version":null,"reminders":null}"#.utf8)),
            ("unknown keys", Data(wrapping(#""extra":{"any":true},"notes":"A/B ✨""#).utf8)),
            ("display keys wrong type", Data(wrapping(#""originAgent":"other","originSessionID":5,"sessionName":[],"subject":null"#).utf8)),
            ("invalid repeating is dropped", Data(wrapping(#""repeating":{"count":0,"unit":"d"}"#).utf8)),
            ("bad late rule is dropped", Data(wrapping(#""lateRules":[{"after":-1,"then":"run"}]"#).utf8)),
            ("explicit defaults", Data(wrapping(#""auto":false,"prompt":null,"push":false,"agent":"codex","cwd":"{home}/work""#).utf8)),
            ("unknown action", Data(wrapping(#""action":"other""#).utf8)),
            ("unknown status", Data(wrapping(#""status":"other""#).utf8)),
            ("wrong collection type", Data(#"{"reminders":{}}"#.utf8)),
            ("wrong version type", Data(#"{"version":"1"}"#.utf8)),
            ("bad run record marker", Data(#"{"runRecord":"1"}"#.utf8)),
            ("too new", Data(#"{"version":2,"reminders":[]}"#.utf8)),
            ("too new before reading rows", Data(#"{"version":9,"reminders":false}"#.utf8)),
            ("bad required fields", Data(#"{"reminders":[{"id":"abcd0001","title":"Sample"}]}"#.utf8)),
            ("bad date", Data(#"{"reminders":[{"id":"abcd0001","title":"Sample","dueAt":"invalid"}]}"#.utf8)),
            ("partial JSON", Data(#"{"reminders":["#.utf8)),
            ("top-level array", Data("[]".utf8)), ("whitespace only", Data(" \n\t".utf8)),
            ("invalid UTF-8", Data([0xff, 0xfe, 0xff])),
        ]
        func bytes(_ data: Data?) -> Any {
            guard let data else { return NSNull() }
            if let text = String(bytes: data, encoding: .utf8), Data(text.utf8) == data { return text }
            return ["base64": data.base64EncodedString()]
        }
        try withHome { home in
            var cases: [Object] = []
            for (index, entry) in inputs.enumerated() {
                let (name, before) = entry
                for repair in [false, true] {
                    let folder = home.appendingPathComponent("file-\(index)-\(repair)")
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let url = folder.appendingPathComponent("reminders.json")
                    if let before {
                        if let text = bytes(before) as? String, text.contains("{home}") {
                            try Data(text.replacingOccurrences(of: "{home}", with: home.path).utf8).write(to: url)
                        } else {
                            try before.write(to: url)
                        }
                    }
                    let store = ReminderStore(url: url, repair: repair)
                    let loaded = store.load()
                    store.mutate { _ in } // A read and a no-op must not rewrite the file.
                    let afterNoChange = try? Data(contentsOf: url)
                    let appended = sample("feed0001")
                    store.mutate { $0.reminders.append(appended) }
                    let broken = folder.appendingPathComponent("reminders.broken.json")
                    let input: Object = ["path": "{home}/\(folder.lastPathComponent)/reminders.json", "repair": repair,
                                         "before": bytes(before), "append": try stored(appended)]
                    let expected: Object = ["loaded": try stored(loaded), "afterNoChange": bytes(afterNoChange),
                                            "after": bytes(try? Data(contentsOf: url)), "broken": bytes(try? Data(contentsOf: broken)),
                                            "repaired": store.repaired, "failure": optional(store.failure)]
                    cases.append(record("\(name) repair=\(repair)", input, expected))
                }
            }
            try check("file", cases, home: home.path)
        }
    }

    func testRuns() throws {
        var cases: [Object] = []
        let base = sample("aaaa0001", offset: 0)
        var snoozed = base
        snoozed.snoozedUntil = at(120)
        var later = base
        later.dueAt = at(60)
        var runs = RunRecord()
        let entries = [(base, RunRecord.Result.ran), (snoozed, .started), (later, .waiting)]
        for (r, result) in entries { runs.begin(r, by: .app, result: result, at: now) }
        let input = try storedRuns(runs)
        let fixed = try ReminderStore.decoder.decode(RunRecord.self, from: JSONSerialization.data(withJSONObject: input))
        let cut = {
            var cut = fixed
            cut.cutOff(except: [fixed.runs[2].id])
            return cut
        }()
        var doubt = fixed
        for run in fixed.runs { doubt.end(run.id, run.fire == snoozed.fireAt ? .doubt : nil) }
        for (name, r, entry, except) in [
            ("planned time", base, fixed, nil), ("different snooze", snoozed, fixed, fixed.runs[1].id),
            ("before its turn", later, fixed, fixed.runs[2].id), ("interrupted snooze", base, cut, fixed.runs[0].id),
            ("doubt from a snooze blocks the planned time", base, doubt, nil),
        ] {
            cases.append(record("blocks \(name)", ["operation": "blocks", "runs": try stored(entry), "reminder": try stored(r),
                                                  "except": optional(except?.uuidString)], entry.blocks(r, except: except)))
        }
        var anotherSnooze = base
        anotherSnooze.snoozedUntil = at(300)
        var unknown = cut, missed = cut
        missed.end(fixed.runs[1].id, .missed)
        unknown.begin(snoozed, by: .user, result: .ran, at: at(180))
        for (name, entry, blocked) in [("after unknown", cut, true), ("after missed", missed, true), ("after a later ran", unknown, false)] {
            XCTAssertEqual(entry.blocks(anotherSnooze), blocked, name)
            cases.append(record("blocks another snooze \(name)", ["operation": "blocks", "runs": try storedRuns(entry),
                                                                  "reminder": try stored(anotherSnooze), "except": NSNull()], blocked))
        }
        var scheduled = base
        scheduled.repeating = Repeat(.every(1, .h), left: 3)
        var spent = runs
        for (offset, result) in [(3600.0, RunRecord.Result.failed), (3600, .ran), (5400, .ran), (7200, .unknown), (10_800, .missed)] {
            spent.begin(sample(base.id, offset: offset), by: .user, result: result, at: now)
        }
        let end = at(14_400)
        cases.append(record("spentSlots once per time on the schedule", ["operation": "spentSlots", "runs": try storedRuns(spent),
                "reminder": try stored(scheduled), "before": stamp(end), "zone": utc],
            ["spent": spent.isSpent(scheduled), "slots": spent.spentSlots(of: scheduled, before: end, calendar: calendar()).map(stamp)]))
        cases.append(record("cutOff preserves this app's wait", ["operation": "cutOff", "runs": input, "except": [fixed.runs[2].id.uuidString]],
                            try stored(cut)))

        spent.follow(child: "bbbb0002", parent: base.id)
        spent.follow(child: "cccc0003", parent: base.id)
        let child = sample("bbbb0002", offset: 7200)
        let future = at(40 * 86_400)
        let stable = try storedRuns(spent)
        var kept: RunRecord = try ReminderStore.decoder.decode(RunRecord.self, from: JSONSerialization.data(withJSONObject: stable))
        kept.prune([child], now: future)
        cases.append(record("prune after 31 days keeps a live slot and link", ["operation": "prune", "runs": stable, "reminders": try stored([child]),
                                                                             "now": stamp(future)], try stored(kept)))

        let clean = String(decoding: try JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]), as: UTF8.self)
        for (name, text) in [("version one", clean), ("version zero", #"{"version":0,"runs":[],"series":{}}"#),
                             ("unknown result", clean.replacingOccurrences(of: #""ran""#, with: #""later""#)),
                             ("damaged entry", clean.replacingOccurrences(of: #""ran""#, with: "8")),
                             ("damage", "{"), ("newer", #"{"version":2}"#)] {
            let expected = answer { try stored(ReminderStore.decoder.decode(RunRecord.self, from: Data(text.utf8))) }
            cases.append(record("decode \(name)", ["operation": "decode", "text": text], expected is Object && (expected as? Object)?["error"] != nil ? ["error": true] : expected))
        }

        let old = #"{"id":"aaaa0001","title":"Check","dueAt":"2027-01-15T08:00:00Z""#
        func legacy(_ fields: String) -> String { #"{"reminders":["# + old + fields + "}]}" }
        let mac = legacy(#","auto":true,"action":"new","launchedAt":"2027-01-15T08:00:00Z","handledAt":"2027-01-15T08:00:00Z""#)
        let windows = legacy(#","auto":true,"action":"command","lastRunFor":"2027-01-15T08:05:00Z","lastRunAt":"2027-01-15T07:59:00Z","exitStatus":1"#)
        let main = legacy(#","claim":"running","lastRunFor":"2027-01-15T08:02:00Z","ranTimes":["2027-01-15T09:00:00Z","2027-01-15T10:00:00Z"],"snoozedUntil":"2027-01-15T09:00:00Z""#)
        let untouched = legacy("")
        let marked = untouched.replacingOccurrences(of: #"{"reminders""#, with: #"{"runRecord":1,"reminders""#)
        let oldSnooze = legacy(#","auto":true,"snoozedUntil":"2027-01-15T08:12:00Z","handledAt":"2027-01-15T08:12:00Z""#)
        for (name, text) in [("Mac 0.7.0", mac), ("Mac 0.7.0 handled snooze", oldSnooze), ("Windows 0.7.0", windows), ("all three marks", main),
                             ("bad values", legacy(#","claim":4,"lastRunFor":"soon","ranTimes":{},"launchedAt":false,"handledAt":"bad""#)),
                             ("untouched", untouched), ("bad JSON", "{")] {
            let moved = RunRecord.movedOver(from: Data(text.utf8))
            let rows = try moved.runs.map { run in
                var row = try XCTUnwrap(stored(run) as? Object)
                row["id"] = nil
                return row
            }
            cases.append(record("movedOver \(name)", ["operation": "movedOver", "reminders": text], rows))
        }

        try withHome { home in
            let empty = #"{"version":1,"runs":[],"series":{}}"#
            let open: [(String, String?, String?)] = [
                ("first update", mac, nil), ("unreleased version zero", windows, #"{"version":0,"runs":[],"series":{}}"#),
                ("old version saved again", main, empty), ("both present", marked, clean),
                ("record missing", marked, nil), ("record damaged", marked, "{"),
                ("damaged before moving over", untouched, "{"), ("newer record", marked, #"{"version":2}"#),
                ("foreign file", marked, #"{"version":1,"reminders":[]}"#), ("record at the reminder path", empty, nil),
                ("damaged reminders", "{", nil), ("both missing", nil, nil),
            ]
            for (index, scene) in open.enumerated() {
                let (name, reminders, recordText) = scene
                for repair in [true, false] {
                    let folder = home.appendingPathComponent("runs-\(index)")
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    defer { try? FileManager.default.removeItem(at: folder) }
                    let path = folder.appendingPathComponent("reminders.json")
                    let store = ReminderStore(url: path, repair: repair)
                    let runURL = try XCTUnwrap(store.runRecordURL)
                    if let reminders { try Data(reminders.utf8).write(to: path) }
                    if let recordText { try Data(recordText.utf8).write(to: runURL) }
                    func snapshot() throws -> Object {
                        let reminders = try? String(contentsOf: path, encoding: .utf8)
                        let text = try? String(contentsOf: runURL, encoding: .utf8)
                        let runs: Any
                        if let text, text != recordText, let decoded = try? ReminderStore.decoder.decode(RunRecord.self, from: Data(text.utf8)) {
                            runs = try storedRuns(decoded)
                        } else { runs = optional(text) }
                        let moved = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains(".broken") }.sorted()
                        return ["reminders": optional(reminders), "runs": runs, "moved": moved, "failure": optional(store.failure)]
                    }
                    store.mutate { _ in }
                    let noChange = try snapshot()
                    let appended = sample("feed0001")
                    store.mutate { $0.reminders.append(appended) }
                    let output: Object = ["afterNoChange": noChange, "afterAppend": try snapshot()]
                    cases.append(record("open \(name) repair=\(repair)", ["operation": "open", "reminders": optional(reminders),
                        "runs": optional(recordText), "repair": repair, "append": try stored(appended)], output))
                }
            }
            try check("runs", cases, home: home.path)
        }
    }

    func testPrompts() throws {
        var cases: [Object] = []
        var r = sample()
        r.action = .resume
        r.sessionID = session
        r.prompt = "Inspect {title}.\nKeep \"quotes\" and `backticks`."
        r.cwd = "/Users/example/project"
        func prompt(_ name: String, _ r: Reminder, launcher: Launcher = .terminal, close: String = "",
                    automatic: Bool = false, zone: String = "UTC") throws {
            var settings = LaunchSettings()
            settings.launcher = launcher
            settings.closeInstruction = close
            cases.append(record(name, ["operation": "promptText", "reminder": try stored(r), "launcher": launcher.rawValue,
                                       "closeInstruction": close, "automatic": automatic, "now": stamp(now), "zone": zone],
                                LaunchPlanner.promptText(r, settings: settings, now: now, automatic: automatic, timeZone: calendar(zone).timeZone),
                                machine: true))
        }
        for (by, label) in [("user", "user"), (session, "same session"), ("other-session-456", "other session"),
                             ("ops", "short byline"), ("sample operator", "invalid session id")] {
            r.createdBy = by
            try prompt(label, r)
        }
        r.notes = "First line\nSecond line {prompt}"
        r.closeWhenDone = true
        for launcher in Launcher.allCases {
            try prompt("close \(launcher.rawValue)", r, launcher: launcher)
        }
        try prompt("close custom text", r, launcher: .ghostex, close: " \n Give a summary and stop.  ")
        try prompt("close whitespace uses default", r, close: " \n\t ")
        try prompt("automatic in Berlin", r, automatic: true, zone: "Europe/Berlin")
        try prompt("automatic in New York", r, automatic: true, zone: "America/New_York")
        r.closeWhenDone = false
        r.prompt = ""
        r.action = .new // Even when createdBy matches sessionID, a new session has another byline.
        r.createdBy = session
        try prompt("empty prompt, close instruction unused", r, close: "Unused")
        r.action = .resume
        let home = "/Users/example"
        for (kind, detail, error) in [("sessionGone", session, LaunchError.sessionGone(session)),
                                      ("folderGone", home + "/gone", .folderGone(home + "/gone")),
                                      ("badSessionID", "", .badSessionID)] {
            let fallback = LaunchPlanner.fallback(r, after: error, home: home)
            let expected: Any
            if let fallback {
                expected = ["reminder": try stored(fallback.reminder), "unavailable": fallback.unavailable,
                            "prompt": LaunchPlanner.promptText(fallback.reminder, settings: LaunchSettings(), now: now,
                                                               unavailable: fallback.unavailable, timeZone: calendar().timeZone)]
            } else {
                expected = NSNull()
            }
            cases.append(record("fallback \(kind)", ["operation": "fallback", "reminder": try stored(r), "error": kind, "detail": detail,
                                                     "home": "{home}", "now": stamp(now), "zone": utc], expected, machine: fallback != nil))
        }
        try check("prompts", cases, home: home)
    }

    func testCopy() throws {
        var due = sample()
        due.title = "A \"quote\", “curly”, `tick`\u{2028}line\u{2029}paragraph"
        due.notes = "Notes left out"
        due.prompt = "Original prompt left out"
        let launched = try sampleSession(due).launched(sessionID: session, now: now, automatic: true).get()
        let completed = try launched.markedDone(by: writer, note: "Done", now: now).get()
        var invalid = due
        invalid.id = "ABCD0001"
        var hostile = due
        hostile.id = "a;echo x"
        let variants = [("due", due), ("today", sample(offset: 300)), ("tomorrow", sample(offset: 86_400)),
                        ("week", sample(offset: 3 * 86_400)), ("later", sample(offset: 14 * 86_400)),
                        ("snoozed", try due.snoozed(until: at(3600), now: now).get()),
                        ("done", try due.closed(.done, by: writer, now: now).get()),
                        ("dismissed", try due.closed(.dismissed, by: writer, now: now).get()),
                        ("expired", try due.closed(.expired, by: writer, now: now).get()),
                        ("launched", launched), ("completed", completed), ("uppercase id", invalid), ("invalid id", hostile)]
        var cases: [Object] = []
        for (name, r) in variants {
            for localeID in ["en_US", "en_GB"] {
                let language = Locale(identifier: localeID)
                let binary = "/Users/example/Local Tools/agent's bin/agent-reminders"
                cases.append(record("\(name) \(localeID)", ["reminder": try stored(r), "binary": binary, "now": stamp(now),
                                                            "locale": localeID, "zone": utc],
                                    optional(CopyForAgent.prompt(r, now: now, binary: binary, calendar: calendar(locale: language), locale: language))))
            }
        }
        try check("copy", cases, home: "/Users/example")
    }

    private func sampleSession(_ source: Reminder) -> Reminder {
        var r = source
        (r.action, r.agent, r.cwd, r.prompt) = (.new, .codex, "/Users/example/project", "Check this.")
        return r
    }

    func testNtfy() throws {
        let home = "/Users/example"
        var cases: [Object] = []
        let actions: [(ReminderAction, AgentKind)] = [(.remind, .claude), (.resume, .claude), (.resume, .codex),
                                                      (.new, .claude), (.new, .codex), (.command, .claude)]
        for (action, agent) in actions {
            var r = sampleSession(sample())
            r.action = action
            r.agent = agent
            r.sessionID = session
            r.command = "echo hidden"
            r.notes = "Private sample notes"
            var locations: [(String, String?, Bool)] = [("folder", home + "/project", false)]
            if action == .resume, agent == .claude {
                locations += [("home", "~", false), ("root", "/", true), ("no folder", nil, false),
                              ("late override", home + "/project", true)]
            }
            for (kind, cwd, late) in locations {
                r.cwd = cwd
                r.handledAt = late ? now : nil
                r.lateRules = kind == "late override" ? [LateRule(after: 3600, then: .command, text: "echo other")] : []
                for event in Ntfy.Event.allCases {
                    let message = Ntfy.message(r, event, home: home)
                    let input: Object = ["operation": "message", "reminder": try stored(r), "event": event.rawValue, "home": "{home}"]
                    let output: Object = ["title": message.title, "body": message.body, "priority": message.priority,
                                          "tags": message.tags, "flow": message.flow]
                    cases.append(record("\(action.rawValue) \(agent.rawValue) \(kind) \(event.rawValue)", input, output))
                    if action == .resume, agent == .claude, kind == "late override" {
                        let eventID = "20270115-080000-abcd"
                        let topic = "sample-topic"
                        cases.append(record("payload \(event.rawValue)", ["operation": "payload", "message": output, "topic": topic, "event": eventID],
                                            try stored(Ntfy.payload(message, topic: topic, event: eventID)), machine: true))
                    }
                }
            }
        }
        for raw in ["", "example.invalid/topic", "https://example.invalid", "https://example.invalid/", "https://example.invalid/topic",
                    "https://example.invalid:8443/prefix/topic?sample=1", "http://example.invalid/channel%20one", "https://[::1]:8443/topic",
                    "mailto:test@example.invalid", "https://example.invalid/topic/"] {
            let expected = Ntfy.fallbackTarget(raw).map { ["root": $0.root.absoluteString, "topic": $0.topic] }
            cases.append(record("fallback \(raw.debugDescription)", ["operation": "fallbackTarget", "url": raw], optional(expected)))
        }
        try check("ntfy", cases, home: home)
    }
}

extension VectorTests {
    func testCLI() throws {
        // CLI.run uses the process defaults for local dates. Keep the override in this process only.
        let defaults = UserDefaults.standard
        let domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        let priorZone = NSTimeZone.default
        let zoneVariable = ProcessInfo.processInfo.environment["TZ"]
        defaults.setVolatileDomain(domain.merging(["AppleLocale": locale.identifier]) { _, value in value },
                                   forName: UserDefaults.argumentDomain)
        setenv("TZ", utc, 1)
        tzset()
        NSTimeZone.resetSystemTimeZone()
        NSTimeZone.default = calendar().timeZone
        defer {
            defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
            if let zoneVariable { setenv("TZ", zoneVariable, 1) } else { unsetenv("TZ") }
            tzset()
            NSTimeZone.resetSystemTimeZone()
            NSTimeZone.default = priorZone
        }

        try withHome { home in
            let fm = FileManager.default
            let folder = home.appendingPathComponent("work")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let version = "1.2.3"
            let standardEnv = ["HOME": home.path, "PWD": folder.path]
            let claudeEnv = ["CLAUDE_CODE_SESSION_ID": session]
            let metadata = ["--session-name", "sample-session", "--subject", "Checking the sample"]
            let id = "abcd0001"
            let due = sample(id)
            let upcoming = sample("abcd0002", offset: 3600)
            let closed = try sample("dead0001").closed(.done, by: writer, now: at(-600)).get()
            let dismissed = try sample("dead0002").closed(.dismissed, by: writer, now: at(-500)).get()
            let expired = try sample("dead0003").closed(.expired, by: "rule", now: at(-400)).get()
            let snoozed = try sample("beef0001").snoozed(until: at(600), now: now).get()
            var codex = sampleSession(sample("beef0002"))
            codex.cwd = folder.path
            codex.originSessionID = "example-thread"
            codex.originAgent = .codex
            codex.push = true
            codex.notes = "Sample notes"
            var resume = codex
            (resume.id, resume.action, resume.agent, resume.sessionID, resume.originSessionID) = ("beef0003", .resume, .claude, session, session)
            resume.originAgent = .claude
            resume.sessionName = "sample-session"
            resume.subject = "Check a report"
            resume.closeWhenDone = true
            resume.auto = true
            resume.repeating = Repeat(.every(1, .d), until: at(4 * 86_400), left: 3)
            resume.lateRules = [LateRule(after: 60, then: .prompt, text: "A different prompt")]
            var command = sample("beef0004")
            (command.action, command.cwd, command.command, command.auto) = (.command, folder.path, "echo sample", true)
            command.lateRules = [LateRule(after: 600, then: .remind)]
            let ranCommand = command.ranCommand(status: 0, startedAt: at(-120), now: at(-100))
            let launched = try resume.launched(sessionID: session, now: at(-60), automatic: true).get()
            let seen = try launched.markedSeen(by: session, note: "Checking", now: at(-30)).get()
            let mix = [upcoming, due, closed, expired, snoozed, dismissed, codex, resume]
            let transcriptPath = ".claude/projects/sample/\(session).jsonl"
            let transcript = #"{"type":"user","cwd":"\#(folder.path)","sessionId":"\#(session)"}"# + "\n"
            let alternateTranscript = "profile/projects/sample/\(session).jsonl"
            var cases: [Object] = []
            var optionsCovered = Set<String>()

            func scene(_ name: String, _ args: [String], rows: [Reminder] = [], rawFile: String? = nil,
                       env extraEnv: [String: String] = [:], stdin: Data = Data(), files: [String: String] = [:],
                       folders: [String] = [], executableFiles: [String] = [], running: Bool = false, installed: Bool = true,
                       automatic: Bool = false, phone: Bool = false, launcher: Launcher = .terminal,
                       version build: String? = nil, status: Int32 = 0, machine: Bool = false) throws {
                optionsCovered.formUnion(args)
                let url = home.appendingPathComponent("state/reminders.json")
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                defer {
                    try? fm.removeItem(at: url.deletingLastPathComponent())
                    for path in files.keys { try? fm.removeItem(at: home.appendingPathComponent(path)) }
                    for path in folders { try? fm.removeItem(at: home.appendingPathComponent(path)) }
                    for path in [".claude", ".codex", "profile", "bin"] { try? fm.removeItem(at: home.appendingPathComponent(path)) }
                }
                let before = try rawFile ?? (rows.isEmpty ? nil : String(decoding: ReminderStore.encoder.encode(ReminderFile(reminders: rows)), as: UTF8.self))
                if let before { try Data(before.utf8).write(to: url) }
                for path in folders {
                    try fm.createDirectory(at: home.appendingPathComponent(path), withIntermediateDirectories: true)
                }
                for (path, content) in files {
                    let file = home.appendingPathComponent(path)
                    try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data(content.utf8).write(to: file)
                }
                for path in executableFiles {
                    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: home.appendingPathComponent(path).path)
                }
                var settings = LaunchSettings()
                settings.allowAutomaticRuns = automatic
                settings.launcher = launcher
                settings.ntfyServer = "https://example.invalid"
                settings.ntfyTopic = phone ? "sample-topic" : ""
                let env = standardEnv.merging(extraEnv) { _, value in value }
                let store = ReminderStore(url: url, repair: false)
                let result = CLI.run(args, store: store, env: env, now: now, appRunning: { running }, installed: { _ in installed },
                                     settings: { settings }, version: build ?? version, stdin: { stdin })
                XCTAssertEqual(result.status, status, "\(name): \(result.error)")
                let after = try? String(contentsOf: url, encoding: .utf8)
                let original = Set(rows.map(\.id))
                let newIDs = store.load().reminders.map(\.id).filter { !original.contains($0) }
                XCTAssertLessThanOrEqual(newIDs.count, 1, "\(name) needs distinct placeholders for generated ids")
                func normalize(_ text: String) -> String {
                    var text = text
                    if let newID = newIDs.first { text = text.replacingOccurrences(of: newID, with: "{id}") }
                    if args.isEmpty || args.contains(where: { ["help", "--help", "-h"].contains($0) }) {
                        text = text.replacingOccurrences(of: #"(?m)^Made by .+$"#, with: "{credits}", options: .regularExpression)
                    }
                    return text
                }
                let input: Object = ["args": args, "env": env, "now": stamp(now), "zone": utc, "locale": locale.identifier,
                                     "stdin": String(data: stdin, encoding: .utf8).map { $0 as Any } ?? ["base64": stdin.base64EncodedString()],
                                     "file": optional(before), "store": "{home}/state/reminders.json", "files": files, "folders": folders,
                                     "executableFiles": executableFiles, "appRunning": running, "installed": installed, "launcher": launcher.rawValue,
                                     "allowAutomaticRuns": automatic, "phoneReady": phone, "version": build ?? version]
                let output: Object = ["output": normalize(result.output), "error": normalize(result.error), "status": result.status,
                                      "file": optional(after.map(normalize))]
                cases.append(record(name, input, output, machine: machine))
            }

            try scene("implicit help", [], machine: true)
            try scene("long help", ["--help"], machine: true)
            try scene("short help", ["-h"], machine: true)
            try scene("help command", ["help"], machine: true)
            try scene("command help", ["add", "--help"], machine: true)
            try scene("version", ["--version"])
            try scene("development version", ["version"], version: "")

            try scene("add plain", ["add", "--title", "Sample", "--in", "1h"], running: true)
            try scene("add json cleans data", ["add", "--title=  Sample   title ", "--in", "90m", "--notes", "Sample\nnotes", "--by", writer, "--push", "on", "--json"])
            try scene("help as title", ["add", "--title", "--help", "--in", "1h", "--json"])
            try scene("add local date", ["add", "--title", "Sample", "--at", "2027-04-30 10:00", "--json"])
            try scene("add date only", ["add", "--title", "Sample", "--at", "2027-04-30", "--json"])
            try scene("add clock only", ["add", "--title", "Sample", "--at", "10:00", "--json"])
            try scene("add every with limits", ["add", "--title", "Sample", "--every", "1d", "--from", "2027-04-01", "--until", "2027-04-02", "--times", "2", "--json"])
            try scene("add every implicit start", ["add", "--title", "Sample", "--every", "2w", "--json"])
            try scene("add cron with implicit start", ["add", "--title", "Sample", "--cron", "@hourly", "--json"])
            try scene("add cron at inclusive start", ["add", "--title", "Sample", "--cron", "0 9 * * 1-5", "--at", "2027-04-01T09:00:00Z", "--json"])
            try scene("add Claude self from stdin", ["add", "--title", "Sample", "--in", "1h", "--resume-self", "--prompt-file", "-", "--close-when-done", "--json"] + metadata,
                      env: claudeEnv, stdin: Data("Sample \"prompt\"\n".utf8), files: [transcriptPath: transcript])
            try scene("add Claude resume from a profile", ["add", "--title", "Sample", "--in", "1h", "--resume", session, "--prompt", "Go", "--json"],
                      env: ["CLAUDE_CONFIG_DIR": home.path + "/profile"], files: [alternateTranscript: transcript])
            try scene("add Codex resume with origin override", ["add", "--title", "Sample", "--in", "1h", "--resume", session, "--agent", "codex",
                                                               "--session-id", "sample-override", "--cwd", "~/work", "--prompt", "Go", "--json"] + metadata,
                      env: ["CODEX_THREAD_ID": "different-thread"])
            try scene("add new session from prompt file", ["add", "--title", "Sample", "--in", "1h", "--new-session", "--prompt-file", home.path + "/prompt.txt", "--json"],
                      files: ["prompt.txt": "\"Literal\"\nGo\n"])
            try scene("add command", ["add", "--title", "Sample", "--in", "1h", "--run", "echo sample", "--auto", "--json"])
            try scene("add command from file with late alternatives", ["add", "--title", "Sample", "--in", "1h", "--run-file", home.path + "/command.txt", "--auto",
                                                                        "--if-late", "1h", "remind", "--if-late", "2h", "command=echo late", "--json"],
                      files: ["command.txt": "echo sample\n"], automatic: true)
            try scene("add command with Windows line ends", ["add", "--title", "Sample", "--in", "1h", "--run-file", home.path + "/command.txt",
                                                             "--if-late", "1h", "command=echo late\r\ntrue", "--json"], files: ["command.txt": "echo one\r\necho two\r\n"])
            try scene("refuse a carriage return in a command", ["add", "--title", "Sample", "--in", "1h", "--run", "echo one\recho two"], status: 2)
            try scene("add command from stdin", ["add", "--title", "Sample", "--in", "1h", "--run-file", "-", "--json"], stdin: Data("echo sample\t\n".utf8))
            try scene("add push configured", ["add", "--title", "Sample", "--in", "1h", "--push", "on", "--json"], running: true, phone: true)

            try scene("list empty", ["list"])
            try scene("list text", ["list"], rows: [due])
            try scene("list default JSON", ["list", "--json"], rows: mix)
            for state in ReminderState.allCases.map(\.rawValue) + ["active", "all"] {
                try scene("list state \(state)", ["list", "--state", state, "--json"], rows: mix)
            }
            try scene("list session id", ["list", "--session", "example-thread", "--json"], rows: mix)
            try scene("list session self", ["list", "--session", "self", "--json"], rows: mix, env: claudeEnv)
            try scene("list agent Codex", ["list", "--agent", "codex", "--json"], rows: mix)
            try scene("list agent Claude", ["list", "--agent", "claude", "--json"], rows: mix)
            try scene("list folder and agent", ["list", "--cwd", "~/work/", "--agent", "codex", "--json"], rows: mix)
            try scene("show unique prefix", ["show", "abcd0", "--json"], rows: [due])
            try scene("show uppercase id", ["show", "ABCD0001", "--json"], rows: mix)
            try scene("refuse surrounding whitespace on an id", ["show", " ABCD0001 ", "--json"], rows: mix, status: 1)
            try scene("show full JSON", ["show", resume.id, "--json"], rows: [resume], phone: true)
            try scene("show full text", ["show", resume.id], rows: [resume], phone: true)
            try scene("show run log", ["show", ranCommand.id, "--json"], rows: [ranCommand])
            try scene("show automatic launch mark", ["show", launched.id, "--json"], rows: [launched])
            try scene("plan command", ["show", command.id, "--plan", "--json"], rows: [command], automatic: true, machine: true)
            try scene("plan command text", ["show", command.id, "--plan"], rows: [command], machine: true)
            try scene("plan Codex", ["show", codex.id, "--plan", "--json"], rows: [codex], machine: true)
            try scene("plan Claude text", ["show", resume.id, "--plan"], rows: [resume], files: [transcriptPath: transcript], machine: true)
            try scene("plan just remind refusal", ["show", id, "--plan", "--json"], rows: [due], status: 1)
            var missingFolder = codex
            missingFolder.cwd = home.appendingPathComponent("absent").path
            try scene("plan missing folder", ["show", codex.id, "--plan"], rows: [missingFolder], status: 1)
            try scene("plan unavailable launcher", ["show", codex.id, "--plan"], rows: [codex], installed: false, status: 1, machine: true)
            try scene("plan Codex in VS Code is refused", ["show", codex.id, "--plan"], rows: [codex], launcher: .vscode, status: 1, machine: true)
            try scene("plan missing transcript", ["show", resume.id, "--plan"], rows: [resume],
                      files: [".claude/projects/sample/a-different-session.jsonl": transcript], status: 1)
            try scene("snooze due", ["snooze", id, "--in", "10m", "--json"], rows: [due])
            try scene("snooze at", ["snooze", id, "--at", "2027-04-01T09:00:00Z"], rows: [due])
            try scene("edit snoozed time and metadata", ["edit", snoozed.id, "--in", "2d", "--title", "Later", "--session-name", "Edited", "--subject", "New subject", "--json"], rows: [snoozed])
            try scene("edit repeat limits", ["edit", resume.id, "--times", "2", "--until", "2027-04-30", "--json"], rows: [resume])
            try scene("edit turns switches off", ["edit", resume.id, "--no-repeat", "--no-auto", "--no-close-when-done", "--clear-late-rules", "--push", "off", "--json"], rows: [resume])
            try scene("edit remind only", ["edit", codex.id, "--remind-only", "--json"], rows: [codex])
            try scene("edit replaces a late rule", ["edit", resume.id, "--if-late", "1m", "expire", "--json"], rows: [resume])
            try scene("edit plain", ["edit", id, "--notes", "New note"], rows: [due])
            try scene("seen due", ["seen", id, "--note", "  Checking   now ", "--by", writer, "--json"], rows: [due])
            try scene("seen after a launch", ["seen", launched.id, "--note", "Checking", "--json"], rows: [launched], env: claudeEnv)
            try scene("done after a launch", ["done", seen.id, "--note", "Finished", "--json"], rows: [seen], env: claudeEnv)
            try scene("done scheduled", ["done", upcoming.id, "--json"], rows: [upcoming])
            try scene("done spawns the next repeat", ["done", resume.id, "--json"], rows: [resume])
            try scene("dismiss stops a repeat", ["dismiss", resume.id, "--by", writer, "--json"], rows: [resume])
            try scene("cancel alias", ["cancel", id, "--json"], rows: [due])
            try scene("reopen done", ["reopen", closed.id, "--json"], rows: [closed])
            try scene("remove", ["rm", closed.id, "--json"], rows: [closed])
            try scene("setup guide", ["setup", "guide"], machine: true)
            try scene("setup prompt", ["setup", "prompt"], machine: true)
            try scene("setup status text", ["setup", "status"], rows: mix, machine: true)
            try scene("setup status JSON", ["setup", "status", "--json"], rows: mix, running: true)
            try scene("setup status CLI on PATH", ["setup", "status", "--json"], env: ["PATH": home.path + "/bin"],
                      files: ["bin/agent-reminders": ""], executableFiles: ["bin/agent-reminders"], machine: true)
            try scene("setup install Claude", ["setup", "install", "--claude"], folders: [".claude"])
            try scene("setup install Codex", ["setup", "install", "--codex"], folders: [".codex"])
            try scene("setup uninstall Claude", ["setup", "uninstall", "--claude"],
                      files: [".claude/skills/agent-reminders/SKILL.md": AgentSetup.skill], machine: true)
            try scene("setup uninstall Codex", ["setup", "uninstall", "--codex"], files: [".codex/AGENTS.md": AgentSetup.codexBlock],
                      machine: true)

            let add = ["add", "--title", "Sample", "--in", "1h", "--json"]
            let addErrors: [(String, [String])] = [
                ("unknown option", ["--unknown"]), ("positional", ["extra"]), ("duplicate value", ["--title", "Other"]),
                ("duplicate flag", ["--json"]), ("flag value", ["--auto=true"]), ("missing value", ["--notes"]),
                ("late pair missing value", ["--if-late", "1h"]), ("late pair inline value", ["--if-late=1h", "run"]),
                ("exclusive times", ["--at", "09:00"]), ("exclusive actions", ["--new-session", "--run", "echo hi"]),
                ("invalid agent", ["--agent", "other"]), ("self outside Claude", ["--resume-self"]),
                ("invalid resume id", ["--resume", "../bad"]), ("missing transcript", ["--resume", session, "--prompt", "Go"]),
                ("invalid origin id", ["--session-id", "../bad"]), ("invalid push", ["--push", "yes"]),
                ("prompt without action", ["--prompt", "Go"]), ("invalid cwd", ["--cwd", "relative"]),
                ("missing cwd", ["--cwd", "~/absent"]), ("auto without action", ["--auto"]), ("invalid late duration", ["--if-late", "soon", "run"]),
                ("invalid late action", ["--if-late", "1h", "oops"]), ("duplicate late duration", ["--if-late", "60m", "run", "--if-late", "1h", "expire"]),
                ("late prompt on command", ["--run", "echo sample", "--if-late", "1h", "prompt=Go"]),
                ("late command empty", ["--if-late", "1h", "command="]),
                ("command close", ["--run", "echo sample", "--close-when-done"]),
                ("empty command", ["--run", " "]), ("control command", ["--run", "echo \u{0001}sample"]),
                ("invisible command", ["--run", "echo \u{200B}sample"]), ("long command", ["--run", String(repeating: "x", count: 8193)]),
                ("unreadable command file", ["--run-file", home.path + "/absent"]),
                ("two command inputs", ["--run", "echo hi", "--run-file", "-"]),
                ("missing prompt", ["--new-session"]), ("empty prompt", ["--new-session", "--prompt", " \n"]),
                ("unreadable prompt file", ["--new-session", "--prompt-file", home.path + "/absent"]),
                ("two prompt inputs", ["--new-session", "--prompt", "Go", "--prompt-file", "-"]),
                ("long prompt", ["--new-session", "--prompt", String(repeating: "é", count: 16_385)]),
                ("empty session name", ["--session-name", "  "]), ("empty subject", ["--subject", " "]),
                ("repeat kinds exclusive", ["--every", "1d", "--cron", "@daily"]), ("bad every", ["--every", "1m"]),
                ("bad cron", ["--cron", "99 9 * * *"]), ("never-matching cron", ["--cron", "0 0 31 2 *"]),
                ("repeat end without repeat", ["--times", "2"]), ("invalid repeat count", ["--every", "1d", "--times", "0"]),
                ("invalid repeat end", ["--every", "1d", "--until", "soon"]),
                ("first after end", ["--every", "1d", "--until", "2027-01-15T08:01:00Z"]),
            ]
            for (name, args) in addErrors {
                try scene("refuse add \(name)", add + args, status: name == "missing transcript" ? 1 : 2)
            }
            try scene("refuse add without title", ["add", "--in", "1h"], status: 2)
            try scene("refuse add without time", ["add", "--title", "Sample"], status: 2)
            try scene("refuse empty inline title", ["add", "--title=", "--in", "1h"], status: 2)
            try scene("refuse bad duration", ["add", "--title", "Sample", "--in", "0m"], status: 2)
            try scene("refuse invalid date", ["add", "--title", "Sample", "--at", "soon"], status: 2)
            try scene("refuse past date", ["add", "--title", "Sample", "--at", "2000-01-01"], status: 2)
            try scene("refuse non-UTF8 prompt", add + ["--new-session", "--prompt-file", "-"], stdin: Data([0xff]), status: 2)
            try scene("refuse non-UTF8 command", add + ["--run-file", "-"], stdin: Data([0xff]), status: 2)
            try scene("refuse missing agent metadata", add, env: claudeEnv, status: 2)
            try scene("refuse missing subject", add + ["--session-name", "Sample"], env: ["CODEX_THREAD_ID": session], status: 2)
            try scene("refuse missing session name", add + ["--subject", "Sample"], env: claudeEnv, status: 2)
            try scene("refuse invalid implicit session id", add + metadata, env: ["CODEX_THREAD_ID": "../bad"], status: 2)
            try scene("refuse resume-self with Codex", add + metadata + ["--resume-self", "--agent", "codex"], env: claudeEnv, status: 2)
            let tooManyLateRules = (1...11).flatMap { ["--if-late", "\($0)m", "run"] }
            try scene("refuse too many late rules", add + tooManyLateRules, status: 2)
            let fullStore = (0..<Reminder.maxScheduled).map { sample(String(format: "%08x", $0)) }
            let compactRows = fullStore.map { #"{"id":"\#($0.id)","title":"Sample","dueAt":"\#(stamp($0.dueAt))"}"# }
            try scene("refuse over scheduled limit", add, rows: fullStore, rawFile: #"{"reminders":["# + compactRows.joined(separator: ",") + "]}", status: 1)
            try scene("refuse unknown command", ["launch"], status: 2)
            try scene("refuse list state", ["list", "--state", "other"], status: 2)
            try scene("refuse list session self outside Claude", ["list", "--session", "self"], status: 2)
            try scene("refuse list agent", ["list", "--agent", "other"], status: 2)
            try scene("refuse missing id", ["show"], status: 2)
            try scene("refuse extra id", ["show", id, upcoming.id], status: 2)
            try scene("refuse short prefix", ["show", "abc"], rows: mix, status: 2)
            try scene("refuse ambiguous prefix", ["show", "abcd"], rows: mix, status: 1)
            try scene("refuse missing prefix", ["show", "ffff"], rows: mix, status: 1)
            try scene("refuse edits to closed", ["edit", closed.id, "--in", "1h"], rows: [closed], status: 1)
            try scene("refuse no-op edit", ["edit", id, "--json"], rows: [due], status: 2)
            try scene("refuse edit both auto flags", ["edit", resume.id, "--auto", "--no-auto"], rows: [resume], status: 2)
            try scene("refuse edit both close flags", ["edit", resume.id, "--close-when-done", "--no-close-when-done"], rows: [resume], status: 2)
            try scene("refuse edit to missing transcript", ["edit", codex.id, "--resume", session, "--agent", "claude"], rows: [codex], status: 1)
            try scene("refuse snooze without time", ["snooze", id], rows: [due], status: 2)
            try scene("refuse snooze before due", ["snooze", upcoming.id, "--in", "1h"], rows: [upcoming], status: 1)
            try scene("refuse snooze closed", ["snooze", closed.id, "--in", "1h"], rows: [closed], status: 1)
            try scene("refuse seeing early", ["seen", upcoming.id], rows: [upcoming], status: 1)
            try scene("refuse seeing closed without launch", ["seen", closed.id], rows: [closed], status: 1)
            try scene("refuse done after command only", ["done", ranCommand.id], rows: [ranCommand], status: 1)
            try scene("refuse dismiss closed", ["dismiss", closed.id], rows: [closed], status: 1)
            try scene("refuse reopen scheduled", ["reopen", id], rows: [due], status: 1)
            try scene("refuse ambiguous setup target", ["setup", "install", "--claude", "--codex"], status: 2)
            try scene("refuse missing setup target", ["setup", "uninstall"], status: 2)
            try scene("refuse missing Claude config", ["setup", "install", "--claude"], status: 1)
            try scene("refuse missing Codex config", ["setup", "install", "--codex"], status: 1)
            try scene("refuse unknown setup command", ["setup", "other"], status: 2)
            try scene("refuse broken store", add, rawFile: "{broken", status: 1)
            try scene("refuse newer store", ["list", "--json"], rawFile: #"{"version":42}"#, status: 1)

            let helpOptions = Set(CLI.help.matches(of: #/--[a-z][a-z-]*/#).map { String($0.0) })
            XCTAssertTrue(helpOptions.isSubset(of: optionsCovered), "Missing CLI options: \(helpOptions.subtracting(optionsCovered).sorted())")
            try check("cli", cases, home: home.path)
        }
    }
}
