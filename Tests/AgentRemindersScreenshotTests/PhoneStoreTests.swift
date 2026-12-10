import AgentRemindersCore
import XCTest
@testable import AgentReminders

/// The phone secrets stay in memory outside the real app: renders and tests never read or write the keychain.
@MainActor
final class PhoneStoreTests: XCTestCase {
    func test_fixtureStoreNeverTouchesTheKeychain() async {
        let saved = Keychain.security
        defer { Keychain.security = saved }
        nonisolated(unsafe) var calls = 0
        Keychain.security = { _, _ in calls += 1; return nil }
        let store = Fixtures.sampleStore()
        store.ntfyToken = "tk_1"
        store.ntfyFallbackURL = "https://ntfy.sh/backup"
        store.fixturePhone.ntfyTopic = "reminders"
        var r = store.reminder("1a2b3c4d")!
        r.push = true
        store.push(r, .due)  // fixtures never send
        let sent = await store.sendTestPush()
        XCTAssertFalse(sent)
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(store.ntfyToken, "tk_1")
    }
}

/// Review round 3: a Duplicate is a reminder that has not fired or run yet.
@MainActor
final class DuplicateStoreTests: XCTestCase {
    func test_duplicateDropsHandlingAndLastRun() {
        let store = Fixtures.sampleStore()
        var copy = store.reminder("1a2b3c4d")!
        (copy.handledAt, copy.lastRunAt, copy.exitStatus) = (Date(), Date(), 1)
        copy.dueAt = Date().addingTimeInterval(3600)
        let id = store.add(copy)!
        let added = store.reminder(id)!
        XCTAssertNil(added.handledAt)
        XCTAssertNil(added.lastRunAt)
        XCTAssertNil(added.exitStatus)
    }
}
