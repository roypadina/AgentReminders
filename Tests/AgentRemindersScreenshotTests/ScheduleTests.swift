import AgentRemindersCore
import XCTest
@testable import AgentReminders

/// Automatic runs, their queue and their results: on a file in a temp folder, with a clock the test moves and a launcher the
/// test answers for. Nothing is shown and no app starts; commands run only in the temp folder.
@MainActor
final class ScheduleTests: XCTestCase {
    /// Whole seconds: the file keeps no fraction.
    private let noon = Date(timeIntervalSince1970: 1_800_000_000)
    private var clock = Date()
    private var folder: URL!
    private var url: URL { folder.appendingPathComponent("reminders.json") }

    override func setUpWithError() throws {
        clock = noon
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-reminders-schedule-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    /// The launcher: counts, and answers when the test says so.
    @MainActor private final class Launcher {
        var started: [Reminder] = []
        var answers: [String: CheckedContinuation<String?, Never>] = [:]
        var atOnce = false
        func run(_ r: Reminder) async -> String? {
            started.append(r)
            if atOnce { return nil }
            return await withCheckedContinuation { answers[r.id] = $0 }
        }
        func answer(_ id: String, _ error: String? = nil) { answers.removeValue(forKey: id)?.resume(returning: error) }
    }

    private func makeStore(_ reminders: [Reminder]? = nil, _ launcher: Launcher, allowed: Bool = true) -> Store {
        let file = ReminderStore(url: url, patience: 0.2)
        if let reminders {
            file.resetRunRecordForTest()
            file.mutate { $0.reminders = reminders }
        }
        let store = Store(file: file, mode: .fixture)
        store.fixtureAllowsAutomaticRuns = allowed
        store.fixtureRun = { await launcher.run($0) }
        store.fixtureHome = folder.path
        store.date = { [unowned self] in clock }
        return store
    }

    /// Another program changes the file: the command line.
    private func edit(_ body: (inout [Reminder]) -> Void) { ReminderStore(url: url).mutate { body(&$0.reminders) } }
    private var record: RunRecord { ReminderStore(url: url).load().runs }

    private func saved(_ id: String) -> Reminder? { ReminderStore(url: url).load().reminders.first { $0.id == id } }

    private func pass(_ store: Store) {
        store.tick()
        store.handleDue()
        store.showInterrupted()
    }

    private func wait(_ what: String = "", _ condition: () -> Bool) async {
        for _ in 0..<600 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "never happened: \(what)")
    }

    private func session(_ n: Int, due: TimeInterval = 0) -> Reminder {
        var r = Reminder(id: "aaaa000\(n)", title: "Check \(n)", dueAt: noon.addingTimeInterval(due), createdAt: noon.addingTimeInterval(-3600), createdBy: "user")
        (r.action, r.cwd, r.prompt, r.auto) = (.new, folder.path, "Look at the dashboard.", true)
        return r
    }

    private func command(_ n: Int, _ text: String, due: TimeInterval = 0) -> Reminder {
        var r = session(n, due: due)
        (r.action, r.command, r.prompt) = (.command, text, "")
        return r
    }

    private func steps(_ store: Store, _ r: Reminder) -> [NoticeStep] {
        store.history.loadNow().entries.first { $0.id == ReminderNotices.id(r) }?.steps ?? []
    }

    // MARK: The queue

    /// What waits for its turn is decided again when its turn comes.
    func testAWaitingRunIsDecidedAgain() async throws {
        for change in ["off", "expire", "remind", "snooze", "time", "done"] {
            let launcher = Launcher()
            let first = session(1), second = session(2, due: 1)
            clock = noon.addingTimeInterval(1)
            let store = makeStore([first, second], launcher)
            pass(store)
            await wait("the first run") { launcher.started.count == 1 }
            XCTAssertEqual(store.runningAutomatically, [first.id, second.id])
            clock = noon.addingTimeInterval(120)
            switch change {
            case "off": store.fixtureAllowsAutomaticRuns = false
            case "snooze": edit { $0[1] = try! $0[1].snoozed(until: self.clock.addingTimeInterval(600), now: self.clock).get() }
            case "time": edit { $0[1] = try! $0[1].edited(now: self.clock) { $0.dueAt = self.clock.addingTimeInterval(600) }.get() }
            case "done": edit { $0[1] = try! $0[1].closed(.done, by: "agent-x", now: self.clock).get() }
            default: edit { $0[1].lateRules = [LateRule(after: 60, then: change == "expire" ? .expire : .remind)] }
            }
            launcher.answer(first.id)
            await wait("the queue is empty") { !store.isRunning }
            XCTAssertEqual(launcher.started.map(\.id), [first.id], "\(change): the second must not run")
            let r = try XCTUnwrap(saved(second.id))
            XCTAssertEqual(r.status, change == "expire" ? .expired : change == "done" ? .done : .scheduled, change)
            XCTAssertFalse(record.runs.contains { $0.reminder == r.id }, change)
            if change == "expire" { XCTAssertEqual(steps(store, second).last?.code, "expired") }
            if change == "off" { XCTAssertEqual(store.panelDue.map(\.id), [second.id]) }
        }
    }

    /// The clock went back while it waited: it runs when its time comes again.
    func testAClockSetBackKeepsTheRunForItsTime() async {
        let launcher = Launcher()
        let store = makeStore([session(1), session(2)], launcher)
        pass(store)
        await wait("the first run") { launcher.started.count == 1 }
        clock = noon.addingTimeInterval(-3600)
        launcher.answer("aaaa0001")
        await wait("the queue is empty") { !store.isRunning }
        XCTAssertEqual(launcher.started.count, 1)
        clock = noon.addingTimeInterval(5)
        pass(store)
        await wait("the second run") { launcher.started.count == 2 }
        launcher.answer("aaaa0002")
        await wait("its result") { !store.isRunning }
        XCTAssertEqual(saved("aaaa0002")?.status, .done)
    }

    func testAResultWaitsForABusyFile() async throws {
        let launcher = Launcher()
        let store = makeStore([session(1)], launcher)
        pass(store)
        await wait("the run") { launcher.started.count == 1 }
        let lock = open(folder.appendingPathComponent("reminders.lock").path, O_RDWR)
        defer { close(lock) }
        flock(lock, LOCK_EX)
        launcher.answer("aaaa0001")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(store.isRunning)
        XCTAssertNil(store.run("aaaa0001"), "no second run while the result waits")
        flock(lock, LOCK_UN)
        await wait("the result") { !store.isRunning }
        XCTAssertEqual(saved("aaaa0001")?.status, .done)
        XCTAssertEqual(launcher.started.count, 1)
    }

    /// A click while another command holds the file changes nothing and says so; a start then marks the cut-off runs later.
    func testABusyFileRefusesAClickAndDelaysTheStart() throws {
        var r = session(1)
        r.handledAt = noon
        _ = makeStore([r], Launcher())
        ReminderStore(url: url).mutate { $0.runs.begin(r, by: .app, result: .waiting, at: noon) }
        let store = makeStore(nil, Launcher())
        let lock = open(folder.appendingPathComponent("reminders.lock").path, O_RDWR)
        defer { close(lock) }
        flock(lock, LOCK_EX)
        XCTAssertFalse(store.close([r.id], .done))
        XCTAssertEqual(store.fixtureNotes.count, 1)
        XCTAssertFalse(store.undoManager.canUndo)
        store.markInterrupted()
        XCTAssertEqual(store.record.runs.last?.result, .waiting)
        flock(lock, LOCK_UN)
        store.markInterrupted()
        XCTAssertEqual(record.interruption(of: r), .missed)
    }

    func testRecordReplacesARolledWaitingRunAndDropsATurnThatIsOff() async throws {
        let launcher = Launcher()
        let first = session(1, due: -1)
        var roll = session(2)
        roll.repeating = Repeat(.cron(try Cron("* * * * *")))
        let later = session(3)
        let store = makeStore([first, roll, later], launcher)
        pass(store)
        await wait("the first run") { launcher.started.count == 1 }
        let waiting = store.file.load().runs.runs.filter { $0.result == .waiting }
        XCTAssertEqual(Set(waiting.map(\.reminder)), [roll.id, later.id])
        clock = noon.addingTimeInterval(125)
        edit {
            let i = $0.firstIndex { $0.id == later.id }!
            $0[i] = try! $0[i].snoozed(until: self.clock.addingTimeInterval(120), now: self.clock).get()
        }
        launcher.answer(first.id)
        await wait("the rolled turn") { launcher.started.count == 2 }
        let started = store.file.load().runs.runs.filter { $0.reminder == roll.id }
        XCTAssertEqual(started.map(\.due), [noon.addingTimeInterval(120)])
        XCTAssertEqual(started.map(\.result), [.started])
        XCTAssertTrue(Set(waiting.map(\.id)).isDisjoint(with: started.map(\.id)))
        launcher.answer(roll.id)
        await wait("the queue is empty") { !store.isRunning }
        XCTAssertFalse(store.file.load().runs.runs.contains { $0.reminder == later.id })
    }

    // MARK: A quit

    /// A start after a quit in the middle of automatic runs: they say what happened, and only a click runs them.
    func testARestartTellsWhichRunsWereCutOff() async throws {
        let launcher = Launcher()
        let running = session(1), waiting = session(2)
        var click = session(3)
        click.auto = false
        let before = makeStore([running, waiting, click], launcher)
        pass(before)
        await wait("the first run") { launcher.started.count == 1 }

        let after = Launcher()
        clock = noon.addingTimeInterval(60)
        let store = makeStore(nil, after)
        store.markInterrupted()
        pass(store)
        XCTAssertEqual(store.failures[running.id]?.message, "Agent Reminders closed before the result was known")
        XCTAssertEqual(store.failures[waiting.id]?.message, "Agent Reminders closed before this could run")
        XCTAssertEqual(store.failures[waiting.id]?.automatic, true)
        XCTAssertNil(store.failures[click.id])
        XCTAssertEqual(steps(store, waiting).map(\.what), [.runFailed])
        XCTAssertEqual(steps(store, waiting).last.flatMap(ReminderNotices.words), "Agent Reminders closed before it could run")

        // Snoozed and back: still only a click.
        store.snooze([waiting.id], .hour1)
        clock = noon.addingTimeInterval(7200)
        pass(store)
        XCTAssertEqual(after.started.count, 0)
        XCTAssertNotNil(store.failures[waiting.id])
        let run = try XCTUnwrap(store.run(waiting.id))
        await wait("the click's run") { after.started.count == 1 }
        after.answer(waiting.id)
        _ = await run.value
        XCTAssertEqual(saved(waiting.id)?.status, .done)
        XCTAssertNil(record.interruption(of: waiting))

        // A second start tells the history nothing new.
        let again = makeStore(nil, Launcher())
        again.markInterrupted()
        XCTAssertEqual(again.record.interruption(of: running), .unknown)
        XCTAssertEqual(steps(again, running), [])
        launcher.answer(running.id)
        await wait("the first store ends") { !before.isRunning }
    }

    /// The time that was cut off is not run again, but its series goes on.
    func testASeriesGoesOnAfterACutOffRun() async throws {
        var r = session(1)
        r.repeating = Repeat(.every(1, .h))
        r.handledAt = noon
        let launcher = Launcher()
        clock = noon.addingTimeInterval(20)
        _ = makeStore([r], launcher)
        ReminderStore(url: url).mutate { $0.runs.begin(r, by: .app, result: .started, at: noon) }
        let store = makeStore(nil, launcher)
        store.markInterrupted()
        pass(store)
        XCTAssertEqual(launcher.started.count, 0)
        clock = noon.addingTimeInterval(3600)
        pass(store)
        await wait("the next time") { launcher.started.count == 1 }
        XCTAssertEqual(launcher.started.first?.dueAt, noon.addingTimeInterval(3600))
        XCTAssertEqual(store.fixtureNotes, ["An Earlier Run Was Interrupted: Agent Reminders closed before it ended. The next time has come: Check 1"])
        launcher.answer(r.id)
        await wait("its result") { !store.isRunning }
        XCTAssertEqual(steps(store, r).map(\.code), ["unknown", "nextTime"])
    }

    /// A quit ends a running command with everything it started, and the next start says so.
    func testAQuitEndsARunningCommand() async throws {
        let pidFile = folder.appendingPathComponent("child.pid").path
        let r = command(1, "sh -c 'echo $$ > \(pidFile); exec sleep 60' & sleep 60")
        let store = makeStore([r], Launcher())
        pass(store)
        await wait("the command") { (try? String(contentsOfFile: pidFile, encoding: .utf8))?.hasSuffix("\n") == true }
        let child = try XCTUnwrap(Int32(String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertEqual(kill(child, 0), 0)
        store.stopCommands()
        XCTAssertEqual(kill(child, 0), -1, "what the command started has ended too")
        XCTAssertEqual(record.interruption(of: r), .unknown)
        XCTAssertEqual(steps(store, r).last?.code, "unknown")
        let next = makeStore(nil, Launcher())
        next.markInterrupted()
        pass(next)
        XCTAssertEqual(next.failures[r.id]?.message, "Agent Reminders closed before the result was known")
        await wait("the first store ends") { !store.isRunning }
    }

    // MARK: Results

    /// Changed while it started: what it is now has not run, so it stays, and a note tells of the run.
    func testAReminderChangedDuringItsStartStays() async throws {
        let changes: [(String, (inout Reminder) -> Void)] = [
            ("prompt", { $0.prompt = "Something else" }), ("agent", { $0.agent = .codex }), ("command", { $0.action = .command; $0.command = "true" }),
            ("due", { $0.dueAt.addTimeInterval(600) }), ("snooze", { $0.snoozedUntil = $0.dueAt.addingTimeInterval(600) }),
        ]
        for automatic in [false, true] {
            for (name, change) in changes {
                let launcher = Launcher()
                var r = session(1)
                r.auto = automatic
                let store = makeStore([r], launcher)
                pass(store)
                if !automatic { store.presentReminderNotice(r) }  // its pop-up, which a test never opens
                let click = automatic ? nil : store.run(r.id)
                await wait("the start") { launcher.started.count == 1 }
                edit { change(&$0[0]) }
                launcher.answer(r.id)
                _ = await click?.value
                await wait("the result") { !store.isRunning }
                let now = try XCTUnwrap(saved(r.id))
                XCTAssertEqual(now.status, .scheduled, name)
                XCTAssertNil(now.launchedAt, name)
                XCTAssertEqual(record.runs.last?.result, .ran, name)
                XCTAssertEqual(store.fixtureNotes.count, 1, name)
                XCTAssertEqual(steps(store, r).last { $0.what == .runStarted }?.code, "new", name)
                XCTAssertEqual(launcher.started.count, 1, name)
            }
        }
    }

    /// Snoozed while it ran, and back before the run has ended: the snooze brings its own run.
    func testASnoozeThatIsOverBeforeTheRunEndsStillRuns() async {
        let launcher = Launcher()
        let store = makeStore([session(1)], launcher)
        pass(store)
        await wait("the run") { launcher.started.count == 1 }
        edit { $0[0] = try! $0[0].snoozed(until: self.clock.addingTimeInterval(60), now: self.clock).get() }
        clock = noon.addingTimeInterval(90)
        pass(store)
        launcher.answer("aaaa0001")
        await wait("the first result") { !store.isRunning }
        pass(store)
        await wait("the run after the snooze") { launcher.started.count == 2 }
        launcher.answer("aaaa0001")
        await wait("its result") { !store.isRunning }
        XCTAssertEqual(saved("aaaa0001")?.status, .done)
    }

    /// A click just before its time that fails after it was that time's run, also when no tick saw the time come.
    func testAFailedClickAcrossItsTimeIsNotRunAgain() async throws {
        for interrupted in [false, true] {
            let launcher = Launcher()
            let r = session(1, due: interrupted ? 0 : 10)
            clock = noon
            _ = makeStore([r], launcher)
            if interrupted { ReminderStore(url: url).mutate { $0.runs.begin(r, by: .app, result: .unknown, at: noon) } }
            let store = makeStore(nil, launcher)
            store.tick()
            let run = try XCTUnwrap(store.run(r.id))
            await wait("the run") { launcher.started.count == 1 }
            clock = noon.addingTimeInterval(20)
            launcher.answer(r.id, "It did not start")
            _ = await run.value
            pass(store)
            XCTAssertFalse(store.isRunning)
            XCTAssertEqual(launcher.started.count, 1)
            XCTAssertEqual(saved(r.id)?.status, .scheduled)
        }
    }

    /// A repeat that waited past its next time runs once, for the newest one.
    func testARepeatThatWaitedLongRunsOnce() async throws {
        let launcher = Launcher()
        var r = session(2)
        r.repeating = Repeat(.cron(try Cron("* * * * *")), left: 5)
        let store = makeStore([session(1, due: -1), r], launcher)
        pass(store)
        await wait("the first run") { launcher.started.count == 1 }
        clock = noon.addingTimeInterval(125)
        launcher.answer("aaaa0001")
        await wait("its turn") { launcher.started.count == 2 }
        XCTAssertEqual(launcher.started[1].dueAt, noon.addingTimeInterval(120))
        launcher.answer(r.id, "It did not start")
        await wait("the result") { !store.isRunning }
        pass(store)
        XCTAssertEqual(launcher.started.count, 2)
    }

    /// A click on one that waits for its turn starts no second run beside it.
    func testAClickOnAWaitingRunWaitsToo() async {
        let launcher = Launcher()
        let store = makeStore([session(1), session(2)], launcher)
        pass(store)
        await wait("the first run") { launcher.started.count == 1 }
        XCTAssertNil(store.run("aaaa0002"))
        XCTAssertEqual(store.fixtureNotes.count, 1)
        launcher.answer("aaaa0001")
        await wait("its turn") { launcher.started.count == 2 }
        launcher.answer("aaaa0002")
        await wait("the results") { !store.isRunning }
        XCTAssertEqual(launcher.started.count, 2)
    }

    /// Snoozed while it waited, and undone: in time it keeps its turn, after that it waits for a click.
    func testUndoOfASnoozeBringsAWaitingRunBack() async {
        for inTime in [true, false] {
            let launcher = Launcher()
            let store = makeStore([session(1), session(2)], launcher)
            store.undoManager.groupsByEvent = false
            pass(store)
            await wait("the first run") { launcher.started.count == 1 }
            store.undoManager.beginUndoGrouping()
            store.snooze(["aaaa0002"], .hour1)
            store.undoManager.endUndoGrouping()
            if inTime { store.undoManager.undo() }
            launcher.answer("aaaa0001")
            if inTime {
                await wait("the second run") { launcher.started.count == 2 }
                launcher.answer("aaaa0002")
            }
            await wait("the queue is empty") { !store.isRunning }
            if !inTime { store.undoManager.undo() }
            pass(store)
            XCTAssertFalse(store.isRunning)
            XCTAssertEqual(store.panelDue.map(\.id), inTime ? [] : ["aaaa0002"])
        }
    }

    /// The only time of a repeat, run by a click that fails after that time and the next one have passed.
    func testTheLastTimeOfARepeatIsNotRunAgain() async throws {
        let launcher = Launcher()
        var r = command(1, "true", due: 10)
        r.repeating = Repeat(.cron(try Cron("* * * * *")), left: 0)
        r.dueAt = noon.addingTimeInterval(60)
        let gate = folder.appendingPathComponent("gate"), count = folder.appendingPathComponent("count")
        r.command = "echo x >> '\(count.path)'; while [ ! -e '\(gate.path)' ]; do sleep 0.05; done; exit 23"
        let store = makeStore([r], launcher)
        store.tick()
        let run = try XCTUnwrap(store.run(r.id))
        clock = noon.addingTimeInterval(125)
        try Data().write(to: gate)
        _ = await run.value
        pass(store)
        await wait("nothing runs") { !store.isRunning }
        XCTAssertEqual(try String(contentsOf: count, encoding: .utf8), "x\n")
    }

    /// Undo of a new title does not run a reminder again that had its turn meanwhile.
    func testUndoOfATitleStartsNothing() async {
        let launcher = Launcher()
        let store = makeStore([session(1), session(2)], launcher)
        store.undoManager.groupsByEvent = false
        pass(store)
        await wait("the first run") { launcher.started.count == 1 }
        store.undoManager.beginUndoGrouping()
        store.change("Edit Reminder") { $0[1].title = "Another title" }
        store.undoManager.endUndoGrouping()
        launcher.answer("aaaa0001")
        await wait("the second run") { launcher.started.count == 2 }
        launcher.answer("aaaa0002", "It did not start")
        await wait("its result") { !store.isRunning }
        store.undoManager.undo()
        pass(store)
        XCTAssertEqual(saved("aaaa0002")?.title, "Check 2")
        XCTAssertFalse(store.isRunning)
        XCTAssertEqual(launcher.started.count, 2)
    }

    /// Moved to later while it waited: its turn is off, so a click runs it.
    func testAClickRunsOneWhoseTurnIsOff() async throws {
        let launcher = Launcher()
        let store = makeStore([session(1), session(2)], launcher)
        pass(store)
        await wait("the first run") { launcher.started.count == 1 }
        edit { $0[1] = try! $0[1].edited(now: self.clock) { $0.dueAt = self.clock.addingTimeInterval(3600) }.get() }
        store.tick()
        let run = try XCTUnwrap(store.run("aaaa0002"))
        await wait("the click's run") { launcher.started.count == 2 }
        launcher.answer("aaaa0002")
        _ = await run.value
        XCTAssertEqual(saved("aaaa0002")?.status, .done)
        XCTAssertNil(saved("aaaa0002")?.automaticRunAt)
        launcher.answer("aaaa0001")
        await wait("the queue is empty") { !store.isRunning }
        XCTAssertEqual(launcher.started.count, 2)
    }

    /// A new title is no change of what ran.
    func testANewTitleDuringTheStartIsStillDone() async {
        let launcher = Launcher()
        let store = makeStore([session(1)], launcher)
        pass(store)
        await wait("the start") { launcher.started.count == 1 }
        edit { $0[0].title = "Another title" }
        launcher.answer("aaaa0001")
        await wait("the result") { !store.isRunning }
        XCTAssertEqual(saved("aaaa0001")?.status, .done)
        XCTAssertEqual(store.fixtureNotes, [])
    }

    func testSeenDuringTheStartStays() async {
        let launcher = Launcher()
        let store = makeStore([session(1)], launcher)
        pass(store)
        await wait("the start") { launcher.started.count == 1 }
        edit { $0[0] = try! $0[0].markedSeen(by: "agent-x", note: "On it", now: self.clock).get() }
        launcher.answer("aaaa0001")
        await wait("the result") { !store.isRunning }
        XCTAssertEqual(saved("aaaa0001")?.agentPhase, .seen)
        XCTAssertEqual(saved("aaaa0001")?.agentNote, "On it")
    }

    // MARK: Repeats

    /// Longer than its own interval: one run, and the next time is the first one after it ended.
    func testALongRunOfARepeatRunsOnce() async throws {
        for error in [nil, "It did not start"] {
            let launcher = Launcher()
            var r = session(1)
            r.repeating = Repeat(.cron(try Cron("* * * * *")))
            clock = noon
            let store = makeStore([r], launcher)
            pass(store)
            await wait("the run") { launcher.started.count == 1 }
            clock = noon.addingTimeInterval(125)
            pass(store)
            XCTAssertEqual(saved(r.id)?.dueAt, noon, "it stays where it is while it runs")
            launcher.answer(r.id, error)
            await wait("the result") { !store.isRunning }
            XCTAssertEqual(launcher.started.count, 1)
            let list = ReminderStore(url: url).load().reminders
            if error == nil {
                XCTAssertEqual(list.map(\.status), [.done, .scheduled])
                XCTAssertEqual(list[1].dueAt, noon.addingTimeInterval(180))
            } else {
                pass(store)  // its next time has come
                await wait("the next run") { launcher.started.count == 2 }
                XCTAssertEqual(launcher.started[1].dueAt, noon.addingTimeInterval(120))
                launcher.answer(r.id)
                await wait("its result") { !store.isRunning }
            }
        }
    }

    /// A command that failed used one of its `--times`, once, however often a click tries that time again.
    func testAFailedRunCountsAsOneOfItsTimesOnce() async throws {
        let runs = folder.appendingPathComponent("count")
        var r = command(1, "echo x >> '\(runs.path)'; exit 23")
        r.repeating = Repeat(.every(1, .h), left: 1)  // --times 2
        let store = makeStore([r], Launcher())
        func count() -> Int { (try? String(contentsOf: runs, encoding: .utf8))?.split(separator: "\n").count ?? 0 }
        pass(store)
        await wait("the first time") { count() == 1 && !store.isRunning }
        _ = await store.run(r.id)?.value  // a click, the same time
        XCTAssertEqual(count(), 2)
        for hour in 1...3 {
            clock = noon.addingTimeInterval(Double(hour) * 3600)
            pass(store)
            await wait("the result") { !store.isRunning }
        }
        XCTAssertEqual(count(), 3, "twice by itself, once by the click")
        let only = try XCTUnwrap(saved(r.id))
        XCTAssertEqual(only.status, .scheduled, "it stays due, for a click")
        XCTAssertNil(only.repeating)
        XCTAssertEqual(store.failures[r.id]?.message, "The command exited with status 23")
    }

    /// Started by a click just before its time and still running then: it was that time's run.
    func testARunThatCrossesItsTimeIsThatTimesRun() async throws {
        let gate = folder.appendingPathComponent("gate")
        var r = command(1, "echo output; while [ ! -e '\(gate.path)' ]; do sleep 0.05; done; exit 23", due: 10)
        r.repeating = Repeat(.every(1, .h), left: 0)
        let store = makeStore([r], Launcher())
        store.tick()
        let run = try XCTUnwrap(store.run(r.id))
        clock = noon.addingTimeInterval(15)
        pass(store)
        try Data().write(to: gate)
        _ = await run.value
        await wait("the queue is empty") { !store.isRunning }
        let now = try XCTUnwrap(saved(r.id))
        XCTAssertEqual(now.lastRunAt, noon)
        XCTAssertEqual(record.runs.last?.fire, r.dueAt)
        XCTAssertEqual(record.runs.last?.result, .failed)
        let log = folder.appendingPathComponent("runs").appendingPathComponent(try XCTUnwrap(now.lastLogName))
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "output\n")
        clock = noon.addingTimeInterval(3700)
        pass(store)
        XCTAssertFalse(store.isRunning, "that was its only time")
        XCTAssertNil(saved(r.id)?.repeating)
    }
}

extension ReminderStore {
    func resetRunRecordForTest(file: StaticString = #filePath, line: UInt = #line) {
        for url in [url, runRecordURL].compactMap({ $0 }) {
            do { try FileManager.default.removeItem(at: url) }
            catch let error as CocoaError where error.code == .fileNoSuchFile {}
            catch { XCTFail("Could not reset the store: \(error)", file: file, line: line) }
        }
    }
}
