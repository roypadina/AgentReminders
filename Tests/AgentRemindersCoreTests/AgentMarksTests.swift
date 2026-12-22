import XCTest
@testable import AgentRemindersCore

/// After a launch: "Automation ran" / started, the agent's `seen` and `done` (with a note), the app's mark detection, the
/// prompt that asks for them, and Settings › Pop-ups › Show (every agent vs one agent's override).
final class AgentMarksTests: XCTestCase {
    let due = t0.addingTimeInterval(-60)

    func launched(automatic: Bool, action: ReminderAction = .resume) throws -> Reminder {
        try reminder(due: due, action: action, cwd: "/tmp").launched(sessionID: sessionA, now: t0, automatic: automatic).get()
    }

    // MARK: States

    func testPhases() throws {
        XCTAssertNil(reminder(due: due, action: .resume).agentPhase, "scheduled: no agent yet")
        XCTAssertEqual(try launched(automatic: false).agentPhase, .started)
        let ran = try launched(automatic: true)
        XCTAssertEqual(ran.agentPhase, .ran)
        XCTAssertEqual(ran.automaticRunAt, t0)
        XCTAssertEqual(ran.status, .done, "a launch still closes it: no panel comes back")
        let seen = try ran.markedSeen(by: sessionA, note: "on it", now: t0 + 5).get()
        XCTAssertEqual(seen.agentPhase, .seen)
        XCTAssertEqual(seen.agentNote, "on it")
        let done = try seen.markedDone(by: sessionA, note: "all clean", now: t0 + 60).get()
        XCTAssertEqual(done.agentPhase, .done)
        XCTAssertEqual(done.closedBy, "launch", "the agent's done keeps the launch's record")
        XCTAssertEqual(done.agentNote, "all clean")
        XCTAssertEqual(try seen.markedDone(by: sessionA, note: nil, now: t0 + 60).get().agentNote, "on it", "no --note keeps the last one")
    }

    /// The Ko-fi card waits for a launched agent's first mark, at most 2 minutes.
    func testAwaitsAgent() throws {
        for automatic in [true, false] {
            let r = try launched(automatic: automatic)
            XCTAssertTrue(r.awaitsAgent(now: t0 + 119))
            XCTAssertFalse(r.awaitsAgent(now: t0 + 120), "an agent that never marks holds nothing back")
            XCTAssertFalse(try r.markedSeen(by: sessionA, note: nil, now: t0 + 5).get().awaitsAgent(now: t0 + 6))
        }
        XCTAssertFalse(try reminder(due: due).closed(.done, by: "user", now: t0).get().awaitsAgent(now: t0 + 1), "no agent to wait for")
    }

    func testSeenAfterALaunchOrOnADueOne() throws {
        let seenDue = try reminder(due: due).markedSeen(by: "x", note: "looking", now: t0).get()
        XCTAssertEqual(seenDue.status, .scheduled, "a due one stays scheduled")
        XCTAssertTrue(seenDue.seenThisFire, "its pop-up goes")
        XCTAssertFalse(try seenDue.snoozed(until: t0 + 3600, now: t0).get().seenThisFire, "a snooze is a new fire")
        XCTAssertNil(try seenDue.launched(sessionID: nil, now: t0).get().seenAt, "a launch starts without old marks")
        XCTAssertEqual(reminder().markedSeen(by: "x", note: nil, now: t0).failure, .notDue)
        XCTAssertEqual(try reminder(due: due).closed(.done, by: "user", now: t0).get().markedSeen(by: "x", note: nil, now: t0).failure, .notLaunched)
        XCTAssertEqual(try launched(automatic: true, action: .command).markedSeen(by: "x", note: nil, now: t0).failure, .notLaunched,
                       "a command has no agent")
        let done = try launched(automatic: true).markedDone(by: "x", note: nil, now: t0).get()
        XCTAssertEqual(try done.markedSeen(by: "x", note: "late", now: t0 + 9).get(), done, "seen after done changes nothing")
    }

    func testDoneOnAScheduledOneClosesIt() throws {
        let r = try reminder(due: due).markedDone(by: "deploy-check", note: "checked", now: t0).get()
        XCTAssertEqual(r.status, .done)
        XCTAssertEqual(r.closedBy, "deploy-check")
        XCTAssertEqual(r.agentDoneAt, t0)
        XCTAssertNil(r.agentPhase, "not launched")
        XCTAssertEqual(try reminder(due: due).closed(.dismissed, by: "user", now: t0).get().markedDone(by: "x", note: nil, now: t0).failure,
                       .notScheduled(.dismissed))
    }

    func testReopenAndKeepingRunState() throws {
        let seen = try launched(automatic: true).markedSeen(by: sessionA, note: "on it", now: t0 + 5).get()
        let reopened = try seen.reopened().get()
        XCTAssertNil(reopened.automaticRunAt)
        XCTAssertNil(reopened.seenAt)
        XCTAssertNil(reopened.agentNote)
        let older = try launched(automatic: true)
        let kept = older.keepingRunState(of: seen)
        XCTAssertEqual(kept.seenAt, t0 + 5, "an Undo from an older copy keeps the agent's newer mark")
        XCTAssertEqual(kept.agentNote, "on it")
    }

    func testFieldsRoundTripAndAreCleanedOnRead() throws {
        var r = try launched(automatic: true).markedSeen(by: sessionA, note: "on it", now: t0 + 5).get()
        r = try r.markedDone(by: sessionA, note: "done", now: t0 + 9).get()
        let data = try JSONEncoder().encode(ReminderFile(reminders: [r]))
        XCTAssertEqual(try JSONDecoder().decode(ReminderFile.self, from: data).reminders, [r])
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var one = (raw["reminders"] as! [[String: Any]])[0]
        one["agentNote"] = "evil\u{1B}[31m\u{202E}note" + String(repeating: "x", count: 300)
        one["agentBy"] = 42  // a wrong type is dropped, never refused
        raw["reminders"] = [one]
        let read = try JSONDecoder().decode(ReminderFile.self, from: JSONSerialization.data(withJSONObject: raw)).reminders[0]
        XCTAssertNil(read.agentBy)
        XCTAssertEqual(read.agentNote?.count, Reminder.agentNoteMax)
        XCTAssertFalse(read.agentNote!.unicodeScalars.contains { $0.value == 0x1B || $0.value == 0x202E })
    }

    // MARK: The app's detection

    func testAgentMarksDiff() throws {
        let ran = try launched(automatic: true)
        let seen = try ran.markedSeen(by: sessionA, note: nil, now: t0).get()
        let done = try seen.markedDone(by: sessionA, note: nil, now: t0).get()
        let scheduled = reminder("bbbb0001", due: due)
        let byAgent = try scheduled.closed(.dismissed, by: "deploy-check", now: t0).get()
        let byUser = try scheduled.closed(.dismissed, by: "user", now: t0).get()
        func marks(_ old: [Reminder], _ new: [Reminder], now: Date = t0) -> [String] {
            Reminder.agentMarks(from: old, to: new, now: now).map { "\($0.id) \($0.mark.rawValue)" }
        }
        XCTAssertEqual(marks([ran], [seen]), ["aaaa0001 seen"])
        XCTAssertEqual(marks([seen], [done]), ["aaaa0001 done"])
        XCTAssertEqual(marks([ran], [done]), ["aaaa0001 done"], "seen and done in one read: done")
        XCTAssertEqual(marks([scheduled], [byAgent]), ["bbbb0001 dismissed"])
        XCTAssertEqual(marks([scheduled], [byUser]), [], "the user's own dismiss is no agent mark")
        XCTAssertEqual(marks([], [seen]), [], "the first read (launch) shows nothing")
        XCTAssertEqual(marks([seen], [seen]), [])
        XCTAssertEqual(marks([ran], [seen], now: t0 + 600), [], "old news after a sleep shows nothing")
    }

    // MARK: Prompt

    func testPromptAsksForSeenAndDone() throws {
        let home = try FakeHome()
        var r = reminder(due: due, action: .resume, cwd: home.app)
        r.id = "0a1b2c3d"
        let click = LaunchPlanner.promptText(r, settings: LaunchSettings(), now: t0)
        XCTAssertTrue(click.contains("run `agent-reminders seen 0a1b2c3d --note \"<a few words on what you will do>\"`"))
        XCTAssertTrue(click.contains("run `agent-reminders done 0a1b2c3d --note \"<one line on the result>\"`"))
        XCTAssertTrue(click.contains("instead of waiting, then run `agent-reminders done 0a1b2c3d`."))
        XCTAssertFalse(click.contains("started by itself"))
        let auto = LaunchPlanner.promptText(r, settings: LaunchSettings(), now: t0, automatic: true)
        XCTAssertTrue(auto.contains("It started by itself (set to run automatically): the user did not click it."))
        let plan = try LaunchPlanner.plan(r, settings: LaunchSettings(), runID: "R", runsDir: URL(fileURLWithPath: "/tmp/r"), home: home.path,
                                          newSessionID: nil, now: t0, automatic: true)
        XCTAssertTrue(plan.promptText.contains("started by itself"), "the app's automatic run passes it through")
    }

    // MARK: Settings › Pop-ups › Show

    func testPopupPrefsResolution() {
        var claude = reminder(due: due, action: .resume)
        claude.originAgent = .claude
        var codexRun = reminder(due: due, action: .new)
        codexRun.agent = .codex  // set in the app (no origin): the agent it opens
        let mine = reminder(due: due)  // the user's own remind-only: every agent's switch only
        var prefs = PopupPrefs()
        for kind in PopupPrefs.Kind.allCases { XCTAssertTrue(prefs.shows(kind, for: claude), "all on by default") }
        prefs.set(.ran, nil, false)
        XCTAssertFalse(prefs.shows(.ran, for: claude))
        XCTAssertFalse(prefs.shows(.ran, for: mine))
        prefs.set(.ran, .codex, true)
        XCTAssertTrue(prefs.shows(.ran, for: codexRun), "an agent's On beats every agent's Off")
        XCTAssertFalse(prefs.shows(.ran, for: claude))
        prefs.set(.due, .claude, false)
        XCTAssertFalse(prefs.shows(.due, for: claude))
        XCTAssertTrue(prefs.shows(.due, for: mine))
        prefs.set(.due, .claude, nil)
        XCTAssertTrue(prefs.shows(.due, for: claude), "Same follows every agent")
        prefs.set(.ran, nil, true)
        XCTAssertEqual(prefs.values, ["codex.ran": true], "every agent's On is the default: not stored")
        XCTAssertEqual(PopupPrefs.agent(of: mine), nil)
        XCTAssertEqual(PopupPrefs.agent(of: codexRun), .codex)
    }

    func testPopupPrefsLenientRead() {
        XCTAssertEqual(PopupPrefs(raw: nil), PopupPrefs())
        XCTAssertEqual(PopupPrefs(raw: "junk"), PopupPrefs())
        XCTAssertEqual(PopupPrefs(raw: ["ran": false, "due": "no"] as [String: Any]).values, ["ran": false], "a wrong type is dropped")
        XCTAssertFalse(PopupPrefs(raw: ["ran": false]).all(.ran))
    }

    func testMarkTiming() {
        XCTAssertFalse(PopupPrefs.markExpired(shownAt: t0, now: t0 + 4.9, held: false))
        XCTAssertTrue(PopupPrefs.markExpired(shownAt: t0, now: t0 + 5, held: false))
        XCTAssertFalse(PopupPrefs.markExpired(shownAt: t0, now: t0 + 60, held: true), "never while the pointer is over it")
    }
}

private extension Result {
    var failure: Failure? { if case .failure(let f) = self { f } else { nil } }
}

/// `agent-reminders seen` / `done --note` through the CLI.
final class CLIMarkTests: XCTestCase {
    func testSeenAndDoneWithNotes() throws {
        let home = try FakeHome()
        let store = ReminderStore(url: nil)
        var r = reminder("abcd0001", due: t0.addingTimeInterval(-60), action: .resume, cwd: home.app)
        r = try r.launched(sessionID: sessionA, now: t0, automatic: true).get()
        store.mutate { $0.reminders = [r] }
        var env = home.env
        env["CLAUDE_CODE_SESSION_ID"] = sessionA
        func run(_ args: String...) -> (output: String, error: String, status: Int32) {
            CLI.run(args, store: store, env: env, now: t0.addingTimeInterval(5), appRunning: { true }, settings: { LaunchSettings() }, version: "0", stdin: { Data() })
        }
        let seen = run("seen", "abcd", "--note", "on it:\u{1B} checking CI", "--json")
        XCTAssertEqual(seen.status, 0, seen.error)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(seen.output.utf8)) as? [String: Any])
        XCTAssertEqual(json["agent_state"] as? String, "seen")
        XCTAssertEqual(json["agent_note"] as? String, "on it:  checking CI", "control characters become spaces")
        XCTAssertEqual(json["agent_by"] as? String, sessionA)
        XCTAssertEqual(run("done", "abcd0001", "--note", "green").output, "Reminder abcd0001 marked as done.")
        XCTAssertEqual(store.load().reminders[0].agentPhase, .done)
        XCTAssertEqual(store.load().reminders[0].agentNote, "green")
        XCTAssertEqual(run("seen", "abcd0001").status, 0, "seen after done: nothing changes, no error to act on")
        XCTAssertEqual(store.load().reminders[0].agentPhase, .done)
        store.mutate { $0.reminders.append(reminder("abcd0002")) }
        let notDue = run("seen", "abcd0002")
        XCTAssertEqual(notDue.status, 1)
        XCTAssertTrue(notDue.error.contains("not due yet"), notDue.error)
        XCTAssertTrue(run("show", "abcd0001").output.contains("agent: done by \(sessionA): green"))
        XCTAssertTrue(CLI.help.contains("seen <id> [--note <text>]"))
    }
}
