import Foundation

/// `{name}` placeholders in custom launch lines, and cleaning of text an agent wrote.
public enum PromptTemplate {
    /// One pass, so an inserted value is never expanded again; unknown tokens (and a stray `{}`) stay as typed.
    public static func render(_ template: String, _ values: [String: String]) -> String {
        template.replacing(#/\{([a-z_]+)\}/#) { match in values[String(match.1)] ?? String(match.0) }
    }

    /// Text written by an agent: C0/C1 control characters (newlines too) become spaces, invisible ones go (`isInvisible`),
    /// trimmed, at most `max` characters.
    public static func clean(_ text: String, max: Int) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where !scalar.isInvisible { scalars.append(scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) ? " " : scalar) }
        return String(String(scalars).trimmingCharacters(in: .whitespaces).prefix(max))
    }
}

extension Unicode.Scalar {
    /// Shows nothing but is read by a model or a parser: format characters (text direction, zero-width, soft hyphen, Unicode
    /// tags) and the rest of the default-ignorable ones (variation selectors, fillers). Text can hide in them.
    var isInvisible: Bool { properties.generalCategory == .format || properties.isDefaultIgnorableCodePoint }
}

public struct LaunchPlan: Sendable, Equatable {
    public var cwd: String
    public var title: String
    public var promptText: String
    public var promptPath: String
    public var scriptPath: String
    public var script: String
    /// The agent's command line inside the script (`show --plan`).
    public var command: String
    /// Run as `/bin/zsh -lc <launchLine>` in `cwd`.
    public var launchLine: String
    /// Ghostex: the line reads `$AGENT_REMINDERS_GHOSTEX_PROJECT`, which the launcher sets from `ghostex projects` (`GhostexProjects.pick`).
    public var needsGhostexProject = false
    /// Ghostex resume: `ghostex` arguments that ask whether the session is already open there (instead of a second copy), and
    /// that then send the draft line to it (`GhostexSessions`). Show: `focus … --if-running` focuses it as it answers; keep:
    /// `sessions --json`, which only looks (`GhostexSessions.found`). nil = always a new session.
    public var focusRunning: [String]? = nil
    public var draftLine: [String]? = nil
    /// The session a Ghostex reuse looks for (`focusRunning`).
    public var reuseSessionID: String? = nil
    /// Open & Show or Open Without Showing: the launch line (`open -g`, no `activate`) and, for Ghostex, whether the launcher
    /// brings the new session forward (`ghostex focus`; Ghostex itself starts it off-screen).
    public var focus = OpenFocus.show
    /// The new Claude session's id (`--session-id`): `launchedSessionID` after a successful launch.
    public var newSessionID: String? = nil
    public var launcher = Launcher.terminal

    /// How long the launch line may run, and what a timeout says. Ghostty's first launch waits on the Automation prompt
    /// (`osascript`), which the user may take a while to answer.
    public var timeout: (seconds: TimeInterval, message: String) {
        launcher == .ghostty
            ? (60, "Ghostty did not answer within 60 seconds. Allow Agent Reminders to control Ghostty in System Settings › Privacy › Automation, then Try Again")
            : (10, "The launcher did not finish within 10 seconds")
    }
}

/// Ghostex sessions Agent Reminders starts, focuses or finds. Every value reaches `ghostex` as an argument, never as shell text.
public enum GhostexSessions {
    /// The launch note when a click focused a running session instead of starting one.
    public static let focusedNote = " (focused running session)"
    /// Open Without Showing: sent to the session open in Ghostex, which stays where it is.
    public static let runningNote = " (sent to running session, not shown)"
    /// Open Without Showing: a new Ghostex session, left off-screen.
    public static let notShownNote = " (not shown)"

    /// `/bin/zsh` arguments running `ghostex <args>` in a login shell (Homebrew on PATH); `args` stay argv.
    public static func shell(_ args: [String]) -> [String] { ["-lc", "ghostex \"$@\"", "zsh"] + args }

    /// `create-session`'s `{ok, session: {globalRef, …}}`: the new session's ref, nil when absent or not a plain ref (one that
    /// starts with `-` would be read as an option by `ghostex focus`).
    public static func globalRef(_ json: Data) -> String? {
        let raw = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any]
        return (raw?["session"] as? [String: Any]).flatMap(plainRef)
    }

    private static func plainRef(_ session: [String: Any]) -> String? {
        guard let ref = session["globalRef"] as? String, ref.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9:_-]{0,63}/#) != nil else { return nil }
        return ref
    }

    /// `focus … --if-running --json` that exited 0: focused a running session. Older Ghostex printed `{"focused": true}`;
    /// Ghostex 13 prints the focus result `{"ok": true, "session": {…}, "shown": true}` with no `focused` key, and answers
    /// "not running" with `{"focused": false, "reason": "notRunning"}` and exit 3.
    public static func focused(_ json: Data) -> Bool {
        let raw = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any]
        return raw?["focused"] as? Bool ?? (raw?["ok"] as? Bool == true)
    }

    /// `ref`: the open session's Ghostex ref, when Ghostex gave one.
    public enum Found: Equatable { case open(ref: String?), notOpen }

    /// The reuse check's answer (`LaunchPlan.focusRunning`): show asked `focus … --if-running` (`focused`), keep only looked
    /// (`sessions --json`; a sleeping session counts, as it does for `focus`: Ghostex wakes it). nil = no usable answer (no
    /// output, an error, a failed focus): it may be open, so never start a second copy on it.
    public static func found(_ json: Data, plan: LaunchPlan) -> Found? {
        let raw = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any]
        guard plan.focus == .show else {
            guard let id = plan.reuseSessionID, let rows = raw?["sessions"] as? [[String: Any]] else { return nil }
            let open = rows.first { $0["agentSessionId"] as? String == id && ["running", "sleep"].contains($0["status"] as? String) }
            return open.map { .open(ref: plainRef($0)) } ?? .notOpen
        }
        if focused(json) { return .open(ref: globalRef(json)) }
        return raw?["reason"] as? String == "notRunning" ? .notOpen : nil
    }

    public static let sessions = ["sessions", "--json"]
    public static func focus(globalRef: String) -> [String] { ["focus", globalRef] }
    public static func focusRunning(sessionID: String, agent: AgentKind) -> [String] {
        ["focus", "--agent-session-id", sessionID, "--agent", agent.rawValue, "--if-running", "--json"]
    }
    /// Sent to the open session: a fixed sentence and Agent Reminders' own prompt path, no agent-written text. Ghostex's prompt
    /// queue wakes a sleeping session and waits until the agent is free; `send-message` fails on a sleeping one. The launcher
    /// swaps the agent session id for the session's ref (`Found.open`).
    public static func draft(sessionID: String, promptPath: String) -> [String] {
        ["queue-session-chat-prompt", sessionID, "Agent Reminders: a reminder you set is due. Read \(promptPath) and act on it."]
    }
}

/// `ghostex create-session` needs a project id; `--cwd` still opens the folder, so any project works, the closest one reads best.
public enum GhostexProjects {
    /// The project whose path is `cwd` or its nearest parent, else the first one; nil when Ghostex lists none.
    public static func pick(_ json: Data, cwd: String) -> String? {
        let raw = try? JSONSerialization.jsonObject(with: json)
        let rows = (raw as? [[String: Any]]) ?? ((raw as? [String: Any])?["projects"] as? [[String: Any]]) ?? []
        let projects: [(id: String, path: String)] = rows.compactMap { row in
            guard let id = (row["projectId"] ?? row["id"]) as? String, !id.isEmpty else { return nil }
            return (id, ((row["path"] ?? row["projectPath"]) as? String ?? "").replacingOccurrences(of: "/+$", with: "", options: .regularExpression))
        }
        let containing = projects.filter { !$0.path.isEmpty && (cwd == $0.path || cwd.hasPrefix($0.path + "/")) }
        return (containing.max { $0.path.count < $1.path.count } ?? projects.first)?.id
    }
}

public enum LaunchError: Error, Equatable, LocalizedError {
    case badWorkingDirectory(String), badSessionID, emptyCustomCommand, folderGone(String), sessionGone(String), notInstalled(String),
         nothingToLaunch, badCommand(String), claudeOnly(String)

    public var errorDescription: String? {
        switch self {
        case .badWorkingDirectory(let path): "Working directory is not an existing folder: \(path)"
        case .badSessionID: "Session id must start with a letter or digit and may only contain letters, digits, '.', '_' and '-' (at most 128)"
        case .emptyCustomCommand: "The custom command is empty or has no {script}"
        case .folderGone(let path): "The folder is gone: \(path)"
        case .sessionGone(let id): "The session's transcript is gone: \(id)"
        case .notInstalled(let app): "\(app) is not installed; choose another app in Settings › Sessions"
        case .nothingToLaunch: "This reminder only reminds; there is nothing to launch"
        case .badCommand(let problem): problem
        case .claudeOnly(let app): "\(app) opens Claude sessions only; choose a terminal for Codex in Settings › Sessions"
        }
    }

    /// Folder or transcript gone: the panel also offers Start New Session.
    public var offersNewSession: Bool {
        switch self {
        case .folderGone, .sessionGone: true
        default: false
        }
    }
}

/// What to write and run for one reminder's launch. Pure but for the folder check. Prompt text never enters a shell line.
public enum LaunchPlanner {
    public static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Claude: a UUID; Codex: a UUID or a thread name. Starts with a letter or digit: a leading `-` would make it an option
    /// of the agent (`codex resume --…`) or of `ghostex send-message`.
    public static func isValidSessionID(_ id: String) -> Bool { id.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9._-]{0,127}/#) != nil }

    /// The launch line's environment: the app's own minus the agent-session variables it inherits when opened from an agent's
    /// terminal (a session id, a child-session flag, a messaging token), so a launched agent starts as a fresh session. The
    /// script's `zsh -il` profile sets anything the user wants again.
    public static func launchEnvironment(_ env: [String: String]) -> [String: String] {
        // SESSIONHOPPER_ / AGENTCTL_: session-switching tools that wrap claude and export their own session ids. Terminal hosts
        // (Ghostex, zmx, cmux) export session ids and tokens too; an app opened from an agent's shell must not hand them on,
        // nor API keys (GH_TOKEN, ANTHROPIC_, OPENAI_).
        // Any other credential by its name (AWS_SECRET_ACCESS_KEY, HF_TOKEN, OPENROUTER_API_KEY…): a login shell sets up its own.
        env.filter { key, _ in !["CLAUDE", "SESSIONHOPPER_", "CODEX_", "AGENTCTL_", "GHOSTEX_", "ZMX_", "CMUX_", "AI_AGENT", "GITHUB_",
                                 "GH_", "ANTHROPIC_", "OPENAI_", "NPM_CONFIG", "AGENT_REMINDERS_"].contains { key.hasPrefix($0) }
            && !["TOKEN", "SECRET", "PASSWORD", "PASSWD", "API_KEY", "APIKEY", "ACCESS_KEY", "CREDENTIAL"].contains { key.uppercased().contains($0) } }
    }

    /// The id to start a new Claude session with (`--session-id`), recorded as `launchedSessionID`; nil for Codex (no way to
    /// choose one) and for a resume.
    public static func newSessionID(for r: Reminder) -> String? {
        r.action == .new && r.agent == .claude ? UUID().uuidString.lowercased() : nil
    }

    /// Resume a Claude session: its transcript must still exist (only checked where Claude keeps transcripts at all). With a
    /// `configDir` it must be in that folder, the only one `claude --resume` looks in then.
    public static func preflight(_ r: Reminder, env: [String: String]) throws {
        guard r.action == .resume, r.agent == .claude, let session = r.sessionID else { return }
        if let raw = r.configDir {
            guard let dir = configDir(raw, home: env["HOME"] ?? NSHomeDirectory()),
                  ClaudeSessions.transcriptPath(sessionID: session, env: env.merging(["CLAUDE_CONFIG_DIR": dir]) { $1 })?.hasPrefix(dir + "/projects/") == true
            else { throw LaunchError.sessionGone(session) }
            return
        }
        if !ClaudeSessions.projectDirectories(env: env).isEmpty, ClaudeSessions.transcriptPath(sessionID: session, env: env) == nil {
            throw LaunchError.sessionGone(session)
        }
    }

    /// A recorded `CLAUDE_CONFIG_DIR`, valid as `directory` checks it (absolute, existing, no `..`); nil otherwise.
    public static func configDir(_ raw: String, home: String) -> String? { try? directory(raw, home: home) }

    /// Start New Session after a failed launch (§5): the same prompt as a new session in its folder, or in `home` when the
    /// folder is gone, plus the `unavailable` sentence for the preamble. nil when the error offers no new session. Never saved.
    public static func fallback(_ r: Reminder, after error: LaunchError, home: String) -> (reminder: Reminder, unavailable: String)? {
        var r = r
        let sentence: String
        switch error {
        case .sessionGone(let id): sentence = "The session that set this reminder (\(id)) was no longer available, so this is a new session."
        case .folderGone(let path):
            sentence = "The folder this reminder was for (\(path)) no longer exists, so this session started in the home folder."
            r.cwd = home
        default: return nil
        }
        r.action = .new
        return (r, sentence)
    }

    /// A command reminder's run (`CommandRunner`): the folder it runs in and the command, both checked.
    public static func commandPlan(_ r: Reminder, home: String) throws -> (cwd: String, command: String) {
        if let problem = Reminder.commandProblem(r.command) { throw LaunchError.badCommand(problem) }
        return (try directory(r.cwd ?? "", home: home), r.command)
    }

    /// `home` expands a leading `~`. `newSessionID` (a UUID): a new Claude session starts with this id; ignored otherwise.
    /// `installed`: the app checks the launcher's app. `unavailable`: Start New Session after a failure (the original session
    /// or folder was gone); a sentence in the preamble says so.
    public static func plan(_ r: Reminder, settings: LaunchSettings, runID: String, runsDir: URL, home: String,
                            newSessionID: String?, now: Date, installed: (Launcher) -> Bool = { _ in true },
                            unavailable: String? = nil, automatic: Bool = false, timeZone: TimeZone = .current) throws -> LaunchPlan {
        guard r.action == .resume || r.action == .new else { throw LaunchError.nothingToLaunch }
        let launcher = settings.launcher
        guard installed(launcher) else { throw LaunchError.notInstalled(launcher.title) }
        if launcher == .vscode, r.agent != .claude { throw LaunchError.claudeOnly("VS Code") }
        let session = r.action == .resume ? r.sessionID ?? "" : nil
        if let session, !isValidSessionID(session) { throw LaunchError.badSessionID }
        // VS Code's extension picks the new session's id itself.
        let newSession = r.action == .new && r.agent == .claude && launcher != .vscode ? newSessionID : nil
        if let newSession, UUID(uuidString: newSession) == nil { throw LaunchError.badSessionID }
        guard let cwd = try? directory(r.cwd ?? "", home: home) else { throw LaunchError.folderGone(r.cwd ?? "") }
        let title = PromptTemplate.clean("Agent Reminders: \(r.title)", max: 200)
        let promptPath = runsDir.appendingPathComponent("\(runID).prompt.md").path
        let scriptPath = runsDir.appendingPathComponent("\(runID).command").path
        // A resumed Claude session kept under a non-default config folder: only the agent's own command gets it (no export).
        let config = r.action == .resume && r.agent == .claude ? r.configDir.flatMap { configDir($0, home: home) } : nil
        var command = (config.map { "CLAUDE_CONFIG_DIR=\(shellQuote($0)) " } ?? "")
            + agentCommand(r, settings: settings, session: session, newSession: newSession, promptPath: promptPath)
        // -il: interactive login shell, so the user's PATH, functions and aliases apply; the exec keeps the window open.
        // No reminder text in it, not even the title in a comment: every script line is shell.
        var script = """
            #!/bin/zsh -il
            # Agent Reminders reminder
            cd \(shellQuote(cwd)) || exit 1
            \(command)
            exec /bin/zsh -il

            """
        let q = shellQuote
        let focus = settings.focus(automatic: automatic)
        // open -g: the app opens the window without coming to the front; an app already in front still makes it key.
        let open = focus == .keep ? "open -g" : "open"
        let line: String
        switch launcher {
        case .terminal: line = "\(open) -a Terminal \(q(scriptPath))"
        // iTerm2 runs a script file it is asked to open, in a new window (or tab: its OpenFileInNewWindows setting).
        case .iterm2: line = "\(open) -b com.googlecode.iterm2 \(q(scriptPath))"
        // Ghostty's AppleScript dictionary (in 1.4): a new window in cwd running the script. argv keeps both values out of the
        // AppleScript text; Ghostty runs the command line through /bin/sh, and zsh runs the script as its shebang would.
        case .ghostty:
            line = "osascript -e 'on run argv' -e 'tell application id \"com.mitchellh.ghostty\"' -e 'set cfg to new surface configuration' "
                + "-e 'set initial working directory of cfg to item 1 of argv' -e 'set command of cfg to item 2 of argv' "
                + "-e 'new window with configuration cfg' \(focus == .keep ? "" : "-e 'activate' ")-e 'end tell' -e 'end run' \(q(cwd)) \(q("/bin/zsh -il " + q(scriptPath)))"
        // Ghostex 11.5: `ghostex terminal` only records a session that never starts; create-session --start runs it and types
        // --input (the quoted script path, submitted). The project id comes from the launcher at run time.
        case .ghostex: line = "ghostex create-session \(q(title)) --start --project-id \"$AGENT_REMINDERS_GHOSTEX_PROJECT\" --cwd \(q(cwd)) --input \(q(q(scriptPath)))"
        // cmux opens a script file it is asked to open in a new tab, like Terminal (its CLI only answers processes inside cmux).
        case .cmux: line = "\(open) -b com.cmuxterm.app \(q(scriptPath))"
        // The Claude Code extension's link (`/open?session=&prompt=`), after the folder's window is open. The prompt is
        // percent-encoded to unreserved characters only, so it is inert inside the script's single quotes.
        case .vscode:
            command = "Claude Code extension: " + (session.map { "resume \($0)" } ?? "new session") + ", prompt in the link"
            line = "/bin/zsh -f \(q(scriptPath))"
        case .custom:
            let custom = settings.customCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            guard custom.contains("{script}") else { throw LaunchError.emptyCustomCommand }
            line = PromptTemplate.render(custom, ["script": q(scriptPath), "cwd": q(cwd), "title": q(title), "prompt_file": q(promptPath)])
        }
        var text = promptText(r, settings: settings, now: now, unavailable: unavailable, automatic: automatic, timeZone: timeZone)
        // The prompt is the agent's positional argument: starting with "-" it would be an option. A leading newline makes it
        // plain text for claude and codex alike.
        if text.first == "-" { text = "\n" + text }
        if launcher == .vscode { script = vscodeScript(cwd: cwd, session: session, prompt: text, promptPath: promptPath) }
        // Only Ghostex can find the window of an agent session; Settings can turn that off.
        let reuse = launcher == .ghostex && settings.reuseRunningGhostex ? session : nil
        return LaunchPlan(cwd: cwd, title: title, promptText: text, promptPath: promptPath, scriptPath: scriptPath, script: script,
                          command: command, launchLine: line, needsGhostexProject: launcher == .ghostex,
                          focusRunning: reuse.map { focus == .keep ? GhostexSessions.sessions : GhostexSessions.focusRunning(sessionID: $0, agent: r.agent) },
                          draftLine: reuse.map { GhostexSessions.draft(sessionID: $0, promptPath: promptPath) },
                          reuseSessionID: reuse, focus: focus, newSessionID: newSession, launcher: launcher)
    }

    /// VS Code: open the folder, give the window a moment, then the extension's link (verified 2026-12-11, extension 2.1.325:
    /// the session opens with the prompt filled in, not sent). shortcut: a fixed 2 s wait; a cold
    /// VS Code start may take longer, then the link opens in whichever window is first.
    static func vscodeScript(cwd: String, session: String?, prompt: String, promptPath: String) -> String {
        // shortcut: links over ~8000 prompt characters untested; the rest stays in the prompt file the agent can read.
        let prompt = prompt.count <= vscodePromptMax ? prompt
            : String(prompt.prefix(vscodePromptMax)) + "\n\n[Cut here. The whole reminder is in \(promptPath)]"
        var allowed = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)..<Unicode.Scalar(128)))
        allowed.insert(charactersIn: "-._~")
        let encoded = prompt.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        let link = "vscode://anthropic.claude-code/open?" + (session.map { "session=\($0)&" } ?? "") + "prompt=" + encoded
        return """
            #!/bin/zsh -f
            # Agent Reminders reminder
            open -b com.microsoft.VSCode \(shellQuote(cwd)) || exit 1
            sleep 2
            open -b com.microsoft.VSCode \(shellQuote(link)) 2>/dev/null

            """
    }

    static let vscodePromptMax = 8000

    /// The prompt file (§6.3): the only place the reminder's texts meet. Values are inserted once, never expanded.
    public static func promptText(_ r: Reminder, settings: LaunchSettings, now: Date, unavailable: String? = nil,
                                  automatic: Bool = false, timeZone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = timeZone
        format.dateFormat = "d MMM yyyy, HH:mm"
        var parts = ["""
            This is a reminder from Agent Reminders (a reminder app on this Mac). \(who(r)) set it on \(format.string(from: r.createdAt))
            for \(format.string(from: r.dueAt)). It is now \(format.string(from: now)).
            """ + (automatic ? "\nIt started by itself (set to run automatically): the user did not click it." : "")]
        if let unavailable { parts.append(unavailable) }
        parts.append("Reminder: \(r.title)" + (r.notes.isEmpty ? "" : "\n\(r.notes)"))
        parts.append("What to do:\n\(r.prompt)")
        // The id (8 hex characters) is the only reminder value in these commands.
        parts.append("""
            First, as soon as you read this, run `agent-reminders seen \(r.id) --note "<a few words on what you will do>"`: the user \
            sees that you have it. When the work is finished, run `agent-reminders done \(r.id) --note "<one line on the result>"`.
            """)
        parts.append("If this cannot be finished now, set a new reminder with `agent-reminders add` (see `agent-reminders setup guide`) instead of waiting, then run `agent-reminders done \(r.id)`.")
        if r.closeWhenDone {
            let custom = settings.closeInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
            parts.append(custom.isEmpty ? builtInClose(settings.launcher) : custom)
        }
        return parts.joined(separator: "\n\n") + "\n"
    }

    /// The close paragraph when Settings has none: Ghostex can close its own session; other terminals only get an instruction.
    public static func builtInClose(_ launcher: Launcher) -> String {
        launcher == .ghostex
            ? "When you have finished, write a short summary of what you did, then close this session by running: `ghostex kill \"$GHOSTEX_GLOBAL_SESSION_REF\"`"
            : "When you have finished, write a short summary of what you did, say that this window can be closed, and stop. Do not start other work."
    }

    /// `{who}`: the session being resumed set it, another agent session, or the user in the app.
    static func who(_ r: Reminder) -> String {
        if r.createdBy == "user" { return "The user" }
        if r.action == .resume, r.createdBy == r.sessionID { return "You (this session)" }
        if r.createdBy.count > 8, isValidSessionID(r.createdBy) { return "Agent session \(r.createdBy.prefix(8))…" }
        return "An agent (\(r.createdBy))"
    }

    /// Interactive sessions: the user watches and steers. The command override replaces the leading word; no permission flags ever.
    static func agentCommand(_ r: Reminder, settings: LaunchSettings, session: String?, newSession: String?, promptPath: String) -> String {
        let override = settings.command(for: r.agent).trimmingCharacters(in: .whitespacesAndNewlines)
        // `\claude` skips shell aliases (e.g. one adding a permission-bypass flag) but keeps functions; the override is the user's own.
        let exe = override.isEmpty ? "\\" + r.agent.rawValue : override
        let prompt = " \"$(< \(shellQuote(promptPath)))\""
        if let newSession { return "\(exe) --session-id \(shellQuote(newSession))\(prompt)" }
        guard let session else { return "\(exe)\(prompt)" }
        switch r.agent {
        case .claude: return "\(exe) --resume \(shellQuote(session))\(prompt)"
        case .codex: return "\(exe) resume \(shellQuote(session))\(prompt)"
        }
    }

    /// Trimmed, a leading `~` expanded.
    public static func expand(_ raw: String, home: String) -> String {
        let path = raw.trimmingCharacters(in: .whitespaces)
        if path == "~" { return home }
        return path.hasPrefix("~/") ? home + path.dropFirst() : path
    }

    /// Absolute, existing, no `..` segment, after `~` expansion.
    public static func directory(_ raw: String, home: String) throws -> String {
        let path = expand(raw, home: home)
        var isDirectory: ObjCBool = false
        guard path.hasPrefix("/"), !path.split(separator: "/").contains(".."),
              FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue
        else { throw LaunchError.badWorkingDirectory(path) }
        return path
    }
}
