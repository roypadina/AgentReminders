import XCTest
@testable import AgentRemindersCore

/// `--every`: the date math (DST, a long sleep), the series (done, expired, dismissed, still open) and the CLI.
final class RepeatTests: XCTestCase {
    /// New York: DST starts 2026-03-08 02:00 and ends 2026-11-01 02:00.
    let ny: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }()

    func local(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0) -> Date {
        ny.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }

    let daily = Repeat(.every(1, .d))

    // MARK: Date math

    func testParse() throws {
        XCTAssertEqual(try Repeat.every("1d"), .every(1, .d))
        XCTAssertEqual(try Repeat.every("12h"), .every(12, .h))
        XCTAssertEqual(try Repeat.every("2W"), .every(2, .w))
        for bad in ["", "0d", "1000d", "1d12h", "1m", "d", "1", "-1d", "1.5d"] { XCTAssertThrowsError(try Repeat.every(bad), bad) }
        XCTAssertEqual(daily.title, "every day")
        XCTAssertEqual(Repeat(.every(12, .h)).title, "every 12 hours")
    }

    func testDailyKeepsWallClockAcrossDST() {
        let spring = local(2026, 3, 7, 9)
        XCTAssertEqual(daily.next(after: spring, now: spring, calendar: ny), local(2026, 3, 8, 9), "spring forward: 23 hours later, still 9:00")
        let fall = local(2026, 10, 31, 21)
        XCTAssertEqual(daily.next(after: fall, now: fall, calendar: ny), local(2026, 11, 1, 21), "fall back: 25 hours later, still 21:00")
        let weekly = Repeat(.every(1, .w))
        XCTAssertEqual(weekly.next(after: local(2026, 3, 2, 9), now: local(2026, 3, 2, 9), calendar: ny), local(2026, 3, 9, 9))
    }

    func testHoursAreFixed() {
        let base = local(2026, 3, 8, 0)
        XCTAssertEqual(Repeat(.every(6, .h)).next(after: base, now: base, calendar: ny), base.addingTimeInterval(6 * 3600), "6 real hours over the DST change")
    }

    func testNonexistentTimeDoesNotDrift() {
        // 2:30 does not exist on 2026-03-08: that day's slot moves, the next day's is 2:30 again.
        let base = local(2026, 3, 7, 2, 30)
        let moved = daily.next(after: base, now: base, calendar: ny)!
        XCTAssertNotEqual(ny.component(.hour, from: moved), 2)
        XCTAssertEqual(daily.next(after: base, now: moved, calendar: ny), local(2026, 3, 9, 2, 30))
    }

    func testLongSleepSkipsToTheNextFutureSlot() {
        let base = local(2026, 3, 1, 9)
        XCTAssertEqual(daily.next(after: base, now: local(2026, 3, 20, 10), calendar: ny), local(2026, 3, 21, 9), "one slot, not 20")
        XCTAssertEqual(daily.next(after: base, now: local(2026, 3, 20, 8), calendar: ny), local(2026, 3, 20, 9))
        XCTAssertEqual(daily.next(after: base, now: local(2026, 3, 20, 9), calendar: ny), local(2026, 3, 21, 9), "strictly after now")
        let hourly = Repeat(.every(1, .h))
        XCTAssertEqual(hourly.next(after: base, now: base.addingTimeInterval(366 * 86_400 + 1), calendar: ny), base.addingTimeInterval(366 * 86_400 + 3600))
        XCTAssertEqual(daily.next(after: base, now: local(2026, 2, 1, 9), calendar: ny), local(2026, 3, 2, 9), "now before the base: one step after it")
    }

    // MARK: Series

    func repeating(due: Date) -> Reminder {
        var r = reminder(due: due, action: .resume, cwd: "/tmp")
        (r.sessionID, r.prompt, r.auto, r.closeWhenDone, r.repeating) = (sessionA, "Run the digest.", true, true, daily)
        return r
    }

    func testDoneSchedulesTheNextFromThePlannedTime() throws {
        let due = local(2026, 3, 7, 9)
        var list = [repeating(due: due)]
        // Launched (done) 40 minutes late: the next is tomorrow 9:00, not 9:40.
        list[0] = try list[0].launched(sessionID: nil, now: due.addingTimeInterval(2400), automatic: true).get()
        Reminder.followSeries(&list, now: due.addingTimeInterval(2400), calendar: ny)
        XCTAssertEqual(list.count, 2)
        XCTAssertNil(list[0].repeating, "the closed one stops repeating: Reopen can't fork the series")
        let next = list[1]
        XCTAssertNotEqual(next.id, list[0].id)
        XCTAssertEqual(next.dueAt, local(2026, 3, 8, 9))
        XCTAssertEqual(next.status, .scheduled)
        XCTAssertEqual(next.repeating, daily)
        XCTAssertEqual([next.sessionID, next.prompt], [sessionA, "Run the digest."])
        XCTAssertTrue(next.auto && next.closeWhenDone)
        XCTAssertNil(next.launchedAt)
        XCTAssertNil(next.automaticRunAt)
        Reminder.followSeries(&list, now: due.addingTimeInterval(2500), calendar: ny)
        XCTAssertEqual(list.count, 2, "once")
        // The agent's own done on the launched one changes nothing in the series.
        list[0] = try list[0].markedDone(by: "agent", note: "ok", now: due.addingTimeInterval(3000)).get()
        Reminder.followSeries(&list, now: due.addingTimeInterval(3000), calendar: ny)
        XCTAssertEqual(list.count, 2)
    }

    func testDoneAfterASleepSkipsMissedSlots() throws {
        var list = [repeating(due: local(2026, 3, 1, 9))]
        let woke = local(2026, 3, 5, 12)
        list[0] = try list[0].closed(.done, by: "user", now: woke).get()
        Reminder.followSeries(&list, now: woke, calendar: ny)
        XCTAssertEqual(list.map(\.dueAt), [local(2026, 3, 1, 9), local(2026, 3, 6, 9)])
    }

    func testExpiredContinuesDismissedEnds() throws {
        let due = local(2026, 3, 7, 9)
        var expired = [repeating(due: due)]
        expired[0] = try expired[0].closed(.expired, by: "rule", now: due).get()
        Reminder.followSeries(&expired, now: due, calendar: ny)
        XCTAssertEqual(expired.count, 2)

        var dismissed = [repeating(due: due)]
        dismissed[0] = try dismissed[0].closed(.dismissed, by: "user", now: due).get()
        Reminder.followSeries(&dismissed, now: due, calendar: ny)
        XCTAssertEqual(dismissed.count, 1, "dismiss ends the series")
    }

    func testStillOpenMovesToTheLatestSlotOnce() {
        // The run failed (or nobody clicked): handled, still scheduled. Three days later the app wakes.
        let due = local(2026, 3, 1, 21)
        var list = [repeating(due: due)]
        list[0].handledAt = due
        list[0].seenAt = due.addingTimeInterval(60)
        XCTAssertFalse(list[0].needsRoll(now: local(2026, 3, 2, 20, 59), calendar: ny))
        let woke = local(2026, 3, 4, 8)
        XCTAssertTrue(list[0].needsRoll(now: woke, calendar: ny))
        let pass = Reminder.handleDue(&list, now: woke, allowed: true, calendar: ny)
        XCTAssertEqual(pass.runs, [list[0].id], "one run")
        XCTAssertEqual(list[0].dueAt, local(2026, 3, 3, 21), "the latest slot not after now")
        XCTAssertEqual(list[0].handledAt, woke)
        XCTAssertNil(list[0].seenAt, "a new fire")
        XCTAssertEqual(Reminder.handleDue(&list, now: woke.addingTimeInterval(60), allowed: true, calendar: ny).runs, [], "no second run")
    }

    func testSnoozedOccurrenceIsNotMoved() throws {
        let due = local(2026, 3, 1, 21)
        var r = repeating(due: due)
        r = try r.snoozed(until: local(2026, 3, 3, 9), now: due.addingTimeInterval(60)).get()
        XCTAssertFalse(r.needsRoll(now: local(2026, 3, 2, 22), calendar: ny), "snoozed past the next slot: the snooze wins")
    }

    func testFileRoundTripAndBadValue() throws {
        var r = repeating(due: t0)
        r.repeating = Repeat(.every(12, .h), until: t0.addingTimeInterval(86_400), left: 3)
        let data = try ReminderStore.encoder.encode(ReminderFile(reminders: [r]))
        XCTAssertEqual(try ReminderStore.decoder.decode(ReminderFile.self, from: data).reminders.first?.repeating, r.repeating)
        var c = r
        c.repeating = Repeat(.cron(try Cron("0 9 * * 1-5")))
        let cronData = try ReminderStore.encoder.encode(ReminderFile(reminders: [c]))
        XCTAssertEqual(try ReminderStore.decoder.decode(ReminderFile.self, from: cronData).reminders.first?.repeating, c.repeating)
        let badCron = String(decoding: cronData, as: UTF8.self).replacingOccurrences(of: "0 9 * * 1-5", with: "0 25 * * *")
        XCTAssertNil(try ReminderStore.decoder.decode(ReminderFile.self, from: Data(badCron.utf8)).reminders.first?.repeating)
        let bad = String(decoding: data, as: UTF8.self).replacingOccurrences(of: #""count" : 12"#, with: #""count" : 0"#)
        XCTAssertNotEqual(bad, String(decoding: data, as: UTF8.self))
        let read = try ReminderStore.decoder.decode(ReminderFile.self, from: Data(bad.utf8))
        XCTAssertEqual(read.reminders.count, 1, "the reminder stays")
        XCTAssertNil(read.reminders[0].repeating, "a bad repeat is dropped")
    }

    // MARK: CLI

    func cli(_ store: ReminderStore, _ args: String..., now: Date = t0) -> (output: String, error: String, status: Int32) {
        CLI.run(args, store: store, env: ["HOME": NSTemporaryDirectory(), "PWD": "/tmp"], now: now)
    }

    func testCLIAddEditDoneDismiss() throws {
        let store = ReminderStore(url: nil)
        let added = cli(store, "add", "--title", "Digest", "--every", "12h", "--json")
        XCTAssertEqual(added.status, 0, added.error)
        let r = store.load().reminders[0]
        XCTAssertEqual(r.repeating, Repeat(.every(12, .h)))
        XCTAssertEqual(r.dueAt, t0.addingTimeInterval(12 * 3600), "--every alone: one step from now")
        XCTAssertTrue(added.output.contains(#""repeat_every" : "12h""#), added.output)
        XCTAssertTrue(cli(store, "list").output.contains("[every 12 hours] Digest"))
        XCTAssertTrue(cli(store, "show", r.id).output.contains("repeats: every 12 hours"))

        XCTAssertEqual(cli(store, "done", r.id).status, 0)
        let after = store.load().reminders
        XCTAssertEqual(after.count, 2)
        XCTAssertEqual(after[1].dueAt, r.dueAt.addingTimeInterval(12 * 3600), "done early: the next slot after the planned one")

        XCTAssertEqual(cli(store, "dismiss", after[1].id).status, 0)
        XCTAssertEqual(store.load().reminders.count, 2, "dismiss: no next one")

        XCTAssertEqual(cli(store, "add", "--title", "x", "--in", "1h").status, 0)
        let plain = store.load().reminders[2].id
        XCTAssertEqual(cli(store, "edit", plain, "--every", "1d").status, 0)
        XCTAssertEqual(store.load().reminders[2].repeating, daily)
        XCTAssertEqual(store.load().reminders[2].dueAt, t0.addingTimeInterval(3600), "edit --every keeps the time")
        XCTAssertEqual(cli(store, "edit", plain, "--no-repeat").status, 0)
        XCTAssertNil(store.load().reminders[2].repeating)
    }

    func testCLIRefusals() {
        let store = ReminderStore(url: nil)
        XCTAssertEqual(cli(store, "add", "--title", "x", "--every", "1m").status, 2)
        XCTAssertEqual(cli(store, "add", "--title", "x", "--every", "0d").status, 2)
        XCTAssertEqual(cli(store, "add", "--title", "x").status, 2, "still needs a time or a repeat")
        XCTAssertEqual(cli(store, "add", "--title", "x", "--in", "1h").status, 0)
        let id = store.load().reminders[0].id
        XCTAssertEqual(cli(store, "edit", id, "--every", "1d", "--no-repeat").status, 2)
        XCTAssertEqual(cli(store, "edit", id, "--every", "1d", "--cron", "@daily").status, 2)
        XCTAssertEqual(cli(store, "edit", id, "--until", "2099-01-01").status, 2, "--until needs a repeat")
        XCTAssertEqual(cli(store, "add", "--title", "x", "--cron", "0 0 30 2 *").status, 2, "never matches")
        XCTAssertEqual(cli(store, "add", "--title", "x", "--cron", "0 9 * *").status, 2, "4 fields")
        XCTAssertEqual(cli(store, "add", "--title", "x", "--every", "1d", "--times", "0").status, 2)
        XCTAssertEqual(cli(store, "add", "--title", "x", "--in", "1h", "--from", "10:00").status, 2, "one start")
        XCTAssertEqual(cli(store, "add", "--title", "x", "--no-repeat", "--in", "1h").status, 2, "--no-repeat is edit only")
    }

    // MARK: Cron and limits

    func testCronFields() throws {
        let weekdays9 = try Cron("0 9 * * 1-5")
        // 2026-03-06 is a Friday.
        XCTAssertEqual(weekdays9.next(after: local(2026, 3, 6, 9), calendar: ny), local(2026, 3, 9, 9), "Friday 9:00 → Monday")
        XCTAssertEqual(weekdays9.next(after: local(2026, 3, 6, 8, 59), calendar: ny), local(2026, 3, 6, 9))
        XCTAssertEqual(try Cron("*/15 * * * *").next(after: local(2026, 3, 6, 9, 1), calendar: ny), local(2026, 3, 6, 9, 15))
        XCTAssertEqual(try Cron("30 8,20 * * *").next(after: local(2026, 3, 6, 9), calendar: ny), local(2026, 3, 6, 20, 30))
        XCTAssertEqual(try Cron("0 0 1 jan,jul *").next(after: local(2026, 3, 6, 9), calendar: ny), local(2026, 7, 1, 0))
        XCTAssertEqual(try Cron("0 12 * * sun").next(after: local(2026, 3, 6, 9), calendar: ny), local(2026, 3, 8, 12))
        XCTAssertEqual(try Cron("0 12 * * 7").next(after: local(2026, 3, 6, 9), calendar: ny), local(2026, 3, 8, 12), "7 = Sunday")
        XCTAssertEqual(try Cron("@daily").next(after: local(2026, 3, 6, 9), calendar: ny), local(2026, 3, 7, 0))
        XCTAssertEqual(try Cron("0 0 */2 * *").next(after: local(2026, 3, 1, 1), calendar: ny), local(2026, 3, 3, 0), "a * field only narrows")
        // Day 13 OR a Friday, as cron does when both are set: Friday 2026-03-06 comes before the 13th.
        XCTAssertEqual(try Cron("0 0 13 * 5").next(after: local(2026, 3, 1, 1), calendar: ny), local(2026, 3, 6, 0))
        XCTAssertEqual(try Cron("0 0 29 2 *").next(after: local(2026, 3, 1, 0), calendar: ny), local(2028, 2, 29, 0), "leap day")
        XCTAssertNil(try Cron("0 0 30 2 *").next(after: local(2026, 3, 1, 0), calendar: ny))
        for bad in ["", "* * * *", "60 * * * *", "* 24 * * *", "* * 0 * *", "* * * 13 *", "* * * * 8", "*/0 * * * *", "5-1 * * * *", "x * * * *", "@often"] {
            XCTAssertThrowsError(try Cron(bad), bad)
        }
    }

    func testCronSkipsTheDSTGap() throws {
        // 2:30 does not exist on 2026-03-08 (New York): that day has no fire.
        XCTAssertEqual(try Cron("30 2 * * *").next(after: local(2026, 3, 7, 3), calendar: ny), local(2026, 3, 9, 2, 30))
    }

    func testCronSeriesAndLatest() throws {
        var series = Repeat(.cron(try Cron("0 9,21 * * *")))
        XCTAssertEqual(series.next(after: local(2026, 3, 6, 9), now: local(2026, 3, 6, 12), calendar: ny), local(2026, 3, 6, 21))
        XCTAssertEqual(series.latest(after: local(2026, 3, 1, 21), notAfter: local(2026, 3, 6, 12), calendar: ny), local(2026, 3, 6, 9))
        series.until = local(2026, 3, 4, 0)
        XCTAssertEqual(series.latest(after: local(2026, 3, 1, 21), notAfter: local(2026, 3, 6, 12), calendar: ny), local(2026, 3, 3, 21), "not past --until")
        XCTAssertNil(series.next(after: local(2026, 3, 3, 21), now: local(2026, 3, 3, 21), calendar: ny), "the series ended")
    }

    func testTimesAndUntilEndTheSeries() throws {
        let due = local(2026, 3, 7, 9)
        var list = [repeating(due: due)]
        list[0].repeating?.left = 1  // --times 2: this one and one more
        list[0] = try list[0].closed(.done, by: "user", now: due).get()
        Reminder.followSeries(&list, now: due, calendar: ny)
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list[1].repeating?.left, 0)
        list[1] = try list[1].closed(.done, by: "user", now: list[1].dueAt).get()
        Reminder.followSeries(&list, now: list[1].dueAt, calendar: ny)
        XCTAssertEqual(list.count, 2, "--times used up")

        var ending = [repeating(due: due)]
        ending[0].repeating?.until = local(2026, 3, 8, 8)
        ending[0] = try ending[0].closed(.done, by: "user", now: due).get()
        Reminder.followSeries(&ending, now: due, calendar: ny)
        XCTAssertEqual(ending.count, 1, "the next slot is after --until")
    }

    func testCLICronStartAndEnd() throws {
        let store = ReminderStore(url: nil)
        // A start on a match counts: --from on the minute of the first match.
        let start = t0.addingTimeInterval(86_400 - t0.timeIntervalSince1970.truncatingRemainder(dividingBy: 3600))  // a whole hour, a day on
        let iso = ISO8601DateFormatter().string(from: start)
        let added = cli(store, "add", "--title", "Hourly", "--cron", "0 * * * *", "--from", iso, "--times", "3", "--until", "2099-01-01")
        XCTAssertEqual(added.status, 0, added.error)
        let r = store.load().reminders[0]
        XCTAssertEqual(r.dueAt, start)
        XCTAssertEqual(r.repeating?.left, 2)
        XCTAssertEqual(r.repeating?.cronText, "0 * * * *")
        XCTAssertTrue(cli(store, "show", r.id).output.contains("repeats: cron 0 * * * *, until"), cli(store, "show", r.id).output)
        XCTAssertTrue(cli(store, "show", r.id, "--json").output.contains(#""repeat_left" : 2"#))
        XCTAssertEqual(cli(store, "add", "--title", "x", "--cron", "@hourly", "--until", ISO8601DateFormatter().string(from: t0.addingTimeInterval(600))).status, 2,
                       "first one after --until")
    }

    // MARK: Review fixes

    func testSnoozePastASlotKeepsItsTime() throws {
        let due = local(2026, 3, 1, 21)
        var r = repeating(due: due)
        r.handledAt = due
        r = try r.snoozed(until: local(2026, 3, 2, 22), now: due.addingTimeInterval(60)).get()
        let at = local(2026, 3, 2, 22, 1)
        XCTAssertFalse(r.needsRoll(now: at, calendar: ny), "the snooze fires as set, not rolled back to 3-2 21:00")
        XCTAssertTrue(r.needsRoll(now: local(2026, 3, 3, 21), calendar: ny), "the next slot after the snooze still comes")
    }

    func testCronLatestSearchesBackward() throws {
        let series = Repeat(.cron(try Cron("*/5 * * * *")))
        // A month asleep on a 5-minute cron: one answer, no walk.
        let base = local(2026, 3, 1, 0), woke = local(2026, 4, 1, 10, 7)
        XCTAssertEqual(series.latest(after: base, notAfter: woke, calendar: ny), local(2026, 4, 1, 10, 5))
        XCTAssertNil(series.latest(after: woke, notAfter: woke.addingTimeInterval(60), calendar: ny))
    }

    func testDateOnlyUntilAndFrom() throws {
        let store = ReminderStore(url: nil)
        XCTAssertEqual(cli(store, "add", "--title", "x", "--every", "1d", "--until", "2099-01-31").status, 0)
        let until = try XCTUnwrap(store.load().reminders[0].repeating?.until)
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: until)
        XCTAssertEqual([parts.year, parts.month, parts.day, parts.hour, parts.minute], [2099, 1, 31, 23, 59], "a date alone ends at the end of that day")
        XCTAssertEqual(cli(store, "add", "--title", "y", "--cron", "0 * * * *", "--from", "2099-01-31").status, 0)
        let due = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: store.load().reminders[1].dueAt)
        XCTAssertEqual([due.year, due.month, due.day, due.hour, due.minute], [2099, 1, 31, 0, 0], "a date alone starts at the start of that day")
    }

    /// A mark of a later fire (an undone snooze) uses up one of the times, not one at each slot.
    func testALaterRunMarkCountsOnce() throws {
        var r = reminder()
        r.dueAt = t0
        r.repeating = Repeat(.every(1, .h), left: 2)
        var runs = RunRecord(), snoozed = r
        snoozed.snoozedUntil = t0.addingTimeInterval(5400)
        runs.begin(snoozed, by: .user, result: .ran, at: t0)
        r.roll(now: t0.addingTimeInterval(3600), calendar: .current, runs: runs)
        XCTAssertEqual(r.repeating?.left, 1)
        r.roll(now: t0.addingTimeInterval(7200), calendar: .current)
        XCTAssertEqual(r.repeating?.left, 1)
        XCTAssertEqual(r.dueAt, t0.addingTimeInterval(7200))
    }

    /// Slept through, a time that had its run uses up one of the `--times`, as it does for a Mac that was awake.
    func testATimeThatRanCountsWhenSleptThrough() {
        var r = reminder()
        (r.dueAt, r.repeating) = (t0, Repeat(.every(1, .h), left: 0))
        var awake = r, asleep = r, ran = r, runs = RunRecord()
        ran.dueAt = t0.addingTimeInterval(3600)
        runs.begin(ran, by: .user, result: .ran, at: t0)
        awake.roll(now: t0.addingTimeInterval(3600), calendar: .current, runs: runs)
        awake.roll(now: t0.addingTimeInterval(7200), calendar: .current, runs: runs)
        asleep.roll(now: t0.addingTimeInterval(7200), calendar: .current, runs: runs)
        XCTAssertNil(awake.repeating)
        XCTAssertEqual(asleep, awake)
        XCTAssertTrue(runs.isSpent(asleep))
        // One that is not on the schedule does not count.
        r.repeating?.left = 1
        ran.dueAt = t0.addingTimeInterval(5400)
        runs.begin(ran, by: .user, result: .ran, at: t0)
        r.roll(now: t0.addingTimeInterval(7200), calendar: .current, runs: runs)
        XCTAssertEqual(r.repeating?.left, 0)
        XCTAssertEqual(r.dueAt, t0.addingTimeInterval(7200))
        XCTAssertNil(r.handledAt)
    }

    /// The file keeps whole seconds: another fraction is no move, so the handling and the snooze stay.
    func testAnEditWithinTheSameSecondIsNoMove() throws {
        var r = reminder()
        r.dueAt = t0.addingTimeInterval(0.2)
        (r.handledAt, r.snoozedUntil) = (t0, t0.addingTimeInterval(60))
        let edited = try r.edited(now: t0.addingTimeInterval(0.5)) { $0.dueAt = t0.addingTimeInterval(0.9); $0.title = "Edited" }.get()
        r.title = "Edited"
        XCTAssertEqual(edited, r)
        XCTAssertThrowsError(try r.edited(now: t0.addingTimeInterval(1.2)) { $0.dueAt = t0.addingTimeInterval(1.9) }.get())
    }
}
