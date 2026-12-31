import XCTest
@testable import AgentRemindersCore

final class ReminderTests: XCTestCase {
    let due = t0.addingTimeInterval(3600)

    func testStateAtTheBoundaries() {
        var r = reminder(due: due)
        XCTAssertEqual(r.state(now: due.addingTimeInterval(-1)), .upcoming)
        XCTAssertEqual(r.state(now: due), .due, "due at fireAt itself")
        XCTAssertFalse(r.isOverdue(now: due.addingTimeInterval(60)))
        XCTAssertTrue(r.isOverdue(now: due.addingTimeInterval(61)))
        r.snoozedUntil = due.addingTimeInterval(600)
        XCTAssertEqual(r.fireAt, due.addingTimeInterval(600))
        XCTAssertEqual(r.state(now: due.addingTimeInterval(599)), .snoozed)
        XCTAssertEqual(r.state(now: due.addingTimeInterval(600)), .due)
        r.status = .done
        XCTAssertEqual(r.state(now: due.addingTimeInterval(600)), .done)
        r.status = .dismissed
        XCTAssertEqual(r.state(now: t0), .dismissed)
    }

    /// Missed while asleep or quit: no special state, just due (and overdue) when the clock is read again.
    func testCatchUpAfterAThreeDayGap() {
        let r = reminder(due: due)
        let later = due.addingTimeInterval(3 * 86_400)
        XCTAssertEqual(r.state(now: later), .due)
        XCTAssertTrue(r.isOverdue(now: later))
    }

    func testSnoozeOnlyWhenDue() throws {
        let r = reminder(due: due)
        XCTAssertEqual(r.snoozed(until: due.addingTimeInterval(7200), now: t0), .failure(.notDue))
        let snoozed = try r.snoozed(until: due.addingTimeInterval(600), now: due).get()
        XCTAssertEqual(snoozed.snoozedUntil, due.addingTimeInterval(600))
        XCTAssertEqual(snoozed.state(now: due.addingTimeInterval(599)), .snoozed)
        XCTAssertEqual(snoozed.state(now: due.addingTimeInterval(600)), .due)
        XCTAssertEqual(try snoozed.closed(.done, by: "user", now: due.addingTimeInterval(30)).get().state(now: due.addingTimeInterval(600)), .done)
        let closed = try r.closed(.done, by: "user", now: t0).get()
        XCTAssertEqual(closed.snoozed(until: due, now: due), .failure(.notScheduled(.done)))
    }

    func testDoneAndDismissOnlyWhenScheduled() throws {
        let r = reminder()
        let done = try r.closed(.done, by: "user", now: t0).get()
        XCTAssertEqual([done.status.rawValue, done.closedBy], ["done", "user"])
        XCTAssertEqual(done.closedAt, t0)
        XCTAssertEqual(done.closed(.dismissed, by: "user", now: t0), .failure(.notScheduled(.done)))
        let dismissed = try r.closed(.dismissed, by: sessionB, now: t0).get()
        XCTAssertEqual(dismissed.state(now: t0), .dismissed)
        XCTAssertEqual(dismissed.closed(.done, by: "user", now: t0), .failure(.notScheduled(.dismissed)))
    }

    func testLaunchMarksDone() throws {
        let r = reminder(action: .new, cwd: "/tmp")
        let launched = try r.launched(sessionID: sessionB, now: due).get()
        XCTAssertEqual(launched.status, .done)
        XCTAssertEqual(launched.closedBy, "launch")
        XCTAssertEqual(launched.launchedAt, due)
        XCTAssertEqual(launched.launchedSessionID, sessionB)
        XCTAssertEqual(launched.launched(sessionID: nil, now: due), .failure(.notScheduled(.done)))
        XCTAssertNoThrow(try r.launched(sessionID: nil, now: t0).get(), "Run Now: not due yet is fine")
    }

    func testReopenClearsTheCloseAndTheSnooze() throws {
        var r = reminder(due: due)
        r.snoozedUntil = due.addingTimeInterval(600)
        XCTAssertEqual(r.reopened(), .failure(.notClosed))
        let reopened = try r.closed(.dismissed, by: "user", now: t0).get().reopened().get()
        XCTAssertEqual(reopened.status, .scheduled)
        XCTAssertNil(reopened.closedAt)
        XCTAssertEqual(reopened.closedBy, "")
        XCTAssertNil(reopened.snoozedUntil)
        XCTAssertEqual(reopened.state(now: due.addingTimeInterval(86_400)), .due, "a past due time is due at once")
    }

    func testEditRules() throws {
        let home = try FakeHome()
        var r = reminder(due: due)
        r.snoozedUntil = due.addingTimeInterval(600)
        let retitled = try r.edited(home: home.path) { $0.title = "New title" }.get()
        XCTAssertEqual(retitled.snoozedUntil, r.snoozedUntil, "a title change keeps the snooze")
        let moved = try r.edited(now: t0, home: home.path) { $0.dueAt = due.addingTimeInterval(86_400) }.get()
        XCTAssertNil(moved.snoozedUntil, "a new due time clears the snooze")
        XCTAssertEqual(r.edited(now: t0, home: home.path) { $0.dueAt = t0.addingTimeInterval(-1) }, .failure(.invalid("The time is in the past")))
        XCTAssertEqual(r.edited(home: home.path) { $0.action = .new }, .failure(.invalid("A folder is needed to start the session in")))
        XCTAssertEqual(r.edited(home: home.path) { $0.action = .new; $0.cwd = home.app }, .failure(.invalid("The prompt is empty")))
        XCTAssertNoThrow(try r.edited(home: home.path) { $0.action = .new; $0.cwd = home.app; $0.prompt = "Go" }.get())
        let closed = try r.closed(.done, by: "user", now: t0).get()
        XCTAssertEqual(closed.edited(home: home.path) { $0.title = "x" }, .failure(.notScheduled(.done)))
    }

    func testProblems() throws {
        let home = try FakeHome()
        var r = reminder(action: .resume, cwd: home.app)
        XCTAssertTrue(r.problems(home: home.path).isEmpty)
        r.sessionID = "../etc"
        XCTAssertEqual(r.problems(home: home.path).map(\.field), [.session])
        r.sessionID = sessionA
        r.cwd = home.app + "/../other"
        XCTAssertEqual(r.problems(home: home.path).map(\.field), [.folder], "no .. segment")
        r.cwd = "~/Code/app"
        XCTAssertTrue(r.problems(home: home.path).isEmpty, "~ expands")
        r.prompt = String(repeating: "x", count: Reminder.promptMaxBytes + 1)
        XCTAssertEqual(r.problems(home: home.path).map(\.field), [.prompt])
        r.title = " "
        r.prompt = "ok"
        XCTAssertEqual(r.problems(now: t0.addingTimeInterval(7200), home: home.path).map(\.field), [.title, .when])
    }

    func testCleaning() {
        XCTAssertEqual(Reminder.cleanTitle("Check\nthe\u{200B} deploy\u{7}"), "Check the deploy")
        XCTAssertEqual(Reminder.cleanTitle(String(repeating: "a", count: 300)).count, Reminder.titleMax)
        XCTAssertEqual(Reminder.cleanNotes("line one\u{202E}\nline\ttwo\n"), "line one\nline two")
        XCTAssertEqual(Reminder.cleanBy(""), "cli")
        XCTAssertEqual(Reminder.cleanBy(String(repeating: "b", count: 100)).count, Reminder.byMax)
        for reserved in ["user", "User", "launch", " cli\u{7}"] { XCTAssertEqual(Reminder.cleanBy(reserved), "cli", "\(reserved) is the app's own") }
    }

    /// Anything can write `reminders.json`: decoding cleans title, notes and the "who" texts, and keeps the app's own records.
    func testDecodingCleansAndKeepsTheAppsOwnRecords() throws {
        let json = #"{"id":"aaaa0001","title":"Check\u0007 the\u200b deploy","notes":"a\u202e\nb","dueAt":"2027-01-15T09:00:00Z","#
            + #""createdBy":"user","closedBy":"launch\u001b","status":"done","configDir":"/tmp/x"}"#
        let r = try ReminderStore.decoder.decode(Reminder.self, from: Data(json.utf8))
        XCTAssertEqual(r.title, "Check  the deploy")
        XCTAssertEqual(r.notes, "a\nb")
        XCTAssertEqual(r.createdBy, "user")
        XCTAssertEqual(r.closedBy, "launch")
        XCTAssertEqual(r.configDir, "/tmp/x")
        let old = try ReminderStore.decoder.decode(Reminder.self, from: Data(#"{"id":"a","title":"t","dueAt":"2027-01-15T09:00:00Z"}"#.utf8))
        XCTAssertNil(old.configDir)
        XCTAssertEqual(old.closedBy, "")
    }

    func testNewIDIsEightHexAndUnique() {
        let id = Reminder.newID(existing: [])
        XCTAssertNotNil(id.wholeMatch(of: #/[0-9a-f]{8}/#))
        var seen = Set<String>()
        for _ in 0..<200 { seen.insert(Reminder.newID(existing: seen)) }
        XCTAssertEqual(seen.count, 200)
    }

    func testPruneDropsOnlyOldClosedOnes() throws {
        let old = try reminder("aaaa0001").closed(.done, by: "user", now: t0).get()
        let recent = try reminder("aaaa0002").closed(.dismissed, by: "user", now: t0.addingTimeInterval(20 * 86_400)).get()
        let scheduled = reminder("aaaa0003", due: t0.addingTimeInterval(-90 * 86_400))
        var all = [old, recent, scheduled]
        Reminder.prune(&all, now: t0.addingTimeInterval(30 * 86_400 + 1))
        XCTAssertEqual(all.map(\.id), ["aaaa0002", "aaaa0003"])
    }

    func testSortDueFirstThenFireAtThenClosedNewestFirst() throws {
        let upcomingLate = reminder("aaaa0001", due: t0.addingTimeInterval(7200))
        let upcomingSoon = reminder("aaaa0002", due: t0.addingTimeInterval(600))
        let due = reminder("aaaa0003", due: t0.addingTimeInterval(-60))
        let closedOld = try reminder("aaaa0004").closed(.done, by: "user", now: t0.addingTimeInterval(-100)).get()
        let closedNew = try reminder("aaaa0005").closed(.dismissed, by: "user", now: t0).get()
        XCTAssertEqual(Reminder.sorted([closedOld, upcomingLate, closedNew, upcomingSoon, due], now: t0).map(\.id),
                       ["aaaa0003", "aaaa0002", "aaaa0001", "aaaa0005", "aaaa0004"])
    }

    /// Undo puts back only the records an action changed, by id; a reminder changed elsewhere meanwhile keeps its change.
    func testChangesAndSwapUndoAndRedo() throws {
        let a = reminder("aaaa0001"), b = reminder("aaaa0002"), c = reminder("aaaa0003")
        var list = [a, b, c]
        let before = list
        list[0] = try a.closed(.done, by: "user", now: t0).get()
        list.remove(at: 1)
        let added = reminder("aaaa0004")
        list.append(added)
        let undo = Reminder.changes(from: before, to: list)
        XCTAssertEqual(Set(undo.keys), ["aaaa0001", "aaaa0002", "aaaa0004"])
        XCTAssertEqual(undo["aaaa0004"], .some(nil), "added: undo removes it")

        list[1].title = "Changed by the CLI"  // c, untouched by the action
        let redo = Reminder.swap(&list, to: undo)
        XCTAssertEqual(list.map(\.id).sorted(), ["aaaa0001", "aaaa0002", "aaaa0003"])
        XCTAssertEqual(list.first { $0.id == "aaaa0001" }?.status, .scheduled)
        XCTAssertEqual(list.first { $0.id == "aaaa0003" }?.title, "Changed by the CLI")

        Reminder.swap(&list, to: redo)
        XCTAssertEqual(list.map(\.id).sorted(), ["aaaa0001", "aaaa0003", "aaaa0004"])
        XCTAssertEqual(list.first { $0.id == "aaaa0001" }?.status, .done)
        XCTAssertTrue(Reminder.changes(from: list, to: list).isEmpty)
    }
}
