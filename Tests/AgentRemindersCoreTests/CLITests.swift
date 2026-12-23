import XCTest
@testable import AgentRemindersCore

final class CLITests: XCTestCase {
    var home: FakeHome!
    var store: ReminderStore!
    var env: [String: String] = [:]
    var stdin = Data()
    var appRunning = false

    override func setUpWithError() throws {
        home = try FakeHome()
        store = ReminderStore(url: nil)
        env = home.env
    }

    override func tearDown() { home = nil }

    /// Inside a session `add` needs a name and a subject: `inSession` sets these and `run` adds them to every `add`.
    var named: [String] = []

    @discardableResult
    func run(_ args: String..., settings: LaunchSettings = LaunchSettings()) -> (output: String, error: String, status: Int32) {
        CLI.run(args.first == "add" ? args + named : args, store: store, env: env, now: t0, appRunning: { [appRunning] in appRunning }, settings: { settings }, version: "0.1.0",
                stdin: { [stdin] in stdin })
    }

    func object(_ output: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any], output)
    }

    /// Adds a remind-only reminder and returns its id.
    func add(_ extra: String...) throws -> String {
        let result = CLI.run(["add", "--title", "Check the soak", "--in", "1h", "--json"] + extra, store: store, env: env, now: t0)
        XCTAssertEqual(result.status, 0, result.error)
        return try object(result.output)["id"] as! String
    }

    func inSession(_ id: String = sessionA) {
        env["CLAUDE_CODE_SESSION_ID"] = id
        named = ["--session-name", "deploy-check", "--subject", "Watching the staging deploy"]
    }

    // MARK: Invocation

    func testIsCLIInvocation() {
        XCTAssertTrue(CLI.isCLIInvocation(["add"], program: "/Applications/AgentReminders.app/Contents/MacOS/AgentReminders"))
        XCTAssertTrue(CLI.isCLIInvocation(["--help"], program: "x"))
        XCTAssertTrue(CLI.isCLIInvocation(["--version"], program: "x"))
        XCTAssertTrue(CLI.isCLIInvocation([], program: "/opt/homebrew/bin/agent-reminders"))
        XCTAssertFalse(CLI.isCLIInvocation([], program: "/Applications/AgentReminders.app/Contents/MacOS/AgentReminders"))
        XCTAssertFalse(CLI.isCLIInvocation(["-psn_0_12345"], program: "Agent Reminders"))
        XCTAssertFalse(CLI.isCLIInvocation(["-NSDocumentRevisionsDebugMode", "YES"], program: "Agent Reminders"))
        XCTAssertFalse(CLI.isCLIInvocation(["-ApplePersistenceIgnoreState", "YES"], program: "Agent Reminders"))
        XCTAssertTrue(CLI.isCLIInvocation(["--bogus"], program: "Agent Reminders"), "an unknown option is the CLI's usage error, not the app")
        XCTAssertTrue(CLI.isCLIInvocation(["-x"], program: "Agent Reminders"))
        XCTAssertTrue(CLI.isCLIInvocation(["-psn_0_12345"], program: "/opt/homebrew/bin/agent-reminders"), "as agent-reminders: always the CLI")
        XCTAssertTrue(CLI.isCLIInvocation(["--bogus"], program: "agent-reminders"))
    }

    func testHelpOnlyAsTheCommandOrRightAfterIt() throws {
        XCTAssertEqual(run("help").output, CLI.help)
        XCTAssertEqual(run("-h").output, CLI.help)
        XCTAssertEqual(run("list", "-h").output, CLI.help)
        let added = try object(run("add", "--title", "--help", "--in", "1h", "--json").output)
        XCTAssertEqual(added["title"] as? String, "--help", "a value, not a help request")
        XCTAssertEqual(run("list", "--state", "all", "--help").status, 2, "unknown option")
    }

    func testEmptyInlineValueDoesNotTakeTheNextArgument() throws {
        XCTAssertEqual(run("add", "--title=", "--in", "1h").status, 2, "--title is empty")
        XCTAssertEqual(run("list", "--json=").status, 2, "a flag takes no value")
        XCTAssertTrue(store.load().reminders.isEmpty)
        let added = try object(run("add", "--title=x", "--in=1h", "--notes=", "--json").output)
        XCTAssertNil(added["notes"], "empty notes; --json stays an option")
    }

    func testHelpVersionAndUsageErrors() {
        XCTAssertEqual(run("--help").output, CLI.help)
        XCTAssertEqual(run("add", "--help").status, 0)
        XCTAssertTrue(CLI.help.contains("Made by Roy Padina") && CLI.help.contains("ko-fi.com/roypadina"))
        XCTAssertEqual(run("--version").output, "0.1.0")
        for args in [["frobnicate"], ["run", "aaaa"], ["add", "--title", "x"], ["add", "--in", "1h"], ["add", "--title", "x", "--in", "1h", "--at", "10:00"],
                     ["add", "--title", "x", "--in", "1h", "--bogus"], ["add", "--title", "x", "--title", "y", "--in", "1h"],
                     ["add", "--title", "x", "--in"], ["add", "--title", "\u{7}\u{200B}", "--in", "1h"], ["list", "--state", "late"], ["show"],
                     ["show", "a", "b"], ["setup"], ["setup", "install"], ["setup", "install", "--claude", "--codex"]] {
            let r = CLI.run(args, store: store, env: env, now: t0)
            XCTAssertEqual(r.status, 2, "\(args)")
            XCTAssertTrue(r.error.hasPrefix("agent-reminders: ") && !r.error.contains("\n"), "one stderr line: \(r.error)")
        }
        XCTAssertTrue(store.load().reminders.isEmpty)
    }

    // MARK: add

    func testAddRemindOnlyJSONShape() throws {
        let result = run("add", "--title", "Check\nthe\u{200B} soak", "--in", "2d23h", "--notes", "first\nsecond", "--json")
        XCTAssertEqual(result.status, 0, result.error)
        let json = try object(result.output)
        XCTAssertEqual(json["title"] as? String, "Check the soak", "cleaned")
        XCTAssertEqual(json["state"] as? String, "upcoming")
        XCTAssertEqual(json["due_at"] as? String, "2027-01-18T07:00:00Z")
        XCTAssertEqual(json["fires_in"] as? String, "2d 23h")
        XCTAssertEqual(json["action"] as? String, "remind")
        XCTAssertEqual(json["created_by"] as? String, "cli", "no session, no --by")
        XCTAssertEqual(json["notes"] as? String, "first\nsecond")
        XCTAssertEqual(json["close_when_done"] as? Bool, false)
        XCTAssertEqual(json["app_running"] as? Bool, false)
        XCTAssertEqual(json["warning"] as? String, CLI.notRunningWarning)
        XCTAssertNil(json["session"])
        XCTAssertNotNil((json["id"] as? String)?.wholeMatch(of: #/[0-9a-f]{8}/#))
        let stored = store.load().reminders[0]
        XCTAssertEqual([stored.createdAt, stored.dueAt], [t0, t0.addingTimeInterval(2 * 86_400 + 23 * 3600)])
        XCTAssertNil(stored.cwd, "remind-only keeps no folder unless given")
    }

    func testAddPlainAndAppRunning() {
        appRunning = true
        let plain = run("add", "--title", "x", "--in", "90m")
        XCTAssertTrue(plain.output.hasPrefix("Reminder ") && plain.output.hasSuffix("(in 1h 30m): remind you."), plain.output)
        appRunning = false
        XCTAssertTrue(run("add", "--title", "x", "--in", "90m").output.hasSuffix("\n" + CLI.notRunningWarning))
        appRunning = true
        let json = run("add", "--title", "x", "--in", "90m", "--json").output
        XCTAssertFalse(json.contains("warning"))
        XCTAssertTrue(json.contains(#""app_running" : true"#))
    }

    func testResumeSelfUsesTheTranscriptsLaunchFolder() throws {
        XCTAssertEqual(run("add", "--title", "x", "--in", "1h", "--resume-self", "--prompt", "Go").error,
                       "agent-reminders: --resume-self works only inside Claude Code; pass --resume <session-id> (see agent-reminders --help)")
        inSession()
        let missing = run("add", "--title", "x", "--in", "1h", "--resume-self", "--prompt", "Go")
        XCTAssertEqual(missing.status, 1, "no transcript")
        try home.transcript([#"{"type":"summary"}"#, FakeHome.cwdLine(home.app)])
        let result = run("add", "--title", "x", "--in", "1h", "--resume-self", "--prompt", "Go", "--json")
        XCTAssertEqual(result.status, 0, result.error)
        let json = try object(result.output)
        XCTAssertEqual(json["session"] as? String, sessionA)
        XCTAssertEqual(json["cwd"] as? String, home.app, "the launch folder, not $PWD")
        XCTAssertEqual(json["created_by"] as? String, sessionA)
        XCTAssertEqual(json["action"] as? String, "resume")
        XCTAssertTrue(run("add", "--title", "x", "--in", "1h", "--resume-self", "--prompt", "Go").output.contains(": resume this session."))
        let explicit = try object(run("add", "--title", "x", "--in", "1h", "--resume-self", "--prompt", "Go", "--cwd", "~/Code/other", "--json").output)
        XCTAssertEqual(explicit["cwd"] as? String, home.other, "--cwd wins")
        XCTAssertEqual(run("add", "--title", "x", "--in", "1h", "--resume-self", "--agent", "codex", "--prompt", "Go").status, 2)
        env["CLAUDE_CODE_SESSION_ID"] = ""
        XCTAssertEqual(run("add", "--title", "x", "--in", "1h", "--resume-self", "--prompt", "Go").status, 2, "empty = missing")
    }

    /// `--by user|launch|cli` can't pose as the user, a launch or the command.
    func testByCannotPoseAsTheApp() throws {
        let added = try object(run("add", "--title", "x", "--in", "1h", "--by", "user", "--json").output)
        XCTAssertEqual(added["created_by"] as? String, "cli")
        let id = try XCTUnwrap(added["id"] as? String)
        XCTAssertEqual(try object(run("done", id, "--by", "launch", "--json").output)["closed_by"] as? String, "cli")
    }

    /// A session under a non-default `CLAUDE_CONFIG_DIR` records it, but only when the transcript is in it.
    func testResumeRecordsANonDefaultConfigDir() throws {
        inSession()
        try home.transcript([FakeHome.cwdLine(home.app)], config: "profile2")
        env["CLAUDE_CONFIG_DIR"] = home.path + "/profile2"
        XCTAssertEqual(run("add", "--title", "x", "--in", "1h", "--resume-self", "--prompt", "Go").status, 0)
        XCTAssertEqual(store.load().reminders.last?.configDir, home.path + "/profile2")
        try home.transcript([FakeHome.cwdLine(home.app)], id: sessionB)  // in ~/.claude, not in profile2
        XCTAssertEqual(run("add", "--title", "x", "--in", "1h", "--resume", sessionB, "--prompt", "Go").status, 0)
        XCTAssertNil(store.load().reminders.last?.configDir, "the transcript is not in profile2")
        env["CLAUDE_CONFIG_DIR"] = home.path + "/.claude"
        XCTAssertEqual(run("add", "--title", "x", "--in", "1h", "--resume", sessionB, "--prompt", "Go").status, 0)
        XCTAssertNil(store.load().reminders.last?.configDir, "the default is never recorded")
        let id = try XCTUnwrap(store.load().reminders.first?.id)
        XCTAssertEqual(run("edit", id, "--new-session").status, 0)
        XCTAssertNil(store.load().reminders.first?.configDir, "a changed action drops it")
    }

    func testResumeOtherAndCodex() throws {
        try home.transcript([FakeHome.cwdLine(home.app)], id: sessionB)
        let claude = try object(run("add", "--title", "x", "--in", "1h", "--resume", sessionB, "--prompt", "Go", "--by", "planner", "--json").output)
        XCTAssertEqual([claude["session"], claude["cwd"], claude["created_by"]] as? [String], [sessionB, home.app, "planner"])
        XCTAssertEqual(run("add", "--title", "x", "--in", "1h", "--resume", "../etc", "--prompt", "Go").status, 2)
        XCTAssertEqual(run("add", "--title", "x", "--in", "1h", "--resume", "no-such-session", "--prompt", "Go").status, 1)
        let codex = try object(run("add", "--title", "x", "--in", "1h", "--resume", "thread.7", "--agent", "codex", "--prompt", "Go", "--json").output)
        XCTAssertEqual([codex["agent"], codex["session"], codex["cwd"]] as? [String], ["codex", "thread.7", home.other], "Codex: $PWD, no transcript needed")
    }

    func testNewSession() throws {
        stdin = Data("Line one\n--not-an-option \"$(x)\"\n".utf8)
        let result = run("add", "--title", "x", "--at", "2027-01-16", "--new-session", "--cwd", home.app, "--prompt-file", "-", "--close-when-done", "--json")
        XCTAssertEqual(result.status, 0, result.error)
        let json = try object(result.output)
        XCTAssertEqual([json["action"], json["agent"], json["cwd"]] as? [String], ["new", "claude", home.app])
        XCTAssertEqual(json["close_when_done"] as? Bool, true)
        XCTAssertEqual(store.load().reminders[0].prompt, "Line one\n--not-an-option \"$(x)\"\n", "verbatim")
        let file = home.url.appendingPathComponent("prompt.md")
        try Data("From a file".utf8).write(to: file)
        XCTAssertEqual(run("add", "--title", "x", "--in", "1h", "--new-session", "--prompt-file", file.path).status, 0)
        XCTAssertEqual(store.load().reminders.last?.prompt, "From a file")
        XCTAssertEqual(store.load().reminders.last?.cwd, home.other, "$PWD")
        XCTAssertTrue(run("add", "--title", "x", "--in", "1h", "--new-session", "--agent", "codex", "--prompt", "Go").output
            .contains("start a new Codex session in ~/Code/other"))
    }

    func testAddValidation() throws {
        for args in [["--new-session"], ["--new-session", "--prompt", "  \n"], ["--resume-self", "--new-session", "--prompt", "x"],
                     ["--new-session", "--prompt", "x", "--prompt-file", "-"], ["--prompt", "x"], ["--new-session", "--prompt", "x", "--cwd", "/no/such"],
                     ["--new-session", "--prompt", "x", "--cwd", home.app + "/../other"], ["--new-session", "--prompt", "x", "--cwd", "Code/app"],
                     ["--new-session", "--prompt", "x", "--agent", "gpt"], ["--new-session", "--prompt-file", "/no/such/file"]] {
            XCTAssertEqual(CLI.run(["add", "--title", "x", "--in", "1h"] + args, store: store, env: env, now: t0).status, 2, "\(args)")
        }
        XCTAssertEqual(run("add", "--title", "x", "--at", "2027-01-15 07:00").status, 2, "past")
        XCTAssertEqual(run("add", "--title", "x", "--in", "400d").status, 2)
        XCTAssertTrue(store.load().reminders.isEmpty)
    }

    func testPromptCapIs32KB() {
        stdin = Data(String(repeating: "x", count: 32 * 1024).utf8)
        XCTAssertEqual(run("add", "--title", "x", "--in", "1h", "--new-session", "--prompt-file", "-").status, 0)
        stdin.append(Data("y".utf8))
        let over = run("add", "--title", "x", "--in", "1h", "--new-session", "--prompt-file", "-")
        XCTAssertEqual(over.status, 2)
        XCTAssertTrue(over.error.contains("32 KB"))
    }

    func testAtMost500Scheduled() throws {
        store.mutate { file in
            file.reminders = (0..<500).map { reminder(String(format: "%08x", $0)) }
            file.reminders[0].status = .done
        }
        XCTAssertEqual(run("add", "--title", "x", "--in", "1h").status, 0, "a closed one doesn't count")
        let refused = run("add", "--title", "x", "--in", "1h")
        XCTAssertEqual(refused.status, 1)
        XCTAssertEqual(store.load().reminders.count, 501)
    }

    // MARK: list, show

    func testListFiltersAndOrder() throws {
        store.mutate { file in
            file.reminders = [reminder("aaaa0001", due: t0.addingTimeInterval(7200)), reminder("aaaa0002", due: t0.addingTimeInterval(-60)),
                              reminder("aaaa0003", due: t0.addingTimeInterval(600), action: .new, cwd: home.app)]
            file.reminders[2].agent = .codex
            file.reminders[2].createdBy = sessionB
            var snoozed = reminder("aaaa0004", due: t0.addingTimeInterval(-600))
            snoozed.snoozedUntil = t0.addingTimeInterval(300)
            file.reminders.append(snoozed)
            file.reminders.append(try! reminder("aaaa0005").closed(.done, by: "user", now: t0).get())
        }
        func ids(_ args: String...) throws -> [String] {
            let r = CLI.run(["list", "--json"] + args, store: store, env: env, now: t0)
            XCTAssertEqual(r.status, 0, r.error)
            return try (JSONSerialization.jsonObject(with: Data(r.output.utf8)) as! [[String: Any]]).map { $0["id"] as! String }
        }
        XCTAssertEqual(try ids(), ["aaaa0002", "aaaa0004", "aaaa0003", "aaaa0001"], "active: due first, then by fireAt")
        XCTAssertEqual(try ids("--state", "all").last, "aaaa0005")
        XCTAssertEqual(try ids("--state", "due"), ["aaaa0002"])
        XCTAssertEqual(try ids("--state", "snoozed"), ["aaaa0004"])
        XCTAssertEqual(try ids("--state", "upcoming"), ["aaaa0003", "aaaa0001"])
        XCTAssertEqual(try ids("--state", "done"), ["aaaa0005"])
        XCTAssertEqual(try ids("--agent", "codex"), ["aaaa0003"])
        XCTAssertEqual(try ids("--cwd", "~/Code/app/"), ["aaaa0003"])
        XCTAssertEqual(try ids("--session", sessionB), ["aaaa0003"], "created by that session")
        XCTAssertEqual(run("list", "--session", "self").status, 2, "outside Claude Code")
        inSession()
        XCTAssertEqual(try ids("--session", "self"), ["aaaa0002", "aaaa0004", "aaaa0001"])
        let plain = run("list").output.split(separator: "\n")
        XCTAssertEqual(plain.count, 4)
        XCTAssertTrue(plain[0].hasPrefix("aaaa0002  due        "), String(plain[0]))
        XCTAssertTrue(plain[0].hasSuffix("  remind   Check the soak"))
        XCTAssertEqual(run("list", "--state", "dismissed").output, "No reminders.")
    }

    func testShowAndIDPrefixes() throws {
        store.mutate { $0.reminders = [reminder("abcd1111", action: .new, cwd: home.app), reminder("abcd2222")] }
        let json = try object(run("show", "abcd1", "--json").output)
        XCTAssertEqual(json["id"] as? String, "abcd1111")
        XCTAssertEqual(json["prompt"] as? String, "Look at the dashboard.", "show has the full prompt")
        let rows = try JSONSerialization.jsonObject(with: Data(run("list", "--json").output.utf8)) as? [[String: Any]]
        XCTAssertEqual(rows?.count, 2)
        XCTAssertTrue(rows?.allSatisfy { $0["prompt"] == nil } == true, "list does not")
        XCTAssertTrue(run("show", "ABCD2222").output.hasPrefix("abcd2222  Check the soak\nstate: upcoming"))
        XCTAssertEqual(run("show", "abcd").status, 1, "ambiguous")
        XCTAssertTrue(run("show", "abcd").error.contains("ambiguous: abcd1111, abcd2222"))
        XCTAssertEqual(run("show", "abc").status, 2, "shorter than 4")
        XCTAssertEqual(run("show", "ffff").status, 1, "not found")
    }

    func testShowPlanStartsNothing() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agent-reminders-plan-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        store = ReminderStore(url: dir.appendingPathComponent("reminders.json"))
        store.mutate { $0.reminders = [reminder("abcd1111", action: .resume, cwd: home.app), reminder("abcd2222")] }
        try home.transcript([FakeHome.cwdLine(home.app)])
        let plain = run("show", "abcd1111", "--plan", settings: LaunchSettings(launcher: .ghostex))
        XCTAssertEqual(plain.status, 0, plain.error)
        XCTAssertTrue(plain.output.contains("opens in: Ghostex (focuses the session when it already runs there)\n  shows:    Open & Show\n"), plain.output)
        XCTAssertTrue(plain.output.contains("command:  \\claude --resume '\(sessionA)' \"$(< '\(dir.path)/runs/abcd1111-"))
        XCTAssertTrue(plain.output.contains("What to do:\nLook at the dashboard."))
        let json = try object(run("show", "abcd1111", "--plan", "--json").output)
        XCTAssertEqual([json["launcher"], json["cwd"]] as? [String], ["terminal", home.app])
        XCTAssertEqual(json["focus_if_running"] as? Bool, false)
        store.mutate { $0.reminders[0].auto = true }
        var allowed = LaunchSettings(launcher: .ghostex)
        allowed.allowAutomaticRuns = true
        let automatic = try object(run("show", "abcd1111", "--plan", "--json", settings: allowed).output)
        XCTAssertEqual(automatic["focus"] as? String, "keep")
        XCTAssertEqual([automatic["focus_if_running"], automatic["reuse_if_running"]] as? [Bool], [false, true])
        XCTAssertTrue(run("show", "abcd1111", "--plan", settings: allowed).output.contains("Ghostex (sends it to the session when it already runs there)\n  shows:    Open Without Showing\n"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("runs").path), "no run files written")
        XCTAssertEqual(run("show", "abcd2222", "--plan").status, 1, "remind-only: nothing to launch")
        try FileManager.default.removeItem(at: home.url.appendingPathComponent(".claude/projects/-Code-app/\(sessionA).jsonl"))
        try home.transcript([FakeHome.cwdLine(home.app)], id: sessionB)
        XCTAssertEqual(run("show", "abcd1111", "--plan").error, "agent-reminders: The session's transcript is gone: \(sessionA)")
    }

    // MARK: Changes

    func testSnoozeDoneDismissReopenRm() throws {
        let id = try add()
        XCTAssertEqual(run("snooze", id, "--in", "10m").status, 1, "not due yet")
        XCTAssertTrue(run("snooze", id, "--in", "10m").error.contains("not due yet"))
        let due = CLI.run(["snooze", id, "--in", "10m", "--json"], store: store, env: env, now: t0.addingTimeInterval(3600))
        XCTAssertEqual(try object(due.output)["state"] as? String, "snoozed")
        XCTAssertEqual(store.load().reminders[0].snoozedUntil, t0.addingTimeInterval(4200))
        XCTAssertEqual(run("snooze", id).status, 2)
        inSession()
        XCTAssertEqual(run("done", id).output, "Reminder \(id) marked as done.")
        XCTAssertEqual(store.load().reminders[0].closedBy, sessionA, "default --by is the session")
        XCTAssertEqual(run("done", id).status, 1, "closed already")
        XCTAssertEqual(run("dismiss", id).status, 1)
        XCTAssertEqual(run("reopen", id).output, "Reminder \(id) reopened: upcoming.")
        XCTAssertNil(store.load().reminders[0].snoozedUntil)
        XCTAssertEqual(run("reopen", id).status, 1, "scheduled already")
        XCTAssertEqual(try object(run("cancel", id, "--by", "tidy\u{7}up", "--json").output)["closed_by"] as? String, "tidy up")
        XCTAssertEqual(store.load().reminders[0].status, .dismissed)
        XCTAssertEqual(run("rm", id).output, "Reminder \(id) deleted.")
        XCTAssertTrue(store.load().reminders.isEmpty)
        XCTAssertEqual(run("rm", id).status, 1)
    }

    func testEdit() throws {
        let id = try add()
        store.mutate { $0.reminders[0].snoozedUntil = t0.addingTimeInterval(86_400) }
        XCTAssertEqual(run("edit", id).status, 2, "nothing to change")
        XCTAssertEqual(run("edit", id, "--json").status, 2)
        XCTAssertEqual(run("edit", id, "--title", "Renamed").status, 0)
        XCTAssertEqual(store.load().reminders[0].snoozedUntil, t0.addingTimeInterval(86_400), "title only: snooze kept")
        XCTAssertEqual(run("edit", id, "--in", "2d").status, 0)
        XCTAssertNil(store.load().reminders[0].snoozedUntil, "new time: snooze cleared")
        XCTAssertEqual(run("edit", id, "--new-session").status, 2, "a new session needs a prompt")
        let new = try object(run("edit", id, "--new-session", "--prompt", "Go", "--close-when-done", "--json").output)
        XCTAssertEqual([new["action"], new["cwd"]] as? [String], ["new", home.other])
        XCTAssertEqual(run("edit", id, "--no-close-when-done", "--close-when-done").status, 2)
        XCTAssertEqual(run("edit", id, "--no-close-when-done").status, 0)
        XCTAssertFalse(store.load().reminders[0].closeWhenDone)
        XCTAssertEqual(run("edit", id, "--by", "x").status, 2, "who set it stays")
        let only = try object(run("edit", id, "--remind-only", "--json").output)
        XCTAssertEqual(only["action"] as? String, "remind")
        XCTAssertEqual(store.load().reminders[0].prompt, "")
        XCTAssertEqual(run("edit", id, "--at", "2027-01-15 07:00").status, 2, "past")
        XCTAssertEqual(run("done", id).status, 0)
        XCTAssertEqual(run("edit", id, "--title", "x").status, 1, "closed: reopen first")
    }

    func testEditToResumeChecksTheTranscript() throws {
        let id = try add()
        inSession()
        XCTAssertEqual(run("edit", id, "--resume-self", "--prompt", "Go").status, 1)
        try home.transcript([FakeHome.cwdLine(home.app)])
        let json = try object(run("edit", id, "--resume-self", "--prompt", "Go", "--json").output)
        XCTAssertEqual([json["session"], json["cwd"]] as? [String], [sessionA, home.app])
    }

    /// A session id that starts with `-` (or any non-alphanumeric) would reach `codex resume` / `ghostex send-message` as an option.
    func testSessionIDMustStartWithALetterOrDigit() throws {
        let id = try add()
        for bad in ["--dangerously-bypass-approvals-and-sandbox", "-x", ".hidden", "_x"] {
            for args in [["add", "--title", "x", "--in", "1h", "--resume", bad, "--agent", "codex", "--prompt", "Go"],
                         ["add", "--title", "x", "--in", "1h", "--resume=\(bad)", "--prompt", "Go"],
                         ["edit", id, "--resume", bad, "--agent", "codex", "--prompt", "Go"]] {
                XCTAssertEqual(CLI.run(args, store: store, env: env, now: t0).status, 2, "\(args)")
            }
            inSession(bad)
            XCTAssertEqual(run("add", "--title", "x", "--in", "1h", "--resume-self", "--prompt", "Go").status, 2, bad)
            XCTAssertEqual(run("edit", id, "--resume-self", "--prompt", "Go").status, 2, bad)
            env["CLAUDE_CODE_SESSION_ID"] = nil
        }
        XCTAssertEqual(store.load().reminders.map(\.action), [.remind], "nothing was saved")
        XCTAssertEqual(run("add", "--title", "x", "--in", "1h", "--resume", "thread.2", "--agent", "codex", "--prompt", "Go").status, 0)
    }

    // MARK: setup, store

    func testSetup() throws {
        XCTAssertEqual(run("setup", "guide").output, AgentSetup.guide)
        XCTAssertEqual(run("setup", "prompt").output, AgentSetup.prompt)
        try FileManager.default.createDirectory(at: home.url.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        XCTAssertEqual(run("setup", "install", "--claude").status, 0)
        XCTAssertEqual(run("setup", "install", "--codex").status, 1, "no ~/.codex")
        let bin = home.url.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: bin.path + "/agent-reminders", contents: Data(), attributes: [.posixPermissions: 0o755])
        env["PATH"] = "/usr/bin:" + bin.path
        _ = try add()
        let status = try object(run("setup", "status", "--json").output)
        XCTAssertEqual(status["version"] as? String, "0.1.0")
        XCTAssertEqual(status["cli_on_path"] as? Bool, true)
        XCTAssertEqual(status["cli_path"] as? String, bin.path + "/agent-reminders")
        XCTAssertEqual(status["claude_skill"] as? Bool, true)
        XCTAssertEqual(status["codex_note"] as? Bool, false)
        XCTAssertEqual(status["app_running"] as? Bool, false)
        XCTAssertEqual((status["counts"] as? [String: Int])?["upcoming"], 1)
        XCTAssertTrue(run("setup", "status").output.contains("Claude Code skill: installed"))
        XCTAssertEqual(run("setup", "uninstall", "--claude").status, 0)
        XCTAssertFalse(AgentSetup.isClaudeInstalled(config: home.url.appendingPathComponent(".claude")))
    }

    func testUnreadableStoreExitsOneAndChangesNothing() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agent-reminders-bad-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("reminders.json")
        try Data("{".utf8).write(to: file)
        store = ReminderStore(url: file, repair: false)
        let result = run("add", "--title", "x", "--in", "1h")
        XCTAssertEqual(result.status, 1)
        XCTAssertTrue(result.error.hasPrefix("agent-reminders: \(file.path) is unreadable"))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "{")
    }

    func testNewerStoreVersionExitsOneAndChangesNothing() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agent-reminders-newer-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("reminders.json"), newer = #"{"version":99,"reminders":[]}"#
        try Data(newer.utf8).write(to: file)
        for args in [["add", "--title", "x", "--in", "1h"], ["list"]] {
            store = ReminderStore(url: file, repair: false)
            let result = CLI.run(args, store: store, env: env, now: t0)
            XCTAssertEqual(result.status, 1, "\(args)")
            XCTAssertEqual(result.error, "agent-reminders: \(file.path) is from a newer version of Agent Reminders (file version 99); update Agent Reminders. Nothing was changed")
        }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), newer)
    }
}
