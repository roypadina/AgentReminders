import AgentRemindersCore
import XCTest
@testable import AgentReminders

/// What the launcher learns from the script it opened. The "terminal" is a plain zsh that runs the script in a temp folder.
final class AgentStartTests: XCTestCase {
    private var dir: URL!
    private var runs: URL { dir.appendingPathComponent("runs") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("agent-reminders-it's-start-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: dir) }

    /// `agent`: what stands in for the agent's program.
    private func launch(_ agent: String, opens: Bool = true) throws -> String? {
        var r = Reminder(id: "aaaa0001", title: "Check", dueAt: Date(), createdAt: Date(), createdBy: "user")
        (r.action, r.cwd, r.prompt) = (.new, dir.path, "Look.")
        let plan = try LaunchPlanner.plan(r, settings: LaunchSettings(launcher: .terminal, claudeCommand: agent), runID: "RUN", runsDir: runs, home: dir.path,
                                          newSessionID: UUID().uuidString, now: Date())
        let terminal = Process()
        defer { if opens { terminal.waitUntilExit() } }
        return AgentLauncher.run(plan, runsDir: runs, runner: { [dir] _, cwd, _, _, _ in
            guard opens else { return AgentLauncher.Run(status: 0) }
            terminal.executableURL = URL(fileURLWithPath: "/bin/zsh")
            terminal.arguments = ["-f", plan.scriptPath]
            terminal.currentDirectoryURL = cwd.map { URL(fileURLWithPath: $0) }
            terminal.environment = ["HOME": dir!.path, "PATH": "/usr/bin:/bin"]
            (terminal.standardInput, terminal.standardOutput, terminal.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice, FileHandle.nullDevice)
            do { try terminal.run() } catch { return AgentLauncher.Run(startError: error.localizedDescription) }
            return AgentLauncher.Run(status: 0)
        }, watch: AgentLauncher.Watch(start: opens ? 10 : 0.2, agent: 0.5)).error
    }

    func testAnAgentThatEndsAtOnceIsNotLaunched() throws {
        XCTAssertEqual(try launch("no-such-program"), "The agent ended at once with status 127. Its terminal window shows why")
        try FileManager.default.removeItem(at: runs)
        XCTAssertEqual(try launch("sh -c 'exit 3' --"), "The agent ended at once with status 3. Its terminal window shows why")
    }

    func testAnAgentThatRunsOrEndsWellIsLaunched() throws {
        XCTAssertNil(try launch("sh -c 'sleep 1; exit 3' --"))
        try FileManager.default.removeItem(at: runs)
        XCTAssertNil(try launch("true"))
    }

    /// A custom command can open the script later.
    func testAScriptThatNeverStartsCountsAsLaunched() throws {
        XCTAssertNil(try launch("true", opens: false))
    }
}
