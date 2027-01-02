import Foundation
import CoreFoundation

public enum ReminderNotices {
    public enum Origin {
        case app, cli(AgentKind?), clock, undo
        case launch(Reminder, action: ReminderAction, automatic: Bool, timedOut: Bool = false)
    }

    /// A snooze keeps the entry, but its return is a new fire.
    public struct Fire: Hashable {
        public let id: UUID
        private let at: Int64

        public init(_ r: Reminder) {
            id = ReminderNotices.id(r)
            at = ReminderNotices.seconds(r.fireAt)
        }
    }

    public static func heldCode(paused: Bool, wouldShow: Bool, running: Bool, seen: Bool) -> String? {
        guard !running, !seen else { return nil }
        return paused && wouldShow ? "paused" : wouldShow ? nil : "off"
    }

    public struct Change: Equatable, Sendable {
        public let entry: NoticeEntry
        public let step: NoticeStep
        public let startsEntry: Bool

        public init(_ reminder: Reminder, _ step: NoticeStep, startsEntry: Bool = false) {
            entry = ReminderNotices.entry(reminder)
            self.step = step
            self.startsEntry = startsEntry
        }
    }

    public static func historyURL(beside store: URL?) -> URL? {
        // A reminder file the user named like the history would be taken for a broken one and moved away.
        let taken = ["notices.jsonl", "notices.jsonl.lock", "notices.broken.jsonl"]
        guard let store, ![store, store.resolvingSymlinksInPath()].contains(where: { taken.contains($0.lastPathComponent.lowercased()) }) else { return nil }
        return store.deletingLastPathComponent().appendingPathComponent("notices.jsonl")
    }

    public static func seconds(_ date: Date) -> Int64 {
        Int64(date.timeIntervalSince1970.rounded(.towardZero))
    }

    /// The file keeps whole seconds; a reminder changed in the app still has its fraction in memory.
    public static func sameTime(_ a: Date, _ b: Date) -> Bool { seconds(a) == seconds(b) }

    public static func id(_ r: Reminder) -> UUID {
        NoticeHistory.id(from: "\(r.id)@\(seconds(r.dueAt))")
    }

    public static func entry(_ r: Reminder) -> NoticeEntry {
        let action: String
        switch r.action {
        case .remind: action = "Reminder only"
        case .resume: action = "Resume \(r.agent.title)"
        case .new: action = "Start \(r.agent.title)"
        case .command: action = "Run a command"
        }
        let place = [action, r.sessionName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return NoticeEntry(id: id(r), kind: r.action.rawValue, title: r.title, place: place,
                           refs: ["reminder": r.id, "due": String(seconds(r.dueAt))])
    }

    /// A diff of one committed mutation. The clock and the editor can both move dueAt, with different meanings.
    public static func steps(from old: [Reminder], to new: [Reminder], by origin: Origin, now: Date) -> [Change] {
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let after = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if case .undo = origin {
            let changed = (old + new).filter { before[$0.id] != after[$0.id] }
            var seen: Set<UUID> = []
            return changed.filter { seen.insert(id($0)).inserted }.map {
                Change($0, NoticeStep(at: now, what: .acted, who: .you, code: "undone"))
            }
        }

        return new.flatMap { r -> [Change] in
            guard let previous = before[r.id], previous != r else { return [] }
            var changes: [Change] = []
            let moved = id(previous) != id(r)
            let actor = who(by: "", origin: origin)
            if moved {
                if case .clock = origin {
                    changes.append(Change(previous, NoticeStep(at: now, what: .replaced, who: .rule, code: "nextTime")))
                } else {
                    changes.append(Change(previous, NoticeStep(at: now, what: .resolved, who: actor, code: "rescheduled")))
                }
            } else if let until = r.snoozedUntil, until != previous.snoozedUntil {
                changes.append(Change(r, NoticeStep(at: now, what: .snoozed, who: actor, until: until)))
            }

            if r.status == .expired, r.closedBy == "rule", moved || previous.status != .expired {
                changes.append(Change(r, NoticeStep(at: now, what: .notShown, who: .rule, code: "expired"), startsEntry: true))
                return changes
            }

            let run: Reminder
            let automatic: Bool
            let action: ReminderAction
            let timedOut: Bool
            let recordedCommandStart: Bool
            if case .launch(let launched, let actualAction, let auto, let timeout) = origin {
                (run, action, automatic, timedOut) = (launched, actualAction, auto, timeout)
                recordedCommandStart = action == .command
            } else {
                (run, action, automatic, timedOut) = (r, r.effective.action, r.automaticRunAt != nil, false)
                recordedCommandStart = false
            }
            let commandEnded = r.lastRunAt != nil && r.lastRunAt != previous.lastRunAt
            if commandEnded, let exit = r.exitStatus, exit != 0 || timedOut {
                changes.append(Change(run, NoticeStep(at: now, what: .runFailed, who: automatic ? .rule : actor, code: "exit")))
            } else if r.status == .done, r.closedBy == "launch", r.launchedAt != previous.launchedAt {
                if !recordedCommandStart {
                    changes.append(Change(run, runStarted(run, action: action, automatic: automatic, now: now), startsEntry: automatic))
                }
            } else if r.status == .scheduled, previous.status != .scheduled {
                changes.append(Change(r, NoticeStep(at: now, what: .acted, who: actor, code: "reopened")))
            } else if r.status != previous.status, r.status == .dismissed {
                changes.append(Change(r, NoticeStep(at: now, what: .dismissed, who: who(by: r.closedBy, origin: origin))))
            } else if r.status != previous.status, r.status == .done, r.agentDoneAt == nil {
                changes.append(Change(r, NoticeStep(at: now, what: .acted, who: who(by: r.closedBy, origin: origin), code: "done")))
            }

            for (code, mark, oldMark) in [("seen", r.seenAt, previous.seenAt), ("done", r.agentDoneAt, previous.agentDoneAt)] {
                guard let mark, mark != oldMark else { continue }
                let actor = who(by: r.agentBy ?? "", origin: origin)
                var agent: AgentKind?
                if case .cli(let caller) = origin { agent = caller }
                changes.append(Change(r, NoticeStep(at: now, what: .agentMark, who: actor, code: code, name: actor == .agent ? agent?.title : nil)))
            }
            return changes
        }
    }

    private static func who(by: String, origin: Origin) -> NoticeStep.Who {
        if !by.isEmpty, !Reminder.reservedBy.contains(by.lowercased()) { return .agent }
        switch by.lowercased() {
        case "rule": return .rule
        case "cli": return .elsewhere
        default:
            if case .cli = origin { return .elsewhere }
            return .you
        }
    }

    public static func runStarted(_ r: Reminder, action: ReminderAction, automatic: Bool, now: Date) -> NoticeStep {
        NoticeStep(at: now, what: .runStarted, who: automatic ? .rule : .you, code: action.rawValue, name: r.sessionName)
    }

    public static func phoneResult(sent: Bool, at: Date = Date()) -> NoticeStep {
        NoticeStep(at: at, what: sent ? .phoneSent : .phoneFailed, who: .app)
    }

    public static func failureCode(_ error: LaunchError?) -> String {
        switch error {
        case .badWorkingDirectory, .folderGone: "folder"
        case .badSessionID, .sessionGone: "session"
        default: "launcher"
        }
    }

    public static func shownCode(_ r: Reminder, failed: Bool, now: Date) -> String {
        if failed { return "failed" }
        if r.snoozedUntil != nil { return "returned" }
        return r.appliedRule != nil || r.isOverdue(now: now) ? "late" : "due"
    }

    public static func words(_ step: NoticeStep) -> String? {
        if step.who == .elsewhere {
            if step.what == .agentMark { return step.code == "seen" ? "Marked seen from the command line" : "Marked done from the command line" }
            var fromCLI = step
            fromCLI.who = .app
            return NoticeWords.sentence(fromCLI) + " from the command line"
        }
        if step.what == .runStarted, step.who == .rule {  // by its own setting, not by a rule of the user's
            let session = step.name.map { "the session “\($0)”" } ?? "a session"
            switch step.code {
            case "resume": return "Resumed \(session) automatically"
            case "new": return "Started a session automatically"
            case "command": return "Ran the command automatically"
            default: return "Ran automatically"
            }
        }
        if step.what == .runFailed {
            switch step.code.flatMap(RunRecord.Result.init(rawValue:)) {
            case .missed: return "Agent Reminders closed before it could run"
            case .unknown: return "Agent Reminders closed before the result was known"
            default: return nil
            }
        }
        if step.what == .interrupted, step.code == "refused" { return "Your click did nothing: the reminder had changed" }
        guard step.what == .shown || step.what == .shownAgain else { return nil }
        switch step.code {
        case "due": return "Shown: it was due"
        case "late": return "Shown late"
        case "failed": return "Shown: the run failed"
        case "returned": return "Shown again"
        case "ran": return "Shown: it ran automatically"
        default: return nil
        }
    }

    public static func days(from raw: Any?) -> Int {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return 7 }
        let value = number.doubleValue
        guard value.isFinite, value.rounded(.towardZero) == value else { return 7 }
        return Int(min(max(value, 1), 365))
    }
}

public extension NoticeHistory {
    func record(_ changes: [ReminderNotices.Change], synchronously: Bool = false) {
        for change in changes {
            if change.startsEntry {
                var entry = change.entry
                entry.steps = [change.step]
                if synchronously { beginNow(entry) } else { begin(entry) }
            } else if synchronously {
                stepNow(change.entry.id, change.step)
            } else {
                step(change.entry.id, change.step)
            }
        }
    }

    @discardableResult
    func removeReminders(_ ids: Set<String>) throws -> [NoticeEntry] {
        guard !ids.isEmpty else { return [] }
        return try remove { $0.refs["reminder"].map(ids.contains) == true }
    }
}
