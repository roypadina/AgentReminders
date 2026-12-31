import AgentRemindersCore
import AppKit
import PadinaDesignSystem
import XCTest
@testable import AgentReminders

@MainActor
final class CopyForAgentTests: XCTestCase {
    func testCopyOnlyChangesFeedbackAndKeepsPopup() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("copy-for-agent-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("reminders.json")
        let file = ReminderStore(url: url)
        file.mutate { $0.reminders = Fixtures.reminders(now: Date()) }
        let store = Store(file: file, mode: .fixture)
        store.failures = Fixtures.failures
        let bytes = try Data(contentsOf: url)
        let due = store.due, panelDue = store.panelDue, failures = store.failures, launching = store.launching
        let keys = ["usageDataCounts", DefaultsKey.remindersActedOn, "supportPrompt", "feedbackPrompt"]
        let counts = UserDefaults.standard.dictionaryWithValues(forKeys: keys) as NSDictionary
        var copied: [String] = []
        store.writeCopiedPrompt = { copied.append($0) }
        let id = "4d5e6f70"
        var closed = false
        let state = PopupState(.capsule)
        state.pinned = true
        let popup = AlertContent(store: store, item: .reminder(id), note: nil, state: state) { closed = true }
        let action = try XCTUnwrap(popup.notice().actions.last)
        XCTAssertEqual(action.title, "Copy for Agent")
        XCTAssertEqual(action.symbol, "doc.on.doc")
        XCTAssertEqual(action.display, .icon)
        XCTAssertFalse(action.prominent)
        XCTAssertFalse(action.disabled)
        action.run?()
        XCTAssertEqual(copied, [try XCTUnwrap(CopyForAgent.prompt(try XCTUnwrap(store.reminder(id)), now: store.now,
                                                                binary: try XCTUnwrap(Bundle.main.executablePath)))])
        XCTAssertEqual(store.copiedForAgent, id)
        XCTAssertEqual(popup.notice().actions.last?.title, "Copied")
        XCTAssertEqual(popup.notice().actions.last?.symbol, "checkmark")
        XCTAssertTrue(state.pinned)
        XCTAssertFalse(closed)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(store.due, due)
        XCTAssertEqual(store.panelDue, panelDue)
        XCTAssertEqual(store.failures, failures)
        XCTAssertEqual(store.launching, launching)
        XCTAssertFalse(store.undoManager.canUndo)
        XCTAssertEqual(UserDefaults.standard.dictionaryWithValues(forKeys: keys) as NSDictionary, counts)

        // Copy again before the first confirmation expires. Its timer should start over.
        try await Task.sleep(for: .milliseconds(300))
        store.copyForAgent(id, feedback: .editor)
        try await Task.sleep(for: .milliseconds(1_800))
        XCTAssertEqual(store.copiedForAgent, id)
        XCTAssertEqual(store.copyFeedback, .editor)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(store.copiedForAgent)
    }

    func testMenuTitlesAndEligibility() throws {
        let store = Fixtures.sampleStore()
        let r = try XCTUnwrap(store.reminder("4d5e6f70"))
        for (primary, titles) in [
            (true, ["Resume Session", "Start New Session", "Snooze", "Mark as Done", "Dismiss", "Copy for Agent", "Show Details"]),
            (false, ["Snooze", "Mark as Done", "Dismiss", "Copy for Agent", "Show Details"])
        ] {
            let menu = StatusItem.reminderMenu(store, r, primary: primary)
            XCTAssertEqual(menu.items.map(\.title), titles)
            let copy = try XCTUnwrap(menu.item(withTitle: "Copy for Agent"))
            XCTAssertTrue(copy.isEnabled)
            XCTAssertEqual(copy.isEnabled, menu.item(withTitle: "Show Details")?.isEnabled)
        }

        let one = Store(file: ReminderStore(url: nil), mode: .fixture)
        for state in ReminderState.allCases {
            var r = r
            r.dueAt = state == .upcoming ? one.now + 3600 : one.now - 60
            r.snoozedUntil = state == .snoozed ? one.now + 3600 : nil
            r.status = ReminderStatus(rawValue: state.rawValue) ?? .scheduled
            one.change(nil) { $0 = [r] }
            XCTAssertEqual(ReminderMenuItems.copyID(one, ids: [r.id]), r.id, "\(state)")
            XCTAssertNil(ReminderMenuItems.copyID(one, ids: []))
            XCTAssertNil(ReminderMenuItems.copyID(one, ids: [r.id, "missing"]))
            XCTAssertNil(ReminderMenuItems.copyID(one, ids: ["missing"]))
        }
    }

    func testOnlyReminderNoticesOfferCopy() {
        let store = Fixtures.sampleStore()
        let group = AlertBlock(store: store, items: [.reminder("1a2b3c4d"), .ran("4d5e6f70"), .note,
                                                    .mark("4d5e6f70"), .preview(.due)], note: nil,
                               marks: [("4d5e6f70", .seen, store.now)], block: PDNoticeBlock(compact: true),
                               state: PopupState(.hairline)) { _ in }
        XCTAssertEqual(group.notice.rows.map { $0.actions.contains { $0.title == "Copy for Agent" } },
                       [true, false, false, false, false])
    }
}
