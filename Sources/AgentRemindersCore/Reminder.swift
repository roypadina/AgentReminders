import Foundation

/// The only stored state; due, upcoming and snoozed are derived from the clock (`Reminder.state(now:)`).
public enum ReminderStatus: String, Codable, Sendable, CaseIterable { case scheduled, done, dismissed, expired }

/// Just remind, resume a session, start a new one, or run a shell command.
public enum ReminderAction: String, Codable, Sendable, CaseIterable { case remind, resume, new, command }

/// What the lists show: the stored status for closed ones, the clock for scheduled ones.
public enum ReminderState: String, Codable, Sendable, CaseIterable { case due, upcoming, snoozed, done, dismissed, expired }

/// One reminder in `reminders.json`. Text an agent wrote (title, notes, prompt) is data: title and notes are cleaned,
/// the prompt is kept verbatim and only ever written to an owner-only file (`LaunchPlanner`).
public struct Reminder: Codable, Identifiable, Equatable, Sendable {
    public static let titleMax = 120, notesMax = 2_000, sessionNameMax = 80, subjectMax = 160, originCwdMax = 1_024, promptMaxBytes = 32 * 1024, byMax = 64, commandMaxBytes = 8 * 1024,
                      maxLateRules = 10, agentNoteMax = 160
    /// `add` refuses more scheduled reminders than this.
    public static let maxScheduled = 500
    /// Closed reminders stay this long (by `closedAt`), then `prune` drops them.
    public static let keepClosed: TimeInterval = 30 * 86_400
    /// "Overdue" is only a label: due for more than this.
    public static let overdueAfter: TimeInterval = 60

    /// 8 lowercase hex characters, unique in the file.
    public var id: String
    public var title: String
    public var notes = ""
    public var dueAt: Date
    public var snoozedUntil: Date?
    public var status = ReminderStatus.scheduled
    public var closedAt: Date?
    /// "user", "launch", or a session id / `--by` text. Display only.
    public var closedBy = ""
    public var action = ReminderAction.remind
    public var agent = AgentKind.claude
    /// Required for `.resume`: `LaunchPlanner.isValidSessionID`.
    public var sessionID: String?
    /// Required for `.resume` and `.new`: an absolute existing folder (`LaunchPlanner.directory`).
    public var cwd: String?
    /// Required for `.resume` and `.new`; verbatim, never cleaned, never in a shell line.
    public var prompt = ""
    public var closeWhenDone = false
    public var createdAt: Date
    /// "user" (the app) or the creating session id / `--by` text. Display only.
    public var createdBy: String
    public var launchedAt: Date?
    public var launchedSessionID: String?
    /// The creating session's non-default `CLAUDE_CONFIG_DIR` when the resumed transcript is in it: `claude --resume` looks only
    /// there (`LaunchPlanner.configDir`).
    public var configDir: String?
    /// `.command` (and a `command=` late rule's own text): run as `/bin/zsh -l -c` in `cwd` (`CommandRunner`); verbatim.
    public var command = ""
    /// When due, Agent Reminders performs the action itself, but only while Settings › Agents › Allow automatic runs is on.
    public var auto = false
    /// When the app first handled the current fire (on time, or catching up after sleep or a closed app): one handling,
    /// one automatic run per fire. Its lateness picks the late rule (`appliedRule`).
    public var handledAt: Date?
    /// An automatic run that is not over yet. A quit or a crash leaves it in the file, so the next start knows of it.
    public enum AutomaticClaim: String, Codable, Sendable {
        case waiting, running
        /// Cut off before it could run, or with its result unknown: only a click runs this time again.
        case missed, unknown

        public var isInterrupted: Bool { self == .missed || self == .unknown }
    }
    public var claim: AutomaticClaim?
    /// What to do instead when the app handles it late; the largest `after` not over the lateness wins.
    public var lateRules: [LateRule] = []
    /// The last command run: when it started (its log's name, `logName`) and its exit status (128 + signal when killed).
    public var lastRunAt: Date?
    public var exitStatus: Int?
    /// Set when that run started early and was still running at this planned time: it was that time's run.
    public var lastRunFor: Date?
    /// Other planned times, still ahead, that had their run before the reminder was moved away from them. Back at one of them,
    /// only a click runs it again. nil = none.
    public var ranTimes: [Date]?
    /// Send to phone (ntfy): only true sends; nil (older files, never set) = off. The CLI's `--push on|off` and the editor set it.
    public var push: Bool?
    /// The session that set it (agent-written, display only; never in a launch, a prompt or a phone push): its human name,
    /// what it was working on, its id (any action kind), the CLI's folder and which agent it was.
    public var sessionName: String?
    public var subject: String?
    public var originSessionID: String?
    public var originCwd: String?
    public var originAgent: AgentKind?
    /// The launch that closed it was an automatic run (no click): "Automation ran" until the agent says it has it.
    public var automaticRunAt: Date?
    /// The launched agent's own marks (`agent-reminders seen` / `done` after a launch): when, by whom, and its short note.
    /// Agent-written, display only (never in a launch, a prompt or a phone push).
    public var seenAt: Date?
    public var agentDoneAt: Date?
    public var agentBy: String?
    public var agentNote: String?
    /// Repeats (`--every`, `--cron`): done or expired, the next occurrence is a new reminder (`followSeries`); still open when its next
    /// slot comes, it moves to that slot (`handleDue`). Dismiss ends the series. A closed occurrence has none (the
    /// successor carries it), so Reopen never forks the series.
    public var repeating: Repeat?

    public init(id: String, title: String, dueAt: Date, createdAt: Date, createdBy: String) {
        self.id = id
        self.title = title
        self.dueAt = dueAt
        self.createdAt = createdAt
        self.createdBy = createdBy
    }

    /// Missing keys take their defaults (a file from an older or newer Agent Reminders stays readable); `id`, `title` and `dueAt`
    /// are required. A missing `createdAt` is `dueAt`, a missing `createdBy` is "cli". Title, notes and the "who" texts are
    /// cleaned as the CLI cleans them: anything can write the file.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = Self.cleanTitle(try c.decode(String.self, forKey: .title))
        dueAt = try c.decode(Date.self, forKey: .dueAt)
        notes = Self.cleanNotes(try c.decodeIfPresent(String.self, forKey: .notes) ?? "")
        snoozedUntil = try c.decodeIfPresent(Date.self, forKey: .snoozedUntil)
        status = try c.decodeIfPresent(ReminderStatus.self, forKey: .status) ?? .scheduled
        closedAt = try c.decodeIfPresent(Date.self, forKey: .closedAt)
        closedBy = PromptTemplate.clean(try c.decodeIfPresent(String.self, forKey: .closedBy) ?? "", max: Self.byMax)
        action = try c.decodeIfPresent(ReminderAction.self, forKey: .action) ?? .remind
        agent = try c.decodeIfPresent(AgentKind.self, forKey: .agent) ?? .claude
        sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID)
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd)
        prompt = try c.decodeIfPresent(String.self, forKey: .prompt) ?? ""
        closeWhenDone = try c.decodeIfPresent(Bool.self, forKey: .closeWhenDone) ?? false
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? dueAt
        createdBy = PromptTemplate.clean(try c.decodeIfPresent(String.self, forKey: .createdBy) ?? "cli", max: Self.byMax)
        launchedAt = try c.decodeIfPresent(Date.self, forKey: .launchedAt)
        launchedSessionID = try c.decodeIfPresent(String.self, forKey: .launchedSessionID)
        configDir = try c.decodeIfPresent(String.self, forKey: .configDir)
        command = try c.decodeIfPresent(String.self, forKey: .command) ?? ""
        auto = try c.decodeIfPresent(Bool.self, forKey: .auto) ?? false
        handledAt = try c.decodeIfPresent(Date.self, forKey: .handledAt)
        claim = try? c.decodeIfPresent(AutomaticClaim.self, forKey: .claim)
        lateRules = try c.decodeIfPresent([LateRule].self, forKey: .lateRules) ?? []
        lastRunAt = try c.decodeIfPresent(Date.self, forKey: .lastRunAt)
        exitStatus = try c.decodeIfPresent(Int.self, forKey: .exitStatus)
        lastRunFor = try c.decodeIfPresent(Date.self, forKey: .lastRunFor)
        ranTimes = try? c.decodeIfPresent([Date].self, forKey: .ranTimes)
        push = try c.decodeIfPresent(Bool.self, forKey: .push)
        // Display only, so a bad value is dropped, never refused: older files have none of these.
        sessionName = (try? c.decodeIfPresent(String.self, forKey: .sessionName)).flatMap { Self.cleanOrigin($0, max: Self.sessionNameMax) }
        subject = (try? c.decodeIfPresent(String.self, forKey: .subject)).flatMap { Self.cleanOrigin($0, max: Self.subjectMax) }
        originSessionID = (try? c.decodeIfPresent(String.self, forKey: .originSessionID)).flatMap { LaunchPlanner.isValidSessionID($0) ? $0 : nil }
        originCwd = (try? c.decodeIfPresent(String.self, forKey: .originCwd)).flatMap { $0.hasPrefix("/") ? Self.cleanOrigin($0, max: Self.originCwdMax) : nil }
        originAgent = try? c.decodeIfPresent(AgentKind.self, forKey: .originAgent)
        automaticRunAt = try? c.decodeIfPresent(Date.self, forKey: .automaticRunAt)
        seenAt = try? c.decodeIfPresent(Date.self, forKey: .seenAt)
        agentDoneAt = try? c.decodeIfPresent(Date.self, forKey: .agentDoneAt)
        agentBy = (try? c.decodeIfPresent(String.self, forKey: .agentBy)).flatMap { Self.cleanOrigin($0, max: Self.byMax) }
        agentNote = (try? c.decodeIfPresent(String.self, forKey: .agentNote)).flatMap { Self.cleanOrigin($0, max: Self.agentNoteMax) }
        repeating = try? c.decodeIfPresent(Repeat.self, forKey: .repeating)  // a bad value is dropped, never the whole file
    }

    /// Session name, subject and origin folder: cleaned like the title; empty = nil.
    public static func cleanOrigin(_ text: String, max: Int) -> String? {
        let cleaned = PromptTemplate.clean(text, max: max)
        return cleaned.isEmpty ? nil : cleaned
    }

    public var fireAt: Date { snoozedUntil ?? dueAt }

    public func state(now: Date) -> ReminderState {
        switch status {
        case .done: return .done
        case .dismissed: return .dismissed
        case .expired: return .expired
        case .scheduled: return fireAt <= now ? .due : snoozedUntil == nil ? .upcoming : .snoozed
        }
    }

    public func isOverdue(now: Date) -> Bool { state(now: now) == .due && now.timeIntervalSince(fireAt) > Self.overdueAfter }

    /// A new id: 8 lowercase hex characters from a UUID, not in `existing`.
    public static func newID(existing: Set<String>) -> String {
        while true {
            let id = String(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(8))
            if !existing.contains(id) { return id }
        }
    }

    // MARK: Cleaning and validation (the CLI and the editor share these)

    public static func cleanTitle(_ text: String) -> String { PromptTemplate.clean(text, max: titleMax) }

    /// Cleaned per line (newlines stay), at most `notesMax` characters.
    public static func cleanNotes(_ text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { PromptTemplate.clean(String($0), max: notesMax) }
        return String(lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines).prefix(notesMax))
    }

    /// `--by` and the other display-only "who" texts; empty = `fallback`. "user", "launch" and "cli" are the app's own
    /// records (the user, a launch, the command): given here they are `fallback` too, so an agent can't pose as them.
    public static func cleanBy(_ text: String, fallback: String = "cli") -> String {
        let by = PromptTemplate.clean(text, max: byMax)
        return by.isEmpty || reservedBy.contains(by.lowercased()) ? fallback : by
    }

    static let reservedBy: Set<String> = ["user", "launch", "cli", "rule"]

    public enum Field: String, Sendable { case title, notes, when, session, folder, prompt, command, auto, late }

    /// A command's text as it is saved: Windows line ends become the ones zsh reads.
    public static func cleanCommand(_ text: String) -> String { text.replacingOccurrences(of: "\r\n", with: "\n") }

    /// Why this shell command can't be saved; nil = fine.
    public static func commandProblem(_ text: String) -> String? {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "The command is empty" }
        if text.utf8.count > commandMaxBytes { return "The command is longer than 8 KB" }
        if text.contains("\0") { return "The command contains a NUL character" }
        // Escape sequences, carriage returns and bidi or zero-width marks can make `show --plan` and the editor show a
        // different command than the one that runs.
        if text.unicodeScalars.contains(where: { $0 != "\n" && $0 != "\t" && ($0.properties.generalCategory == .control || $0.properties.generalCategory == .format) }) {
            return "The command contains a control or invisible formatting character"
        }
        return nil
    }

    /// Why this prompt can't be saved; nil = fine.
    public static func promptProblem(_ text: String) -> String? {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "The prompt is empty" }
        if text.utf8.count > promptMaxBytes { return "The prompt is longer than 32 KB" }
        return nil
    }

    /// What keeps this reminder from being saved, per field; empty = valid. `now` given: the due time must be after it.
    /// The folder check reads the disk (`LaunchPlanner.directory`).
    public func problems(now: Date? = nil, home: String = NSHomeDirectory()) -> [(field: Field, message: String)] {
        var found: [(Field, String)] = []
        if title.trimmingCharacters(in: .whitespaces).isEmpty { found.append((.title, "The title is empty")) }
        if title.count > Self.titleMax { found.append((.title, "The title is longer than \(Self.titleMax) characters")) }
        if notes.count > Self.notesMax { found.append((.notes, "The notes are longer than \(Self.notesMax) characters")) }
        if let now, dueAt <= now { found.append((.when, "The time is in the past")) }
        if action == .resume, !LaunchPlanner.isValidSessionID(sessionID ?? "") {
            found.append((.session, (sessionID ?? "").isEmpty ? "A session id is needed to resume a session" : LaunchError.badSessionID.localizedDescription))
        }
        if action != .remind || cwd != nil || lateRules.contains(where: { $0.then == .command }) {
            if let cwd, !cwd.isEmpty {
                if (try? LaunchPlanner.directory(cwd, home: home)) == nil { found.append((.folder, LaunchError.badWorkingDirectory(cwd).localizedDescription)) }
            } else {
                found.append((.folder, "A folder is needed to start the session in"))
            }
        }
        if action == .resume || action == .new, let problem = Self.promptProblem(prompt) { found.append((.prompt, problem)) }
        if action != .resume, action != .new, prompt.utf8.count > Self.promptMaxBytes { found.append((.prompt, "The prompt is longer than 32 KB")) }
        if action == .command, let problem = Self.commandProblem(command) { found.append((.command, problem)) }
        if auto, action == .remind { found.append((.auto, "Run automatically needs an action: a session or a command")) }
        found += lateProblems().map { (.late, $0) }
        return found
    }

    /// The late rules' checks: at most 10, no two for the same lateness, each lateness a valid `--in` duration, each text
    /// within the main limits, `prompt=` only for a session.
    func lateProblems() -> [String] {
        var found: [String] = []
        if lateRules.count > Self.maxLateRules { found.append("At most \(Self.maxLateRules) late rules") }
        if Set(lateRules.map(\.after)).count != lateRules.count { found.append("Two late rules have the same time") }
        for rule in lateRules {
            let after = LateRule.durationText(rule.after)
            if !(When.minDuration...When.maxDuration).contains(rule.after) { found.append("A late rule's time must be between 1 minute and 366 days") }
            switch rule.then {
            case .prompt:
                if action != .resume, action != .new { found.append("The rule after \(after) gives a prompt, which needs a session to resume or start") }
                if let problem = Self.promptProblem(rule.text) { found.append("The rule after \(after): \(problem.lowercased())") }
            case .command:
                if let problem = Self.commandProblem(rule.text) { found.append("The rule after \(after): \(problem.lowercased())") }
            case .run, .remind, .expire: break
            }
        }
        return found
    }

    // MARK: Operations (§3.1): each returns the changed reminder, or why it is refused

    public enum Refusal: Error, Equatable, LocalizedError {
        case notDue, notScheduled(ReminderStatus), notClosed, notLaunched, invalid(String)

        public var errorDescription: String? {
            switch self {
            case .notDue: "it is not due yet; change its time with edit instead"
            case .notScheduled(let status): "it is \(status.rawValue) already; reopen it first"
            case .notClosed: "it is still scheduled"
            case .notLaunched: "it did not start a session; use done or dismiss instead"
            case .invalid(let message): message
            }
        }
    }

    /// Snooze: only a due reminder.
    public func snoozed(until date: Date, now: Date) -> Result<Reminder, Refusal> {
        guard state(now: now) == .due else { return .failure(status == .scheduled ? .notDue : .notScheduled(status)) }
        // As the file keeps it: in the same second it would be the time that has come already.
        guard !ReminderNotices.sameTime(date, now) else { return .failure(.invalid("the snooze time is in the past")) }
        var r = self
        if claim == .running || claim == .unknown { r.lastRunFor = fireAt }  // the claim can go with a run of the snoozed time
        r.snoozedUntil = date
        r.handledAt = nil  // a new fire; also after the clock was set back past the last handling
        if r.claim == .waiting { r.claim = nil }
        return .success(r)
    }

    /// Mark as Done (`.done`), Dismiss (`.dismissed`) or expire (`.expired`, by a late rule): only a scheduled reminder.
    public func closed(_ status: ReminderStatus, by: String, now: Date) -> Result<Reminder, Refusal> {
        guard self.status == .scheduled else { return .failure(.notScheduled(self.status)) }
        var r = self
        r.status = status
        r.closedAt = now
        r.closedBy = by
        return .success(r)
    }

    /// Closed by a session launch (a click or an automatic run): the launched agent can still mark it seen and done.
    public var wasLaunched: Bool {
        // A command (also a late rule's on a session reminder) records its exit status; a session launch never does.
        status == .done && closedBy == "launch" && launchedAt != nil && (action == .resume || action == .new) && exitStatus == nil
    }

    /// An agent marked the current fire seen (`seen` on a due reminder): no pop-up for it.
    public var seenThisFire: Bool { status == .scheduled && seenAt.map { $0 >= fireAt } ?? false }

    /// Where the launched agent is: started (a click, nothing heard yet), ran (an automatic run, nothing heard yet), seen
    /// (it has it), done (it finished). nil = not closed by a launch.
    public enum AgentPhase: String, Sendable { case started, ran, seen, done }

    public var agentPhase: AgentPhase? {
        guard wasLaunched else { return nil }
        if agentDoneAt != nil { return .done }
        if seenAt != nil { return .seen }
        return automaticRunAt != nil ? .ran : .started
    }

    /// A session launched in the last 2 minutes whose agent has marked nothing yet: its small pop-up is likely about to show.
    public func awaitsAgent(now: Date) -> Bool {
        (agentPhase == .started || agentPhase == .ran) && launchedAt.map { now.timeIntervalSince($0) < 120 } ?? false
    }

    /// `agent-reminders seen`: an agent has it, after a launch or on a due reminder (its pop-up goes; it stays scheduled, and a
    /// snooze or a new time brings it back). After the agent's done: nothing changes.
    public func markedSeen(by: String, note: String?, now: Date) -> Result<Reminder, Refusal> {
        guard wasLaunched || state(now: now) == .due else { return .failure(status == .scheduled ? .notDue : .notLaunched) }
        if agentDoneAt != nil { return .success(self) }
        var r = self
        r.seenAt = now
        r.agentBy = by
        if let note { r.agentNote = note }
        return .success(r)
    }

    /// `agent-reminders done`: a scheduled reminder is closed as done; one a launch closed records the agent's own done.
    public func markedDone(by: String, note: String?, now: Date) -> Result<Reminder, Refusal> {
        var r = self
        if !wasLaunched {
            switch closed(.done, by: by, now: now) {
            case .success(let closed): r = closed
            case .failure(let refusal): return .failure(refusal)
            }
        }
        r.agentDoneAt = now
        r.agentBy = by
        if let note { r.agentNote = note }
        return .success(r)
    }

    /// A successful Resume / Start Session: done, by "launch". `sessionID`: the resumed or the new Claude session's id.
    /// `before`: the reminder as it was launched. Marks the agent made since then, while the launcher was still busy, are this launch's.
    public func launched(sessionID: String?, now: Date, automatic: Bool = false, fromClosed: Bool = false, before: Reminder? = nil) -> Result<Reminder, Refusal> {
        let marked = before.map { ($0.seenAt, $0.agentDoneAt, $0.agentBy, $0.agentNote) != (seenAt, agentDoneAt, agentBy, agentNote) } ?? false
        var r = self
        if fromClosed {
            guard !automatic, canRunFromHistory else { return .failure(.notScheduled(status)) }
            r.status = .done
            r.closedAt = now
            r.closedBy = "launch"
            r.repeating = nil  // a closed occurrence can run once without reviving its series
        } else {
            switch closed(.done, by: "launch", now: now) {
            case .success(let done): r = done
            case .failure(let refusal): return .failure(refusal)
            }
        }
        r.launchedAt = now
        r.launchedSessionID = sessionID
        r.claim = nil
        r.exitStatus = nil  // of an earlier run as a command: a session has none (`wasLaunched`)
        if !marked { r.clearAgentMarks() }  // marks from an earlier fire (a seen due one, a Redo) are not this launch's
        r.automaticRunAt = automatic ? now : nil
        return .success(r)
    }

    public var canRunFromHistory: Bool { status == .dismissed || status == .expired }

    /// A command run ended: its start and status are kept; status 0 marks it done by "launch" (when still eligible).
    public func ranCommand(status: Int32, startedAt: Date, now: Date, fromClosed: Bool = false, before: Reminder? = nil) -> Reminder {
        var r = self
        if status == 0, case .success(let done) = r.launched(sessionID: nil, now: now, fromClosed: fromClosed, before: before) {
            r = done
        }
        r.claim = nil
        r.lastRunAt = startedAt
        r.exitStatus = Int(status)
        // One that had its run already keeps it: a second one before its time takes nothing back.
        r.lastRunFor = startedAt < fireAt && now >= fireAt || lastRunFor == fireAt ? fireAt : nil
        return r
    }

    /// `runs/<id>-<unix time>.log`: a command run's output. nil for an id that is not 8 hex characters (anything can
    /// write the file), so the name never leaves the folder.
    public static func logName(id: String, at: Date) -> String? {
        id.wholeMatch(of: #/[0-9a-f]{8}/#) == nil ? nil : "\(id)-\(Int(at.timeIntervalSince1970)).log"
    }

    /// The last command run's log; nil when it never ran.
    public var lastLogName: String? { lastRunAt.flatMap { Self.logName(id: id, at: $0) } }

    // MARK: Late handling (missed while the Mac slept or the app was closed)

    /// What the app does the first time it handles a due fire.
    public enum Handling: Equatable, Sendable { case panel, run, expire }

    /// Due and not handled yet for this fire.
    public func needsHandling(now: Date) -> Bool { state(now: now) == .due && (handledAt.map { $0 < fireAt } ?? true) }

    /// How late the app handled the current fire; nil = not handled yet.
    public var lateness: TimeInterval? { handledAt.flatMap { $0 >= fireAt ? $0.timeIntervalSince(fireAt) : nil } }

    /// The rule with the largest `after` not over `lateness`; nil = none (the reminder's own behaviour).
    public func lateRule(lateness: TimeInterval) -> LateRule? {
        lateRules.filter { $0.after <= lateness }.max { $0.after < $1.after }
    }

    /// The rule the handling picked; nil before handling or when none matched.
    public var appliedRule: LateRule? { lateness.flatMap(lateRule) }

    /// This reminder with `rule`'s prompt or command in place: what a click, or an automatic run, runs.
    public func applying(_ rule: LateRule?) -> Reminder {
        guard let rule else { return self }
        var r = self
        switch rule.then {
        case .prompt: r.prompt = rule.text
        case .command: (r.action, r.command, r.sessionID, r.closeWhenDone) = (.command, rule.text, nil, false)
        case .run, .remind, .expire: break
        }
        return r
    }

    /// With the applied rule: what Run / Resume runs now.
    public var effective: Reminder { applying(appliedRule) }

    /// Runs by itself under `rule` (Allow automatic runs aside): set to run automatically, the rule is not "remind", and
    /// there is something to run.
    public func runsAutomatically(under rule: LateRule?) -> Bool {
        auto && rule?.then != .remind && applying(rule).action != .remind
    }

    /// The handling at `lateness` (now − `fireAt`): a matching `expire` rule expires it; an automatic one runs when
    /// `allowed` (Settings' switch); everything else is a panel.
    public func handling(lateness: TimeInterval, allowed: Bool) -> Handling {
        let rule = lateRule(lateness: lateness)
        if rule?.then == .expire { return .expire }
        return allowed && runsAutomatically(under: rule) ? .run : .panel
    }

    /// At most this many automatic runs start per handling pass: a catch-up after a long sleep must not start them all.
    public static let automaticRunsPerPass = 5

    /// The app's handling pass (each tick, at launch, on wake): every due fire not handled yet is marked handled now, then
    /// expired by its rule, or returned to run automatically; the rest keep their panel. Oldest fire first. `runs`: the ids
    /// to run (at most `maxRuns`); `skipped`: automatic ones past the cap, left to their panel. `except`: left alone.
    public static func handleDue(_ reminders: inout [Reminder], now: Date, allowed: Bool, maxRuns: Int = automaticRunsPerPass,
                                 calendar: Calendar = .current, except: (Reminder) -> Bool = { _ in false }) -> (runs: [String], skipped: [String]) {
        var runs: [String] = [], skipped: [String] = []
        for i in reminders.indices where !except(reminders[i]) && reminders[i].needsRoll(now: now, calendar: calendar) { reminders[i].roll(now: now, calendar: calendar) }
        for i in reminders.indices.sorted(by: { reminders[$0].fireAt < reminders[$1].fireAt }) where !except(reminders[i]) && reminders[i].needsHandling(now: now) {
            let handling = reminders[i].handling(lateness: now.timeIntervalSince(reminders[i].fireAt), allowed: allowed)
            reminders[i].handledAt = now
            if handling == .expire, case .success(let expired) = reminders[i].closed(.expired, by: "rule", now: now) { reminders[i] = expired }
            if handling == .run {
                if runs.count < maxRuns { runs.append(reminders[i].id) } else { skipped.append(reminders[i].id) }
            }
        }
        return (runs, skipped)
    }

    /// Reopen: a done or dismissed reminder is scheduled again; a past due time makes it due at once.
    public func reopened() -> Result<Reminder, Refusal> {
        guard status != .scheduled else { return .failure(.notClosed) }
        var r = self
        r.status = .scheduled
        r.closedAt = nil
        r.closedBy = ""
        r.snoozedUntil = nil
        // It had its run: closed by one that started early, or closed while it ran or after that (the snooze it ran for is off).
        if claim == .running || claim == .unknown { r.lastRunFor = max(lastRunFor ?? dueAt, dueAt) }
        let hadRun = closedBy == "launch" || [r.lastRunFor, lastRunAt].contains { $0.map { $0 >= dueAt } ?? false }  // also a command that failed at its time
        if hadRun, handledAt.map({ $0 < dueAt }) ?? true { (r.handledAt, r.lastRunFor) = (dueAt, dueAt) }
        r.clearAgentMarks()
        return .success(r)
    }

    /// Edit: only a scheduled reminder; a new due time clears the snooze. `now` given: the edited due time must be after it
    /// when it changed.
    public func edited(now: Date? = nil, home: String = NSHomeDirectory(), _ change: (inout Reminder) -> Void) -> Result<Reminder, Refusal> {
        guard status == .scheduled else { return .failure(.notScheduled(status)) }
        var r = self
        change(&r)
        let moved = !ReminderNotices.sameTime(r.dueAt, dueAt)
        if !moved {
            r.dueAt = dueAt  // the file keeps whole seconds: another fraction is no new time
        } else {
            r.dueAt = Date(timeIntervalSince1970: TimeInterval(ReminderNotices.seconds(r.dueAt)))  // checked and kept as the file has it
            (r.snoozedUntil, r.handledAt, r.claim, r.lastRunFor) = (nil, nil, nil, nil)  // a new fire, handled anew
            r.ranTimes = ranTimes
            r.rememberRun(of: self, now: now)
            r.recallRun()
        }
        if let problem = r.problems(now: moved ? now : nil, home: home).first { return .failure(.invalid(problem.message)) }
        return .success(r)
    }

    /// What an editor opened on (`record`; `opened` as its fields show it) and what its fields show now: what the user changed.
    public struct Draft {
        public static let changedMeanwhile = "This reminder was changed while the editor was open. Close it and open it again to see the change"

        public var record: Reminder, opened: Reminder, shown: Reminder
        public init(record: Reminder, opened: Reminder, shown: Reminder) { (self.record, self.opened, self.shown) = (record, opened, shown) }

        /// The user's changes on the newest record: a field the user left alone keeps what an agent wrote meanwhile. `cleaned`:
        /// `shown`, ready to be saved. Refused: automatic runs for something that the one who turned them on did not see, and two
        /// changes of the late rules.
        public func merged(_ cleaned: Reminder, onto current: Reminder) -> Result<Reminder, Refusal> {
            let refused = Result<Reminder, Refusal>.failure(.invalid(Self.changedMeanwhile))
            let newRules = record.lateRules != current.lateRules
            if newRules, shown.lateRules != opened.lateRules { return refused }
            if shown.auto, !opened.auto, newRules || record.notes != current.notes || !record.runsTheSame(as: current) { return refused }
            let newAction = shown.action != opened.action
            func pick<T: Equatable>(_ field: KeyPath<Reminder, T>) -> T {
                if shown[keyPath: field] != opened[keyPath: field] { return cleaned[keyPath: field] }
                // Another action clears the fields it does not use, but not what an agent wrote there meanwhile.
                return newAction && current[keyPath: field] == record[keyPath: field] ? cleaned[keyPath: field] : current[keyPath: field]
            }
            var r = current
            (r.title, r.notes, r.dueAt, r.action, r.agent) = (pick(\.title), pick(\.notes), pick(\.dueAt), pick(\.action), pick(\.agent))
            (r.sessionID, r.cwd, r.prompt, r.closeWhenDone) = (pick(\.sessionID), pick(\.cwd), pick(\.prompt), pick(\.closeWhenDone))
            (r.command, r.auto, r.lateRules, r.push) = (pick(\.command), pick(\.auto), pick(\.lateRules), pick(\.push))
            // The recorded config folder belongs to the session it was recorded for.
            if (r.action, r.agent, r.sessionID) != (current.action, current.agent, current.sessionID) { r.configDir = nil }
            if r.auto, !shown.auto, r.lateRules != current.lateRules || !r.runsTheSame(as: current) { return refused }
            return .success(r)
        }
    }

    // MARK: Repeats

    /// A repeating occurrence still open (its run failed, nobody clicked) when its next slot comes: it moves on.
    public func needsRoll(now: Date, calendar: Calendar = .current) -> Bool {
        // A slot after the current fire (a snooze past a slot keeps its time) that has come.
        guard let repeating, state(now: now) == .due, let next = repeating.next(after: dueAt, now: fireAt, calendar: calendar) else { return false }
        return next <= now
    }

    /// It leaves the planned time of `old`. A run that goes on, or that a quit cut off, counts: nobody knows better when it comes back.
    public mutating func rememberRun(of old: Reminder, now: Date?) {
        let hadRun = old.lastRunFor == old.dueAt || old.claim == .running || old.claim == .unknown
        ranTimes = Self.ahead((ranTimes ?? []) + (hadRun ? [old.dueAt] : []), after: now)
    }

    /// The planned time is new. Was it there before, and had its run, it has it still.
    public mutating func recallRun() {
        if ranTimes?.contains(where: { ReminderNotices.sameTime($0, dueAt) }) == true { (handledAt, lastRunFor) = (dueAt, dueAt) }
    }

    private static func ahead(_ times: [Date], after now: Date?) -> [Date]? {
        let times = Set(times).filter { time in now.map { time > $0 } ?? true }.sorted()
        return times.isEmpty ? nil : times
    }

    /// The latest slot not after `now` becomes the new fire: one fire however long the Mac slept, handled anew. It is the
    /// same occurrence moved, so `--times` is not used up, unless its command ran for it (and failed, or a quit cut it off): that was one of its times.
    public mutating func roll(now: Date, calendar: Calendar) {
        guard var latest = repeating?.latest(after: dueAt, notAfter: now, calendar: calendar), latest > fireAt else { return }
        if let left = repeating?.left, claim == .unknown || [lastRunAt, lastRunFor].contains(where: { $0.map { $0 >= dueAt } ?? false }) {
            guard left > 0 else { return repeating = nil }  // the last one failed: it stays due, for a click
            repeating?.left = left - 1
        }
        // A slot that was slept through counts too when it had its run, as it does for a Mac that was awake.
        for time in ranSlots(before: latest, calendar: calendar) where time > fireAt && time != lastRunFor {
            guard let left = repeating?.left else { break }
            guard left > 0 else {  // the last one: it stays there
                (latest, repeating) = (time, nil)
                break
            }
            repeating?.left = left - 1
        }
        (dueAt, snoozedUntil, handledAt) = (latest, nil, nil)
        if let at = lastRunFor, at >= latest { lastRunFor = nil }  // counted above, not once more at the next slot
        clearAgentMarks()
        recallRun()
    }

    /// The slots between the planned time and `end` that had their run.
    private func ranSlots(before end: Date, calendar: Calendar) -> [Date] {
        (ranTimes ?? []).filter { $0 > dueAt && $0 < end && repeating?.latest(after: dueAt, notAfter: $0, calendar: calendar) == $0 }
    }

    /// Each done or expired occurrence that still repeats gets its successor: a new reminder at the first slot after its
    /// planned time and after `now` (no catch-up runs), unless `--until` or `--times` ended the series. The closed one stops
    /// repeating. The app and the CLI call it in the same change that closed it (Undo takes both back). Returns whose successor each new one is.
    @discardableResult
    public static func followSeries(_ reminders: inout [Reminder], now: Date, calendar: Calendar = .current) -> [String: String] {
        var parents: [String: String] = [:]
        for i in reminders.indices where reminders[i].repeating != nil && (reminders[i].status == .done || reminders[i].status == .expired) {
            let old = reminders[i]
            reminders[i].repeating = nil
            guard var series = old.repeating, let next = series.next(after: old.dueAt, now: now, calendar: calendar) else { continue }
            series.left = series.left.map { $0 - 1 - old.ranSlots(before: next, calendar: calendar).count }
            guard series.left ?? 0 >= 0 else { continue }
            var r = Reminder(id: newID(existing: Set(reminders.map(\.id))), title: old.title, dueAt: next, createdAt: now, createdBy: old.createdBy)
            (r.notes, r.action, r.agent, r.sessionID, r.cwd, r.prompt, r.closeWhenDone) = (old.notes, old.action, old.agent, old.sessionID, old.cwd, old.prompt, old.closeWhenDone)
            (r.configDir, r.command, r.auto, r.lateRules, r.push) = (old.configDir, old.command, old.auto, old.lateRules, old.push)
            (r.sessionName, r.subject, r.originSessionID, r.originCwd, r.originAgent) = (old.sessionName, old.subject, old.originSessionID, old.originCwd, old.originAgent)
            r.repeating = series
            r.ranTimes = ahead(old.ranTimes ?? [], after: now)
            r.recallRun()
            reminders.append(r)
            parents[r.id] = old.id
        }
        return parents
    }

    // MARK: Lists

    /// Drops done, dismissed and expired reminders closed more than 30 days ago. The app calls it; the CLI never prunes.
    public static func prune(_ reminders: inout [Reminder], now: Date) {
        reminders.removeAll { $0.status != .scheduled && now.timeIntervalSince($0.closedAt ?? now) > keepClosed }
    }

    /// Undo: the records in `before` that differ in `after`, by id (nil = it was not there). Only these go back, so a
    /// reminder the CLI changed meanwhile keeps its change.
    public static func changes(from before: [Reminder], to after: [Reminder]) -> [String: Reminder?] {
        let old = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let new = Dictionary(after.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var records: [String: Reminder?] = [:]
        for id in Set(old.keys).union(new.keys) where old[id] != new[id] { records.updateValue(old[id], forKey: id) }  // keeps a nil value
        return records
    }

    /// A new fire (Reopen, Duplicate): no automatic run and no agent marks.
    public mutating func clearAgentMarks() { (automaticRunAt, seenAt, agentDoneAt, agentBy, agentNote, claim) = (nil, nil, nil, nil, nil, nil) }

    /// What runs is the same, now and under the late rule that applies.
    public func runsTheSame(as other: Reminder) -> Bool {
        func same(_ a: Reminder, _ b: Reminder) -> Bool {
            (a.action, a.agent, a.sessionID, a.cwd) == (b.action, b.agent, b.sessionID, b.cwd)
                && (a.prompt, a.command, a.configDir, a.closeWhenDone) == (b.prompt, b.command, b.configDir, b.closeWhenDone)
        }
        /// As the file keeps it: the fraction of a second must not pick another late rule.
        func ruled(_ r: Reminder) -> Reminder {
            func whole(_ date: Date) -> Date { Date(timeIntervalSince1970: TimeInterval(ReminderNotices.seconds(date))) }
            var r = r
            (r.dueAt, r.snoozedUntil, r.handledAt) = (whole(r.dueAt), r.snoozedUntil.map(whole), r.handledAt.map(whole))
            return r.effective
        }
        return same(self, other) && same(ruled(self), ruled(other))
    }

    /// What the launched agent marked since `old` (the CLI wrote it): seen, done (also a scheduled one it closed) or dismissed.
    /// Marks older than `fresh` are dropped: a file read after a sleep must not pop up old news.
    public enum AgentMark: String, Sendable { case seen, done, dismissed }

    public static func agentMarks(from old: [Reminder], to new: [Reminder], now: Date, fresh: TimeInterval = 120) -> [(id: String, mark: AgentMark)] {
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func recent(_ at: Date?) -> Bool { at.map { now.timeIntervalSince($0) <= fresh } ?? false }
        return new.compactMap { r in
            guard let o = before[r.id] else { return nil }
            if r.agentDoneAt != o.agentDoneAt, recent(r.agentDoneAt) { return (r.id, .done) }
            if r.seenAt != o.seenAt, recent(r.seenAt) { return (r.id, .seen) }
            if o.status == .scheduled, r.status == .dismissed, !reservedBy.contains(r.closedBy), recent(r.closedAt) { return (r.id, .dismissed) }
            return nil
        }
    }

    /// `self` with `current`'s newer handling and last run: an edit or Undo made from an older copy must not make a handled
    /// fire look unhandled (a second automatic run) or drop the last run's record.
    public func keepingRunState(of current: Reminder) -> Reminder {
        var r = self
        if let at = current.handledAt, r.handledAt.map({ $0 < at }) ?? true { r.handledAt = at }
        r.claim = current.claim ?? (r.claim?.isInterrupted == true ? r.claim : nil)
        if let at = current.lastRunAt, r.lastRunAt.map({ $0 < at }) ?? true { (r.lastRunAt, r.exitStatus, r.lastRunFor) = (at, current.exitStatus, current.lastRunFor) }
        r.ranTimes = Self.ahead((r.ranTimes ?? []) + (current.ranTimes ?? []), after: nil)
        // The agent's marks (the CLI) are newer news too.
        if let at = [current.seenAt, current.agentDoneAt].compactMap({ $0 }).max(), [r.seenAt, r.agentDoneAt].compactMap({ $0 }).max().map({ $0 < at }) ?? true {
            (r.seenAt, r.agentDoneAt, r.agentBy, r.agentNote) = (current.seenAt, current.agentDoneAt, current.agentBy, current.agentNote)
        }
        return r
    }

    /// Undo may go on: every reminder is as `expected` left it (nil = not there). Newer handling and marks are fine, they stay
    /// (`keepingRunState`); anything else is a newer run or change, or a deletion, that Undo must not take back.
    public static func isUnchanged(_ reminders: [Reminder], since expected: [String: Reminder?]) -> Bool {
        func stored(_ r: Reminder) -> Data? { try? ReminderStore.encoder.encode(r) }  // whole seconds, as the file keeps them
        return expected.allSatisfy { id, old in
            let current = reminders.first { $0.id == id }
            guard let old, let current else { return old == nil && current == nil }
            var same = old.keepingRunState(of: current)
            (same.lastRunAt, same.exitStatus) = (old.lastRunAt, old.exitStatus)
            same.lastRunFor = current.lastRunAt == old.lastRunAt ? current.lastRunFor : old.lastRunFor  // alone it is only a mark: its run was of what was there before
            return stored(same) == stored(current)
        }
    }

    /// Puts `records` back by id (nil = remove; a missing one is appended) and returns what they replaced: the redo. A
    /// record put back keeps the newer handling and last run (`keepingRunState`).
    @discardableResult
    public static func swap(_ reminders: inout [Reminder], to records: [String: Reminder?]) -> [String: Reminder?] {
        var replaced: [String: Reminder?] = [:]
        for (id, record) in records {
            let index = reminders.firstIndex { $0.id == id }
            replaced.updateValue(index.map { reminders[$0] }, forKey: id)  // a nil value stays: redo removes it
            switch (index, record) {
            case let (i?, r?): reminders[i] = r.keepingRunState(of: reminders[i])
            case let (i?, nil): reminders.remove(at: i)
            case let (nil, r?): reminders.append(r)
            case (nil, nil): break
            }
        }
        return replaced
    }

    /// Due first, then by `fireAt`; closed ones after them, newest `closedAt` first.
    public static func sorted(_ reminders: [Reminder], now: Date) -> [Reminder] {
        func rank(_ r: Reminder) -> Int { r.status != .scheduled ? 2 : r.state(now: now) == .due ? 0 : 1 }
        return reminders.sorted { a, b in
            if rank(a) != rank(b) { return rank(a) < rank(b) }
            if rank(a) == 2 { return (a.closedAt ?? .distantPast) > (b.closedAt ?? .distantPast) }
            return a.fireAt < b.fireAt
        }
    }
}

/// `reminders.json`.
public struct ReminderFile: Codable, Equatable, Sendable {
    /// The newest file version this build reads and writes.
    public static let currentVersion = 1
    public var version = currentVersion
    public var reminders: [Reminder] = []
    public var runs = RunRecord()
    public init(reminders: [Reminder] = []) { self.reminders = reminders }

    private enum CodingKeys: String, CodingKey { case version, reminders }

    /// A file from a newer Agent Reminders: refused, never repaired (`ReminderStore`).
    public struct TooNew: Error { public let version: Int }

    /// Missing keys: version 1, no reminders. The version is checked before the reminders are read.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        guard version <= Self.currentVersion else { throw TooNew(version: version) }
        reminders = try c.decodeIfPresent([Reminder].self, forKey: .reminders) ?? []
    }
}

/// One "if late" rule: handled at least `after` late, do `then` instead (`--if-late <duration> <then>`).
public struct LateRule: Codable, Equatable, Sendable {
    public enum Then: String, Codable, Sendable, CaseIterable { case run, remind, prompt, command, expire }

    public var after: TimeInterval
    public var then: Then
    /// `prompt` and `command`: the text used instead of the reminder's own.
    public var text = ""

    public init(after: TimeInterval, then: Then, text: String = "") {
        self.after = after
        self.then = then
        self.text = then == .prompt || then == .command ? text : ""
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let after = try c.decode(TimeInterval.self, forKey: .after)
        // Anything can write the file: a negative time matches every fire, a huge one traps in `Int(_:)` (show, --json).
        guard (When.minDuration...When.maxDuration).contains(after) else {
            throw DecodingError.dataCorruptedError(forKey: .after, in: c, debugDescription: "a late rule's time must be 1 minute to 366 days")
        }
        self.init(after: after, then: try c.decode(Then.self, forKey: .then),
                  text: try c.decodeIfPresent(String.self, forKey: .text) ?? "")
    }

    /// `--if-late <duration> <then>`: `run`, `remind`, `expire`, `prompt=<text>` or `command=<text>`; the duration in the
    /// `--in` grammar. The text is checked with the reminder (`Reminder.problems`).
    public static func parse(_ duration: String, _ then: String) throws -> LateRule {
        let after: TimeInterval
        do { after = try When.duration(duration) } catch { throw When.Invalid(message: "--if-late takes a duration like 1h or 1d first, not '\(duration)'") }
        let parts = then.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let kind = Then(rawValue: parts[0]), (parts.count == 2) == (kind == .prompt || kind == .command) else {
            throw When.Invalid(message: "--if-late \(duration) takes run, remind, expire, prompt=<text> or command=<text>, not '\(then)'")
        }
        return LateRule(after: after, then: kind, text: parts.count != 2 ? "" : kind == .command ? Reminder.cleanCommand(parts[1]) : parts[1])
    }

    /// The CLI form of `then`: "remind", "prompt=<text>".
    public var thenText: String { then == .prompt || then == .command ? "\(then.rawValue)=\(text)" : then.rawValue }

    /// What it does, in a few words: the pop-up's "rule: …".
    public var summary: String {
        switch then {
        case .run: "run as planned"
        case .remind: "remind only"
        case .prompt: "a different prompt"
        case .command: "a different command"
        case .expire: "expire"
        }
    }

    /// "1d12h", "90m" → "1h30m": the `--in` form, which `When.duration` reads back.
    public static func durationText(_ seconds: TimeInterval) -> String {
        var rest = Int(seconds / 60)
        var text = ""
        for (unit, minutes) in [("d", 1440), ("h", 60), ("m", 1)] where rest >= minutes {
            text += "\(rest / minutes)\(unit)"
            rest %= minutes
        }
        return text.isEmpty ? "0m" : text
    }
}

