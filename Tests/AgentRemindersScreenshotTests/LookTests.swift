import AgentRemindersCore
import PadinaDesignSystem
import XCTest
@testable import AgentReminders

/// What the design system is told about the reminders.
@MainActor
final class LookTests: XCTestCase {
    func test_theSentenceCountsWhatNeedsTheUser() {
        let all = Standing(Fixtures.sampleStore())
        XCTAssertEqual(all.sentence, "4 of 7 need you")
        XCTAssertEqual(all.tip, "1 failed · 3 due · 3 upcoming")
        XCTAssertEqual(Standing(Fixtures.emptyStore()).sentence, "Nothing open")
    }

    func test_whoseTurnAReminderIs() {
        XCTAssertEqual(Look.role(.due), .turn)
        XCTAssertEqual(Look.role(.due, failed: true), .fix)
        XCTAssertEqual([ReminderState.upcoming, .snoozed, .done, .dismissed, .expired].map { Look.role($0) }, [.waiting, .waiting, .done, .quiet, .quiet])
        XCTAssertNil(Look.pill(.started), "nothing to say until it ran or the agent answered")
    }

    /// Done in the panel, then Undo: the reminder is due again.
    func test_undoBringsAReminderBack() {
        let store = Fixtures.sampleStore()
        store.undoManager.groupsByEvent = false
        store.undoManager.beginUndoGrouping()
        store.close(["1a2b3c4d"], .done)
        store.undoManager.endUndoGrouping()
        XCTAssertEqual(store.reminder("1a2b3c4d")?.status, .done)
        XCTAssertEqual(store.undoManager.undoActionName, "Mark as Done")
        store.undoManager.undo()
        XCTAssertEqual(store.reminder("1a2b3c4d")?.state(now: Date()), .due)
    }
}
