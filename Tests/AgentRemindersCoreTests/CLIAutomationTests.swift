import XCTest
@testable import AgentRemindersCore

/// `--run`, `--auto` and `--if-late` (the CLI's side of automatic runs and late rules).
extension CLITests {
    @discardableResult
    func run(_ args: [String], settings: LaunchSettings = LaunchSettings()) -> (output: String, error: String, status: Int32) {
        CLI.run(args, store: store, env: env, now: t0, appRunning: { [appRunning] in appRunning }, settings: { settings }, stdin: { [stdin] in stdin })
    }

    var allowed: LaunchSettings {
        var settings = LaunchSettings()
        settings.allowAutomaticRuns = true
        return settings
    }

    func testRunAddsACommandReminderInThisFolder() throws {
        let result = run("add", "--title", "Back up", "--in", "1h", "--run", "rsync -a ~/Notes/ ~/Backups/", "--json")
        XCTAssertEqual(result.status, 0, result.error)
        let json = try object(result.output)
        XCTAssertEqual(json["action"] as? String, "command")
        XCTAssertEqual(json["cwd"] as? String, home.other, "default: where agent-reminders add ran")
        XCTAssertEqual(json["auto"] as? Bool, false)
        XCTAssertNil(json["command"], "the full text only in show")
        let id = try XCTUnwrap(json["id"] as? String)
        let show = try object(run("show", id, "--json").output)
        XCTAssertEqual(show["command"] as? String, "rsync -a ~/Notes/ ~/Backups/")
        XCTAssertTrue(run("show", id).output.contains("action: run a command in ~/Code/other\n"))
        XCTAssertTrue(run("show", id).output.hasSuffix("command:\nrsync -a ~/Notes/ ~/Backups/"))
    }

    func testRunConflictsAndLimits() throws {
        func error(_ args: String...) -> String { run(["add", "--title", "x", "--in", "1h"] + args).error }
        XCTAssertTrue(error("--run", "true", "--resume", sessionA).contains("use only one of --resume, --run"))
        XCTAssertTrue(error("--run", "true", "--run-file", "/x").contains("use only one of --run, --run-file"))
        XCTAssertTrue(error("--run", "true", "--new-session").contains("use only one of --new-session, --run"))
        XCTAssertTrue(error("--run", "true", "--prompt", "p").contains("--prompt needs --resume-self, --resume or --new-session"))
        XCTAssertTrue(error("--run", "true", "--close-when-done").contains("--close-when-done is for a session"))
        XCTAssertTrue(error("--run", " ").contains("the command is empty"))
        XCTAssertTrue(error("--run", "a\0b").contains("the command contains a nul character"))
        XCTAssertTrue(error("--run", String(repeating: "x", count: 8 * 1024 + 1)).contains("the command is longer than 8 KB"))
        XCTAssertEqual(run(["add", "--title", "x", "--in", "1h", "--run", String(repeating: "x", count: 8 * 1024)]).status, 0, "8 KB is fine")
        let big = home.url.appendingPathComponent("big.sh")
        try Data(repeating: 0x41, count: 100_000).write(to: big)
        XCTAssertTrue(error("--run-file", big.path).contains("the command is longer than 8 KB"))
        stdin = Data("make backup\n".utf8)
        XCTAssertEqual(run("add", "--title", "x", "--in", "1h", "--run-file", "-").status, 0)
        XCTAssertEqual(store.load().reminders.last?.command, "make backup\n")
    }

    func testAutoNeedsAnActionAndWarnsWhileTheSwitchIsOff() throws {
        XCTAssertTrue(run("add", "--title", "x", "--in", "1h", "--auto").error.contains("--auto needs an action"))
        appRunning = true
        let off = try object(run("add", "--title", "x", "--in", "1h", "--run", "true", "--auto", "--json").output)
        XCTAssertEqual(off["auto"] as? Bool, true)
        XCTAssertEqual(off["warning"] as? String, CLI.automaticOffWarning, "saved anyway, with the warning")
        XCTAssertTrue(run("add", "--title", "x", "--in", "1h", "--run", "true", "--auto").output.hasSuffix("\n" + CLI.automaticOffWarning))
        let on = try object(run("add", "--title", "x", "--in", "1h", "--run", "true", "--auto", "--json",
                                settings: allowed).output)
        XCTAssertNil(on["warning"])
        let id = try XCTUnwrap(on["id"] as? String)
        XCTAssertTrue(run("list").output.contains("[automatic] x"))
        XCTAssertEqual(run("edit", id, "--no-auto").status, 0)
        XCTAssertFalse(try XCTUnwrap(store.load().reminders.first { $0.id == id }).auto)
        XCTAssertTrue(run("edit", id, "--auto", "--no-auto").error.contains("use --auto or --no-auto, not both"))
        XCTAssertTrue(run("edit", id, "--auto").output.hasSuffix(CLI.automaticOffWarning))
        XCTAssertEqual(run("edit", id, "--remind-only").status, 0)
        XCTAssertFalse(try XCTUnwrap(store.load().reminders.first { $0.id == id }).auto, "remind-only clears --auto")
    }

    func testIfLateRules() throws {
        let result = run("add", "--title", "x", "--in", "1h", "--new-session", "--prompt", "Go", "--json",
                         "--if-late", "5d", "expire", "--if-late", "1h", "remind", "--if-late", "1d", "prompt=The window passed; report instead")
        XCTAssertEqual(result.status, 0, result.error)
        let json = try object(result.output)
        let rules = try XCTUnwrap(json["late_rules"] as? [[String: Any]])
        XCTAssertEqual(rules.map { $0["after"] as? String }, ["1h", "1d", "5d"], "sorted")
        XCTAssertEqual(rules.map { $0["then"] as? String }, ["remind", "prompt=The window passed; report instead", "expire"])
        XCTAssertNil(json["late_rule_now"], "not due")
        let id = try XCTUnwrap(json["id"] as? String)
        XCTAssertTrue(run("show", id).output.contains("if late 1d: prompt=The window passed; report instead"))
        // edit: same duration replaces, a new one adds, --clear-late-rules starts over
        XCTAssertEqual(run("edit", id, "--if-late", "1h", "run", "--if-late", "2h", "remind").status, 0)
        XCTAssertEqual(store.load().reminders[0].lateRules.map(\.thenText), ["run", "remind", "prompt=The window passed; report instead", "expire"])
        XCTAssertEqual(run("edit", id, "--clear-late-rules", "--if-late", "3d", "expire").status, 0)
        XCTAssertEqual(store.load().reminders[0].lateRules, [LateRule(after: 3 * 86_400, then: .expire)])
        // the rule that applies now, once it is late
        XCTAssertEqual(CLI.run(["show", id, "--json"], store: store, env: env, now: t0.addingTimeInterval(4 * 86_400)).status, 0)
        let late = try object(CLI.run(["show", id, "--json"], store: store, env: env, now: t0.addingTimeInterval(4 * 86_400)).output)
        XCTAssertEqual((late["late_rule_now"] as? [String: Any])?["then"] as? String, "expire")
    }

    func testIfLateErrors() {
        func error(_ args: String...) -> String { run(["add", "--title", "x", "--in", "1h", "--run", "true"] + args).error }
        XCTAssertTrue(error("--if-late", "1h", "later").contains("takes run, remind, expire, prompt=<text> or command=<text>"))
        XCTAssertTrue(error("--if-late", "soon", "remind").contains("--if-late takes a duration"))
        XCTAssertTrue(error("--if-late", "1h").contains("--if-late needs a duration and what to do"))
        XCTAssertTrue(error("--if-late", "1h", "remind", "--if-late", "60m", "expire").contains("two --if-late rules have the same duration"))
        XCTAssertTrue(error("--if-late", "1h", "prompt=Go").contains("gives a prompt, which needs a session"), "prompt= on a command reminder")
        XCTAssertTrue(error("--if-late", "1h", "command=").contains("the command is empty"))
        let many = (1...11).flatMap { ["--if-late", "\($0)h", "remind"] }
        XCTAssertTrue(run(["add", "--title", "x", "--in", "1h"] + many).error.contains("At most 10 late rules"))
        XCTAssertEqual(run("add", "--title", "x", "--in", "1h", "--if-late", "1d", "command=echo late").status, 0, "a remind-only one can run a command late")
        XCTAssertEqual(store.load().reminders.last?.cwd, home.other, "...in this folder")
    }

    func testExpiredIsListed() throws {
        var r = reminder("aaaa0001")
        if case .success(let expired) = r.closed(.expired, by: "rule", now: t0) { r = expired }
        store.mutate { $0.reminders = [r, reminder("aaaa0002")] }
        XCTAssertEqual(try (JSONSerialization.jsonObject(with: Data(run("list", "--state", "expired", "--json").output.utf8)) as? [[String: Any]])?
            .map { $0["id"] as? String }, ["aaaa0001"])
        XCTAssertFalse(run("list").output.contains("aaaa0001"), "not active")
        XCTAssertEqual(run("reopen", "aaaa0001").status, 0)
    }

    func testShowPlanForACommand() throws {
        var r = reminder("abcd3333", due: t0.addingTimeInterval(-7200), action: .resume, cwd: home.app)
        (r.auto, r.lateRules) = (true, [LateRule(after: 3600, then: .command, text: "echo late")])
        store.mutate { $0.reminders = [r] }
        let plan = run("show", "abcd3333", "--plan")
        XCTAssertEqual(plan.status, 0, plan.error)
        XCTAssertTrue(plan.output.hasPrefix("Run plan for abcd3333 (nothing was run):"), plan.output)
        XCTAssertTrue(plan.output.contains("automatic: yes, by itself when due (automatic runs are off in the app: a panel instead)"))
        XCTAssertTrue(plan.output.contains("late rule: 1h command=echo late"))
        XCTAssertTrue(plan.output.hasSuffix("Command:\necho late"))
        let json = try object(run("show", "abcd3333", "--plan", "--json", settings: allowed).output)
        XCTAssertEqual([json["action"], json["command"], json["cwd"]] as? [String], ["command", "echo late", home.app])
        XCTAssertEqual(json["automatic_runs_allowed"] as? Bool, true)
        XCTAssertEqual(json["shell"] as? [String], ["/bin/zsh", "-l", "-c"])
    }
}
