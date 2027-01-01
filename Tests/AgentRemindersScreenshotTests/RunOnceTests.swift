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
            _ = await run.value
            store.undoManager.undo()
            XCTAssertEqual(saved()?.status, deleted ? .scheduled : .dismissed, "a run since then: Undo leaves it")
            clock = noon.addingTimeInterval(130)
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

    /// Whatever happens in between, in any order. `RUN_ONCE_SEEDS`: more orders than the usual.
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
                     "end", "end", "end", "fail", "snooze", "wait", "wait", "wait", "wait", "restart", "end other", "auto", "auto"]
        let seeds = ProcessInfo.processInfo.environment["RUN_ONCE_SEEDS"].flatMap(UInt64.init) ?? 200
        var byItself = 0
        for seed in 0..<seeds {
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
                let action = often.randomElement(using: &random)!
                story.append(action)
                switch action {
                case "run": _ = store.run(id)
                case "move":
                    var due = clock.addingTimeInterval(TimeInterval(Int.random(in: 1..<200, using: &random)))
                    while !times.insert(due).inserted { due.addTimeInterval(1) }  // never the same time twice
                    edit(store) { $0.dueAt = due }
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
                case "end other": launcher.answer("bbbb0002")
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
            }
            XCTAssertNil(wrong, "seed \(seed): \(story.joined(separator: ", "))")
            launcher.end()
            await settled()
        }
        XCTAssertGreaterThan(byItself, Int(seeds) / 4, "too few automatic runs to say anything")
    }
}
