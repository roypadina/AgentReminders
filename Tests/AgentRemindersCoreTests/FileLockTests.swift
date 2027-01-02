import XCTest
@testable import AgentRemindersCore

/// The app and every command share one lock: nobody may hold it while waiting for something slow, and the app never waits long.
final class FileLockTests: XCTestCase {
    var home: FakeHome!
    private var file: URL { home.url.appendingPathComponent("store/reminders.json") }

    override func setUpWithError() throws { home = try FakeHome() }
    override func tearDown() { home = nil }

    func testEditReadsItsInputBeforeItLocksTheFile() {
        let url = file
        ReminderStore(url: url).mutate { $0.reminders = [reminder(action: .new, cwd: home.app)] }
        var others: Bool?
        let result = CLI.run(["edit", "aaaa0001", "--prompt-file", "-"], store: ReminderStore(url: url, repair: false), env: home.env, now: t0, stdin: {
            // Another program while the command waits for its input; it also changes the title.
            others = ReminderStore(url: url, patience: 0.2).attempt { $0.reminders[0].title = "Changed meanwhile" } != nil
            return Data("The new prompt".utf8)
        })
        XCTAssertEqual(result.status, 0, result.error)
        XCTAssertEqual(others, true, "the file was locked while the command waited for its input")
        let saved = ReminderStore(url: url).load().reminders[0]
        XCTAssertEqual(saved.prompt, "The new prompt")
        XCTAssertEqual(saved.title, "Changed meanwhile")
    }

    /// The input ends after the new time has come: refused, as if the command had begun then.
    func testEditLooksAtTheClockAfterItsInput() {
        let url = file, due = t0.addingTimeInterval(60)
        var original = reminder(action: .new, cwd: home.app)
        original.dueAt = t0.addingTimeInterval(600)
        ReminderStore(url: url).mutate { $0.reminders = [original] }
        let before = ReminderStore(url: url).load().reminders
        var clock = t0
        let result = CLI.run(["edit", "aaaa0001", "--at", ISO8601DateFormatter().string(from: due), "--prompt-file", "-"],
                             store: ReminderStore(url: url, repair: false), env: home.env, now: t0, clock: { clock }, stdin: {
            clock = due.addingTimeInterval(5)
            return Data("The new prompt".utf8)
        })
        XCTAssertEqual(result.status, 2)
        XCTAssertTrue(result.error.contains("in the past"), result.error)
        XCTAssertEqual(ReminderStore(url: url).load().reminders, before)
    }

    /// The start and the schedule give a new time too.
    func testEditLooksAtTheClockForAStartAndASchedule() throws {
        var original = reminder(action: .new, cwd: home.app)
        original.dueAt = t0.addingTimeInterval(600)
        for (option, value, status) in [("--from", ISO8601DateFormatter().string(from: t0.addingTimeInterval(60)), 2), ("--cron", "* * * * *", 0)] as [(String, String, Int32)] {
            ReminderStore(url: file).mutate { $0.reminders = [original] }
            var clock = t0
            let result = CLI.run(["edit", "aaaa0001", option, value, "--prompt-file", "-"],
                                 store: ReminderStore(url: file, repair: false), env: home.env, now: t0, clock: { clock }, stdin: {
                clock = t0.addingTimeInterval(125)
                return Data("The new prompt".utf8)
            })
            XCTAssertEqual(result.status, status, option + result.error)
            XCTAssertGreaterThan(try XCTUnwrap(ReminderStore(url: file).load().reminders.first).dueAt, clock, option)
        }
    }

    /// An agent's sandbox: reading works, writing does not. The command says what to ask for; the exit code stays.
    func testAFolderItMayNotWriteToTellsAnAgentToAsk() throws {
        let fm = FileManager.default, folder = file.deletingLastPathComponent()
        ReminderStore(url: file).mutate { $0.reminders = [reminder(action: .new, cwd: home.app)] }
        func run(_ args: String...) -> (output: String, error: String, status: Int32) {
            CLI.run(args, store: ReminderStore(url: file, repair: false), env: home.env, now: t0)
        }
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        let refused = run("dismiss", "aaaa0001")
        XCTAssertEqual(refused.status, 1)
        for part in ["could not save", "Nothing was changed. If you are an agent in a sandbox", "ask the user for access to the folder \(folder.path)", "do not change the sandbox settings"] {
            XCTAssertTrue(refused.error.contains(part), "\(part): \(refused.error)")
        }
        XCTAssertEqual(run("show", "aaaa0001").status, 0)
        let inside = ReminderStore(url: folder.appendingPathComponent("new/reminders.json"), repair: false)
        let first = CLI.run(["add", "--title", "x", "--in", "1h"], store: inside, env: home.env, now: t0)
        XCTAssertTrue(first.error.contains("ask the user for access to the folder \(folder.path)/new"), "not made yet: \(first.error)")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let unread = run("dismiss", "aaaa0001")
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        XCTAssertTrue(unread.error.contains("ask the user for access to the folder \(folder.path)"), unread.error)
        XCTAssertEqual(unread.error.components(separatedBy: "othing was changed").count, 2, "said once: \(unread.error)")
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        XCTAssertEqual(run("dismiss", "aaaa0001").status, 0)
    }

    /// A short id that fits another reminder by the time the input has been read.
    func testEditKeepsToTheReminderItBeganWith() {
        let url = file
        ReminderStore(url: url).mutate { $0.reminders = [reminder("aaaa0001", action: .new, cwd: home.app)] }
        let other = reminder("aaaa0002", action: .new, cwd: home.app)
        let result = CLI.run(["edit", "aaaa", "--prompt-file", "-"], store: ReminderStore(url: url, repair: false), env: home.env, now: t0, stdin: {
            ReminderStore(url: url).mutate { $0.reminders = [other] }
            return Data("For the first one".utf8)
        })
        XCTAssertEqual(result.status, 1)
        XCTAssertEqual(ReminderStore(url: url).load().reminders, [other])
    }

    func testEditRefusesBeforeItReadsItsInput() {
        ReminderStore(url: file).mutate { $0.reminders = [reminder(action: .new, cwd: home.app)] }
        let result = CLI.run(["edit", "bbbb0001", "--prompt-file", "-"], store: ReminderStore(url: file, repair: false), env: home.env, now: t0, stdin: {
            XCTFail("there is nothing to read for")
            return Data()
        })
        XCTAssertEqual(result.error, "agent-reminders: no reminder bbbb0001")
    }

    func testNoLockMeansNoChangeButTheListCanBeRead() throws {
        let app = ReminderStore(url: file, patience: 0.01)
        app.mutate { $0.reminders = [reminder()] }
        let lock = file.deletingLastPathComponent().appendingPathComponent("reminders.lock")
        let before = try Data(contentsOf: file)
        let runURL = try XCTUnwrap(app.runRecordURL)
        let beforeRuns = try Data(contentsOf: runURL)
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        for repair in [false, true] {
            let store = ReminderStore(url: file, repair: repair, patience: 0.01)
            XCTAssertEqual(store.load().reminders, [reminder()])
            XCTAssertNil(store.attempt { _ in XCTFail("no lock") })
            XCTAssertTrue(store.failure?.contains("could not be locked") == true)
            XCTAssertNil(store.mutate { _ in XCTFail("no lock") })
            XCTAssertFalse(store.isBusy)
            XCTAssertEqual(try Data(contentsOf: file), before)
            XCTAssertEqual(try Data(contentsOf: runURL), beforeRuns)
        }
        try FileManager.default.removeItem(at: lock)
        try Data().write(to: lock)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: lock.path)
        let denied = CLI.run(["dismiss", "aaaa0001"], store: ReminderStore(url: file, repair: false), env: home.env, now: t0)
        XCTAssertEqual(denied.status, 1)
        XCTAssertTrue(denied.error.contains("could not be locked"), denied.error)
        XCTAssertTrue(denied.error.contains("ask the user for access"), denied.error)
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testTheAppGivesUpOnALockedFileAndTriesAgain() {
        let app = ReminderStore(url: file, patience: 0.2)
        XCTAssertNotNil(app.attempt { $0.reminders = [reminder()] })
        let fd = open(file.deletingLastPathComponent().appendingPathComponent("reminders.lock").path, O_RDWR)
        defer { close(fd) }
        XCTAssertEqual(flock(fd, LOCK_EX), 0)
        let start = Date()
        XCTAssertEqual(app.load(), ReminderFile())
        XCTAssertTrue(app.isBusy)
        XCTAssertNil(app.attempt { _ in XCTFail("the file is not ours") })
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        XCTAssertNil(app.failure, "busy is no problem with the file")
        flock(fd, LOCK_UN)
        XCTAssertEqual(app.load().reminders.count, 1)
        XCTAssertFalse(app.isBusy)
    }
}
