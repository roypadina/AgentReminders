import XCTest
@testable import AgentRemindersCore

final class StoreTests: XCTestCase {
    var dir: URL!
    var file: URL { dir.appendingPathComponent("Agent Reminders/reminders.json") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("agent-reminders-store-" + UUID().uuidString)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func testRoundTrip() throws {
        let store = ReminderStore(url: file)
        XCTAssertEqual(store.load(), ReminderFile(), "missing = empty")
        var r = reminder(action: .resume, cwd: "/tmp")
        r.notes = "two\nlines"
        r.prompt = "Verbatim \"$(rm -rf ~)\" `x`\n"
        r.snoozedUntil = t0.addingTimeInterval(60)
        store.mutate { $0.reminders.append(r) }
        XCTAssertEqual(ReminderStore(url: file).load().reminders, [r])
        let json = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(json.contains(#""version" : 1"#))
        XCTAssertTrue(json.contains(#""dueAt" : "2027-01-15T09:00:00Z""#), json)
    }

    func testOwnerOnlyPermissions() throws {
        ReminderStore(url: file).mutate { $0.reminders.append(reminder()) }
        let fm = FileManager.default
        XCTAssertEqual(try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try fm.attributesOfItem(atPath: file.deletingLastPathComponent().path)[.posixPermissions] as? Int, 0o700)
    }

    func testWritesOnlyWhenChanged() throws {
        let store = ReminderStore(url: file)
        store.mutate { $0.reminders.append(reminder()) }
        let before = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        Thread.sleep(forTimeInterval: 0.05)
        store.mutate { _ in }
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date, before)
    }

    func testThrowingBodySavesNothing() {
        struct Stop: Error {}
        let store = ReminderStore(url: file)
        store.mutate { $0.reminders.append(reminder("aaaa0001")) }
        XCTAssertThrowsError(try store.mutate { file in
            file.reminders.append(reminder("aaaa0002"))
            throw Stop()
        })
        XCTAssertEqual(store.load().reminders.map(\.id), ["aaaa0001"])
    }

    /// Two stores on one file (the app and the CLI): the lock keeps every add.
    func testTwoStoresOnOneFileLoseNothing() {
        let a = ReminderStore(url: file), b = ReminderStore(url: file)
        DispatchQueue.concurrentPerform(iterations: 40) { i in
            (i.isMultiple(of: 2) ? a : b).mutate { $0.reminders.append(reminder(String(format: "bbbb%04d", i))) }
        }
        XCTAssertEqual(Set(a.load().reminders.map(\.id)).count, 40)
    }

    func testUnreadableFileWithoutRepairIsLeftAlone() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        let cli = ReminderStore(url: file, repair: false)
        XCTAssertEqual(cli.load(), ReminderFile())
        cli.mutate { $0.reminders.append(reminder()) }
        XCTAssertNotNil(cli.failure)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "not json", "nothing was written over it")
    }

    func testUnreadableFileWithRepairIsMovedAside() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        let app = ReminderStore(url: file)
        XCTAssertEqual(app.load(), ReminderFile())
        XCTAssertTrue(app.repaired)
        XCTAssertNil(app.failure)
        let broken = file.deletingLastPathComponent().appendingPathComponent("reminders.broken.json")
        XCTAssertEqual(try String(contentsOf: broken, encoding: .utf8), "not json")
        app.mutate { $0.reminders.append(reminder()) }
        XCTAssertEqual(ReminderStore(url: file).load().reminders.count, 1)
    }

    func testEveryUnreadableFileIsKept() throws {
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for n in 1...3 {
            try Data("broken \(n)".utf8).write(to: file)
            let app = ReminderStore(url: file)
            _ = app.load()
            XCTAssertEqual(app.repairedName, n == 1 ? "reminders.broken.json" : "reminders.broken-\(n).json")
        }
        for n in 1...3 {
            let copy = folder.appendingPathComponent(n == 1 ? "reminders.broken.json" : "reminders.broken-\(n).json")
            XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "broken \(n)")
        }
    }

    func testMissingKeysTakeDefaults() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: file)
        XCTAssertEqual(ReminderStore(url: file, repair: false).load(), ReminderFile())
        try Data(#"{"reminders":[{"id":"aaaa0001","title":"Old","dueAt":"2027-01-15T09:00:00Z"}]}"#.utf8).write(to: file)
        let cli = ReminderStore(url: file, repair: false)
        let r = try XCTUnwrap(cli.load().reminders.first)
        XCTAssertNil(cli.failure)
        XCTAssertEqual([r.id, r.title, r.notes, r.closedBy, r.prompt, r.createdBy], ["aaaa0001", "Old", "", "", "", "cli"])
        XCTAssertEqual(r.status, .scheduled)
        XCTAssertEqual(r.action, .remind)
        XCTAssertEqual(r.agent, .claude)
        XCTAssertEqual(r.createdAt, r.dueAt)
        XCTAssertFalse(r.closeWhenDone)
        XCTAssertNil(r.sessionID ?? r.cwd ?? r.launchedSessionID)
        XCTAssertNil(r.snoozedUntil ?? r.closedAt ?? r.launchedAt)
        try Data(#"{"version":1,"reminders":[{"title":"No id","dueAt":"2027-01-15T09:00:00Z"}]}"#.utf8).write(to: file)
        XCTAssertEqual(ReminderStore(url: file, repair: false).load(), ReminderFile(), "id is required")
    }

    /// A file from a newer Agent Reminders is refused by the CLI and the app alike: never repaired, moved or written over.
    func testNewerVersionIsRefusedNotRepaired() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let newer = #"{"version":2,"reminders":[{"id":"aaaa0001","kind":"future","action":"teleport"}]}"#
        try Data(newer.utf8).write(to: file)
        for repair in [false, true] {
            let store = ReminderStore(url: file, repair: repair)
            XCTAssertEqual(store.load(), ReminderFile())
            store.mutate { $0.reminders.append(reminder()) }
            XCTAssertFalse(store.repaired)
            XCTAssertTrue(store.failure?.contains("newer version of Agent Reminders (file version 2)") == true, store.failure ?? "")
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), newer, "byte for byte")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.deletingLastPathComponent().appendingPathComponent("reminders.broken.json").path))
    }

    func testRunRecordAtTheReminderPathIsRefusedByTheAppAndCLI() throws {
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try ReminderStore.encoder.encode(RunRecord())
        for repair in [false, true] {
            try data.write(to: file)
            let store = ReminderStore(url: file, repair: repair)
            _ = store.load()
            let failure = "\(file.path) is unreadable; nothing was changed (fix the file or move it aside)"
            XCTAssertEqual(store.failure, failure)
            XCTAssertFalse(store.repaired)
            let result = CLI.run(["add", "--title", "Example", "--in", "1h"], store: store, env: ["HOME": folder.path], now: t0)
            XCTAssertEqual(result.status, 1)
            XCTAssertEqual(result.error, "agent-reminders: " + failure)
            XCTAssertEqual(try Data(contentsOf: file), data)
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("reminders.broken.json").path))
        }
    }

    /// Only a missing file reads as empty; any other read error leaves the file alone in the app too.
    func testReadErrorIsNotEmpty() throws {
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)  // a folder where the file goes
        let app = ReminderStore(url: file)
        XCTAssertEqual(app.load(), ReminderFile())
        app.mutate { $0.reminders.append(reminder()) }
        XCTAssertFalse(app.repaired)
        XCTAssertTrue(app.failure?.contains("could not be read") == true, app.failure ?? "")
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory) && isDirectory.boolValue, "left alone")
    }

    /// A 0-byte file (a crash mid-create, `touch`) reads as empty: no failure, not moved aside, and the next change saves.
    func testEmptyFileIsEmpty() throws {
        for repair in [false, true] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
            let store = ReminderStore(url: file, repair: repair)
            XCTAssertEqual(store.load(), ReminderFile())
            XCTAssertNil(store.failure)
            XCTAssertFalse(store.repaired)
            store.mutate { $0.reminders.append(reminder()) }
            XCTAssertEqual(ReminderStore(url: file).load().reminders.count, 1)
            try FileManager.default.removeItem(at: file)
        }
    }

    func testMemoryStoreAndRunsDirectory() {
        let memory = ReminderStore(url: nil)
        memory.mutate { $0.reminders.append(reminder()) }
        XCTAssertEqual(memory.load().reminders.count, 1)
        XCTAssertNil(memory.runsDirectory)
        XCTAssertEqual(ReminderStore(url: file).runsDirectory, file.deletingLastPathComponent().appendingPathComponent("runs"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path), "a memory store touches no disk")
    }
}
