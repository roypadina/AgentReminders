import AgentRemindersCore
import XCTest
@testable import AgentReminders

/// `AgentLauncher.run` against a fake runner: canned answers per `ghostex` subcommand, no process ever starts.
final class LauncherTests: XCTestCase {
    private final class FakeRunner {
        var answers: [String: (status: Int32?, stdout: String)]
        private(set) var calls: [[String]] = []
        private(set) var environments: [[String: String]] = []
        private(set) var timeouts: [TimeInterval] = []
        init(_ answers: [String: (Int32?, String)]) { self.answers = answers }

        /// The `ghostex` subcommand, or "launch" for the launch line.
        static func name(_ arguments: [String]) -> String { arguments.count > 3 ? arguments[3] : "launch" }
        var names: [String] { calls.map(Self.name) }

        func run(_ arguments: [String], _ cwd: String?, _ environment: [String: String], _ captureStdout: Bool, _ timeout: TimeInterval) -> AgentLauncher.Run {
            calls.append(arguments)
            environments.append(environment)
            timeouts.append(timeout)
            guard let answer = answers[Self.name(arguments)] else {
                XCTFail("no answer for \(arguments)")
                return AgentLauncher.Run(status: 1)
            }
            return AgentLauncher.Run(status: answer.status, stdout: Data(answer.stdout.utf8))
        }
    }

    private let session = "0f3c2a1e-0000-4000-8000-000000000001"
    private let notRunning = #"{"agentSessionId":"X","focused":false,"ok":true,"reason":"notRunning"}"#
    private var dir: URL!
    private var runs: URL { dir.appendingPathComponent("runs") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("agent-reminders-launcher-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: dir) }

    private func plan(_ action: ReminderAction = .resume, automatic: Bool, _ launcher: Launcher = .ghostex,
                      change: (inout LaunchSettings) -> Void = { _ in }) throws -> LaunchPlan {
        var settings = LaunchSettings(launcher: launcher)
        change(&settings)
        var r = Reminder(id: "aaaa0001", title: "Check", dueAt: Date(), createdAt: Date(), createdBy: "user")
        r.action = action
        r.cwd = dir.path
        r.prompt = "Look."
        if action == .resume { r.sessionID = session }
        return try LaunchPlanner.plan(r, settings: settings, runID: "RUN", runsDir: runs, home: dir.path, newSessionID: UUID().uuidString,
                                      now: Date(), automatic: automatic)
    }

    private func listed(_ status: String, id: String? = nil) -> String {
        #"{"ok":true,"sessions":[{"globalRef":"S1:P1:G9","agentSessionId":"other","status":"running"},{"globalRef":"S1:P1:G2","agentSessionId":"\#(id ?? session)","status":"\#(status)"}]}"#
    }

    private func ghostex(_ changes: [String: (Int32?, String)] = [:]) -> FakeRunner {
        let base: [String: (Int32?, String)] = [
            "sessions": (0, listed("running")), "focus": (0, #"{"ok":true,"session":{"globalRef":"S1:P1:G2"},"shown":true}"#),
            "queue-session-chat-prompt": (0, "{}"), "projects": (0, #"{"projects":[{"projectId":"P1","path":"/w"}]}"#),
            "launch": (0, #"{"ok":true,"session":{"globalRef":"S1:P1:G7"}}"#),
        ]
        return FakeRunner(base.merging(changes) { $1 })
    }

    private func run(_ plan: LaunchPlan, _ fake: FakeRunner) -> (error: String?, note: String, timedOut: Bool) {
        AgentLauncher.run(plan, runsDir: runs, runner: fake.run)
    }

    func testAnAutomaticRunNeverFocuses() throws {
        for status in ["running", "sleep"] {
            let open = ghostex(["sessions": (0, listed(status))])
            let sent = run(try plan(automatic: true), open)
            XCTAssertNil(sent.error, status)
            XCTAssertEqual(sent.note, " (sent to running session, not shown)")
            XCTAssertEqual(open.names, ["sessions", "queue-session-chat-prompt"], "looks, then sends: no focus, no second copy")
            XCTAssertEqual(open.calls[1][4], "S1:P1:G2", "to that session's ref")
            XCTAssertTrue(open.calls[1][5].contains(runs.path + "/RUN.prompt.md"))
        }
        XCTAssertTrue(try String(contentsOf: runs.appendingPathComponent("RUN.prompt.md"), encoding: .utf8).contains("Look."))

        for rows in [#"{"ok":true,"sessions":[]}"#, listed("unknown"), listed("running", id: "another")] {
            let closed = ghostex(["sessions": (0, rows)])
            let started = run(try plan(automatic: true), closed)
            XCTAssertNil(started.error)
            XCTAssertEqual(started.note, " (not shown)")
            XCTAssertEqual(closed.names, ["sessions", "projects", "launch"])
            XCTAssertEqual(closed.environments.last?["AGENT_REMINDERS_GHOSTEX_PROJECT"], "P1")
        }

        let new = ghostex()
        XCTAssertEqual(run(try plan(.new, automatic: true), new).note, " (not shown)")
        XCTAssertEqual(new.names, ["projects", "launch"])
    }

    func testAClickShowsByDefault() throws {
        let open = ghostex()
        XCTAssertEqual(run(try plan(automatic: false), open).note, " (focused running session)")
        XCTAssertEqual(open.names, ["focus", "queue-session-chat-prompt"])
        XCTAssertEqual(open.calls[0].dropFirst(4), ["--agent-session-id", session, "--agent", "claude", "--if-running", "--json"])
        XCTAssertEqual(open.calls[1][4], "S1:P1:G2")

        let new = ghostex()
        XCTAssertEqual(run(try plan(.new, automatic: false), new).note, "")
        XCTAssertEqual(new.names, ["projects", "launch", "focus"])
        XCTAssertEqual(new.calls[2].dropFirst(3), ["focus", "S1:P1:G7"])
        XCTAssertEqual(run(try plan(.new, automatic: false), ghostex(["focus": (1, "")])).note, " (not focused)", "no failure")
    }

    func testTheSettingsSwapBothChoices() throws {
        let click = ghostex()
        _ = run(try plan(automatic: false) { $0.clickFocus = .keep }, click)
        XCTAssertFalse(click.names.contains("focus"))
        let automatic = ghostex()
        _ = run(try plan(automatic: true) { $0.autoFocus = .show }, automatic)
        XCTAssertEqual(automatic.names.first, "focus")
    }

    /// No usable answer to "is it open?": asked twice, then an error; never a second copy.
    func testNoAnswerFromGhostexStartsNothing() throws {
        for (automatic, command) in [(true, "sessions"), (false, "focus")] {
            for answer: (Int32?, String) in [(nil, ""), (1, ""), (1, #"{"ok":false,"error":"boom"}"#)] {
                let fake = ghostex([command: answer])
                XCTAssertTrue(try XCTUnwrap(run(try plan(automatic: automatic), fake).error).contains("did not answer"))
                XCTAssertEqual(fake.names, [command, command])
            }
        }
        // Exit 3 is Ghostex's "not running": an answer.
        let closed = ghostex(["focus": (3, notRunning)])
        XCTAssertNil(run(try plan(automatic: false), closed).error)
        XCTAssertEqual(closed.names, ["focus", "projects", "launch", "focus"])
        XCTAssertTrue(try XCTUnwrap(run(try plan(.new, automatic: true), ghostex(["projects": (1, "")])).error).contains("did not answer"))
        XCTAssertTrue(try XCTUnwrap(run(try plan(.new, automatic: true), ghostex(["projects": (0, #"{"projects":[]}"#)])).error).contains("no project"))
    }

    /// The reminder must not count as launched when its text did not arrive.
    func testAFailedSendIsAnErrorAndStartsNothing() throws {
        for automatic in [true, false] {
            let fake = ghostex(["queue-session-chat-prompt": (1, "")])
            XCTAssertTrue(try XCTUnwrap(run(try plan(automatic: automatic), fake).error).contains("prompt not sent"))
            XCTAssertFalse(fake.names.contains("launch"))
        }
    }

    func testATimedOutSendMayHaveReachedTheOpenSession() throws {
        for automatic in [true, false] {
            let fake = ghostex(["queue-session-chat-prompt": (nil, "")])
            let result = run(try plan(automatic: automatic), fake)
            XCTAssertTrue(result.timedOut)
            XCTAssertTrue(try XCTUnwrap(result.error).contains("may have been sent"))
            XCTAssertEqual(fake.names, [automatic ? "sessions" : "focus", "queue-session-chat-prompt"])
        }
    }

    func testTheLaunchLineKeepsItsOwnTimeout() throws {
        let ghostty = FakeRunner(["launch": (nil, "")])
        let p = try plan(automatic: true, .ghostty)
        let result = run(p, ghostty)
        XCTAssertEqual(result.error, p.timeout.message)
        XCTAssertTrue(result.timedOut)
        XCTAssertEqual(ghostty.timeouts, [60])
    }
}
