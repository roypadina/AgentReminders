import XCTest
@testable import AgentRemindersCore

final class ReminderNoticesTests: XCTestCase {
    func testCommittedChangesAndUndo() throws {
        var r = reminder(due: t0, action: .resume)
        r.sessionName = "deploy-soak"
        let now = t0.addingTimeInterval(3_600)
        let until = now.addingTimeInterval(600)
        let snoozed = try r.snoozed(until: until, now: now).get()
        let done = try r.closed(.done, by: "user", now: now).get()
        let dismissed = try r.closed(.dismissed, by: "user", now: now).get()
        let cliDismissed = try r.closed(.dismissed, by: "cli", now: now).get()
        let agentDismissed = try r.closed(.dismissed, by: sessionA, now: now).get()
        let seen = try r.markedSeen(by: sessionA, note: "private", now: now).get()
        let agentDone = try r.markedDone(by: sessionA, note: "private", now: now).get()
        let launched = try r.launched(sessionID: sessionA, now: now).get()
        let auto = try r.launched(sessionID: sessionA, now: now, automatic: true).get()
        let autoDone = try auto.markedDone(by: sessionA, note: nil, now: until).get()
        let reopened = try done.reopened().get()
        let expired = try r.closed(.expired, by: "rule", now: now).get()
        let failed = r.ranCommand(status: 1, startedAt: now, now: until)
        let command = reminder(due: t0, action: .command)
        let ended = command.ranCommand(status: 0, startedAt: now, now: until)
        var handled = r
        handled.handledAt = now
        var edited = r
        edited.dueAt = until
        var repeating = r
        repeating.repeating = Repeat(try Repeat.every("1h"))
        var next = [repeating]
        _ = Reminder.handleDue(&next, now: now, allowed: false)
        XCTAssertNotEqual(next[0].dueAt, repeating.dueAt)
        var lateRepeat = repeating
        lateRepeat.lateRules = [try LateRule.parse("1m", "expire")]
        var rolledExpired = [lateRepeat]
        _ = Reminder.handleDue(&rolledExpired, now: now.addingTimeInterval(120), allowed: false)

        typealias Row = (String, Reminder, Reminder, ReminderNotices.Origin, NoticeStep.What, String?, NoticeStep.Who, String?, Bool)
        let rows: [Row] = [
            ("snooze", r, snoozed, .app, .snoozed, nil, .you, nil, false),
            ("CLI snooze", r, snoozed, .cli(nil), .snoozed, nil, .elsewhere, nil, false),
            ("done or group row close", r, done, .app, .acted, "done", .you, nil, false),
            ("dismiss or Dismiss All", r, dismissed, .app, .dismissed, nil, .you, nil, false),
            ("CLI dismiss", r, cliDismissed, .cli(nil), .dismissed, nil, .elsewhere, nil, false),
            ("agent dismiss", r, agentDismissed, .cli(.claude), .dismissed, nil, .agent, nil, false),
            ("manual resume", r, launched, .app, .runStarted, "resume", .you, "deploy-soak", false),
            ("fallback new session", r, launched, .launch(r, action: .new, automatic: false), .runStarted, "new", .you, "deploy-soak", false),
            ("auto resume", r, auto, .app, .runStarted, "resume", .rule, "deploy-soak", true),
            ("command success", command, ended, .app, .runStarted, "command", .you, nil, false),
            ("command exit", r, failed, .app, .runFailed, "exit", .you, nil, false),
            ("command timeout", command, ended, .launch(command, action: .command, automatic: true, timedOut: true), .runFailed, "exit", .rule, nil, false),
            ("agent seen", r, seen, .cli(.codex), .agentMark, "seen", .agent, "Codex", false),
            ("agent done while due", r, agentDone, .cli(.claude), .agentMark, "done", .agent, "Claude", false),
            ("agent done after a run", auto, autoDone, .cli(.codex), .agentMark, "done", .agent, "Codex", false),
            ("reopen", done, reopened, .app, .acted, "reopened", .you, nil, false),
            ("late expiry", r, expired, .clock, .notShown, "expired", .rule, nil, true),
            ("missed repeat", repeating, next[0], .clock, .replaced, "nextTime", .rule, nil, false),
            ("edit time", r, edited, .app, .resolved, "rescheduled", .you, nil, false),
            ("CLI edit time", r, edited, .cli(nil), .resolved, "rescheduled", .elsewhere, nil, false),
        ]
        for (label, old, new, origin, what, code, who, name, startsEntry) in rows {
            let changes = ReminderNotices.steps(from: [old], to: [new], by: origin, now: now)
            XCTAssertEqual(changes.map(\.step), [NoticeStep(at: now, what: what, who: who, code: code, name: name,
                                                             until: what == .snoozed ? until : nil)], label)
            XCTAssertEqual(changes.map(\.entry.id), [ReminderNotices.id(old)], label)
            XCTAssertEqual(changes.map(\.startsEntry), [startsEntry], label)
            let expectedIDs = Set([ReminderNotices.id(old), ReminderNotices.id(new)])
            for (before, after) in [(new, old), (old, new)] {
                let undo = ReminderNotices.steps(from: [before], to: [after], by: .undo, now: now)
                XCTAssertEqual(Set(undo.map(\.entry.id)), expectedIDs, label)
                XCTAssertEqual(undo.map(\.step), Array(repeating: NoticeStep(at: now, what: .acted, who: .you, code: "undone"),
                                                       count: expectedIDs.count), label)
                XCTAssertFalse(undo.contains(where: \.startsEntry), label)
            }
        }
        let expiry = ReminderNotices.steps(from: [lateRepeat], to: rolledExpired, by: .clock, now: now)
        XCTAssertEqual(expiry.map(\.step.code), ["nextTime", "expired"])
        XCTAssertEqual(expiry.map(\.entry.id), [ReminderNotices.id(lateRepeat), ReminderNotices.id(rolledExpired[0])])
        XCTAssertTrue(ReminderNotices.steps(from: [command], to: [ended], by: .launch(command, action: .command, automatic: true), now: now).isEmpty)
        XCTAssertTrue(ReminderNotices.steps(from: [r], to: [handled], by: .clock, now: now).isEmpty,
                      "Clock handling, disabled automation and manual fallback do not say a window appeared")
        XCTAssertTrue(ReminderNotices.steps(from: [done], to: [], by: .clock, now: now).isEmpty, "Pruning does not touch history")
        XCTAssertTrue(ReminderNotices.steps(from: [r], to: [r], by: .undo, now: now).isEmpty)
    }

    func testIdentityAcrossTwoSnoozesAndExistingEntryOnly() throws {
        let r = reminder(due: t0)
        let one = t0.addingTimeInterval(600), two = one.addingTimeInterval(600)
        let first = try r.snoozed(until: one, now: t0).get()
        let second = try first.snoozed(until: two, now: one).get()
        let history = NoticeHistory(url: nil)
        let done = try r.closed(.dismissed, by: "user", now: t0).get()
        history.record(ReminderNotices.steps(from: [r], to: [done], by: .app, now: t0))
        XCTAssertTrue(history.loadNow().entries.isEmpty)
        for (old, new, now, code) in [(r, first, t0, "due"), (first, second, one, "returned")] {
            history.present(ReminderNotices.entry(old), code: code, at: now)
            history.record(ReminderNotices.steps(from: [old], to: [new], by: .app, now: now))
        }
        history.present(ReminderNotices.entry(second), code: "returned", at: two)
        let entry = try XCTUnwrap(history.loadNow().entries.only)
        XCTAssertEqual(entry.id, NoticeHistory.id(from: "\(r.id)@1800000000"))
        XCTAssertEqual(entry.refs, ["reminder": r.id, "due": "1800000000"])
        XCTAssertEqual(entry.steps.map(\.what), [.shown, .snoozed, .shownAgain, .snoozed, .shownAgain])
        XCTAssertEqual(entry.steps.compactMap(\.until), [one, two])
    }

    func testShownHeldAndRetentionWords() throws {
        let r = reminder(due: t0)
        let returned = try r.snoozed(until: t0.addingTimeInterval(600), now: t0).get()
        let cases = [(r, false, t0, "due"), (r, false, t0.addingTimeInterval(601), "late"),
                     (returned, false, returned.fireAt, "returned"), (r, true, t0, "failed")]
        for (reminder, failed, now, code) in cases {
            XCTAssertEqual(ReminderNotices.shownCode(reminder, failed: failed, now: now), code)
            XCTAssertNotNil(ReminderNotices.words(NoticeStep(what: .shown, who: .app, code: code)))
        }
        for (paused, visible, running, seen, code) in [
            (true, true, false, false, "paused"), (false, false, false, false, "off"),
            (false, true, false, false, nil), (true, true, true, false, nil), (true, false, false, true, nil),
        ] as [(Bool, Bool, Bool, Bool, String?)] {
            XCTAssertEqual(ReminderNotices.heldCode(paused: paused, wouldShow: visible, running: running, seen: seen), code)
        }
        XCTAssertEqual(ReminderNotices.words(NoticeStep(what: .dismissed, who: .elsewhere)), "Dismissed from the command line")
        XCTAssertEqual(ReminderNotices.words(NoticeStep(what: .runStarted, who: .rule, code: "resume", name: "deploy-soak")),
                       "Resumed the session “deploy-soak” automatically")
        for (sent, what) in [(true, NoticeStep.What.phoneSent), (false, .phoneFailed)] {
            let step = ReminderNotices.phoneResult(sent: sent, at: t0)
            XCTAssertEqual(step, NoticeStep(at: t0, what: what, who: .app))
        }
        for (value, days) in [(nil, 7), ("3", 7), (true, 7), (3.5, 7), (0, 1), (5, 5), (366, 365)] as [(Any?, Int)] {
            XCTAssertEqual(ReminderNotices.days(from: value), days)
        }
    }

    func testCommandLineMarkNamesNoAgentAndAFileNamedLikeTheHistoryHasNone() throws {
        let r = reminder(due: t0)
        let done = try r.markedDone(by: "cli", note: nil, now: t0).get()
        let step = try XCTUnwrap(ReminderNotices.steps(from: [r], to: [done], by: .cli(nil), now: t0).first?.step)
        XCTAssertNil(step.name)
        XCTAssertEqual(ReminderNotices.words(step), "Marked done from the command line")
        let terminal = try r.markedDone(by: "terminal", note: nil, now: t0).get()
        XCTAssertNil(ReminderNotices.steps(from: [r], to: [terminal], by: .cli(nil), now: t0).first?.step.name)
        let folder = URL(fileURLWithPath: "/made-up")
        XCTAssertNil(ReminderNotices.historyURL(beside: folder.appendingPathComponent("Notices.jsonl")))
        XCTAssertEqual(ReminderNotices.historyURL(beside: folder.appendingPathComponent("reminders.json"))?.path, "/made-up/notices.jsonl")
    }

    func testOnlyAllowlistedFieldsReachTheFile() throws {
        let home = try FakeHome()
        let historyURL = home.url.appendingPathComponent("notices.jsonl")
        let history = NoticeHistory(url: historyURL)
        var r = reminder(due: t0, action: .resume)
        r.sessionName = "deploy-soak"
        (r.notes, r.prompt, r.command, r.cwd, r.sessionID, r.agentNote) =
            ("PRIVATE-NOTES", "PRIVATE-PROMPT", "PRIVATE-COMMAND", "/PRIVATE-FOLDER", "PRIVATE-SESSION", "PRIVATE-AGENT-NOTE")
        (r.originSessionID, r.launchedSessionID, r.originCwd, r.configDir, r.subject) =
            ("PRIVATE-ORIGIN", "PRIVATE-LAUNCHED", "/PRIVATE-ORIGIN-FOLDER", "/PRIVATE-CONFIG", "PRIVATE-SUBJECT")
        history.present(ReminderNotices.entry(r), at: t0)
        let seen = try r.markedSeen(by: "PRIVATE-MARKER", note: r.agentNote, now: t0).get()
        history.record(ReminderNotices.steps(from: [r], to: [seen], by: .cli(.claude), now: t0))
        for (error, code) in [(LaunchError.folderGone("PRIVATE-ERROR"), "folder"),
                              (.sessionGone("PRIVATE-ERROR"), "session"), (.notInstalled("PRIVATE-ERROR"), "launcher")] {
            XCTAssertEqual(ReminderNotices.failureCode(error), code)
            history.step(ReminderNotices.id(r), NoticeStep(at: t0, what: .runFailed, who: .you, code: ReminderNotices.failureCode(error)))
        }
        history.flush()
        XCTAssertFalse(try String(contentsOf: historyURL, encoding: .utf8).contains("PRIVATE-"))
        let entry = try XCTUnwrap(history.loadNow().entries.only)
        XCTAssertEqual(entry.title, r.title)
        XCTAssertEqual(entry.place, "Resume Claude · deploy-soak")
        XCTAssertNil(entry.text)
    }

    func testHistoryWriteFailureDoesNotChangeCLIResult() throws {
        let home = try FakeHome()
        let url = home.url.appendingPathComponent("scratch.json")
        let historyURL = try XCTUnwrap(ReminderNotices.historyURL(beside: url))
        let r = reminder(due: t0)
        NoticeHistory(url: historyURL).presentNow(ReminderNotices.entry(r), at: t0)
        let historyBefore = try Data(contentsOf: historyURL)
        let lock = historyURL.appendingPathExtension("lock")
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        let disk = ReminderStore(url: url), memory = ReminderStore(url: nil)
        for store in [disk, memory] { store.mutate { $0.reminders = [r] } }
        for args in [["snooze", r.id, "--in", "10m", "--json"], ["dismiss", r.id], ["rm", r.id, "--json"]] {
            let actual = CLI.run(args, store: disk, env: home.env, now: t0)
            let expected = CLI.run(args, store: memory, env: home.env, now: t0)
            XCTAssertEqual(actual.status, 0)
            XCTAssertEqual(actual.status, expected.status)
            XCTAssertEqual(actual.output, expected.output)
            XCTAssertEqual(actual.error, expected.error)
        }
        XCTAssertEqual(try Data(contentsOf: historyURL), historyBefore)
    }
}

private extension Array {
    var only: Element? { count == 1 ? first : nil }
}
