import AgentRemindersCore
import XCTest
@testable import AgentReminders

@MainActor
final class NotificationHistoryTests: XCTestCase {
    private func reminder(_ id: String = "abcd1234", due: Date) -> Reminder {
        Reminder(id: id, title: "Check the build", dueAt: due, createdAt: due, createdBy: "user")
    }

    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func testSingleGroupPreviewRetryAndRepeatPresentation() {
        let now = Date()
        var r = reminder(due: now)
        let a = AlertPanels.Presentation.due(ReminderNotices.Fire(r))
        let b = AlertPanels.Presentation.due(ReminderNotices.Fire(reminder("abcd2345", due: now)))
        var previous: Set<AlertPanels.Presentation> = []
        let cases: [(String, Set<AlertPanels.Presentation>, [AlertPanels.Presentation], [AlertPanels.Presentation])] = [
            ("no screen", [a], [], []),
            ("retry succeeded", [a], [a], [a]),
            ("group", [a, b], [a, b], [b]),
            ("redraw or restyle", [a, b], [a, b], []),
            ("single again", [a], [a], []),
            ("preview covers reminder", [a], [], []),
            ("preview closes", [a], [a], []),
            ("no screen during layout switch", [a, b], [], []),
            ("layout retry", [a, b], [a, b], [b]),
        ]
        for (label, wanted, visible, appeared) in cases {
            let result = AlertPanels.presentations(previous: previous, wanted: wanted, visible: visible)
            XCTAssertEqual(result.appeared, appeared, label)
            previous = result.keeping
        }
        r.dueAt.addTimeInterval(3_600)
        let next = AlertPanels.Presentation.due(ReminderNotices.Fire(r))
        let roll = AlertPanels.presentations(previous: previous, wanted: [next, b], visible: [next, b])
        XCTAssertEqual(roll.appeared, [next])
        let paused = AlertPanels.presentations(previous: roll.keeping, wanted: [], visible: [])
        XCTAssertTrue(paused.appeared.isEmpty)
        let resumed = AlertPanels.presentations(previous: paused.keeping, wanted: [next], visible: [next])
        XCTAssertEqual(resumed.appeared, [next])
    }

    func testDeleteUndoRedoRestoresAllOccurrencesAndLeavesOthers() throws {
        let now = Date()
        let r = reminder(due: now)
        let other = reminder("abcd2345", due: now)
        var earlier = r
        earlier.dueAt = now.addingTimeInterval(-3_600)
        let store = Store(file: ReminderStore(url: nil), mode: .fixture)
        store.change(nil) { $0 = [r, other] }
        for reminder in [r, other, earlier] { store.history.present(ReminderNotices.entry(reminder), at: now) }
        let undo = store.undoManager
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        store.delete([r.id])
        undo.endUndoGrouping()
        XCTAssertEqual(store.history.loadNow().entries.map(\.id), [ReminderNotices.id(other)])
        XCTAssertNil(store.reminder(r.id))
        undo.undo()
        XCTAssertEqual(store.reminder(r.id), r)
        let restored = store.history.loadNow().entries.filter { $0.refs["reminder"] == r.id }
        XCTAssertEqual(Set(restored.map(\.id)), Set([ReminderNotices.id(r), ReminderNotices.id(earlier)]))
        for entry in restored { XCTAssertEqual(entry.steps.map(\.code), [nil, "undone"]) }
        undo.redo()
        XCTAssertNil(store.reminder(r.id))
        XCTAssertEqual(store.history.loadNow().entries.map(\.id), [ReminderNotices.id(other)])
        undo.undo()
        XCTAssertEqual(store.history.loadNow().entries.filter { $0.refs["reminder"] == r.id }.count, 2)
    }

    func testAppAndCLIWritesUseSameFileAndReloadDoesNotRecordAgain() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("custom.json")
        let file = ReminderStore(url: url)
        let store = Store(file: file, mode: .demo)
        let now = Date(timeIntervalSince1970: Double(ReminderNotices.seconds(Date())))
        let r = reminder(due: now), other = reminder("abcd2345", due: now)
        store.change(nil) { $0 = [r, other] }
        store.presentReminderNotice(r)
        store.presentReminderNotice(other)
        store.history.flush()
        let cli = ReminderStore(url: url, repair: false)
        let env = ["HOME": folder.path, "CODEX_THREAD_ID": "test-agent"]
        XCTAssertEqual(CLI.run(["seen", r.id, "--by", "test-agent"], store: cli, env: env, now: now).status, 0)
        store.tick()
        XCTAssertNotNil(store.reminder(r.id)?.seenAt)
        let undo = store.undoManager
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        store.change("Close") { list in list[0] = try! list[0].closed(.done, by: "user", now: now).get() }
        undo.endUndoGrouping()
        undo.undo()
        undo.redo()
        XCTAssertEqual(CLI.run(["edit", other.id, "--in", "1h"], store: cli, env: env, now: now).status, 0)
        store.tick()
        let entries = store.history.loadNow().entries
        XCTAssertEqual(entries.first { $0.refs["reminder"] == r.id }?.steps.map(\.code), ["due", "seen", "done", "undone", "undone"])
        XCTAssertEqual(entries.first { $0.refs["reminder"] == other.id }?.steps.map(\.code), ["due", "rescheduled"])
        XCTAssertEqual(CLI.run(["rm", other.id], store: cli, env: env, now: now).status, 0)
        store.tick()
        let sidecar = NoticeHistory(url: folder.appendingPathComponent("notices.jsonl"))
        XCTAssertEqual(sidecar.loadNow().entries.map(\.id), [ReminderNotices.id(r)])
    }

    func testSaveFailureRecordsNothing() throws {
        let folder = try scratch()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let file = ReminderStore(url: folder.appendingPathComponent("reminders.json"))
        let store = Store(file: file, mode: .demo)
        let now = Date(timeIntervalSince1970: Double(ReminderNotices.seconds(Date())))
        let r = reminder(due: now)
        store.change(nil) { $0 = [r] }
        store.presentReminderNotice(r)
        let historyBefore = store.history.loadNow().entries
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        let cliFile = ReminderStore(url: file.url, repair: false)
        XCTAssertEqual(CLI.run(["dismiss", r.id], store: cliFile, env: ["HOME": folder.path], now: now).status, 1)
        XCTAssertNotNil(cliFile.failure)
        store.change(nil) { $0[0] = try! r.closed(.dismissed, by: "user", now: now).get() }
        XCTAssertNotNil(store.fileProblem)
        XCTAssertEqual(store.history.loadNow().entries, historyBefore)
        XCTAssertEqual(ReminderStore(url: file.url).load().reminders, [r])
    }

    func testHeldFireRecordsOnceUntilItShowsAgain() throws {
        let now = Date()
        var r = reminder(due: now.addingTimeInterval(-10))
        let store = Store(file: ReminderStore(url: nil), mode: .fixture)
        store.pause(until: now.addingTimeInterval(600))
        for _ in 0..<2 { store.recordHeldNotices([r], panels: [r]) }
        XCTAssertEqual(store.history.loadNow().entries.first?.steps.map(\.code), ["paused"])
        store.pause(until: nil)
        store.presentReminderNotice(r)
        store.pause(until: now.addingTimeInterval(600))
        store.recordHeldNotices([r], panels: [r])
        XCTAssertEqual(store.history.loadNow().entries.first?.steps.map(\.code), ["paused", "due", "paused"])
        r.snoozedUntil = now.addingTimeInterval(-1)
        store.pause(until: nil)
        for _ in 0..<2 { store.recordHeldNotices([r], panels: []) }
        let entry = try XCTUnwrap(store.history.loadNow().entries.first)
        XCTAssertEqual(entry.id, ReminderNotices.id(r))
        XCTAssertEqual(entry.steps.map(\.code), ["paused", "due", "paused", "off"])
        store.pause(until: now.addingTimeInterval(600))
        store.recordHeldNotices([r], panels: [r])
        XCTAssertEqual(store.history.loadNow().entries.first?.outcome(showing: false), .missed)
    }

    func testFixtureUsesMemoryAndPruningKeepsHistory() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = Store(file: ReminderStore(url: folder.appendingPathComponent("reminders.json")), mode: .fixture)
        let now = Date()
        let old = reminder(due: now.addingTimeInterval(-31 * 86_400))
        store.change(nil) { $0 = [try! old.closed(.done, by: "user", now: old.dueAt).get()] }
        store.history.present(ReminderNotices.entry(old), at: old.dueAt)
        store.change(nil) { Reminder.prune(&$0, now: now) }
        XCTAssertTrue(store.reminders.isEmpty)
        XCTAssertEqual(store.history.loadNow().entries.map(\.id), [ReminderNotices.id(old)])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("notices.jsonl").path))
    }

    func testStartupTrimAndInterruptOnceWithoutOpeningWindows() throws {
        let now = Date()
        let due = reminder(due: now.addingTimeInterval(-720))
        let snoozed = try reminder("abcd2345", due: now.addingTimeInterval(-720)).snoozed(until: now.addingTimeInterval(-60), now: now).get()
        let older = reminder("abcd3456", due: now.addingTimeInterval(-8 * 86_400))
        let store = Store(file: ReminderStore(url: nil), mode: .fixture)
        store.change(nil) { $0 = [due, snoozed, older] }
        store.history.present(ReminderNotices.entry(due), code: "due", at: due.dueAt)
        store.history.present(ReminderNotices.entry(snoozed), code: "due", at: snoozed.dueAt)
        store.history.step(ReminderNotices.id(snoozed), NoticeStep(at: snoozed.dueAt, what: .snoozed, who: .you, until: snoozed.fireAt))
        store.history.present(ReminderNotices.entry(older), code: "due", at: older.dueAt)
        store.startHistory(at: now)
        store.history.step(ReminderNotices.id(due), NoticeStep(at: now, what: .phoneSent, who: .app))
        store.startHistory(at: now)
        let entries = store.history.loadNow().entries
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries.first { $0.id == ReminderNotices.id(due) }?.steps.map(\.what), [.shown, .interrupted, .phoneSent])
        XCTAssertEqual(entries.first { $0.id == ReminderNotices.id(snoozed) }?.steps.map(\.what), [.shown, .snoozed])
    }
}
