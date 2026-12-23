import XCTest
@testable import AgentRemindersCore

final class LaunchPlannerTests: XCTestCase {
    var home: FakeHome!
    let runs = URL(fileURLWithPath: "/tmp/cb runs")
    let newID = "9c8b7a65-0000-4000-8000-0000000000aa"
    let utc = TimeZone(identifier: "UTC")!

    override func setUpWithError() throws { home = try FakeHome() }
    override func tearDown() { home = nil }

    func make(_ action: ReminderAction, agent: AgentKind = .claude, cwd: String? = nil) -> Reminder {
        var r = reminder(action: action, cwd: cwd ?? home.app)
        r.agent = agent
        if action == .resume, agent == .codex { r.sessionID = "thread.2" }
        return r
    }

    func plan(_ r: Reminder, _ settings: LaunchSettings = LaunchSettings(), installed: @escaping (Launcher) -> Bool = { _ in true }) throws -> LaunchPlan {
        try LaunchPlanner.plan(r, settings: settings, runID: "RUN", runsDir: runs, home: home.path, newSessionID: newID,
                               now: t0.addingTimeInterval(3600), installed: installed, timeZone: utc)
    }

    func testCommandsPerAgentAndAction() throws {
        let prompt = #""$(< '/tmp/cb runs/RUN.prompt.md')""#
        XCTAssertEqual(try plan(make(.resume)).command, #"\claude --resume '\#(sessionA)' \#(prompt)"#)
        XCTAssertEqual(try plan(make(.resume, agent: .codex)).command, #"\codex resume 'thread.2' \#(prompt)"#)
        let new = try plan(make(.new))
        XCTAssertEqual(new.command, #"\claude --session-id '\#(newID)' \#(prompt)"#)
        XCTAssertEqual(new.newSessionID, newID)
        let codex = try plan(make(.new, agent: .codex))
        XCTAssertEqual(codex.command, #"\codex \#(prompt)"#, "Codex can't take a chosen id")
        XCTAssertNil(codex.newSessionID)
        XCTAssertEqual(try plan(make(.resume), LaunchSettings(claudeCommand: "cc --fast")).command, #"cc --fast --resume '\#(sessionA)' \#(prompt)"#)
        XCTAssertEqual(try plan(make(.new, agent: .codex), LaunchSettings(claudeCommand: "cc")).command, #"\codex \#(prompt)"#, "the Claude wrapper never runs Codex")
        XCTAssertThrowsError(try plan(make(.remind))) { XCTAssertEqual($0 as? LaunchError, .nothingToLaunch) }
    }

    func testScriptAndLaunchLines() throws {
        let r = make(.resume)
        let p = try plan(r)
        XCTAssertEqual(p.scriptPath, "/tmp/cb runs/RUN.command")
        XCTAssertEqual(p.script, "#!/bin/zsh -il\n# Agent Reminders reminder\ncd '\(home.app)' || exit 1\n\(p.command)\nexec /bin/zsh -il\n")
        XCTAssertEqual(p.launchLine, "open -a Terminal '/tmp/cb runs/RUN.command'")
        XCTAssertEqual(try plan(r, LaunchSettings(launcher: .iterm2)).launchLine, "open -b com.googlecode.iterm2 '/tmp/cb runs/RUN.command'")
        XCTAssertTrue(try plan(r, LaunchSettings(launcher: .ghostty)).launchLine.hasSuffix(" '\(home.app)' '/bin/zsh -il '\\''/tmp/cb runs/RUN.command'\\'''"))
        let ghostex = try plan(r, LaunchSettings(launcher: .ghostex))
        XCTAssertEqual(ghostex.launchLine, "ghostex create-session 'Agent Reminders: Check the soak' --start --project-id \"$AGENT_REMINDERS_GHOSTEX_PROJECT\" --cwd '\(home.app)' --input ''\\''/tmp/cb runs/RUN.command'\\'''")
        XCTAssertTrue(ghostex.needsGhostexProject)
        let custom = try plan(r, LaunchSettings(launcher: .custom, customCommand: "wezterm start --cwd {cwd} -- {script} # {title} {prompt_file} {nope}"))
        XCTAssertEqual(custom.launchLine, "wezterm start --cwd '\(home.app)' -- '/tmp/cb runs/RUN.command' # 'Agent Reminders: Check the soak' '/tmp/cb runs/RUN.prompt.md' {nope}")
        for bad in ["", "  ", "open -a Foo {cwd}"] {
            XCTAssertThrowsError(try plan(r, LaunchSettings(launcher: .custom, customCommand: bad))) { XCTAssertEqual($0 as? LaunchError, .emptyCustomCommand) }
        }
        XCTAssertThrowsError(try plan(r, installed: { $0 != .terminal })) { XCTAssertEqual($0 as? LaunchError, .notInstalled("Terminal")) }
        XCTAssertEqual(try plan(r, LaunchSettings(launcher: .cmux)).launchLine, "open -b com.cmuxterm.app '/tmp/cb runs/RUN.command'")
    }

    /// VS Code: the folder, then the Claude Code extension's link with the session and the encoded prompt. Claude only.
    func testVSCode() throws {
        var r = make(.resume)
        r.prompt = "a b'$(x)`y`&z=1"
        let p = try plan(r, LaunchSettings(launcher: .vscode))
        XCTAssertEqual(p.launchLine, "/bin/zsh -f '/tmp/cb runs/RUN.command'")
        let lines = p.script.components(separatedBy: "\n")
        XCTAssertEqual(Array(lines.prefix(4)), ["#!/bin/zsh -f", "# Agent Reminders reminder", "open -b com.microsoft.VSCode '\(home.app)' || exit 1", "sleep 2"])
        let link = lines[4]
        XCTAssertTrue(link.hasPrefix("open -b com.microsoft.VSCode 'vscode://anthropic.claude-code/open?session=\(sessionA)&prompt=This%20is%20"), link)
        XCTAssertTrue(link.hasSuffix("' 2>/dev/null"), "a failed open must not echo the link")
        XCTAssertTrue(link.contains("a%20b%27%24%28x%29%60y%60%26z%3D1"), link)
        XCTAssertEqual(link.filter { $0 == "'" }.count, 2, "only the wrapping quotes")
        r.prompt = String(repeating: "x", count: 20_000)
        let long = try plan(r, LaunchSettings(launcher: .vscode)).script
        XCTAssertLessThan(long.count, LaunchPlanner.vscodePromptMax * 3 + 1000, "the link is capped")
        XCTAssertTrue(long.contains("The%20whole%20reminder%20is%20in%20%2Ftmp%2Fcb%20runs%2FRUN.prompt.md"))
        let new = try plan(make(.new), LaunchSettings(launcher: .vscode))
        XCTAssertNil(new.newSessionID, "the extension picks the id")
        XCTAssertFalse(new.script.contains("session="))
        XCTAssertThrowsError(try plan(make(.resume, agent: .codex), LaunchSettings(launcher: .vscode))) {
            XCTAssertEqual($0 as? LaunchError, .claudeOnly("VS Code"))
        }
    }

    /// Agent-written text never reaches a shell line: only the prompt file path does, quoted.
    func testQuotingAndAgentTextStayOutOfShellLines() throws {
        let quoted = home.path + "/Code/it's here"
        try FileManager.default.createDirectory(atPath: quoted, withIntermediateDirectories: true)
        var r = make(.new, cwd: quoted)
        r.title = "x'; rm -rf ~; echo '"
        r.prompt = "-p $(touch /tmp/pwned) `id` '\"\n--dangerously-skip-permissions"
        for launcher in Launcher.allCases {
            let p = try plan(r, LaunchSettings(launcher: launcher, customCommand: "run {script} {title} {cwd}"))
            XCTAssertTrue(p.script.contains(launcher == .vscode ? "VSCode '\(home.path)/Code/it'\\''s here' || exit 1"
                                                                 : "cd '\(home.path)/Code/it'\\''s here' || exit 1"), launcher.rawValue)
            for shell in [p.script, p.launchLine] {
                XCTAssertFalse(shell.contains("touch /tmp/pwned"), launcher.rawValue)
                // VS Code: the prompt is in the link, percent-encoded, so its letters remain but no quote, space, $ or backtick.
                if launcher != .vscode { XCTAssertFalse(shell.contains("dangerously"), launcher.rawValue) }
                XCTAssertFalse(shell.contains("x'; rm"), "the title is quoted: \(launcher.rawValue)")
            }
            XCTAssertTrue(p.promptText.contains(r.prompt), "the prompt file keeps it verbatim")
            XCTAssertEqual(p.promptText.first, "T", "never starts with -")
        }
    }

    /// Ghostty's first launch waits on the Automation prompt: 60 s and a message that says what to allow.
    func testLaunchTimeoutPerLauncher() throws {
        let ghostty = try plan(make(.new), LaunchSettings(launcher: .ghostty))
        XCTAssertEqual(ghostty.launcher, .ghostty)
        XCTAssertEqual(ghostty.timeout.seconds, 60)
        XCTAssertTrue(ghostty.timeout.message.hasSuffix("Allow Agent Reminders to control Ghostty in System Settings › Privacy › Automation, then Try Again"))
        for launcher in [Launcher.terminal, .iterm2, .ghostex, .cmux, .vscode] {
            XCTAssertEqual(try plan(make(.new), LaunchSettings(launcher: launcher)).timeout.seconds, 10, launcher.rawValue)
        }
    }

    func testFolderAndSessionChecks() throws {
        XCTAssertThrowsError(try plan(make(.new, cwd: home.path + "/Code/gone"))) { XCTAssertEqual($0 as? LaunchError, .folderGone(home.path + "/Code/gone")) }
        XCTAssertThrowsError(try plan(make(.new, cwd: home.app + "/../other"))) { XCTAssertTrue(($0 as? LaunchError)?.offersNewSession == true) }
        XCTAssertEqual(try plan(make(.new, cwd: "~/Code/app")).cwd, home.app)
        var bad = make(.resume)
        bad.sessionID = "a b"
        XCTAssertThrowsError(try plan(bad)) { XCTAssertEqual($0 as? LaunchError, .badSessionID) }
        // A leading non-alphanumeric would be an option of `codex resume` or `ghostex send-message`: nothing is planned.
        for agent in AgentKind.allCases {
            for id in ["--dangerously-bypass-approvals-and-sandbox", "-x", ".x", "_x"] {
                bad = make(.resume, agent: agent)
                bad.sessionID = id
                XCTAssertThrowsError(try plan(bad, LaunchSettings(launcher: .ghostex))) { XCTAssertEqual($0 as? LaunchError, .badSessionID, id) }
                XCTAssertFalse(LaunchPlanner.isValidSessionID(id))
            }
        }
        XCTAssertTrue(LaunchPlanner.isValidSessionID("0f3c2a1e-x.y_z"))
        XCTAssertFalse(LaunchPlanner.isValidSessionID(String(repeating: "a", count: 129)))
        XCTAssertThrowsError(try LaunchPlanner.plan(make(.new), settings: LaunchSettings(), runID: "R", runsDir: runs, home: home.path,
                                                    newSessionID: "not-a-uuid", now: t0)) { XCTAssertEqual($0 as? LaunchError, .badSessionID) }
    }

    func testPreflightNeedsTheClaudeTranscript() throws {
        XCTAssertNoThrow(try LaunchPlanner.preflight(make(.resume), env: home.env), "no Claude transcripts at all: nothing to say")
        try home.transcript([FakeHome.cwdLine(home.app)], id: sessionB)
        XCTAssertThrowsError(try LaunchPlanner.preflight(make(.resume), env: home.env)) {
            XCTAssertEqual($0 as? LaunchError, .sessionGone(sessionA))
            XCTAssertTrue(($0 as? LaunchError)?.offersNewSession == true)
        }
        try home.transcript([FakeHome.cwdLine(home.app)])
        XCTAssertNoThrow(try LaunchPlanner.preflight(make(.resume), env: home.env))
        XCTAssertNoThrow(try LaunchPlanner.preflight(make(.resume, agent: .codex), env: home.env))
    }

    /// A recorded config folder: the transcript must be in it, and only the Claude command line gets it, quoted.
    func testConfigDirForAResumedClaudeSession() throws {
        let dir = home.path + "/it's profile"
        var r = make(.resume)
        r.configDir = dir
        XCTAssertThrowsError(try LaunchPlanner.preflight(r, env: home.env), "folder gone") { XCTAssertEqual($0 as? LaunchError, .sessionGone(sessionA)) }
        try home.transcript([FakeHome.cwdLine(home.app)])  // in ~/.claude only
        XCTAssertThrowsError(try LaunchPlanner.preflight(r, env: home.env), "not in the recorded folder")
        try home.transcript([FakeHome.cwdLine(home.app)], config: "it's profile")
        XCTAssertNoThrow(try LaunchPlanner.preflight(r, env: home.env))
        let p = try plan(r)
        XCTAssertEqual(p.command, #"CLAUDE_CONFIG_DIR='\#(home.path)/it'\''s profile' \claude --resume '\#(sessionA)' "$(< '/tmp/cb runs/RUN.prompt.md')""#)
        XCTAssertFalse(p.launchLine.contains("CLAUDE_CONFIG_DIR"))
        XCTAssertFalse(p.script.contains("export"))
        var codex = make(.resume, agent: .codex)
        codex.configDir = dir
        XCTAssertFalse(try plan(codex).command.contains("CLAUDE_CONFIG_DIR"))
        r.configDir = home.path + "/Code/../it's profile"
        XCTAssertNil(LaunchPlanner.configDir(r.configDir!, home: home.path), "no ..")
        XCTAssertFalse(try plan(r).command.contains("CLAUDE_CONFIG_DIR"))
        XCTAssertThrowsError(try LaunchPlanner.preflight(r, env: home.env))
        XCTAssertNil(LaunchPlanner.configDir("relative/dir", home: home.path))
    }

    func testEnvironmentDropsAgentSessionVariables() {
        let env = ["PATH": "/bin", "HOME": "/h", "CLAUDE_CODE_SESSION_ID": "x", "CLAUDECODE": "1", "SESSIONHOPPER_PROFILE": "p", "CODEX_HOME": "/c",
                   "AGENTCTL_NAME": "n", "GHOSTEX_SESSION_ID": "g", "GHOSTEX_SESSION_REF": "r", "AGENT_REMINDERS_STORE": "/s", "GHOSTEX_BIN": "/b", "ZMX_SESSION": "z", "CMUX_SOCKET": "c",
                   "AI_AGENT": "a", "GITHUB_TOKEN": "t", "NPM_CONFIG_USERCONFIG": "u", "GH_TOKEN": "t", "GH_ENTERPRISE_TOKEN": "t",
                   "ANTHROPIC_API_KEY": "k", "ANTHROPIC_BASE_URL": "u", "OPENAI_API_KEY": "k"]
        XCTAssertEqual(LaunchPlanner.launchEnvironment(env), ["PATH": "/bin", "HOME": "/h"])
    }

    func testGhostexFocusAndDraft() throws {
        let r = make(.resume)
        let p = try plan(r, LaunchSettings(launcher: .ghostex))
        XCTAssertEqual(p.focusRunning, ["focus", "--agent-session-id", sessionA, "--agent", "claude", "--if-running", "--json"])
        XCTAssertEqual(p.draftLine, ["queue-session-chat-prompt", sessionA, "Agent Reminders: a reminder you set is due. Read /tmp/cb runs/RUN.prompt.md and act on it."])
        XCTAssertNil(try plan(r, LaunchSettings(launcher: .ghostex, reuseRunningGhostex: false)).focusRunning)
        XCTAssertNil(try plan(r).focusRunning, "only Ghostex can find a running session")
        XCTAssertNil(try plan(make(.new), LaunchSettings(launcher: .ghostex)).focusRunning, "a new session has nothing to focus")
        XCTAssertEqual(GhostexSessions.shell(["focus", "x"]), ["-lc", "ghostex \"$@\"", "zsh", "focus", "x"])
        XCTAssertTrue(GhostexSessions.focused(Data(#"{"focused":true}"#.utf8)))
        XCTAssertFalse(GhostexSessions.focused(Data(#"{"focused":false,"notRunning":true}"#.utf8)))
        XCTAssertTrue(GhostexSessions.focused(Data(#"{"ok":true,"session":{"globalRef":"p1:s2"},"shown":true}"#.utf8)), "Ghostex 13")
        XCTAssertFalse(GhostexSessions.focused(Data(#"{"agentSessionId":"x","focused":false,"ok":true,"reason":"notRunning"}"#.utf8)))
        XCTAssertFalse(GhostexSessions.focused(Data(#"{"ok":false,"error":"no window"}"#.utf8)))
        XCTAssertEqual(GhostexSessions.globalRef(Data(#"{"ok":true,"session":{"globalRef":"p1:s2"}}"#.utf8)), "p1:s2")
        XCTAssertNil(GhostexSessions.globalRef(Data(#"{"session":{"globalRef":"-rf"}}"#.utf8)))
        let projects = Data(#"{"projects":[{"projectId":"a","path":"/x"},{"projectId":"b","path":"\#(home.path)/Code/"},{"projectId":"c","path":"\#(home.app)"}]}"#.utf8)
        XCTAssertEqual(GhostexProjects.pick(projects, cwd: home.app + "/sub"), "c")
        XCTAssertEqual(GhostexProjects.pick(projects, cwd: home.other), "b")
        XCTAssertEqual(GhostexProjects.pick(projects, cwd: "/elsewhere"), "a")
    }

    /// Open Without Showing: `open -g`, no `activate`, a look instead of a focus. A custom command and VS Code always show.
    func testOpenWithoutShowing() throws {
        func plan(_ launcher: Launcher, automatic: Bool = true) throws -> LaunchPlan {
            try LaunchPlanner.plan(make(.resume), settings: LaunchSettings(launcher: launcher, customCommand: "open {script}"), runID: "RUN",
                                   runsDir: runs, home: home.path, newSessionID: newID, now: t0, automatic: automatic)
        }
        XCTAssertEqual(try plan(.terminal).launchLine, "open -g -a Terminal '/tmp/cb runs/RUN.command'")
        XCTAssertEqual(try plan(.iterm2).launchLine, "open -g -b com.googlecode.iterm2 '/tmp/cb runs/RUN.command'")
        XCTAssertEqual(try plan(.cmux).launchLine, "open -g -b com.cmuxterm.app '/tmp/cb runs/RUN.command'")
        XCTAssertFalse(try plan(.ghostty).launchLine.contains("activate"))
        XCTAssertTrue(try plan(.ghostty, automatic: false).launchLine.contains("-e 'new window with configuration cfg' -e 'activate' -e 'end tell'"))
        XCTAssertEqual(try plan(.ghostex).focusRunning, ["sessions", "--json"])
        for launcher in [Launcher.custom, .vscode] { XCTAssertEqual(try plan(launcher).focus, .show, launcher.rawValue) }
        for launcher in Launcher.allCases { XCTAssertEqual(try plan(launcher, automatic: false).focus, .show, launcher.rawValue) }
        XCTAssertEqual(LaunchSettings { ["autoFocus": "show", "clickFocus": "keep"][$0] }.focus(automatic: true), .show)
        XCTAssertEqual(LaunchSettings { ["autoFocus": "show", "clickFocus": "keep"][$0] }.focus(automatic: false), .keep)
        XCTAssertEqual(LaunchSettings { _ in "odd" }.focus(automatic: true), .keep, "unknown values: defaults")
    }

    func testPromptText() throws {
        var r = make(.resume)
        r.notes = "Deploy 42\nsecond line"
        r.prompt = "Check the error rate."
        XCTAssertEqual(try plan(r).promptText, """
            This is a reminder from Agent Reminders (a reminder app on this Mac). You (this session) set it on 15 Jan 2027, 08:00
            for 15 Jan 2027, 09:00. It is now 15 Jan 2027, 09:00.

            Reminder: Check the soak
            Deploy 42
            second line

            What to do:
            Check the error rate.

            First, as soon as you read this, run `agent-reminders seen aaaa0001 --note "<a few words on what you will do>"`: the user sees that you have it. When the work is finished, run `agent-reminders done aaaa0001 --note "<one line on the result>"`.

            If this cannot be finished now, set a new reminder with `agent-reminders add` (see `agent-reminders setup guide`) instead of waiting, then run `agent-reminders done aaaa0001`.

            """)
        r.createdBy = sessionB
        XCTAssertTrue(try plan(r).promptText.contains(" Agent session 5e6f7a8b… set it on "))
        r.createdBy = "user"
        XCTAssertTrue(try plan(r).promptText.contains(" The user set it on "))
        r.createdBy = "cli"
        XCTAssertTrue(try plan(r).promptText.contains(" An agent (cli) set it on "))
        let fallback = LaunchPlanner.promptText(r, settings: LaunchSettings(), now: t0, unavailable: "The original session was unavailable.", timeZone: utc)
        XCTAssertTrue(fallback.contains("08:00.\n\nThe original session was unavailable.\n\nReminder:"))
    }

    func testCloseParagraphPerLauncherAndOverride() throws {
        var r = make(.new)
        XCTAssertFalse(try plan(r).promptText.contains("When you have finished"), "only with close when done")
        r.closeWhenDone = true
        XCTAssertTrue(try plan(r).promptText.hasSuffix("instead of waiting, then run `agent-reminders done aaaa0001`.\n\nWhen you have finished, write a short summary of what you did, say that this window can be closed, and stop. Do not start other work.\n"))
        XCTAssertTrue(try plan(r, LaunchSettings(launcher: .ghostex)).promptText.hasSuffix("close this session by running: `ghostex kill \"$GHOSTEX_GLOBAL_SESSION_REF\"`\n"))
        XCTAssertTrue(try plan(r, LaunchSettings(launcher: .ghostex, closeInstruction: " When you are done, run /finish-session close. "))
            .promptText.hasSuffix("instead of waiting, then run `agent-reminders done aaaa0001`.\n\nWhen you are done, run /finish-session close.\n"))
        XCTAssertEqual(LaunchPlanner.builtInClose(.iterm2), LaunchPlanner.builtInClose(.terminal))
    }

    func testSettingsFromStoredValues() {
        let stored: [String: Any] = ["launcher": "ghostex", "customCommand": "x {script}", "reuseRunningGhostex": false, "claudeCommand": "cc",
                                     "codexCommand": "cx", "closeInstruction": "bye"]
        XCTAssertEqual(LaunchSettings { stored[$0] }, LaunchSettings(launcher: .ghostex, customCommand: "x {script}", reuseRunningGhostex: false,
                                                                     claudeCommand: "cc", codexCommand: "cx", closeInstruction: "bye"))
        XCTAssertEqual(LaunchSettings { $0 == "launcher" ? "warp" : nil }, LaunchSettings(), "unknown values: defaults")
    }

    /// Start New Session after a failure: a new session with the same prompt; the home folder when the folder is gone.
    func testFallbackAfterAFailedLaunch() throws {
        let r = make(.resume)
        let gone = try XCTUnwrap(LaunchPlanner.fallback(r, after: .sessionGone(sessionA), home: home.path))
        XCTAssertEqual(gone.reminder.action, .new)
        XCTAssertEqual(gone.reminder.cwd, home.app)
        XCTAssertEqual(gone.reminder.prompt, r.prompt)
        XCTAssertTrue(gone.unavailable.contains(sessionA))
        XCTAssertTrue(try plan(gone.reminder).command.contains("--session-id"))

        let moved = try XCTUnwrap(LaunchPlanner.fallback(make(.new, cwd: "/nowhere/app"), after: .folderGone("/nowhere/app"), home: home.path))
        XCTAssertEqual(moved.reminder.cwd, home.path)
        XCTAssertTrue(moved.unavailable.contains("/nowhere/app"))
        XCTAssertEqual(try plan(moved.reminder).cwd, home.path)

        XCTAssertNil(LaunchPlanner.fallback(r, after: .notInstalled("iTerm2"), home: home.path))
        XCTAssertNil(LaunchPlanner.fallback(r, after: .emptyCustomCommand, home: home.path))
    }
}
