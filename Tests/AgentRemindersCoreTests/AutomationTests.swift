import XCTest
@testable import AgentRemindersCore

/// Automatic runs, command reminders, catch-up and late rules in the model (no app, no clock).
final class AutomationTests: XCTestCase {
    func testOldFilesDecodeWithTheNewDefaults() throws {
        let old = try ReminderStore.decoder.decode(Reminder.self, from: Data(#"{"id":"aaaa0001","title":"t","dueAt":"2027-01-15T09:00:00Z"}"#.utf8))
        XCTAssertEqual([old.command], [""])
        XCTAssertFalse(old.auto)
        XCTAssertEqual(old.lateRules, [])
        XCTAssertNil(old.handledAt)
        XCTAssertNil(old.lastRunAt)
        XCTAssertNil(old.exitStatus)
    }

    func testNewFieldsRoundTripAndExpiredDecodes() throws {
        var r = reminder(action: .command, cwd: "/tmp")
        (r.command, r.auto, r.handledAt, r.lastRunAt, r.exitStatus) = ("make backup", true, t0, t0, 3)
        r.lateRules = [LateRule(after: 3600, then: .remind), LateRule(after: 86_400, then: .command, text: "echo late")]
        if case .success(let closed) = r.closed(.expired, by: "rule", now: t0) { r = closed }
        let back = try ReminderStore.decoder.decode(Reminder.self, from: ReminderStore.encoder.encode(r))
        XCTAssertEqual(back, r)
        XCTAssertEqual(back.state(now: t0), .expired)
        // A rule without "text" (remind) decodes; text on a rule that takes none is dropped.
        let json = #"{"id":"aaaa0002","title":"t","dueAt":"2027-01-15T09:00:00Z","status":"expired","lateRules":[{"after":60,"then":"remind","text":"x"}]}"#
        let decoded = try ReminderStore.decoder.decode(Reminder.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.status, .expired)
        XCTAssertEqual(decoded.lateRules, [LateRule(after: 60, then: .remind)])
        XCTAssertEqual(decoded.lateRules[0].text, "")
    }

    func testRuleSelection() {
        var r = reminder()
        r.lateRules = [LateRule(after: 3600, then: .remind), LateRule(after: 86_400, then: .prompt, text: "p"), LateRule(after: 5 * 86_400, then: .expire)]
        XCTAssertNil(r.lateRule(lateness: 0), "on time: none")
        XCTAssertNil(r.lateRule(lateness: 3599))
        XCTAssertEqual(r.lateRule(lateness: 3600)?.then, .remind, "at the boundary")
        XCTAssertEqual(r.lateRule(lateness: 86_399)?.then, .remind)
        XCTAssertEqual(r.lateRule(lateness: 86_400)?.then, .prompt, "the largest one that fits")
        XCTAssertEqual(r.lateRule(lateness: 30 * 86_400)?.then, .expire)
        r.lateRules = []
        XCTAssertNil(r.lateRule(lateness: 30 * 86_400), "no rules: the default")
    }

    func testHandling() {
        var r = reminder(action: .command, cwd: "/tmp")
        r.command = "true"
        XCTAssertEqual(r.handling(lateness: 0, allowed: true), .panel, "not automatic")
        r.auto = true
        XCTAssertEqual(r.handling(lateness: 0, allowed: true), .run)
        XCTAssertEqual(r.handling(lateness: 0, allowed: false), .panel, "the switch is off")
        XCTAssertEqual(r.handling(lateness: 3 * 86_400, allowed: true), .run, "late without rules: runs late as planned")
        r.lateRules = [LateRule(after: 3600, then: .remind), LateRule(after: 86_400, then: .run), LateRule(after: 5 * 86_400, then: .expire)]
        XCTAssertEqual(r.handling(lateness: 1800, allowed: true), .run)
        XCTAssertEqual(r.handling(lateness: 7200, allowed: true), .panel, "remind: never by itself")
        XCTAssertEqual(r.handling(lateness: 2 * 86_400, allowed: true), .run)
        XCTAssertEqual(r.handling(lateness: 5 * 86_400, allowed: false), .expire, "expire needs no switch")
        // A remind-only reminder with a command= rule runs that command when late (automatic needs an action, so the rule
        // gives the panel's button instead).
        var plain = reminder()
        plain.lateRules = [LateRule(after: 60, then: .command, text: "echo hi")]
        XCTAssertEqual(plain.applying(plain.lateRule(lateness: 120)).action, .command)
        XCTAssertEqual(plain.handling(lateness: 120, allowed: true), .panel)
    }

    func testEffectiveAppliesTheHandledRule() {
        var r = reminder(due: t0, action: .resume, cwd: "/tmp")
        r.lateRules = [LateRule(after: 3600, then: .prompt, text: "Late: report instead."), LateRule(after: 86_400, then: .command, text: "echo late")]
        XCTAssertEqual(r.effective.prompt, "Look at the dashboard.", "not handled yet")
        r.handledAt = t0.addingTimeInterval(7200)
        XCTAssertEqual(r.lateness, 7200)
        XCTAssertEqual(r.effective.prompt, "Late: report instead.")
        XCTAssertEqual(r.effective.action, .resume)
        r.handledAt = t0.addingTimeInterval(2 * 86_400)
        XCTAssertEqual([r.effective.action.rawValue, r.effective.command], ["command", "echo late"])
        XCTAssertNil(r.effective.sessionID)
        r.snoozedUntil = t0.addingTimeInterval(3 * 86_400)
        XCTAssertNil(r.lateness, "a snooze is a new fire, not handled yet")
        XCTAssertEqual(r.effective.prompt, "Look at the dashboard.")
    }

    /// Catch-up: the pass the app runs at launch, on wake and on each tick handles every missed fire once.
    func testCatchUpHandlesEachMissedFireOnce() {
        func auto(_ id: String, due: TimeInterval, rules: [LateRule] = []) -> Reminder {
            var r = reminder(id, due: t0.addingTimeInterval(due), action: .command, cwd: "/tmp")
            (r.command, r.auto, r.lateRules) = ("true", true, rules)
            return r
        }
        let now = t0.addingTimeInterval(3 * 86_400)  // the Mac slept for three days
        var list = [
            auto("aaaa0001", due: 0),
            auto("aaaa0002", due: 0, rules: [LateRule(after: 86_400, then: .remind)]),
            auto("aaaa0003", due: 0, rules: [LateRule(after: 2 * 86_400, then: .expire)]),
            reminder("aaaa0004", due: t0),
            auto("aaaa0005", due: 4 * 86_400),  // not due yet
        ]
        XCTAssertEqual(Reminder.handleDue(&list, now: now, allowed: true).runs, ["aaaa0001"])
        XCTAssertEqual(list.map { $0.handledAt }, [now, now, now, now, nil])
        XCTAssertEqual(list.map { $0.state(now: now) }, [.due, .due, .expired, .due, .upcoming])
        XCTAssertEqual(list[2].closedBy, "rule")
        XCTAssertEqual(Reminder.handleDue(&list, now: now.addingTimeInterval(30), allowed: true).runs, [], "handled once")
        XCTAssertEqual(list[0].handledAt, now)
        var off = [auto("aaaa0006", due: 0)]
        XCTAssertEqual(Reminder.handleDue(&off, now: t0.addingTimeInterval(1), allowed: false).runs, [], "switch off: a panel")
        XCTAssertNotNil(off[0].handledAt)
    }

    /// A catch-up storm: at most 5 automatic runs start per pass, oldest fire first; the rest keep their panel.
    func testCatchUpStartsAtMostFiveAutomaticRuns() {
        var list = (1...8).reversed().map { n -> Reminder in
            var r = reminder("bbbb000\(n)", due: t0.addingTimeInterval(Double(n) * 60), action: .command, cwd: "/tmp")
            (r.command, r.auto) = ("true", true)
            return r
        }
        list.append(reminder("bbbb0009", due: t0))  // remind-only: never run, never counted
        let now = t0.addingTimeInterval(86_400)
        let pass = Reminder.handleDue(&list, now: now, allowed: true)
        XCTAssertEqual(pass.runs, ["bbbb0001", "bbbb0002", "bbbb0003", "bbbb0004", "bbbb0005"])
        XCTAssertEqual(pass.skipped, ["bbbb0006", "bbbb0007", "bbbb0008"])
        XCTAssertTrue(list.allSatisfy { $0.handledAt == now && $0.state(now: now) == .due }, "the skipped ones are handled: a panel")
        XCTAssertEqual(Reminder.handleDue(&list, now: now.addingTimeInterval(30), allowed: true).runs, [], "never run later")
    }

    func testProblems() {
        var r = reminder(action: .command, cwd: "/tmp")
        XCTAssertEqual(r.problems().map(\.field), [.command], "empty command")
        r.command = String(repeating: "x", count: Reminder.commandMaxBytes + 1)
        XCTAssertEqual(r.problems().map(\.message), ["The command is longer than 8 KB"])
        r.command = "echo a\0b"
        XCTAssertEqual(r.problems().map(\.message), ["The command contains a NUL character"])
        r.command = "echo ok"
        XCTAssertTrue(r.problems().isEmpty)
        var plain = reminder()
        plain.auto = true
        XCTAssertEqual(plain.problems().map(\.field), [.auto])
        plain.auto = false
        plain.lateRules = [LateRule(after: 60, then: .prompt, text: "p")]
        XCTAssertEqual(plain.problems().map(\.field), [.late], "prompt= needs a session")
        plain.lateRules = [LateRule(after: 60, then: .remind), LateRule(after: 60, then: .expire)]
        XCTAssertEqual(plain.problems().map(\.message), ["Two late rules have the same time"])
        plain.lateRules = (1...11).map { LateRule(after: TimeInterval($0 * 60), then: .remind) }
        XCTAssertEqual(plain.problems().map(\.message), ["At most 10 late rules"])
        plain.lateRules = [LateRule(after: 60, then: .command, text: "echo")]
        XCTAssertEqual(plain.problems().map(\.field), [.folder], "a command rule needs a folder")
    }

    func testRanCommandAndLogName() {
        let r = reminder(action: .command, cwd: "/tmp")
        let failed = r.ranCommand(status: 2, startedAt: t0, now: t0.addingTimeInterval(5))
        XCTAssertEqual([failed.exitStatus, failed.status == .scheduled ? 1 : 0], [2, 1])
        XCTAssertEqual(failed.lastRunAt, t0)
        XCTAssertEqual(failed.lastLogName, "aaaa0001-1800000000.log")
        let done = r.ranCommand(status: 0, startedAt: t0, now: t0.addingTimeInterval(5))
        XCTAssertEqual(done.status, .done)
        XCTAssertEqual(done.closedBy, "launch")
        XCTAssertNil(Reminder.logName(id: "../../x", at: t0), "the name never leaves runs/")
    }

    func testLateRuleParseAndText() throws {
        XCTAssertEqual(try LateRule.parse("1d12h", "remind"), LateRule(after: 36 * 3600, then: .remind))
        XCTAssertEqual(try LateRule.parse("1h", "prompt=a=b"), LateRule(after: 3600, then: .prompt, text: "a=b"))
        XCTAssertEqual(try LateRule.parse("90m", "command=echo hi").thenText, "command=echo hi")
        for (duration, then) in [("1h", "later"), ("1h", "run=x"), ("1h", "prompt"), ("soon", "remind"), ("0m", "expire")] {
            XCTAssertThrowsError(try LateRule.parse(duration, then), "\(duration) \(then)")
        }
        XCTAssertEqual(LateRule.durationText(36 * 3600), "1d12h")
        XCTAssertEqual(LateRule.durationText(90 * 60), "1h30m")
        XCTAssertEqual(try When.duration(LateRule.durationText(5 * 86_400 + 60)), 5 * 86_400 + 60)
    }
}
