import AgentRemindersCore
import XCTest
@testable import AgentReminders

/// Undo in the app while agents change the same file from the command line.
@MainActor
final class UndoTests: XCTestCase {
    private let due = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 3600).rounded(.down) + 0.4)  // the app's memory keeps the fraction
    private var folder: URL!
    private var url: URL { folder.appendingPathComponent("reminders.json") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-reminders-undo-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func makeStore() -> Store {
        let file = ReminderStore(url: url)
        file.resetRunRecordForTest()
        let store = Store(file: file, mode: .fixture)
        store.undoManager.groupsByEvent = false
        store.change(nil) { [due] in $0 = [Reminder(id: "aaaa0001", title: "Old", dueAt: due, createdAt: due, createdBy: "user")] }
        return store
    }

    private func grouped(_ store: Store, _ body: () -> Void) {
        store.undoManager.beginUndoGrouping()
        body()
        store.undoManager.endUndoGrouping()
    }

    private func rename(_ store: Store, _ title: String) {
        grouped(store) { store.change("Edit Reminder") { $0[0].title = title } }
    }

    /// Another program: the command line.
    private func outside(_ body: (inout [Reminder]) -> Void) { ReminderStore(url: url).mutate { body(&$0.reminders) } }
    private var saved: [Reminder] { ReminderStore(url: url).load().reminders }

    func testUndoLeavesADeletedReminderDeleted() {
        let store = makeStore()
        rename(store, "New")
        outside { $0 = [] }
        store.undoManager.undo()
        XCTAssertEqual(saved, [])
        XCTAssertEqual(store.reminders, [])
        XCTAssertEqual(store.fixtureNotes.count, 1)
        XCTAssertFalse(store.undoManager.canRedo)
    }

    func testUndoLeavesANewerChange() {
        let store = makeStore()
        rename(store, "New")
        outside { $0[0].prompt = "From an agent" }
        store.undoManager.undo()
        XCTAssertEqual(saved.first?.title, "New")
        XCTAssertEqual(saved.first?.prompt, "From an agent")
    }

    /// A repeat that was marked done by mistake: undone as one, or not at all.
    func testUndoOfADoneRepeatIsAllOrNothing() {
        for changed in [false, true] {
            let store = makeStore()
            store.change(nil) { $0[0].repeating = Repeat(.every(1, .d)) }
            grouped(store) { store.close(["aaaa0001"], .done) }
            XCTAssertEqual(saved.count, 2)
            if changed { outside { $0[1].title = "From an agent" } }
            store.undoManager.undo()
            XCTAssertEqual(saved.count, changed ? 2 : 1)
            XCTAssertEqual(saved[0].status, changed ? .done : .scheduled)
        }
    }

    /// The app's own handling and the agent's marks are no reason to refuse; they stay.
    func testUndoAndRedoGoOnAfterTheReminderCameDue() {
        let store = makeStore()
        rename(store, "New")
        outside { $0[0].handledAt = self.due.addingTimeInterval(5); $0[0].seenAt = self.due.addingTimeInterval(9) }
        store.undoManager.undo()
        XCTAssertEqual(saved.first?.title, "Old")
        XCTAssertNotNil(saved.first?.handledAt)
        XCTAssertNotNil(saved.first?.seenAt)
        store.undoManager.redo()
        XCTAssertEqual(saved.first?.title, "New")
        XCTAssertNotNil(saved.first?.handledAt)
        XCTAssertEqual(store.fixtureNotes, [])
    }

    /// A busy file uses up neither the Undo nor the Redo step.
    func testABusyFileKeepsUndoAndRedo() {
        let store = Store(file: ReminderStore(url: url, patience: 0.05), mode: .fixture)
        store.undoManager.groupsByEvent = false
        store.change(nil) { [due] in $0 = [Reminder(id: "aaaa0001", title: "Old", dueAt: due, createdAt: due, createdBy: "user")] }
        rename(store, "A")
        rename(store, "B")
        store.undoManager.undo()
        let lock = open(folder.appendingPathComponent("reminders.lock").path, O_RDWR)
        defer { close(lock) }
        flock(lock, LOCK_EX)
        store.undoManager.undo()
        store.undoManager.redo()
        XCTAssertEqual(store.fixtureNotes.count, 2)
        XCTAssertTrue(store.undoManager.canUndo)
        XCTAssertTrue(store.undoManager.canRedo)
        flock(lock, LOCK_UN)
        store.undoManager.redo()
        XCTAssertEqual(saved.first?.title, "B")
    }

    /// A reminder that ran since is not what the change left.
    func testUndoLeavesANewerRun() {
        let store = makeStore()
        rename(store, "New")
        outside { ($0[0].lastRunAt, $0[0].exitStatus) = (self.due, 42) }
        store.undoManager.undo()
        XCTAssertEqual(saved.first?.title, "New")
        XCTAssertEqual(saved.first?.exitStatus, 42)
    }

    func testRedoLeavesANewerChangeToo() {
        let store = makeStore()
        rename(store, "New")
        store.undoManager.undo()
        outside { $0[0].title = "From an agent" }
        store.undoManager.redo()
        XCTAssertEqual(saved.first?.title, "From an agent")
    }
}
