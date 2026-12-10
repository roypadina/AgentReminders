import AgentRemindersCore
import XCTest
@testable import AgentReminders

/// The editor's Run Now reads the failure right after `run` (a not-due reminder has no panel to show it on).
@MainActor
final class StoreRunTests: XCTestCase {
    func test_runNowOnANotDueReminderReportsItsFailure() async {
        let store = Fixtures.sampleStore()
        XCTAssertNotEqual(store.reminder("7a3c9eb2")?.state(now: store.now), .due)
        let launch = store.run("7a3c9eb2")
        XCTAssertNil(launch, "a fixture store ends at once")
        XCTAssertEqual(store.failures["7a3c9eb2"]?.message, "The demo never starts a session.")
        XCTAssertNil(store.run("8b4daf03"), "remind-only: nothing to run")
        XCTAssertNil(store.failures["8b4daf03"])
    }
}
