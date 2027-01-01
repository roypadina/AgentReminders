import AgentRemindersCore
import XCTest
@testable import AgentReminders

/// A planned time that had its run never runs by itself again: after Undo, an edit, a quit or a crash. On a file in a temp
/// folder, with a clock the test moves and a launcher the test answers for.
@MainActor
final class RunOnceTests: XCTestCase {
    private let noon = Date(timeIntervalSince1970: 1_800_000_000)
    private var clock = Date()
    private var folder: URL!
    private var url: URL { folder.appendingPathComponent("reminders.json") }
    private let id = "aaaa0001"

    override func setUpWithError() throws {
        clock = noon
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-reminders-once-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    @MainActor private final class Launcher {
        var started: [Reminder] = []
        var pending: [(id: String, answer: CheckedContinuation<String?, Never>)] = []
        var onStart: (Reminder) -> Void = { _ in }
        var isOver = false
        func run(_ r: Reminder) async -> String? {
            guard !isOver else { return nil }
            started.append(r)
            onStart(r)
            return await withCheckedContinuation { pending.append((r.id, $0)) }
        }
        func answer(_ id: String, _ error: String? = nil) {
            guard let i = pending.lastIndex(where: { $0.id == id }) else { return }
            pending.remove(at: i).answer.resume(returning: error)
        }
        /// The test ends: what a "crash" left behind may end too.
        func end() {
            isOver = true
            for p in pending { p.answer.resume(returning: nil) }
            pending = []
        }
    }

    private func makeStore(_ launcher: Launcher) -> Store {
        let store = Store(file: ReminderStore(url: url, patience: 0.2), mode: .fixture)
        store.fixtureAllowsAutomaticRuns = true
        store.fixtureRun = { await launcher.run($0) }
        store.fixtureHome = folder.path
        store.date = { [unowned self] in clock }
        store.undoManager.groupsByEvent = false
        store.markInterrupted()
        return store
    }

    private func row(_ id: String, due: TimeInterval) -> Reminder {
        var r = Reminder(id: id, title: "Sample", dueAt: noon.addingTimeInterval(due), createdAt: noon.addingTimeInterval(-300), createdBy: "user")
        (r.action, r.cwd, r.prompt, r.auto) = (.new, folder.path, "Check example", true)
        return r
    }

    private func seed(_ rows: [Reminder]) { ReminderStore(url: url).mutate { $0.reminders = rows } }
    private func saved() -> Reminder? { ReminderStore(url: url).load().reminders.first { $0.id == id } }

    private func pass(_ store: Store) async {
        store.tick()
        store.handleDue()
        store.showInterrupted()
        await settled()
    }

    private func settled() async { for _ in 0..<30 { await Task.yield() } }

    private func grouped(_ store: Store, _ body: () -> Void) {
        store.undoManager.beginUndoGrouping()
        body()
        store.undoManager.endUndoGrouping()
    }

    private func edit(_ store: Store, _ body: @escaping (inout Reminder) -> Void) {
        grouped(store) {
            store.change("Edit Reminder") { [id, clock, folder] list in
                guard let i = list.firstIndex(where: { $0.id == id }), case .success(let r) = list[i].edited(now: clock, home: folder!.path, body) else { return }
                list[i] = r
            }
        }
    }

    /// Run Now before its time, then something else, then its time comes: the click was its run.
    func testARunByHandIsTheRunOfItsTime() async throws {
        let moved: (inout Reminder) -> Void = { $0.dueAt = self.noon.addingTimeInterval(600) }
        let scenes: [(name: String, during: (Store) -> Void, after: (Store) -> Void)] = [
            ("delete, undo", { s in self.grouped(s) { s.delete([self.id]) } }, { $0.undoManager.undo() }),
            ("dismiss, undo", { s in self.grouped(s) { s.close([self.id], .dismissed) } }, { $0.undoManager.undo() }),
            ("done, undo", { s in self.grouped(s) { s.close([self.id], .done) } }, { $0.undoManager.undo() }),
            ("move, undo", { self.edit($0, moved) }, { $0.undoManager.undo() }),
            ("move, late undo", { self.edit($0, moved) }, { self.clock = self.noon.addingTimeInterval(130); $0.undoManager.undo() }),
            ("prompt, undo", { self.edit($0) { $0.prompt = "Interim" } }, { $0.undoManager.undo() }),
            ("prompt and back", { self.edit($0) { $0.prompt = "Interim" } }, { self.edit($0) { $0.prompt = "Check example" } }),
            ("prompt", { self.edit($0) { $0.prompt = "Interim" } }, { _ in }),
            ("dismiss, undo at once", { s in self.grouped(s) { s.close([self.id], .dismissed) }; s.undoManager.undo() }, { _ in }),
        ]
        for scene in scenes {
            clock = noon
            seed([row(id, due: 120)])
            let launcher = Launcher(), store = makeStore(launcher)
            let run = try XCTUnwrap(store.run(id), scene.name)
            await settled()
            scene.during(store)
            launcher.answer(id)
            _ = await run.value
            scene.after(store)
            XCTAssertEqual(saved()?.prompt, scene.name == "prompt" ? "Interim" : "Check example", scene.name)
            clock = noon.addingTimeInterval(140)
            await pass(store)
            await pass(store)
            XCTAssertEqual(launcher.started.count, 1, scene.name)
            if scene.name != "dismiss, undo at once" { XCTAssertEqual(store.panelDue.map(\.id), [id], "\(scene.name): a click can run it") }
            launcher.end()
            await settled()
        }
    }

    /// The same for a command, which also counts when it fails.
    func testACommandThatRanIsNotRunAgainAfterUndo() async throws {
        for (exit, deleted) in [(0, false), (23, false), (0, true), (23, true)] {
            clock = noon
            let count = folder.appendingPathComponent("count-\(exit)-\(deleted)")
            var r = row(id, due: 120)
            (r.action, r.command, r.prompt) = (.command, "echo x >> '\(count.path)'; sleep 0.3; exit \(exit)", "")
            seed([r])
            let store = makeStore(Launcher())
            let run = try XCTUnwrap(store.run(id))
            grouped(store) { if deleted { store.delete([id]) } else { store.close([id], .dismissed) } }
            clock = noon.addingTimeInterval(130)  // it is still running then
            _ = await run.value
            store.undoManager.undo()
            XCTAssertEqual(saved()?.status, deleted ? .scheduled : .dismissed, "a run since then: Undo leaves it")
            await pass(store)
            XCTAssertFalse(store.isRunning)
            XCTAssertEqual(try String(contentsOf: count, encoding: .utf8), "x\n")
        }
    }

    /// The app ends during a run by hand that started before its time. Turning automatic runs on meanwhile changes nothing.
    func testARunByHandBeforeACrashIsTheRunOfItsTime() async throws {
        for turnedOn in [false, true] {
            clock = noon
            var r = row(id, due: 120)
            r.auto = !turnedOn
            seed([r])
            let launcher = Launcher(), store = makeStore(launcher)
            XCTAssertNotNil(store.run(id))
            await settled()
            if turnedOn { edit(store) { $0.auto = true } }
            XCTAssertEqual(launcher.started.count, 1)

            let next = Launcher(), after = makeStore(next)
            clock = noon.addingTimeInterval(120)
            await pass(after)
            XCTAssertEqual(next.started.count, 0)
            XCTAssertEqual(after.failures[id]?.message, "Agent Reminders closed before the result was known")
            launcher.end()
            await settled()
        }
    }

    private func at(_ minutes: Double) -> Date { noon.addingTimeInterval(60 * minutes) }
    private func begin(due minutes: Double = 2) -> (Store, Launcher) {
        seed([row(id, due: minutes * 60)])
        let launcher = Launcher()
        return (makeStore(launcher), launcher)
    }
    private func finish(_ launchers: Launcher...) async {
        launchers.forEach { $0.end() }
        await settled()
    }
    private func ended(_ store: Store) async throws {
        for _ in 0..<300 where store.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(store.isRunning)
    }

    // MARK: What did not run still runs

    func testAStartThatFailedAfterUndoDoesNotCount() async throws {
        let (store, launcher) = begin()
        let run = try XCTUnwrap(store.run(id))
        await settled()
        grouped(store) { store.delete([id]) }
        store.undoManager.undo()
        launcher.answer(id, "It did not start")
        _ = await run.value
        clock = at(2)
        await pass(store)
        XCTAssertEqual(launcher.started.count, 2)
        await finish(launcher)
    }

    /// Snoozed while it ran: the snooze asks for one more run, also after Undo and Redo.
    func testASnoozeKeepsItsOwnRun() async {
        for way in ["delete, undo", "undo, redo"] {
            clock = noon
            let (store, launcher) = begin(due: 0)
            await pass(store)
            grouped(store) { store.snooze([id], .hour1) }
            launcher.answer(id)
            await settled()
            if way == "delete, undo" { grouped(store) { store.delete([id]) } }
            store.undoManager.undo()
            if way == "undo, redo" { store.undoManager.redo() }
            XCTAssertEqual(saved()?.fireAt, at(60), way)
            clock = at(60)
            await pass(store)
            XCTAssertEqual(launcher.started.count, 2, way)
            await finish(launcher)
        }
    }

    func testASnoozeDuringARunFromTheHistoryKeepsItsOwnRun() async throws {
        var r = row(id, due: -120)
        r.lateRules = [LateRule(after: 60, then: .remind)]
        seed([r])
        let launcher = Launcher(), store = makeStore(launcher)
        await pass(store)
        let run = try XCTUnwrap(store.run(id, historyDue: String(ReminderNotices.seconds(r.dueAt))))
        await settled()
        ReminderStore(url: url).mutate { [clock] in $0.reminders[0] = try! $0.reminders[0].snoozed(until: clock.addingTimeInterval(60), now: clock).get() }
        clock = at(1)
        await pass(store)
        launcher.answer(id)
        _ = await run.value
        await pass(store)
        XCTAssertEqual(launcher.started.count, 2)
        await finish(launcher)
    }

    /// Undo of a move: the run of the later time is not the run of the earlier one.
    func testARunOfAnotherTimeDoesNotCountAfterUndo() async {
        let (store, launcher) = begin()
        edit(store) { $0.dueAt = self.at(10) }
        XCTAssertNotNil(store.run(id))
        await settled()
        store.undoManager.undo()
        XCTAssertEqual(saved()?.dueAt, at(2))
        XCTAssertNil(saved()?.claim)
        let next = Launcher(), after = makeStore(next)
        clock = at(2)
        await pass(after)
        XCTAssertEqual(next.started.count, 1)
        await finish(launcher, next)
    }

    func testAFailedRunOfAnotherTimeDoesNotCountAfterUndo() async {
        let (store, launcher) = begin()
        edit(store) { $0.dueAt = self.at(5) }
        clock = at(5)
        await pass(store)
        launcher.answer(id, "It did not start")
        await settled()
        store.undoManager.undo()
        XCTAssertNil(saved()?.lastRunFor)
        await pass(store)
        XCTAssertEqual(launcher.started.map(\.dueAt), [at(5)], "its time has passed: a click runs it")
        XCTAssertEqual(store.panelDue.map(\.id), [id])
        await finish(launcher)
    }

    // MARK: Undo and Redo start nothing

    /// Its time passed while it was gone: it comes back for a click. The next time of a repeat runs by itself again.
    func testWhatUndoBringsBackOverdueWaitsForAClick() async {
        for (name, repeats) in [("delete", false), ("dismiss", false), ("move", false), ("new", false), ("delete", true)] {
            clock = noon
            var r = row(id, due: 120)
            if repeats { r.repeating = Repeat(.every(1, .h)) }
            seed(name == "new" ? [] : [r])
            let launcher = Launcher(), store = makeStore(launcher)
            switch name {
            case "delete": grouped(store) { store.delete([id]) }
            case "dismiss": grouped(store) { store.close([id], .dismissed) }
            case "move": edit(store) { $0.dueAt = self.at(600) }
            default: grouped(store) { store.change("New Reminder") { $0.append(r) } }; store.undoManager.undo()
            }
            clock = at(repeats ? 125 : 3)
            await pass(store)
            if name == "new" { store.undoManager.redo() } else { store.undoManager.undo() }
            await pass(store)
            await pass(store)
            XCTAssertEqual(launcher.started.count, 0, name)
            XCTAssertEqual(store.panelDue.map(\.dueAt), [at(repeats ? 122 : 2)], name)
            if repeats {
                clock = at(182)
                await pass(store)
                XCTAssertEqual(launcher.started.map(\.dueAt), [at(182)])
            }
            await finish(launcher)
        }
    }

    /// Back before its time, it runs by itself.
    func testWhatUndoBringsBackInTimeStillRuns() async {
        let (store, launcher) = begin()
        grouped(store) { store.delete([id]) }
        store.undoManager.undo()
        clock = at(2)
        await pass(store)
        XCTAssertEqual(launcher.started.count, 1)
        await finish(launcher)
    }

    // MARK: What ran does not run again

    /// Changed by a command just before the click: nothing starts, and the new time is not marked.
    func testAClickOnWhatWasJustChangedStartsNothing() async {
        let (store, launcher) = begin()
        var moved = row(id, due: 600)
        moved.prompt = "Another prompt"
        seed([moved])
        XCTAssertNil(store.run(id))
        await settled()
        XCTAssertEqual(launcher.started.count, 0)
        XCTAssertNil(saved()?.claim)
    }

    /// Dismissed, run from the history, the dismissal undone, and then the app ends.
    func testARunFromTheHistoryBeforeACrashCountsAfterUndo() async {
        let (store, launcher) = begin()
        grouped(store) { store.close([id], .dismissed) }
        XCTAssertNotNil(store.run(id, historyDue: String(ReminderNotices.seconds(at(2)))))
        await settled()
        store.undoManager.undo()
        XCTAssertEqual(saved()?.status, .scheduled)
        let next = Launcher(), after = makeStore(next)
        clock = at(2)
        await pass(after)
        XCTAssertEqual(next.started.count, 0)
        await finish(launcher, next)
    }

    /// The file is busy when the app starts after a crash: nothing runs before the cut off runs are found.
    func testABusyStartAfterACrashRunsNothingAgain() async {
        let (store, launcher) = begin()
        XCTAssertNotNil(store.run(id))
        await settled()
        clock = at(2)
        let lock = open(folder.appendingPathComponent("reminders.lock").path, O_RDWR)
        defer { close(lock) }
        let next = Launcher(), after = Store(file: ReminderStore(url: url, patience: 0.05), mode: .fixture)
        after.fixtureAllowsAutomaticRuns = true
        after.fixtureRun = { await next.run($0) }
        after.date = { [unowned self] in clock }
        flock(lock, LOCK_EX)
        after.markInterrupted()
        flock(lock, LOCK_UN)
        await pass(after)
        XCTAssertEqual(next.started.count, 0)
        after.markInterrupted()
        await pass(after)
        XCTAssertEqual(after.panelDue.map(\.id), [id])
        await finish(launcher, next)
    }

    func testATimeThatRanStaysRunAfterAMoveAndAfterARoll() async throws {
        let (store, launcher) = begin()
        var run = try XCTUnwrap(store.run(id))
        await settled()
        edit(store) { $0.prompt = "Another prompt" }
        launcher.answer(id)
        _ = await run.value
        edit(store) { $0.dueAt = self.at(10) }
        edit(store) { $0.dueAt = self.at(2) }
        clock = at(2)
        await pass(store)
        XCTAssertEqual(launcher.started.count, 1)

        clock = noon
        var r = row(id, due: 120)
        r.repeating = Repeat(.every(1, .h))
        seed([r])
        let other = Launcher(), series = makeStore(other)
        edit(series) { $0.dueAt = self.at(62) }
        run = try XCTUnwrap(series.run(id))
        await settled()
        series.undoManager.undo()
        other.answer(id)
        _ = await run.value
        clock = at(62)
        await pass(series)
        XCTAssertEqual(other.started.map(\.dueAt), [at(62)])
        await finish(launcher, other)
    }

    /// Changed while it ran: that was still one of its `--times`.
    func testAnEditDuringTheLastTimeAddsNone() async throws {
        for isCommand in [false, true] {
            clock = noon
            let count = folder.appendingPathComponent("count")
            var r = row(id, due: 0)
            r.repeating = Repeat(.every(1, .h), left: 0)
            if isCommand { (r.action, r.command, r.prompt) = (.command, "echo x >> '\(count.path)'; sleep 0.3; exit 23", "") }
            seed([r])
            let launcher = Launcher(), store = makeStore(launcher)
            await pass(store)
            edit(store) { if isCommand { $0.command += " # changed" } else { $0.prompt = "New" } }
            launcher.answer(id)
            try await ended(store)
            XCTAssertEqual(saved()?.status, .scheduled)
            clock = at(60)
            await pass(store)
            try await ended(store)
            if isCommand { XCTAssertEqual(try String(contentsOf: count, encoding: .utf8), "x\n") } else { XCTAssertEqual(launcher.started.count, 1) }
            await finish(launcher)
        }
    }

    /// An hourly repeat with one time, run early and changed during that run, which succeeds.
    private func ranEarly(_ change: @escaping (inout Reminder) -> Void) async throws -> (Store, Launcher) {
        clock = noon
        var r = row(id, due: 3600)
        r.repeating = Repeat(.every(1, .h), left: 0)
        seed([r])
        let launcher = Launcher(), store = makeStore(launcher)
        let run = try XCTUnwrap(store.run(id))
        await settled()
        edit(store, change)
        launcher.answer(id)
        _ = await run.value
        return (store, launcher)
    }

    /// Moved to an earlier time, where the start fails: that time had no run, so the next one comes.
    func testAMovedTimeHasNotUsedUpTheSeries() async throws {
        let (store, launcher) = try await ranEarly { $0.prompt = "Another prompt" }
        edit(store) { $0.dueAt = self.at(30) }
        clock = at(30)
        await pass(store)
        XCTAssertEqual(launcher.started.count, 2)
        launcher.answer(id, "It did not start")
        await settled()
        clock = at(90)
        await pass(store)
        XCTAssertEqual(launcher.started.map(\.dueAt), [at(60), at(30), at(90)])
        await finish(launcher)
    }

    /// Moved during the run and back after it, by the app or by a command: the run was the only time, also after a restart.
    func testATimeMovedBackHasUsedUpTheSeries() async throws {
        for way in ["app", "command", "restart"] {
            var (store, launcher) = try await ranEarly { $0.dueAt = self.at(600) }
            if way == "command" {
                ReminderStore(url: url).mutate { [clock, folder] in $0.reminders[0] = try! $0.reminders[0].edited(now: clock, home: folder!.path) { $0.dueAt = self.at(60) }.get() }
            } else {
                edit(store) { $0.dueAt = self.at(60) }
            }
            if way == "restart" { store = makeStore(launcher) }
            for minutes in [60, 120.0] {
                clock = at(minutes)
                await pass(store)
            }
            XCTAssertEqual(launcher.started.count, 1, way)
            XCTAssertEqual(store.panelDue.map(\.id), [id], way)
            await finish(launcher)
        }
    }

    /// Run early, moved away and back with a restart in between: that time had its run. The app or a command moves it.
    func testATimeThatRanStaysRunAfterARestartAndAMove() async throws {
        for (during, byCommand) in [("prompt", false), ("prompt", true), ("move", false), ("move", true), ("move, crash", false), ("move, crash", true)] {
            let name = "\(during) byCommand=\(byCommand)"
            clock = noon
            seed([row(id, due: 600)])
            let launcher = Launcher(), store = makeStore(launcher)
            let run = try XCTUnwrap(store.run(id))
            await settled()
            func move(_ store: Store, _ minutes: Double) {
                let body: (inout Reminder) -> Void = { $0.dueAt = self.at(minutes) }
                guard byCommand else { return edit(store, body) }
                ReminderStore(url: url).mutate { [clock, folder] in $0.reminders[0] = try! $0.reminders[0].edited(now: clock, home: folder!.path, body).get() }
                store.tick()
            }
            if during == "prompt" { edit(store) { $0.prompt = "Another prompt" } } else { move(store, 20) }
            if during != "move, crash" {
                launcher.answer(id)
                _ = await run.value
            }
            let next = Launcher(), after = makeStore(next)
            if during == "prompt" { move(after, 20) }
            let again = makeStore(next)
            move(again, 10)
            clock = at(10)
            await pass(again)
            XCTAssertEqual(next.started.count, 0, name)
            XCTAssertEqual(again.panelDue.map(\.id), [id], name)
            await finish(launcher, next)
        }
    }

    /// The same when its repeat comes to that time: by a roll, or as the next one in the series.
    func testARepeatComesToATimeThatRan() async throws {
        for closes in [false, true] {
            clock = noon
            var r = row(id, due: 120)
            r.repeating = Repeat(.every(1, .h))
            seed([r])
            let launcher = Launcher(), store = makeStore(launcher)
            edit(store) { $0.dueAt = self.at(62) }
            let run = try XCTUnwrap(store.run(id))
            await settled()
            edit(store) { $0.dueAt = self.at(2); $0.auto = closes }
            launcher.answer(id)
            _ = await run.value
            let next = Launcher(), after = makeStore(next)
            clock = at(2)
            await pass(after)
            if closes { next.answer(id); await settled() } else { edit(after) { $0.auto = true } }
            let before = next.started.count
            clock = at(62)
            await pass(after)
            XCTAssertEqual(next.started.count, before, "closes=\(closes)")
            XCTAssertEqual(after.panelDue.map(\.dueAt), [at(62)], "closes=\(closes)")
            clock = at(122)
            await pass(after)
            XCTAssertEqual(next.started.last?.dueAt, at(122), "closes=\(closes)")
            await finish(launcher, next)
        }
    }

    /// Edited and deleted while it ran, and undone after its time: the edited one has not run, and only a click starts it.
    func testUndoOfADeleteDuringARunStartsNothing() async throws {
        for error in [nil, "It did not start"] {
            clock = noon
            let (store, launcher) = begin()
            let run = try XCTUnwrap(store.run(id))
            await settled()
            edit(store) { $0.prompt = "Another prompt" }
            grouped(store) { store.delete([id]) }
            clock = at(3)
            await pass(store)
            store.undoManager.undo()
            launcher.answer(id, error)
            _ = await run.value
            await pass(store)
            XCTAssertEqual(launcher.started.count, 1, error ?? "ran")
            XCTAssertEqual(store.panelDue.map(\.prompt), ["Another prompt"], error ?? "ran")
            await finish(launcher)
        }
    }

    /// Edited, run just before its time, and the edit undone just after it: what comes back has not run either.
    func testUndoOfAnEditDuringARunStartsNothing() async throws {
        let (store, launcher) = begin()
        edit(store) { $0.prompt = "Another prompt" }
        let run = try XCTUnwrap(store.run(id))
        await settled()
        clock = at(3)
        await pass(store)
        store.undoManager.undo()
        launcher.answer(id, "It did not start")
        _ = await run.value
        await pass(store)
        XCTAssertEqual(launcher.started.map(\.prompt), ["Another prompt"])
        XCTAssertEqual(store.panelDue.map(\.prompt), ["Check example"])
        await finish(launcher)
    }

    /// The move is undone while the later time runs: that one is remembered too.
    func testUndoOfAMoveRemembersTheTimeThatRuns() async throws {
        let (store, launcher) = begin()
        edit(store) { $0.dueAt = self.at(10) }
        let run = try XCTUnwrap(store.run(id))
        await settled()
        store.undoManager.undo()
        XCTAssertEqual(saved()?.dueAt, at(2))
        launcher.answer(id)
        _ = await run.value
        let after = makeStore(launcher)
        edit(after) { $0.dueAt = self.at(10) }
        clock = at(10)
        await pass(after)
        XCTAssertEqual(launcher.started.map(\.dueAt), [at(10)])
        await finish(launcher)
    }

    /// It waits for its turn while its repeat comes to a time that had its run.
    func testAWaitingRepeatComesToATimeThatRan() async throws {
        var r = row(id, due: 180)
        r.repeating = Repeat(.cron(try Cron("* * * * *")))
        seed([r, row("bbbb0002", due: 119)])
        let launcher = Launcher(), store = makeStore(launcher)
        let run = try XCTUnwrap(store.run(id))
        await settled()
        edit(store) { $0.dueAt = self.at(2) }
        launcher.answer(id)
        _ = await run.value
        let after = makeStore(launcher)
        clock = at(2)
        await pass(after)
        XCTAssertTrue(after.isWaitingForItsTurn(id))
        clock = at(3)
        launcher.answer("bbbb0002")
        await settled()
        XCTAssertEqual(launcher.started.filter { $0.id == id }.map(\.dueAt), [at(3)])
        XCTAssertEqual(after.panelDue.map(\.id), [id])
        await finish(launcher)
    }

    /// Brought back to a late rule that only reminds, while another run goes on: the next rule does not start it.
    func testUndoDuringARunKeepsItsLateRule() async throws {
        var r = row(id, due: 120)
        r.lateRules = [LateRule(after: 60, then: .remind), LateRule(after: 120, then: .run)]
        seed([r])
        let launcher = Launcher(), store = makeStore(launcher)
        edit(store) { $0.dueAt = self.at(10) }
        clock = at(4).addingTimeInterval(-2)
        let run = try XCTUnwrap(store.run(id))
        await settled()
        store.undoManager.undo()
        await pass(store)
        clock = at(4)
        launcher.answer(id)
        _ = await run.value
        await pass(store)
        XCTAssertEqual(launcher.started.map(\.dueAt), [at(10)])
        XCTAssertEqual(store.panelDue.map(\.dueAt), [at(2)])
        await finish(launcher)
    }

    /// Run early, done, and reopened before its time, also after a restart.
    func testAReopenedReminderHadItsRun() async throws {
        let (store, launcher) = begin()
        let run = try XCTUnwrap(store.run(id))
        await settled()
        launcher.answer(id)
        _ = await run.value
        XCTAssertEqual(saved()?.status, .done)
        let after = makeStore(launcher)
        grouped(after) { after.reopen([id]) }
        clock = at(2)
        await pass(after)
        XCTAssertEqual(launcher.started.count, 1)
        XCTAssertEqual(after.panelDue.map(\.id), [id])
        await finish(launcher)
    }

    /// The edit is undone during the run of the last time, and the next slot has come: no run is added.
    func testUndoDuringTheLastTimeAddsNone() async throws {
        var r = row(id, due: 120)
        r.repeating = Repeat(.cron(try Cron("* * * * *")), left: 0)
        seed([r])
        let launcher = Launcher(), store = makeStore(launcher)
        edit(store) { $0.prompt = "Second" }
        clock = at(3).addingTimeInterval(-2)
        await pass(store)
        XCTAssertEqual(launcher.started.map(\.prompt), ["Second"])
        clock = at(3)
        store.undoManager.undo()
        launcher.answer(id)
        try await ended(store)
        for minutes in [3, 4.0] {
            clock = at(minutes)
            await pass(store)
        }
        XCTAssertEqual(launcher.started.count, 1)
        XCTAssertEqual(store.panelDue.map(\.prompt), ["Check example"])
        await finish(launcher)
    }

    /// A time that had its run takes none of the places of a catch-up.
    func testATimeThatRanTakesNoPlace() async throws {
        let others = (1...Reminder.automaticRunsPerPass).map { row("bbbb000\($0)", due: 130) }
        seed([row(id, due: 120)] + others)
        let launcher = Launcher(), store = makeStore(launcher)
        let run = try XCTUnwrap(store.run(id))
        await settled()
        edit(store) { $0.prompt = "Another prompt" }
        launcher.answer(id)
        _ = await run.value
        ReminderStore(url: url).mutate { [clock, folder] in
            for minutes in [10, 2.0] { $0.reminders[0] = try! $0.reminders[0].edited(now: clock, home: folder!.path) { $0.dueAt = self.at(minutes) }.get() }
        }
        clock = at(3)
        await pass(store)
        XCTAssertEqual(store.skippedAutomatic, [])
        XCTAssertEqual(store.runningAutomatically, Set(others.map(\.id)))
        await finish(launcher)
    }

    /// A second, failed run by hand before the time does not take the first one back.
    func testAFailedSecondRunKeepsTheFirst() async throws {
        let count = folder.appendingPathComponent("count"), fail = folder.appendingPathComponent("fail")
        var r = row(id, due: 3600)
        r.repeating = Repeat(.every(1, .h), left: 0)
        (r.action, r.command, r.prompt) = (.command, "echo x >> '\(count.path)'; sleep 0.3; [ ! -e '\(fail.path)' ]", "")
        seed([r])
        let store = makeStore(Launcher())
        var run = try XCTUnwrap(store.run(id))
        edit(store) { $0.command += " # changed" }
        _ = await run.value
        XCTAssertEqual(saved()?.status, .scheduled)
        try Data().write(to: fail)
        run = try XCTUnwrap(store.run(id))
        _ = await run.value
        for minutes in [60, 120.0] {
            clock = at(minutes)
            await pass(store)
            try await ended(store)
        }
        XCTAssertEqual(try String(contentsOf: count, encoding: .utf8), "x\nx\n")
    }

    /// Moved while it ran, and the move undone: that was its only time.
    func testUndoOfAMoveAddsNoTime() async throws {
        var r = row(id, due: 120)
        r.repeating = Repeat(.every(1, .h), left: 0)
        seed([r])
        let launcher = Launcher(), store = makeStore(launcher)
        let run = try XCTUnwrap(store.run(id))
        await settled()
        edit(store) { $0.dueAt = self.at(10) }
        launcher.answer(id)
        _ = await run.value
        store.undoManager.undo()
        for minutes in [2, 62.0] {
            clock = at(minutes)
            await pass(store)
        }
        XCTAssertEqual(launcher.started.count, 1)
        await finish(launcher)
    }

    /// Nothing could say that it ran, so it does not start.
    func testARunByHandNeedsAFileItCanWrite() async throws {
        seed([row(id, due: 120)])
        let launcher = Launcher(), store = makeStore(launcher)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        XCTAssertNil(store.run(id))
        await settled()
        XCTAssertEqual(launcher.started.count, 0)
        XCTAssertFalse(store.isRunning)
    }

    /// Whatever happens in between, in any order. `RUN_ONCE_SEEDS`: more orders than the usual, from `RUN_ONCE_FIRST` on.
    func testNoOrderOfActionsRunsAPlannedTimeTwice() async throws {
        struct What: Hashable { var due: Date, prompt: String }
        struct Random: RandomNumberGenerator {  // the same orders on each run
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
        }
        let often = ["run", "run", "run", "move", "move", "prompt", "delete", "dismiss", "done", "undo", "undo", "undo", "undo", "undo", "redo",
                     "end", "end", "end", "fail", "snooze", "wait", "wait", "wait", "wait", "restart", "end other", "auto", "auto", "move back", "move back"]
        let seeds = ProcessInfo.processInfo.environment["RUN_ONCE_SEEDS"].flatMap(UInt64.init) ?? 200
        var byItself = 0
        let first = ProcessInfo.processInfo.environment["RUN_ONCE_FIRST"].flatMap(UInt64.init) ?? 0
        for seed in first..<first + seeds {
            var random = Random(state: seed)
            clock = noon
            self.seed([row(id, due: 60), row("bbbb0002", due: TimeInterval(Int.random(in: 20..<400, using: &random)))])
            let launcher = Launcher()
            var store = makeStore(launcher)
            var story: [String] = [], had: Set<What> = [], wrong: String?
            var now: (what: What, snoozed: Bool)?
            var times: Set<Date> = [noon.addingTimeInterval(60)]
            launcher.onStart = { [id] r in
                guard r.id == id else { return story.append("OTHER") }
                let what = What(due: r.dueAt, prompt: r.prompt), automatic = store.runningAutomatically.contains(id)
                story.append("\(automatic ? "RAN BY ITSELF" : "RAN") \(Int(r.dueAt.timeIntervalSince(self.noon))) \(r.prompt)")
                if automatic { byItself += 1 }
                if automatic, had.contains(what) { wrong = "twice" }
                had.remove(what)  // a click: the user decided
                now = (what, false)
            }
            for step in 0..<40 where wrong == nil {
                let before = byItself
                let action = often.randomElement(using: &random)!
                story.append(action)
                switch action {
                case "run": _ = store.run(id)
                case "move":
                    var due = clock.addingTimeInterval(TimeInterval(Int.random(in: 1..<200, using: &random)))
                    while !times.insert(due).inserted { due.addTimeInterval(1) }  // never the same time twice
                    edit(store) { $0.dueAt = due }
                case "move back":
                    if let due = times.filter({ $0 > clock }).sorted().randomElement(using: &random) { edit(store) { $0.dueAt = due } }
                case "prompt": edit(store) { $0.prompt = "Prompt \(step)" }
                case "auto": edit(store) { $0.auto.toggle() }
                case "delete": grouped(store) { store.delete([id]) }
                case "dismiss": grouped(store) { store.close([id], .dismissed) }
                case "done": grouped(store) { store.close([id], .done) }
                case "undo": if store.undoManager.canUndo { store.undoManager.undo() }
                case "redo": if store.undoManager.canRedo { store.undoManager.redo() }
                case "end", "fail":
                    if action == "end", let now, !now.snoozed { had.insert(now.what) }
                    if now != nil { launcher.answer(id, action == "end" ? nil : "Example failure") }
                    now = nil
                    await settled()  // what waited for this result starts in this step, not in the next one
                case "end other":
                    launcher.answer("bbbb0002")
                    await settled()
                case "snooze":
                    guard store.reminder(id)?.state(now: clock) == .due else { break }
                    let until = clock.addingTimeInterval(TimeInterval(Int.random(in: 10..<90, using: &random)))
                    grouped(store) { store.change("Snooze") { [id, clock] list in
                        if let i = list.firstIndex(where: { $0.id == id }), case .success(let r) = list[i].snoozed(until: until, now: clock) { list[i] = r }
                    } }
                    had = []  // the user asks for it once more
                    now?.snoozed = true
                case "wait": clock.addTimeInterval(TimeInterval(Int.random(in: 1..<90, using: &random)))
                default:  // what ran now never gets an answer, and nobody knows how far it came
                    if let now { had.insert(now.what) }
                    now = nil
                    store = makeStore(launcher)
                    launcher.pending = launcher.pending.map { ("gone", $0.answer) }
                }
                await pass(store)
                if action == "undo" || action == "redo", byItself != before { wrong = "started by Undo" }
            }
            XCTAssertNil(wrong, "seed \(seed): \(story.joined(separator: ", "))")
            launcher.end()
            await settled()
        }
        XCTAssertGreaterThan(byItself, Int(seeds) / 6, "too few automatic runs to say anything")
    }
}
