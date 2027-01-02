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

/// Settings › Phone: the access token stays with the server it was typed for, and a test's answer with what was tested.
@MainActor
final class PhoneServerTests: XCTestCase {
    func test_aNewServerDoesNotGetTheOldToken() {
        let store = Fixtures.sampleStore()
        store.fixturePhone.ntfyServer = "https://a.example"
        store.ntfyToken = "tk_a"
        store.fixturePhone.ntfyServer = "https://b.example"
        XCTAssertEqual(store.ntfyConfig(store.phoneSettings).token, "")
        XCTAssertEqual(store.ntfyToken, "", "the field shows what is sent")
        store.ntfyToken = ""  // the empty field writes back what it shows
        store.fixturePhone.ntfyServer = "https://a.example"
        XCTAssertEqual(store.ntfyConfig(store.phoneSettings).token, "tk_a")
        store.fixturePhone.ntfyServer = "https://b.example"
        store.ntfyToken = "tk_b"
        XCTAssertEqual(store.ntfyConfig(store.phoneSettings).token, "tk_b")
    }

    func test_anAnswerIsForWhatWasTested() {
        var test = PhoneTest()
        let first = test.start()
        XCTAssertTrue(test.sending)
        test = PhoneTest()  // the topic changed
        test.finish(first, true)
        XCTAssertNil(test.result)
        test.finish(test.start(), true)
        XCTAssertEqual(test.result, true)
        XCTAssertFalse(test.sending)
    }
}

final class DemoStoreTests: XCTestCase {
    /// `AGENT_REMINDERS_DEMO=1` with a file that already has reminders.
    @MainActor func test_theDemoLeavesExistingRemindersAlone() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-reminders-demo-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("reminders.json"), now = Date(timeIntervalSince1970: 1_800_000_000)
        let own = Reminder(id: "aaaa0001", title: "My own", dueAt: now, createdAt: now, createdBy: "user")
        ReminderStore(url: url).mutate { $0.reminders = [own] }
        Store(file: ReminderStore(url: url), mode: .demo).seedDemo(now: now)
        XCTAssertEqual(ReminderStore(url: url).load().reminders, [own])
        try FileManager.default.removeItem(at: url)
        let file = ReminderStore(url: url)
        file.resetRunRecordForTest()
        let empty = Store(file: file, mode: .demo)
        empty.seedDemo(now: now)
        XCTAssertEqual(empty.reminders.count, Fixtures.reminders(now: now).count)
    }
}
