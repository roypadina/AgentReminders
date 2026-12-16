import XCTest
@testable import AgentReminders
@testable import AgentRemindersCore

/// Settings › Pop-ups › Show reaches the pop-ups: `Store.panelDue` follows it, a failed run always shows, a seen fire never.
@MainActor
final class PopupPrefsStoreTests: XCTestCase {
    func testPanelDueFollowsShowSettings() {
        let now = Date()
        let store = Store(file: ReminderStore(url: nil), mode: .fixture)
        var claude = Reminder(id: "aaaa0001", title: "Claude one", dueAt: now.addingTimeInterval(-60), createdAt: now, createdBy: "user")
        claude.originAgent = .claude
        let mine = Reminder(id: "aaaa0002", title: "Mine", dueAt: now.addingTimeInterval(-60), createdAt: now, createdBy: "user")
        var seen = Reminder(id: "aaaa0003", title: "Seen", dueAt: now.addingTimeInterval(-60), createdAt: now, createdBy: "user")
        seen.seenAt = now
        store.change(nil) { $0 = [claude, mine, seen] }
        XCTAssertEqual(store.panelDue.map(\.id), ["aaaa0001", "aaaa0002"], "a fire an agent marked seen has no pop-up")
        store.fixturePopupPrefs = PopupPrefs(["claude.due": false])
        XCTAssertEqual(store.panelDue.map(\.id), ["aaaa0002"])
        store.fixturePopupPrefs = PopupPrefs(["due": false])
        XCTAssertEqual(store.panelDue.map(\.id), [])
        store.failures["aaaa0001"] = LaunchFailure(message: "boom")
        store.failures["aaaa0003"] = LaunchFailure(message: "boom")
        XCTAssertEqual(store.panelDue.map(\.id).sorted(), ["aaaa0001", "aaaa0003"], "a failed launch always shows")
    }
}
