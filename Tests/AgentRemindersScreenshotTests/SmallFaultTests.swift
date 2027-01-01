import AppKit
import AgentRemindersCore
import XCTest
@testable import AgentReminders

@MainActor
final class SmallFaultTests: XCTestCase {
    func testABusyClipboardIsNotCopied() {
        let store = Fixtures.sampleStore()
        var copied: String?
        store.clipboard = { copied = $0; return true }
        store.copyForAgent("1a2b3c4d")
        XCTAssertNotNil(copied)
        XCTAssertEqual(store.copiedForAgent, "1a2b3c4d")
        store.clipboard = { _ in false }
        store.copyForAgent("1a2b3c4d")
        XCTAssertNil(store.copiedForAgent)
        XCTAssertNil(store.copyFeedback)
        XCTAssertEqual(store.fixtureNotes.count, 1)
    }

    /// ⌘D and ⌘↩ leave typing alone; a click in the menu and the same keys in the list do not.
    func testShortcutsLeaveTypingAlone() throws {
        func key(_ flags: NSEvent.ModifierFlags) -> NSEvent? {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: "d",
                             charactersIgnoringModifiers: "d", isARepeat: false, keyCode: 2)
        }
        let click = NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
        XCTAssertTrue(ReminderMenuItems.isTyping(key(.command), in: NSTextView()))
        XCTAssertFalse(ReminderMenuItems.isTyping(key(.command), in: NSTableView()))
        XCTAssertFalse(ReminderMenuItems.isTyping(key([]), in: NSTextView()), "↩ on an item of an open menu")
        XCTAssertFalse(ReminderMenuItems.isTyping(click, in: NSTextView()))
    }

    /// Old output goes with the daily tick, also when nothing runs.
    func testOldOutputGoesWithoutARun() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-reminders-old-" + UUID().uuidString)
        let runs = folder.appendingPathComponent("runs")
        try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = runs.appendingPathComponent("old.log"), new = runs.appendingPathComponent("new.log")
        for url in [old, new] { try Data().write(to: url) }
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-8 * 86_400)], ofItemAtPath: old.path)
        let store = Store(file: ReminderStore(url: folder.appendingPathComponent("reminders.json")), mode: .fixture)
        store.fixtureHome = folder.path
        store.tick()
        for _ in 0..<200 where FileManager.default.fileExists(atPath: old.path) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: new.path))
    }
}
