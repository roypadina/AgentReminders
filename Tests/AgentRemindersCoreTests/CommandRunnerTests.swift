import XCTest
@testable import AgentRemindersCore

/// The shell-command runner, in a fake HOME (zsh -l reads that HOME's profile, never the real one).
final class CommandRunnerTests: XCTestCase {
    var home: FakeHome!

    override func setUpWithError() throws { home = try FakeHome() }
    override func tearDown() { home = nil }

    private var log: URL { home.url.appendingPathComponent("run.log") }

    private func run(_ command: String, env extra: [String: String] = [:], timeout: TimeInterval = 20,
                     outputMax: Int = CommandRunner.outputMax) throws -> (result: CommandRunner.Result, output: String) {
        let result = try CommandRunner.run(command, cwd: home.app, env: home.env.merging(extra) { $1 }, log: log, timeout: timeout,
                                           grace: 1, outputMax: outputMax)
        return (result, try String(contentsOf: log, encoding: .utf8))
    }

    func testRunsInTheFolderWithTheStrippedEnvironment() throws {
        let ran = try run(#"pwd; echo "token=${GH_TOKEN:-none} session=${CLAUDE_CODE_SESSION_ID:-none} keep=$KEEP"; echo err >&2"#,
                          env: ["GH_TOKEN": "secret", "CLAUDE_CODE_SESSION_ID": sessionA, "KEEP": "yes"])
        XCTAssertEqual(ran.result, CommandRunner.Result(status: 0, timedOut: false))
        // pwd prints the physical path (/private/var/… for the temp folder).
        XCTAssertTrue(ran.output.hasSuffix(home.app.replacingOccurrences(of: "/private", with: "") + "\ntoken=none session=none keep=yes\nerr\n"), ran.output)
        let attributes = try FileManager.default.attributesOfItem(atPath: log.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600, "the log is owner-only")
    }

    func testRecordsTheExitStatus() throws {
        XCTAssertEqual(try run("exit 23").result.status, 23)
        XCTAssertEqual(try run("kill -TERM $$").result.status, 128 + 15, "killed by a signal: 128 + the signal")
        XCTAssertEqual(try run("read line; echo \"[$line]\"").output, "[]\n", "stdin is empty")
    }

    func testCapsTheOutput() throws {
        let ran = try run("head -c 5000 /dev/zero | tr '\\0' x; echo; echo after", outputMax: 1000)
        XCTAssertEqual(ran.result.status, 0, "the rest is drained, so the command never stalls")
        XCTAssertTrue(ran.output.hasPrefix(String(repeating: "x", count: 1000) + "\n[Agent Reminders: output cut at 1000 bytes]"), String(ran.output.prefix(40)))
    }

    /// A timeout ends the whole process group, a background child too.
    func testTimeoutKillsTheProcessGroup() throws {
        let pidFile = home.url.appendingPathComponent("child.pid").path
        let start = Date()
        let ran = try run("sh -c 'echo $$ > \(pidFile); exec sleep 30' & sleep 30", timeout: 1)
        XCTAssertTrue(ran.result.timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        XCTAssertTrue(ran.output.contains(CommandRunner.timeoutMessage))
        let child = try XCTUnwrap(Int32(String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        var gone = false
        for _ in 0..<20 where !gone {
            gone = kill(child, 0) == -1 && errno == ESRCH
            if !gone { Thread.sleep(forTimeInterval: 0.1) }
        }
        XCTAssertTrue(gone, "the background child was killed too")
    }

    func testAMissingFolderThrows() {
        XCTAssertThrowsError(try CommandRunner.run("true", cwd: home.path + "/nope", env: home.env, log: log))
    }
}
