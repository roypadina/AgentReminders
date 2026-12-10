import AgentRemindersCore
import XCTest
@testable import AgentReminders

/// A reminders file the app must leave alone (here: from a newer Agent Reminders): every change is refused, so nothing is shown
/// as saved that isn't, and the file stays byte for byte.
@MainActor
final class StoreFileProblemTests: XCTestCase {
    func test_aFileProblemRefusesEveryChange() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agent-reminders-problem-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("reminders.json")
        let newer = #"{"version":2,"reminders":[]}"#
        try Data(newer.utf8).write(to: file)
        let store = Store(file: ReminderStore(url: file), mode: .fixture)
        XCTAssertNotNil(store.fileProblem)
        let now = Date()
        XCTAssertNil(store.add(Reminder(id: "", title: "x", dueAt: now.addingTimeInterval(3600), createdAt: now, createdBy: "user")))
        store.change("Edit") { $0.append(Reminder(id: "aaaa0001", title: "x", dueAt: now, createdAt: now, createdBy: "user")) }
        XCTAssertTrue(store.reminders.isEmpty, "nothing shown as saved")
        XCTAssertEqual(store.save(Reminder(id: "aaaa0001", title: "x", dueAt: now, createdAt: now, createdBy: "user")), store.fileProblem)
        XCTAssertFalse(store.undoManager.canUndo)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), newer)
    }
}
