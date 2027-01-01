import XCTest
@testable import AgentRemindersCore

final class CommandTextTests: XCTestCase {
    func testWindowsLineEndsAreSavedAsPlainOnes() throws {
        let home = try FakeHome()
        let file = home.url.appendingPathComponent("run.sh")
        func add(_ command: String, rule: String? = nil) throws -> (error: String, saved: Reminder?) {
            try Data(command.utf8).write(to: file)
            let store = ReminderStore(url: nil)
            let result = CLI.run(["add", "--title", "Build", "--in", "1h", "--cwd", home.app, "--run-file", file.path] + (rule.map { ["--if-late", "1h", "command=" + $0] } ?? []),
                                 store: store, env: home.env, now: t0)
            return (result.error, store.load().reminders.first)
        }
        let saved = try add("echo one\r\necho two\r\n", rule: "echo late\r\ntrue").saved
        XCTAssertEqual(saved?.command, "echo one\necho two\n")
        XCTAssertEqual(saved?.lateRules.first?.text, "echo late\ntrue")
        XCTAssertTrue(try add("echo one\recho two").error.contains("control or invisible"), "a carriage return alone hides text")
        // Exactly 8 KB once the line ends are plain.
        let lines = String(repeating: "true   \r\n", count: 1024)
        XCTAssertEqual(try add(lines).saved?.command.utf8.count, Reminder.commandMaxBytes)
        XCTAssertTrue(try add(lines + "x").error.contains("longer than 8 KB"))
    }

    func testAFullDiskIsSaid() throws {
        let home = try FakeHome()
        let log = home.url.appendingPathComponent("run.log")
        let lost = try CommandRunner.run("echo one; exit 3", cwd: home.app, env: home.env, log: log, write: { _, _ in throw CocoaError(.fileWriteOutOfSpace) })
        XCTAssertEqual(lost, CommandRunner.Result(status: 3, timedOut: false, outputLost: true))
        XCTAssertFalse(try CommandRunner.run("echo one", cwd: home.app, env: home.env, log: log).outputLost)
    }
}
