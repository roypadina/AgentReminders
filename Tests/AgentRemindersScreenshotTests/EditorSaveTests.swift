import AgentRemindersCore
import XCTest
@testable import AgentReminders

/// The editor is open while an agent changes the same reminder from the command line.
@MainActor
final class EditorSaveTests: XCTestCase {
    private let id = "aaaa0001"
    private var folder: URL!
    private var url: URL { folder.appendingPathComponent("reminders.json") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-reminders-editor-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func makeStore(auto: Bool = true) -> Store {
        let file = ReminderStore(url: url)
        file.resetRunRecordForTest()
        let store = Store(file: file, mode: .fixture)
        var r = Reminder(id: id, title: "Check", dueAt: Date().addingTimeInterval(3600), createdAt: Date(), createdBy: "user")
        (r.action, r.cwd, r.prompt, r.auto) = (.new, NSTemporaryDirectory(), "The old prompt", auto)
        store.change(nil) { $0 = [r] }
        return store
    }

    private func outside(_ body: (inout Reminder) -> Void) { ReminderStore(url: url).mutate { body(&$0.reminders[0]) } }
    private var saved: Reminder { ReminderStore(url: url).load().reminders[0] }

    /// Opens the editor, lets an agent change the reminder, then saves what the user typed.
    private func save(_ store: Store, agent: (inout Reminder) -> Void, typed: (inout Reminder) -> Void) -> String? {
        let record = store.reminder(id)!
        var opened = record
        opened.cwd = (opened.cwd! as NSString).abbreviatingWithTildeInPath
        outside(agent)
        var shown = opened
        typed(&shown)
        var cleaned = shown
        cleaned.cwd = record.cwd
        if cleaned.action == .command { cleaned.prompt = "" } else { cleaned.command = "" }
        return store.save(cleaned, draft: Reminder.Draft(record: record, opened: opened, shown: shown))
    }

    /// Nothing is red before something is typed; a field that was typed in and emptied again is.
    func testANewReminderShowsAProblemOnlyOnceItsFieldWasChanged() {
        let blank = Reminder(id: "", title: "", dueAt: Date().addingTimeInterval(3600), createdAt: Date(), createdBy: "user")
        var typed = blank
        typed.title = "C"
        XCTAssertEqual(ReminderEditorView.changedFields(blank, blank), [])
        XCTAssertEqual(ReminderEditorView.changedFields(blank, typed), [.title])
        XCTAssertEqual(blank.problems().map(\.message), ["The title is empty"])
        XCTAssertEqual(ReminderEditorView.visible(blank.problems(), touched: []).map(\.message), [])
        XCTAssertEqual(ReminderEditorView.visible(blank.problems(), touched: [.title]).map(\.message), ["The title is empty"])
        XCTAssertEqual(ReminderEditorView.visible(blank.problems(), touched: nil).map(\.message), ["The title is empty"], "after Save, and for a saved reminder")
    }

    func testSaveKeepsWhatAnAgentChangedMeanwhile() {
        let store = makeStore()
        let due = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 7200).rounded(.down))
        XCTAssertNil(save(store, agent: { ($0.prompt, $0.auto, $0.dueAt, $0.configDir) = ("The new prompt", false, due, "/tmp/config") }, typed: { $0.title = "Another title" }))
        XCTAssertEqual(saved.title, "Another title")
        XCTAssertEqual(saved.prompt, "The new prompt")
        XCTAssertFalse(saved.auto)
        XCTAssertEqual(saved.dueAt, due)
        XCTAssertEqual(saved.configDir, "/tmp/config")
    }

    func testTheUsersOwnChangeWins() {
        let store = makeStore()
        XCTAssertNil(save(store, agent: { $0.prompt = "An agent's prompt" }, typed: { $0.prompt = "The user's prompt" }))
        XCTAssertEqual(saved.prompt, "The user's prompt")
    }

    func testAnotherActionClearsTheOldFieldsButNotAnAgentsNewText() {
        for agent in [false, true] {
            let store = makeStore()
            XCTAssertNil(save(store, agent: { if agent { $0.prompt = "An agent's prompt" } }, typed: { ($0.action, $0.command) = (.command, "true") }))
            XCTAssertEqual(saved.action, .command)
            XCTAssertEqual(saved.command, "true")
            XCTAssertEqual(saved.prompt, agent ? "An agent's prompt" : "")
        }
    }

    /// Automatic runs are allowed for what the editor showed, never for what came after.
    func testTurningOnAutomaticRunsIsOnlyForWhatTheEditorShowed() {
        let store = makeStore(auto: false)
        XCTAssertEqual(save(store, agent: { $0.prompt = "Something unseen" }, typed: { $0.auto = true }), Reminder.Draft.changedMeanwhile)
        XCTAssertFalse(saved.auto)
        XCTAssertNil(save(store, agent: { $0.title = "Only the title" }, typed: { $0.auto = true }))
        XCTAssertTrue(saved.auto)
    }

    /// An agent turned automatic runs on for the old command, the user typed a new one: nobody allowed that one.
    func testANewCommandIsNotMadeAutomaticByAnotherChange() {
        let store = makeStore(auto: false)
        XCTAssertEqual(save(store, agent: { $0.auto = true }, typed: { $0.prompt = "A new prompt" }), Reminder.Draft.changedMeanwhile)
        XCTAssertEqual(saved.prompt, "The old prompt")
    }

    func testTwoChangesOfTheLateRulesAreRefused() {
        let store = makeStore()
        let rule = { LateRule(after: $0, then: .remind) }
        XCTAssertEqual(save(store, agent: { $0.lateRules = [rule(120)] }, typed: { $0.lateRules = [rule(60)] }), Reminder.Draft.changedMeanwhile)
        XCTAssertEqual(saved.lateRules, [rule(120)])
    }

    /// What could not be read is not taken for unchanged.
    func testAClickDuringABusyFileDoesNothing() {
        let store = Store(file: ReminderStore(url: url, patience: 0.05), mode: .fixture)
        var r = Reminder(id: id, title: "Check", dueAt: Date(), createdAt: Date(), createdBy: "user")
        (r.action, r.cwd, r.prompt) = (.new, NSTemporaryDirectory(), "The old prompt")
        store.change(nil) { $0 = [r] }
        let shown = store.reminder(id)!
        Thread.sleep(forTimeInterval: 0.01)
        outside { $0.prompt = "Something else" }
        let lock = open(folder.appendingPathComponent("reminders.lock").path, O_RDWR)
        defer { close(lock) }
        flock(lock, LOCK_EX)
        XCTAssertFalse(store.isCurrent(shown, runs: true))
    }

    func testAGoneReminderIsSaidSo() {
        let store = makeStore()
        let r = store.reminder(id)!
        ReminderStore(url: url).mutate { $0.reminders = [] }
        XCTAssertEqual(store.save(r, draft: Reminder.Draft(record: r, opened: r, shown: r)), "The reminder is gone.")
    }

    /// Run Now and the menus act on what they showed.
    func testAClickIsForWhatWasShown() {
        let store = makeStore()
        let shown = store.reminder(id)!
        store.presentReminderNotice(shown)
        XCTAssertTrue(store.isCurrent(shown, runs: true))
        Thread.sleep(forTimeInterval: 0.01)
        outside { $0.prompt = "Something else" }
        XCTAssertTrue(store.isCurrent(shown), "Dismiss is still right")
        XCTAssertFalse(store.isCurrent(shown, runs: true), "what runs is not what was shown")
        outside { $0.dueAt.addTimeInterval(86_400) }
        XCTAssertFalse(store.isCurrent(shown))
        let steps = store.history.loadNow().entries.first?.steps ?? []
        XCTAssertEqual(steps.map(\.code), ["due", "refused", "refused"])
        XCTAssertEqual(steps.last.flatMap(ReminderNotices.words), "Your click did nothing: the reminder had changed")
    }

    /// The menu-bar menu was open while an agent moved the reminder to tomorrow.
    func testAnOpenMenuLeavesAMovedReminderAlone() throws {
        for title in ["Mark as Done", "Dismiss", "Start Session", "Snooze"] {
            let store = makeStore(auto: false)
            store.change(nil) { $0[0].dueAt = Date().addingTimeInterval(-60) }
            var ran = 0
            store.fixtureRun = { _ in ran += 1; return nil }
            let menu = StatusItem.reminderMenu(store, store.reminder(id)!)
            var item = try XCTUnwrap(menu.items.first { $0.title == title })
            if let first = item.submenu?.items.first { item = first }
            outside { $0.dueAt = Date().addingTimeInterval(86_400) }
            let before = saved
            XCTAssertTrue(NSApplication.shared.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            XCTAssertEqual(saved, before, title)
            XCTAssertFalse(store.isRunning, title)
            XCTAssertEqual(ran, 0)
        }
    }

    func testAQuitAsksWhenSomethingWouldBeLost() async {
        let store = makeStore()
        XCTAssertNil(store.quitWarning)
        store.hasUnsavedEditor = true
        XCTAssertEqual(store.quitWarning?.title, "Quit Without Saving?")
        store.hasUnsavedEditor = false
        store.fixtureRun = { _ in try? await Task.sleep(for: .milliseconds(30)); return nil }
        let run = store.run(id)
        XCTAssertEqual(store.quitWarning?.title, "Quit While a Reminder Runs?")
        XCTAssertEqual(store.quitWarning?.text.contains("“Check”"), true)
        store.hasUnsavedEditor = true
        XCTAssertEqual(store.quitWarning?.text.contains("not saved"), true, "both losses are named")
        store.hasUnsavedEditor = false
        _ = await run?.value
        XCTAssertNil(store.quitWarning)
    }
}
