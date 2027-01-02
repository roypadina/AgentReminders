import Foundation

/// `agent-reminders …`: the agent CLI (§4). It reads and writes `reminders.json` directly (the app notices at once), never
/// starts or signals the app, and has no `run` command: a reminder runs on the user's click, or by itself only when it is
/// set to (`--auto`) and the user turned on Allow automatic runs in the app, which nothing here can change.
/// Exit status: 0 ok, 1 not found, ambiguous id, refused or store unreadable, 2 usage error.
public enum CLI {
    public static let help = """
        Usage: agent-reminders <command> [options]

        Reminders that bring your agent sessions back. An agent (or you) leaves a reminder; when it is due, Agent Reminders
        shows a panel and one click resumes the session, or starts a new one, with the reminder's prompt. Works while
        Agent Reminders is not running; the app picks changes up at once and alerts once it is open.

        Commands:
          add --title <text> (--in <duration> | --at <when> | --from <when> | --every <n>h|d|w | --cron <expr>)
              [--resume-self | --resume <session-id> | --new-session |    none = just remind
               --run <command> | --run-file <path|->]
              [--prompt <text> | --prompt-file <path|->]                   required with resume/new
              [--agent claude|codex] [--cwd <dir>] [--close-when-done] [--auto]
              [--if-late <duration> <then>]...       then: run, remind, expire, prompt=<text>, command=<text>
              [--every <n>h|d|w | --cron "<min hour day month weekday>"] [--until <when>] [--times <n>]
              [--push on|off] [--notes <text>] [--by <text>] [--json]
              [--session-name <text>] [--subject <text>] [--session-id <id>]   name, subject required inside an agent
          list [--state due|upcoming|snoozed|done|dismissed|expired|active|all]   default active
               [--session <id>|self] [--agent claude|codex] [--cwd <dir>] [--json]
          show <id> [--plan] [--json]       changes nothing; --plan shows what a click or automatic run would do
          edit <id> [add options but --by, --session-id] [--remind-only] [--no-close-when-done] [--no-auto] [--clear-late-rules]
               [--no-repeat] [--json]          --until/--times on a repeating one change its end
          snooze <id> (--in <duration> | --at <when>) [--json]    only a due reminder
          seen <id> [--note <text>] [--by <text>] [--json]    a due one, or after a launch: you have it
          done <id> [--note <text>] [--by <text>] [--json]
          dismiss <id> [--by <text>] [--json]    alias: cancel
          reopen <id> [--json]
          rm <id> [--json]
          setup guide | prompt | status [--json] | install (--claude | --codex) | uninstall (--claude | --codex)
          --help | --version

        --in: 90m, 3h, 2d, 1w, 1d12h (1 minute to 366 days). --at: "YYYY-MM-DD HH:MM", YYYY-MM-DD (9:00), HH:MM (the
        next one), or ISO 8601 with an offset. --resume-self: this Claude Code session ($CLAUDE_CODE_SESSION_ID).
        --prompt-file - reads stdin. --by: who set it, shown in the app; default $CLAUDE_CODE_SESSION_ID, else cli.
        Inside an agent session ($CLAUDE_CODE_SESSION_ID or $CODEX_THREAD_ID set), add needs --session-name (the session's
        human name, at most 80 characters) and --subject (one line on what it is working on, at most 160). The session id
        (from that variable, or --session-id) and this folder are recorded on every reminder; the app shows them.
        <id> is the 8-character id, or a unique prefix of at least 4 characters. Agents: start with agent-reminders setup guide.
        A session a reminder started runs seen <id> as soon as it reads the prompt and done <id> when it has finished;
        --note (at most 160 characters) is shown to the user in a small pop-up and on the reminder.

        --run: a shell command, run by /bin/zsh -l -c in --cwd (default: this folder) without the agent's variables, at
        most 8 KB, stopped after 10 minutes; its output stays in runs/ for 7 days. --auto: when it is due, Agent Reminders does
        the action itself, but only while the user has turned on Settings > Agents > Allow automatic runs in the app;
        nothing in this command turns it on. A reminder missed while the Mac slept or Agent Reminders was closed fires as soon
        as the app can. --if-late <duration> <then> (repeatable): handled at least that late, the rule with the largest
        duration applies instead: run, remind (a panel, never by itself), expire, prompt=<text> or command=<text>.
        Repeats: --every <n>h|d|w (1 to 999; days and weeks keep the wall-clock time across DST), or --cron with 5 fields
        (minute hour day-of-month month weekday: *, 5, 1-5, 1,3, */15, jan, mon; weekday 0 or 7 = Sunday; when both day
        fields are set either matches) or @hourly, @daily, @weekly, @monthly, @yearly; local time. Start: --from (same
        forms as --at; --at and --in work too), default now; --every starts there (alone: one step from now), --cron at
        its first match at or after it. End: --until <when> (no occurrence after it) and/or --times <n> (n occurrences in
        all). Each occurrence is its own reminder: done (a launch, done) or expired, the next one is set for the first slot
        after its planned time that is still ahead, so after a long sleep it runs once, not once per missed slot. One
        still open when its next slot comes moves to that slot. dismiss ends the series; edit --no-repeat stops it.
        --push on|off: send this reminder to the user's phone (ntfy) or not; default: off, nothing goes to the phone. The
        phone gets the title, the kind of action, the folder's name and how late, never the prompt or the command. Only
        the user sets up the server and topic, in the app.

        Reminders live in ~/Library/Application Support/Agent Reminders/reminders.json (AGENT_REMINDERS_STORE overrides it).
        Exit status: 0 ok, 1 not found, ambiguous, refused or unreadable, 2 usage error.

        Made by Roy Padina · Support Agent Reminders on Ko-fi: https://ko-fi.com/roypadina
        """

    struct Usage: Error { let message: String }
    struct Failure: Error { let message: String }

    public static let notRunningWarning = "Agent Reminders is not running: the reminder is saved and will alert once the app is open."
    public static let automaticOffWarning = "Automatic runs are off in the Agent Reminders app: until the user turns on Settings > Agents > Allow automatic runs, this reminder shows a panel instead of running by itself. Only the user can turn it on."
    public static let phoneOffWarning = "Phone pushes are not set up in the Agent Reminders app: until the user adds an ntfy topic in Settings > Phone, nothing goes to the phone. Only the user can set it up."

    private static func deniedAdvice(folder: String) -> String {
        "If you are an agent in a sandbox, do not try again and do not change the sandbox settings: ask the user for access to the folder \(folder), or for approval to run this command outside the sandbox"
    }

    /// The binary is both the app and `agent-reminders`: run as `agent-reminders`, always the CLI. Run as `AgentReminders`, no arguments or a
    /// first argument macOS passes an app (`-psn_…`, `-NS…`, `-Apple…`) launch the app; anything else is a command (an
    /// unknown option exits 2), never a second app instance.
    public static func isCLIInvocation(_ args: [String], program: String) -> Bool {
        if URL(fileURLWithPath: program).lastPathComponent == "agent-reminders" { return true }
        guard let first = args.first else { return false }
        return !["-psn_", "-NS", "-Apple"].contains { first.hasPrefix($0) }
    }

    /// `args` without the program name. `appRunning`: is the app open (the app target asks NSRunningApplication).
    /// `clock`: the time now, for an `edit` that waited for its input; nil = `now`.
    /// `installed`, `settings`: the launcher checks and Settings › Sessions, for `show --plan`. `stdin`: `--prompt-file -`.
    public static func run(_ args: [String], store: ReminderStore, env: [String: String], now: Date, clock: (() -> Date)? = nil,
                           appRunning: @escaping () -> Bool = { false }, installed: @escaping (Launcher) -> Bool = { _ in true },
                           settings: @escaping () -> LaunchSettings = { LaunchSettings() }, version: String = "",
                           stdin: @escaping () -> Data = { FileHandle.standardInput.readDataToEndOfFile() }) -> (output: String, error: String, status: Int32) {
        let context = Context(store: store, env: env, now: now, clock: clock, appRunning: appRunning, installed: installed, settings: settings,
                              version: version, stdin: stdin)
        let result: (String, String, Int32)
        do {
            result = (try context.dispatch(args), "", 0)
        } catch let usage as Usage {
            result = ("", "agent-reminders: \(usage.message) (see agent-reminders --help)", 2)
        } catch let failure as Failure {
            result = ("", "agent-reminders: \(failure.message)", 1)
        } catch {
            result = ("", "agent-reminders: \(error.localizedDescription)", 1)
        }
        guard let failure = store.failure else { return result }
        guard store.isDenied, let folder = store.url?.deletingLastPathComponent().path else { return ("", "agent-reminders: \(failure)", 1) }
        let unchanged = failure.contains("nothing was changed") ? "." : " Nothing was changed."
        return ("", "agent-reminders: \(failure)\(unchanged) \(deniedAdvice(folder: folder))", 1)
    }

    // MARK: Options

    struct Options {
        var values: [String: String] = [:]
        var flags: Set<String> = []
        var positional: [String] = []
        /// Repeatable two-value options (`--if-late <duration> <then>`), in order.
        var pairs: [String: [(String, String)]] = [:]

        func value(_ name: String) -> String? { values[name] }
        func has(_ name: String) -> Bool { flags.contains(name) || values[name] != nil }
    }

    /// `--name value`, `--name=value` and `--flag`; anything else not starting with `-` is positional.
    static func parse(_ args: [String], values: Set<String>, flags: Set<String>, positional: Int, pairs: Set<String> = []) throws -> Options {
        var options = Options()
        var rest = args[...]
        while let arg = rest.popFirst() {
            guard arg.hasPrefix("-"), arg != "-" else { options.positional.append(arg); continue }
            let parts = arg.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let name = parts.first ?? ""
            guard arg.hasPrefix("--"), values.contains(name) || flags.contains(name) || pairs.contains(name) else { throw Usage(message: "unknown option \(arg)") }
            if pairs.contains(name) {
                guard parts.count == 1, let first = rest.popFirst(), let second = rest.popFirst() else { throw Usage(message: "--\(name) needs a duration and what to do") }
                options.pairs[name, default: []].append((first, second))
                continue
            }
            guard !options.has(name) else { throw Usage(message: "--\(name) given twice") }
            if flags.contains(name) {
                guard parts.count == 1 else { throw Usage(message: "--\(name) takes no value") }
                options.flags.insert(name)
            } else if parts.count == 2 {
                options.values[name] = parts[1]
            } else {
                guard let value = rest.popFirst() else { throw Usage(message: "--\(name) needs a value") }
                options.values[name] = value
            }
        }
        guard options.positional.count == positional else {
            throw Usage(message: positional == 1 ? "expected one reminder id" : "unexpected argument '\(options.positional[positional])'")
        }
        return options
    }

    static let addValues: Set<String> = ["title", "in", "at", "resume", "prompt", "prompt-file", "agent", "cwd", "notes", "run", "run-file", "push",
                                         "session-name", "subject", "every", "cron", "from", "until", "times"]
    static let addFlags: Set<String> = ["resume-self", "new-session", "close-when-done", "auto", "json"]
    static let addPairs: Set<String> = ["if-late"]

    struct Context {
        let store: ReminderStore
        let env: [String: String]
        let now: Date
        let clock: (() -> Date)?
        let appRunning: () -> Bool
        let installed: (Launcher) -> Bool
        let settings: () -> LaunchSettings
        let version: String
        let stdin: () -> Data
        /// `--prompt-file` and `--run-file`, read once: `edit` needs the text twice.
        let texts = Texts()
        final class Texts { var read: [String: Data] = [:] }

        var home: String { env["HOME"] ?? NSHomeDirectory() }
        var selfSession: String? { env["CLAUDE_CODE_SESSION_ID"].flatMap { $0.isEmpty ? nil : $0 } }
        var defaultBy: String { Reminder.cleanBy(selfSession ?? "") }
        /// The agent session this runs in: Claude Code's session id, else Codex's thread id.
        var agentSession: (kind: AgentKind, id: String)? {
            if let id = selfSession { return (.claude, id) }
            return env["CODEX_THREAD_ID"].flatMap { $0.isEmpty ? nil : (.codex, $0) }
        }

        func dispatch(_ args: [String]) throws -> String {
            let command = args.first ?? "--help"
            // Only as the command or right after it: elsewhere `--help` can be a value (`--title --help`).
            if ["--help", "-h", "help"].contains(command) || ["--help", "-h"].contains(args.dropFirst().first) { return help }
            let rest = Array(args.dropFirst())
            switch command {
            case "--version", "version": return version.isEmpty ? "unknown (a development build)" : version
            case "add": return try add(rest)
            case "list": return try list(rest)
            case "show": return try show(rest)
            case "edit": return try edit(rest)
            case "snooze": return try snooze(rest)
            case "seen": return try mark(rest, seen: true)
            case "done": return try mark(rest, seen: false)
            case "dismiss", "cancel": return try close(rest, as: .dismissed)
            case "reopen": return try reopen(rest)
            case "rm": return try remove(rest)
            case "setup": return try setup(rest)
            default: throw Usage(message: "unknown command '\(command)'")
            }
        }

        // MARK: Commands

        func add(_ args: [String]) throws -> String {
            let o = try parse(args, values: addValues.union(["by", "session-id"]), flags: addFlags, positional: 0, pairs: addPairs)
            guard o.has("title") else { throw Usage(message: "add needs --title") }
            guard ["in", "at", "from", "every", "cron"].contains(where: o.has) else { throw Usage(message: "add needs --in, --at, --from, --every or --cron") }
            let agent = agentSession
            if agent != nil {
                // Cleaned first: an empty or all-invisible value is missing too.
                let missing = ["session-name", "subject"].filter { o.value($0).flatMap { Reminder.cleanOrigin($0, max: 1) } == nil }.map { "--\($0)" }
                guard missing.isEmpty else {
                    throw Usage(message: "inside an agent session, add needs \(missing.joined(separator: " and ")): the session's name (its /rename or Ghostex title) and one line on what it is working on")
                }
            }
            var r = Reminder(id: "", title: "", dueAt: now, createdAt: now, createdBy: Reminder.cleanBy(o.value("by") ?? selfSession ?? ""))
            if let id = o.value("session-id") ?? agent?.id {
                guard LaunchPlanner.isValidSessionID(id) else {
                    throw Usage(message: o.has("session-id") ? LaunchError.badSessionID.localizedDescription : "this session's id is not valid; pass --session-id <id>")
                }
                r.originSessionID = id
            }
            r.originAgent = agent?.kind
            let here = env["PWD"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? FileManager.default.currentDirectoryPath
            r.originCwd = Reminder.cleanOrigin(URL(fileURLWithPath: here).resolvingSymlinksInPath().path, max: Reminder.originCwdMax)
            try apply(o, to: &r, adding: true)
            if let problem = r.problems(now: now, home: home).first { throw Usage(message: problem.message) }
            guard let saved = try store.mutate({ file -> Reminder in
                guard file.reminders.filter({ $0.status == .scheduled }).count < Reminder.maxScheduled else {
                    throw Failure(message: "there are \(Reminder.maxScheduled) scheduled reminders already; close some first")
                }
                r.id = Reminder.newID(existing: Set(file.reminders.map(\.id)))
                file.reminders.append(r)
                return r
            }) else { throw Failure(message: store.failure ?? "the reminders file is busy") }
            let running = appRunning()
            if o.has("json") { return try json(item(saved, appRunning: running)) }
            let when = saved.dueAt.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
            return (["Reminder \(saved.id) set for \(when) (in \(When.firesIn(saved.dueAt, now: now))): \(phrase(saved))."]
                    + warnings(saved, appRunning: running)).joined(separator: "\n")
        }

        func list(_ args: [String]) throws -> String {
            let o = try parse(args, values: ["state", "session", "agent", "cwd"], flags: ["json"], positional: 0)
            let state = o.value("state") ?? "active"
            guard state == "active" || state == "all" || ReminderState(rawValue: state) != nil else {
                throw Usage(message: "--state takes due, upcoming, snoozed, done, dismissed, active or all")
            }
            var session = o.value("session")
            if session == "self" {
                guard let own = selfSession else { throw Usage(message: "--session self works only inside Claude Code; pass --session <id>") }
                session = own
            }
            let agent = try o.value("agent").map(parseAgent)
            let cwd = o.value("cwd").map { normalize(LaunchPlanner.expand($0, home: home)) }
            let rows = Reminder.sorted(store.load().reminders, now: now).filter { r in
                let s = r.state(now: now)
                return (state == "all" || (state == "active" ? r.status == .scheduled : s.rawValue == state))
                    && (session.map { r.sessionID == $0 || r.createdBy == $0 || r.originSessionID == $0 } ?? true)
                    && (agent.map { (r.action == .resume || r.action == .new) && r.agent == $0 } ?? true)
                    && (cwd.map { r.cwd.map(normalize) == $0 } ?? true)
            }
            if o.has("json") { return try json(rows.map { item($0) }) }
            guard !rows.isEmpty else { return "No reminders." }
            let whens = rows.map { Remind.label($0.status == .scheduled ? $0.fireAt : $0.closedAt ?? $0.fireAt, now: now) }
            let width = whens.map(\.count).max() ?? 0
            return zip(rows, whens).map { r, when in
                [r.id, r.state(now: now).rawValue.padding(toLength: 9, withPad: " ", startingAt: 0),
                 when.padding(toLength: width, withPad: " ", startingAt: 0), r.action.rawValue.padding(toLength: 7, withPad: " ", startingAt: 0),
                 (r.auto ? "[automatic] " : "") + (r.repeating.map { "[\($0.title)] " } ?? "") + r.title + (r.sessionName.map { "  · \($0)" } ?? "")].joined(separator: "  ")
            }.joined(separator: "\n")
        }

        func show(_ args: [String]) throws -> String {
            let o = try parse(args, values: [], flags: ["plan", "json"], positional: 1)
            let file = store.load()
            let r = file.reminders[try index(o.positional[0], in: file)]
            if o.has("plan") { return try plan(r, json: o.has("json")) }
            if o.has("json") { return try json(item(r, full: true)) }
            var lines = ["\(r.id)  \(r.title)", "state: \(r.state(now: now).rawValue)",
                         "due: \(Remind.label(r.dueAt, now: now))" + (r.snoozedUntil.map { ", snoozed until \(Remind.label($0, now: now))" } ?? ""),
                         "action: \(phrase(r))"]
            if let series = r.repeating {
                lines.append("repeats: \(series.title)" + (series.until.map { ", until \(Remind.label($0, now: now))" } ?? "")
                             + (series.left.map { ", \($0) more after this one" } ?? ""))
            }
            if r.auto { lines.append("automatic: yes, it runs by itself when due (automatic runs are \(settings().allowAutomaticRuns ? "on" : "off") in the app)") }
            lines.append("phone: \(r.push == true ? "on" : "off") (\(settings().pushes(r) ? "sent to the phone" : "not sent"))")
            if let cwd = r.cwd { lines.append("folder: \(cwd)") }
            if let name = r.sessionName { lines.append("session: \(name)") }
            if r.action == .resume, let id = r.sessionID, id != r.originSessionID { lines.append("resume session id: \(id)") }
            if let subject = r.subject { lines.append("subject: \(subject)") }
            if let id = r.originSessionID { lines.append("session id: \(id)" + (r.originAgent.map { " (\($0.title))" } ?? "")) }
            if let origin = r.originCwd { lines.append("set in folder: \(origin)") }
            if r.closeWhenDone { lines.append("closes when done") }
            for rule in r.lateRules { lines.append("if late \(LateRule.durationText(rule.after)): \(rule.thenText)") }
            if let rule = ruleNow(r) { lines.append("late rule now: \(LateRule.durationText(rule.after)) \(rule.thenText)") }
            if let at = r.lastRunAt { lines.append("last run: \(Remind.label(at, now: now)), exit status \(r.exitStatus.map(String.init) ?? "unknown")" + (logPath(r).map { ", output \($0)" } ?? "")) }
            lines.append("created: \(Remind.label(r.createdAt, now: now)) by \(r.createdBy)")
            if let closedAt = r.closedAt { lines.append("\(r.status.rawValue): \(Remind.label(closedAt, now: now)) by \(r.closedBy)") }
            if let launched = r.launchedSessionID { lines.append("launched session: \(launched)") }
            if let phase = r.agentPhase { lines.append("agent: \(phase.rawValue)" + (r.agentBy.map { " by \($0)" } ?? "") + (r.agentNote.map { ": \($0)" } ?? "")) }
            if !r.notes.isEmpty { lines.append("notes:\n\(r.notes)") }
            if !r.prompt.isEmpty { lines.append("prompt:\n\(r.prompt)") }
            if !r.command.isEmpty { lines.append("command:\n\(r.command)") }
            return lines.joined(separator: "\n")
        }

        /// `show --plan`: the dry run. Writes nothing and starts nothing.
        func plan(_ original: Reminder, json asJSON: Bool) throws -> String {
            let settings = settings()
            let rule = ruleNow(original)
            let r = original.applying(rule)
            let automatic = original.runsAutomatically(under: rule)
            let autoLine = automatic
                ? "yes, by itself when due" + (settings.allowAutomaticRuns ? "" : " (automatic runs are off in the app: a panel instead)")
                : "no, on the user's click"
            let ruleLine = rule.map { "\n  late rule: \(LateRule.durationText($0.after)) \($0.thenText)" } ?? ""
            if r.action == .command {
                let p = try LaunchPlanner.commandPlan(r, home: home)
                let log = (store.runsDirectory ?? FileManager.default.temporaryDirectory.appendingPathComponent("agent-reminders-runs"))
                    .appendingPathComponent(Reminder.logName(id: r.id, at: now) ?? "\(r.id).log").path
                if asJSON {
                    return try json(CommandPlanOutput(cwd: p.cwd, command: p.command, shell: ["/bin/zsh", "-l", "-c"],
                                                      timeout_seconds: Int(CommandRunner.timeout), output_log: log, automatic: automatic,
                                                      automatic_runs_allowed: settings.allowAutomaticRuns, late_rule: rule.map(LateRuleOutput.init)))
                }
                return """
                    Run plan for \(r.id) (nothing was run):
                      runs:      /bin/zsh -l -c <the command below>, stopped after 10 minutes
                      folder:    \(p.cwd)
                      output:    \(log)
                      automatic: \(autoLine)\(ruleLine)
                    Command:
                    \(p.command)
                    """
            }
            try LaunchPlanner.preflight(r, env: env)
            let runs = store.runsDirectory ?? FileManager.default.temporaryDirectory.appendingPathComponent("agent-reminders-runs")
            let p = try LaunchPlanner.plan(r, settings: settings, runID: "\(r.id)-\(Int(now.timeIntervalSince1970))", runsDir: runs, home: home,
                                           newSessionID: LaunchPlanner.newSessionID(for: r), now: now, installed: installed,
                                           automatic: automatic && settings.allowAutomaticRuns)
            if asJSON {
                return try json(PlanOutput(launcher: settings.launcher.rawValue, cwd: p.cwd, command: p.command, launch_line: p.launchLine,
                                           script: p.script, prompt: p.promptText, prompt_path: p.promptPath,
                                           new_session_id: p.newSessionID, focus_if_running: p.focusRunning != nil && p.focus == .show,
                                           reuse_if_running: p.focusRunning != nil, focus: p.focus.rawValue, automatic: automatic,
                                           automatic_runs_allowed: settings.allowAutomaticRuns, late_rule: rule.map(LateRuleOutput.init)))
            }
            return """
                Launch plan for \(r.id) (nothing was started):
                  opens in: \(settings.launcher.title)\(p.focusRunning == nil ? "" : p.focus == .show ? " (focuses the session when it already runs there)" : " (sends it to the session when it already runs there)")
                  shows:    \(p.focus.title)
                  folder:   \(p.cwd)
                  command:  \(p.command)
                  launch:   \(p.launchLine)
                  automatic: \(autoLine)\(ruleLine)
                Prompt (\(p.promptPath)):
                \(p.promptText)
                """
        }

        func edit(_ args: [String]) throws -> String {
            let o = try parse(args, values: addValues, flags: addFlags.union(["remind-only", "no-close-when-done", "no-auto", "clear-late-rules", "no-repeat"]),
                              positional: 1, pairs: addPairs)
            guard !o.values.isEmpty || !o.flags.subtracting(["json"]).isEmpty || !o.pairs.isEmpty else { throw Usage(message: "edit needs at least one option to change") }
            var id = o.positional[0], waits = o.has("prompt-file") || o.has("run-file")
            let change = { (file: inout ReminderFile) throws -> Reminder in
                let i = try index(id, in: file)
                let r = file.reminders[i]
                id = r.id  // the second time the same one, also when a short id fits another by then
                guard r.status == .scheduled else { throw Failure(message: "\(r.id): \(Reminder.Refusal.notScheduled(r.status).localizedDescription)") }
                var changed = r
                try apply(o, to: &changed, adding: false)
                switch r.edited(now: waits ? now : clock?() ?? now, home: home, { $0 = changed }) {
                case .success(let edited): file.reminders[i] = edited
                case .failure(let refusal): throw Usage(message: refusal.localizedDescription)
                }
                return file.reminders[i]
            }
            // First on a copy: an input that never closes must not hold the lock, which the app and every other command wait for.
            if waits {
                var copy = store.load()
                _ = try change(&copy)
                waits = false
            }
            let saved = try changeWithHistory(change)
            if o.has("json") { return try json(item(saved, warnAutomatic: true)) }
            return (["Reminder \(saved.id) changed: \(Remind.label(saved.fireAt, now: now)), \(phrase(saved))."]
                    + warnings(saved, appRunning: nil)).joined(separator: "\n")
        }

        func snooze(_ args: [String]) throws -> String {
            let o = try parse(args, values: ["in", "at"], flags: ["json"], positional: 1)
            guard let until = try time(o) else { throw Usage(message: "snooze needs --in or --at") }
            let saved = try change(o.positional[0]) { $0.snoozed(until: until, now: now) }
            return o.has("json") ? try json(item(saved)) : "Reminder \(saved.id) snoozed until \(Remind.label(until, now: now))."
        }

        func close(_ args: [String], as status: ReminderStatus) throws -> String {
            let o = try parse(args, values: ["by"], flags: ["json"], positional: 1)
            let by = o.value("by").map { Reminder.cleanBy($0) } ?? defaultBy
            let saved = try change(o.positional[0]) { $0.closed(status, by: by, now: now) }
            return o.has("json") ? try json(item(saved)) : "Reminder \(saved.id) \(status == .done ? "marked as done" : "dismissed")."
        }

        /// `seen` and `done`: the launched agent's marks (`Reminder.markedSeen`, `markedDone`), with its note.
        func mark(_ args: [String], seen: Bool) throws -> String {
            let o = try parse(args, values: ["by", "note"], flags: ["json"], positional: 1)
            let by = o.value("by").map { Reminder.cleanBy($0) } ?? defaultBy
            let note = o.value("note").flatMap { Reminder.cleanOrigin($0, max: Reminder.agentNoteMax) }
            let saved = try change(o.positional[0]) { seen ? $0.markedSeen(by: by, note: note, now: now) : $0.markedDone(by: by, note: note, now: now) }
            return o.has("json") ? try json(item(saved)) : "Reminder \(saved.id) marked as \(seen ? "seen" : "done")."
        }

        func reopen(_ args: [String]) throws -> String {
            let o = try parse(args, values: [], flags: ["json"], positional: 1)
            let saved = try change(o.positional[0]) { $0.reopened() }
            return o.has("json") ? try json(item(saved)) : "Reminder \(saved.id) reopened: \(saved.state(now: now).rawValue)."
        }

        func remove(_ args: [String]) throws -> String {
            let o = try parse(args, values: [], flags: ["json"], positional: 1)
            guard let removed = try store.mutate({ file in
                file.reminders.remove(at: try index(o.positional[0], in: file))
            }, afterSave: { removed in
                let history = NoticeHistory(url: ReminderNotices.historyURL(beside: store.url))
                _ = try? history.removeReminders([removed.id])
            }) else { throw Failure(message: store.failure ?? "the reminders file is busy") }
            return o.has("json") ? try json(item(removed)) : "Reminder \(removed.id) deleted."
        }

        func setup(_ args: [String]) throws -> String {
            let command = args.first ?? ""
            let o = try parse(Array(args.dropFirst()), values: [], flags: ["json", "claude", "codex"], positional: 0)
            switch command {
            case "guide": return AgentSetup.guide
            case "prompt": return AgentSetup.prompt
            case "status": return try status(json: o.has("json"))
            case "install", "uninstall":
                guard o.has("claude") != o.has("codex") else { throw Usage(message: "setup \(command) takes --claude or --codex") }
                let config = AgentSetup.claudeConfig(env: env), codex = AgentSetup.codexHome(env: env)
                switch (command, o.has("claude")) {
                case ("install", true): try AgentSetup.installClaude(config: config); return "Installed the Claude Code skill in \(config.path)/skills/agent-reminders."
                case ("install", false): try AgentSetup.installCodex(home: codex); return "Added the Agent Reminders note to \(codex.path)/AGENTS.md."
                case (_, true): try AgentSetup.uninstallClaude(config: config); return "Removed the Claude Code skill from \(config.path)/skills."
                default: try AgentSetup.uninstallCodex(home: codex); return "Removed the Agent Reminders note from \(codex.path)/AGENTS.md."
                }
            default: throw Usage(message: "setup takes guide, prompt, status, install or uninstall")
            }
        }

        func status(json asJSON: Bool) throws -> String {
            let path = (env["PATH"] ?? "").split(separator: ":").map { "\($0)/agent-reminders" }.first { FileManager.default.isExecutableFile(atPath: $0) }
            var counts: [String: Int] = Dictionary(uniqueKeysWithValues: ReminderState.allCases.map { ($0.rawValue, 0) })
            for r in store.load().reminders { counts[r.state(now: now).rawValue, default: 0] += 1 }
            let out = StatusOutput(version: version.isEmpty ? "unknown" : version, cli_on_path: path != nil, cli_path: path, app_running: appRunning(),
                                   store: store.url?.path ?? "(memory)", counts: counts,
                                   claude_skill: AgentSetup.isClaudeInstalled(config: AgentSetup.claudeConfig(env: env)),
                                   codex_note: AgentSetup.isCodexInstalled(home: AgentSetup.codexHome(env: env)))
            if asJSON { return try json(out) }
            return """
                Agent Reminders \(out.version)
                agent-reminders on PATH: \(path ?? "no (use /Applications/AgentReminders.app/Contents/MacOS/AgentReminders)")
                app running: \(out.app_running ? "yes" : "no")
                store: \(out.store)
                reminders: \(ReminderState.allCases.map { "\(counts[$0.rawValue] ?? 0) \($0.rawValue)" }.joined(separator: ", "))
                Claude Code skill: \(out.claude_skill ? "installed" : "not installed")
                Codex AGENTS.md note: \(out.codex_note ? "installed" : "not installed")
                """
        }

        // MARK: Helpers

        /// The CLI must finish its history write before returning. The app's file reload only updates its reminders.
        func changeWithHistory(_ body: (inout ReminderFile) throws -> Reminder) throws -> Reminder {
            guard let (saved, _) = try store.mutate({ file in
                let before = file.reminders
                let saved = try body(&file)
                return (saved, ReminderNotices.steps(from: before, to: file.reminders, by: .cli(agentSession?.kind), now: now))
            }, afterSave: { _, changes in
                if !changes.isEmpty {
                    NoticeHistory(url: ReminderNotices.historyURL(beside: store.url)).record(changes, synchronously: true)
                }
            }) else { throw Failure(message: store.failure ?? "the reminders file is busy") }
            return saved
        }

        /// Runs one §3.1 operation on the reminder `id` under the lock; a refusal is exit 1 with its reason.
        func change(_ id: String, _ operation: (Reminder) -> Result<Reminder, Reminder.Refusal>) throws -> Reminder {
            try changeWithHistory { file in
                let i = try index(id, in: file)
                switch operation(file.reminders[i]) {
                case .success(let r):
                    file.reminders[i] = r
                    let parents = Reminder.followSeries(&file.reminders, now: now, runs: file.runs)  // done: the next occurrence
                    for (child, parent) in parents { file.runs.follow(child: child, parent: parent) }
                    return file.reminders[i]
                case .failure(let refusal): throw Failure(message: "\(file.reminders[i].id): \(refusal.localizedDescription)")
                }
            }
        }

        /// The reminder with this id, or the only one it is a prefix of (at least 4 characters).
        func index(_ id: String, in file: ReminderFile) throws -> Int {
            let key = id.lowercased()
            guard key.count >= 4 else { throw Usage(message: "an id needs at least 4 characters") }
            if let exact = file.reminders.firstIndex(where: { $0.id == key }) { return exact }
            let matches = file.reminders.indices.filter { file.reminders[$0].id.hasPrefix(key) }
            guard matches.count <= 1 else { throw Failure(message: "id \(id) is ambiguous: \(matches.map { file.reminders[$0].id }.joined(separator: ", "))") }
            guard let only = matches.first else { throw Failure(message: "no reminder \(id)") }
            return only
        }

        func time(_ o: Options) throws -> Date? {
            let given = ["in", "at", "from"].filter(o.has)
            guard given.count <= 1 else { throw Usage(message: "use only one of --\(given.joined(separator: ", --"))") }
            do {
                if let duration = o.value("in") { return now.addingTimeInterval(try When.duration(duration)) }
                if let at = o.value("at") { return try When.date(at, now: now) }
                // A date alone starts at the start of that day.
                if let from = o.value("from") { return try When.date(from.wholeMatch(of: #/\d{4}-\d{2}-\d{2}/#) == nil ? from : from + " 00:00", now: now) }
            } catch let invalid as When.Invalid {
                throw Usage(message: invalid.message)
            }
            return nil
        }

        func parseAgent(_ raw: String) throws -> AgentKind {
            guard let agent = AgentKind(rawValue: raw) else { throw Usage(message: "--agent takes claude or codex") }
            return agent
        }

        /// The add/edit options onto `r` (§4.2). Usage errors exit 2; a missing Claude transcript exits 1.
        func apply(_ o: Options, to r: inout Reminder, adding: Bool) throws {
            if let title = o.value("title") {
                r.title = Reminder.cleanTitle(title)
                guard !r.title.isEmpty else { throw Usage(message: "--title is empty") }
            }
            if let notes = o.value("notes") { r.notes = Reminder.cleanNotes(notes) }
            for (name, max) in [("session-name", Reminder.sessionNameMax), ("subject", Reminder.subjectMax)] {
                guard let raw = o.value(name) else { continue }
                guard let value = Reminder.cleanOrigin(raw, max: max) else { throw Usage(message: "--\(name) is empty") }
                if name == "subject" { r.subject = value } else { r.sessionName = value }
            }
            try applyRepeat(o, to: &r, adding: adding)
            let actions = ["resume-self", "resume", "new-session", "remind-only", "run", "run-file"].filter(o.has)
            guard actions.count <= 1 else { throw Usage(message: "use only one of --\(actions.joined(separator: ", --"))") }
            let before = (r.action, r.agent, r.sessionID)
            if let agent = try o.value("agent").map(parseAgent) { r.agent = agent }
            switch actions.first {
            case "resume-self":
                guard let own = selfSession else { throw Usage(message: "--resume-self works only inside Claude Code; pass --resume <session-id>") }
                guard o.value("agent") ?? "claude" == "claude" else { throw Usage(message: "--resume-self resumes this Claude Code session; it takes no --agent codex") }
                guard LaunchPlanner.isValidSessionID(own) else { throw Usage(message: LaunchError.badSessionID.localizedDescription) }
                (r.action, r.agent, r.sessionID) = (.resume, .claude, own)
            case "resume":
                let id = o.value("resume") ?? ""
                guard LaunchPlanner.isValidSessionID(id) else { throw Usage(message: LaunchError.badSessionID.localizedDescription) }
                (r.action, r.sessionID) = (.resume, id)
            case "new-session": (r.action, r.sessionID) = (.new, nil)
            case "remind-only": (r.action, r.sessionID, r.prompt, r.closeWhenDone, r.auto) = (.remind, nil, "", false, false)
            case "run", "run-file":
                let command = try text(o, "run", "run-file", maxBytes: Reminder.commandMaxBytes, what: "command", size: "8 KB", clean: Reminder.cleanCommand)
                if let problem = Reminder.commandProblem(command) { throw Usage(message: problem.lowercased()) }
                (r.action, r.command, r.sessionID, r.prompt, r.closeWhenDone) = (.command, command, nil, "", false)
            default: break
            }
            if r.action != .command { r.command = "" }
            if let push = o.value("push") {
                guard push == "on" || push == "off" else { throw Usage(message: "--push takes on or off, not '\(push)'") }
                r.push = push == "on"
            }
            if o.has("prompt") || o.has("prompt-file") {
                guard r.action == .resume || r.action == .new else { throw Usage(message: "--prompt needs --resume-self, --resume or --new-session") }
                r.prompt = try prompt(o)
            }
            if let raw = o.value("cwd") {
                guard let dir = try? LaunchPlanner.directory(raw, home: home) else { throw Usage(message: LaunchError.badWorkingDirectory(raw).localizedDescription) }
                r.cwd = dir
            }
            let actionChanged = adding || before != (r.action, r.agent, r.sessionID)
            if actionChanged { r.configDir = nil }
            if r.action == .resume, r.agent == .claude, actionChanged, let session = r.sessionID {
                // `claude --resume` finds a session only from its launch folder, which the transcript records.
                guard let transcript = ClaudeSessions.transcriptPath(sessionID: session, env: env) else {
                    throw Failure(message: "no Claude Code transcript for session \(session); check the id, or use --new-session")
                }
                // ...and only in its config folder: keep a non-default `CLAUDE_CONFIG_DIR` when the transcript is in it.
                r.configDir = env["CLAUDE_CONFIG_DIR"].flatMap { LaunchPlanner.configDir($0, home: home) }
                    .flatMap { $0 != home + "/.claude" && transcript.hasPrefix($0 + "/projects/") ? $0 : nil }
                if o.value("cwd") == nil, let launched = ClaudeSessions.launchDirectory(sessionID: session, env: env) { r.cwd = launched }
            }
            guard !(o.has("auto") && o.has("no-auto")) else { throw Usage(message: "use --auto or --no-auto, not both") }
            if o.has("auto") { r.auto = true }
            if o.has("no-auto") { r.auto = false }
            if r.auto, r.action == .remind { throw Usage(message: "--auto needs an action: --resume-self, --resume, --new-session or --run") }
            if o.has("clear-late-rules") { r.lateRules = [] }
            let rules = try (o.pairs["if-late"] ?? []).map { pair in
                do { return try LateRule.parse(pair.0, pair.1) } catch let invalid as When.Invalid { throw Usage(message: invalid.message) }
            }
            guard Set(rules.map(\.after)).count == rules.count else { throw Usage(message: "two --if-late rules have the same duration") }
            for rule in rules {
                r.lateRules.removeAll { $0.after == rule.after }  // edit: a rule for the same lateness replaces the old one
                r.lateRules.append(rule)
            }
            r.lateRules.sort { $0.after < $1.after }
            let needsFolder = r.action != .remind || r.lateRules.contains { $0.then == .command }
            if needsFolder, r.cwd == nil { r.cwd = env["PWD"].flatMap { $0.isEmpty ? nil : $0 } ?? FileManager.default.currentDirectoryPath }
            guard !(o.has("close-when-done") && o.has("no-close-when-done")) else { throw Usage(message: "use --close-when-done or --no-close-when-done, not both") }
            if o.has("close-when-done") {
                guard r.action != .command else { throw Usage(message: "--close-when-done is for a session; a command ends by itself") }
                r.closeWhenDone = true
            }
            if o.has("no-close-when-done") { r.closeWhenDone = false }
        }

        /// `--every`/`--cron`, `--until`, `--times`, `--no-repeat` and the start (`--from`, `--at`, `--in`) onto `r`.
        func applyRepeat(_ o: Options, to r: inout Reminder, adding: Bool) throws {
            let kinds = ["every", "cron", "no-repeat"].filter(o.has)
            guard kinds.count <= 1 else { throw Usage(message: "use only one of --\(kinds.joined(separator: ", --"))") }
            do {
                if let raw = o.value("every") { r.repeating = Repeat(try Repeat.every(raw), until: r.repeating?.until, left: r.repeating?.left) }
                if let raw = o.value("cron") { r.repeating = Repeat(.cron(try Cron(raw)), until: r.repeating?.until, left: r.repeating?.left) }
            } catch let invalid as When.Invalid { throw Usage(message: invalid.message) }
            if o.has("no-repeat") { r.repeating = nil }
            if o.has("until") || o.has("times") {
                guard r.repeating != nil else { throw Usage(message: "--until and --times need --every or --cron") }
                if let raw = o.value("until") {
                    // A date alone ends at the end of that day.
                    do { r.repeating?.until = try When.date(raw.wholeMatch(of: #/\d{4}-\d{2}-\d{2}/#) == nil ? raw : raw + " 23:59", now: now) } catch let invalid as When.Invalid { throw Usage(message: "--until: " + invalid.message) }
                }
                if let raw = o.value("times") {
                    guard let n = Int(raw), (1...Repeat.maxTimes).contains(n) else { throw Usage(message: "--times takes 1 to \(Repeat.maxTimes), not '\(raw)'") }
                    r.repeating?.left = n - 1
                }
            }
            let start = try time(o)
            if case let .cron(cron)? = r.repeating?.rule, o.has("cron") || start != nil {
                // The first match at or after the start (a match on the start's own minute counts).
                guard let first = cron.next(after: (start ?? clock?() ?? now).addingTimeInterval(start == nil ? 0 : -1)) else {
                    throw Usage(message: "--cron \(cron.text) never matches")
                }
                r.dueAt = first
            } else if let start {
                r.dueAt = start
            } else if adding, let series = r.repeating, let first = series.next(after: now, now: now) {
                r.dueAt = first
            }
            if let until = r.repeating?.until, r.dueAt > until { throw Usage(message: "the first one is after --until") }
        }

        /// `--prompt` or `--prompt-file <path|->`, verbatim; at most 32 KB.
        func prompt(_ o: Options) throws -> String {
            try text(o, "prompt", "prompt-file", maxBytes: Reminder.promptMaxBytes, what: "prompt", size: "32 KB")
        }

        /// `--<inline> <text>` or `--<file> <path|->`, verbatim, non-empty UTF-8 of at most `maxBytes` (a file is read no further).
        /// `clean`: applied before the size is checked; it can halve the text.
        func text(_ o: Options, _ inline: String, _ file: String, maxBytes: Int, what: String, size: String, clean: ((String) -> String)? = nil) throws -> String {
            guard !(o.has(inline) && o.has(file)) else { throw Usage(message: "use --\(inline) or --\(file), not both") }
            let data: Data
            if let text = o.value(inline) {
                data = Data(text.utf8)
            } else {
                let path = o.value(file)!
                if let read = texts.read[file] { data = read } else if path == "-" { data = stdin() } else {
                    guard let handle = FileHandle(forReadingAtPath: LaunchPlanner.expand(path, home: home)),
                          let read = try? handle.read(upToCount: (clean == nil ? 1 : 2) * maxBytes + 1) ?? Data() else {
                        throw Usage(message: "can't read --\(file) \(path)")
                    }
                    try? handle.close()
                    data = read
                }
                texts.read[file] = data
            }
            let long = Usage(message: "the \(what) is longer than \(size)")
            guard data.count <= (clean == nil ? 1 : 2) * maxBytes else { throw long }
            guard var text = String(data: data, encoding: .utf8) else { throw data.count > maxBytes ? long : Usage(message: "the \(what) is not UTF-8 text") }
            if let clean { text = clean(text) }
            guard text.utf8.count <= maxBytes else { throw long }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Usage(message: "the \(what) is empty") }
            return text
        }

        /// The late rule that applies now: the one the app's handling picked, or (due, not handled yet) the one it would pick.
        func ruleNow(_ r: Reminder) -> LateRule? {
            guard r.status == .scheduled else { return nil }
            if let lateness = r.lateness { return r.lateRule(lateness: lateness) }
            return r.state(now: now) == .due ? r.lateRule(lateness: now.timeIntervalSince(r.fireAt)) : nil
        }

        /// Not running (`appRunning` false), automatic runs off for a reminder set to run by itself, and the phone not set up
        /// for one set to go to it.
        func warnings(_ r: Reminder, appRunning: Bool?) -> [String] {
            let settings = settings()
            return (appRunning == false ? [notRunningWarning] : []) + (r.auto && !settings.allowAutomaticRuns ? [automaticOffWarning] : [])
                + (r.push == true && !settings.phoneReady ? [phoneOffWarning] : [])
        }

        /// A command reminder's last output log, when it ran.
        func logPath(_ r: Reminder) -> String? {
            r.lastLogName.flatMap { name in store.runsDirectory.map { $0.appendingPathComponent(name).path } }
        }

        /// "remind you", "resume this session", "resume Claude session 0f3c2a1e", "start a new Codex session in ~/Code/app".
        func phrase(_ r: Reminder) -> String {
            switch r.action {
            case .remind: return "remind you"
            case .resume:
                return r.sessionID == selfSession ? "resume this session" : "resume \(r.agent.title) session \((r.sessionID ?? "").prefix(8))"
            case .new:
                let cwd = r.cwd ?? ""
                return "start a new \(r.agent.title) session in \(cwd.hasPrefix(home + "/") ? "~" + cwd.dropFirst(home.count) : cwd)"
            case .command:
                let cwd = r.cwd ?? ""
                return "run a command in \(cwd.hasPrefix(home + "/") ? "~" + cwd.dropFirst(home.count) : cwd)"
            }
        }

        func normalize(_ path: String) -> String { path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path }

        func item(_ r: Reminder, full: Bool = false, appRunning: Bool? = nil, warnAutomatic: Bool = false) -> Item {
            let warning = warnings(r, appRunning: appRunning).filter { appRunning != nil || warnAutomatic || $0 == notRunningWarning }
            return Item(
id: r.id, title: r.title, state: r.state(now: now).rawValue, due_at: r.dueAt, snoozed_until: r.snoozedUntil,
                 fires_in: r.status == .scheduled ? When.firesIn(r.fireAt, now: now) : nil, action: r.action.rawValue, agent: r.agent.rawValue,
                 session: r.sessionID, cwd: r.cwd, close_when_done: r.closeWhenDone, notes: r.notes.isEmpty ? nil : r.notes,
                 prompt: full && !r.prompt.isEmpty ? r.prompt : nil, created_at: r.createdAt, created_by: r.createdBy, closed_at: r.closedAt,
                 closed_by: r.closedAt == nil ? nil : r.closedBy, launched_at: r.launchedAt, launched_session: r.launchedSessionID,
                 app_running: appRunning, warning: warning.isEmpty ? nil : warning.joined(separator: " "), auto: r.auto,
                 command: full && !r.command.isEmpty ? r.command : nil, late_rules: r.lateRules.isEmpty ? nil : r.lateRules.map(LateRuleOutput.init),
                 late_rule_now: ruleNow(r).map(LateRuleOutput.init), last_run_at: r.lastRunAt, exit_status: r.exitStatus, output_log: logPath(r),
                 push: r.push == true, sends_to_phone: settings().pushes(r), session_name: r.sessionName, subject: r.subject,
                 session_id: r.originSessionID, origin_cwd: r.originCwd, origin_agent: r.originAgent?.rawValue,
                 agent_state: r.agentPhase?.rawValue, automatic_run_at: r.automaticRunAt, seen_at: r.seenAt, agent_done_at: r.agentDoneAt,
                 agent_by: r.agentBy, agent_note: r.agentNote,
                 repeat_every: r.repeating?.everyText, repeat_cron: r.repeating?.cronText, repeat_until: r.repeating?.until, repeat_left: r.repeating?.left)
        }

        func json<T: Encodable>(_ value: T) throws -> String {
            String(decoding: try CLI.encoder.encode(value), as: UTF8.self)
        }
    }

    /// One reminder in `--json` output (`add`, `show`, each `list` element, the changing commands).
    struct Item: Encodable {
        var id, title, state: String
        var due_at: Date
        var snoozed_until: Date?
        var fires_in: String?
        var action, agent: String
        var session, cwd: String?
        var close_when_done: Bool
        var notes, prompt: String?
        var created_at: Date
        var created_by: String
        var closed_at: Date?
        var closed_by: String?
        var launched_at: Date?
        var launched_session: String?
        var app_running: Bool?
        var warning: String?
        var auto: Bool
        var command: String?
        var late_rules: [LateRuleOutput]?
        var late_rule_now: LateRuleOutput?
        var last_run_at: Date?
        var exit_status: Int?
        var output_log: String?
        /// Set to send to the phone (`--push on`); unset = false.
        var push: Bool
        var sends_to_phone: Bool
        /// The session that set it (`--session-name`, `--subject`, its id, the CLI's folder, its agent); `session` above is
        /// the session a resume opens.
        var session_name, subject, session_id, origin_cwd, origin_agent: String?
        /// After a launch: started, ran (automatically), seen or done (`Reminder.AgentPhase`), and the agent's marks.
        var agent_state: String?
        var automatic_run_at, seen_at, agent_done_at: Date?
        var agent_by, agent_note: String?
        /// Repeats: `--every` ("1d") or `--cron` text, the end (`--until`) and the occurrences still to come after this one.
        var repeat_every, repeat_cron: String?
        var repeat_until: Date?
        var repeat_left: Int?
    }

    /// One late rule in `--json`: `after` in the `--in` form, `then` as `--if-late` takes it.
    struct LateRuleOutput: Encodable {
        var after: String
        var after_seconds: Int
        var then: String
        init(_ rule: LateRule) {
            after = LateRule.durationText(rule.after)
            after_seconds = Int(rule.after)
            then = rule.thenText
        }
    }

    struct PlanOutput: Encodable {
        var launcher, cwd, command, launch_line, script, prompt, prompt_path: String
        var new_session_id: String?
        var focus_if_running, reuse_if_running: Bool
        var focus: String
        var automatic, automatic_runs_allowed: Bool
        var late_rule: LateRuleOutput?
    }

    struct CommandPlanOutput: Encodable {
        var action = "command"
        var cwd, command: String
        var shell: [String]
        var timeout_seconds: Int
        var output_log: String
        var automatic, automatic_runs_allowed: Bool
        var late_rule: LateRuleOutput?
    }

    struct StatusOutput: Encodable {
        var version: String
        var cli_on_path: Bool
        var cli_path: String?
        var app_running: Bool
        var store: String
        var counts: [String: Int]
        var claude_skill, codex_note: Bool
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()
}
