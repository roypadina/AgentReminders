import Foundation
import AgentRemindersCore

/// Generic sample reminders for `AGENT_REMINDERS_DEMO=1`, the renders and (phase 2B) the guide pictures and screenshots: made-up
/// sessions and `~/Code/…` folders only.
@MainActor
enum Fixtures {
    nonisolated static let sessionA = "0f3c2a1e-5b7d-4c9e-8a10-2b4d6f8e1c3a"
    nonisolated static let sessionB = "7d2e9b40-1c6a-4f3e-9b55-8e0a3c71d2f4"

    /// What `agent-reminders add` records about the setting session: made-up names, subjects and folders.
    static func fromSession(_ r: inout Reminder, _ session: String) {
        let a = session == sessionA
        (r.sessionName, r.subject, r.originSessionID, r.originCwd, r.originAgent) =
            (a ? "deploy-soak" : "db-migration-review", a ? "Shipping the staging deploy and watching its soak" : "Reviewing the orders table migration",
             session, "~/Code/app", .claude)
    }

    /// Four due ones, one of each panel kind (resume, new, remind-only, a failed launch), then upcoming, snoozed and closed ones.
    static func reminders(now: Date) -> [Reminder] {
        func make(_ id: String, _ title: String, due minutes: Double, _ action: ReminderAction, agent: AgentKind = .claude,
                  session: String? = nil, cwd: String? = nil, notes: String = "", by: String = sessionA) -> Reminder {
            var r = Reminder(id: id, title: title, dueAt: now.addingTimeInterval(minutes * 60), createdAt: now.addingTimeInterval(-3 * 86_400), createdBy: by)
            r.action = action
            r.agent = agent
            r.sessionID = session
            r.cwd = cwd
            r.notes = notes
            if action != .remind { r.prompt = "Check the result and report what changed since the reminder was set." }
            if by == sessionA || by == sessionB { fromSession(&r, by) }
            return r
        }
        var snoozed = make("5e1a7c90", "Review the release notes draft", due: -60, .new, cwd: "~/Code/site", by: "user")
        snoozed.snoozedUntil = now.addingTimeInterval(3 * 3600)
        var done = make("6f2b8da1", "Rotate the staging API key", due: -2 * 1440, .remind, by: "user")
        done.status = .done
        done.closedAt = now.addingTimeInterval(-1440 * 60)
        done.closedBy = "user"
        let tomorrow = Remind.Option.tomorrow.date(from: now).timeIntervalSince(now) / 60
        return [
            make("1a2b3c4d", "Check the deploy soak on staging", due: -0.3, .resume, session: sessionA, cwd: "~/Code/app"),
            make("2b3c4d5e", "Re-run the flaky integration suite", due: -130, .new, agent: .codex, cwd: "~/Code/api", by: "cli"),
            make("3c4d5e6f", "Renew the test certificate", due: -1500, .remind,
                 notes: "It expires on Friday; the renewal steps are in the team wiki.", by: "user"),
            make("4d5e6f70", "Follow up on the database migration review and answer the open questions", due: -12, .resume,
                 session: sessionB, cwd: "~/Code/app", by: sessionB),
            make("7a3c9eb2", "Look at the nightly benchmark trend", due: tomorrow, .resume, session: sessionA, cwd: "~/Code/app"),
            snoozed,
            make("8b4daf03", "Clean up old feature flags", due: 3 * 1440, .remind, by: "user"),
            done,
        ]
    }

    /// The failed launch the demo and the renders show: the resumed session's transcript is gone.
    static let failures = ["4d5e6f70": LaunchFailure(message: LaunchError.sessionGone(sessionB).localizedDescription, error: .sessionGone(sessionB))]

    /// Memory only, nothing runs: renders and tests.
    static func sampleStore(now: Date = Date()) -> Store {
        let store = Store(file: ReminderStore(url: nil), mode: .fixture)
        store.change(nil) { $0 = reminders(now: now) }
        store.failures = failures
        return store
    }

    /// The automation renders: the samples plus shell-command, automatic, late and expired ones. `allowed`: Settings ›
    /// Agents › Allow automatic runs. Made-up commands and folders only.
    static func automationStore(now: Date = Date(), allowed: Bool = true) -> Store {
        let store = sampleStore(now: now)
        store.fixtureAllowsAutomaticRuns = allowed
        func make(_ id: String, _ title: String, due minutes: Double, _ action: ReminderAction, command: String = "",
                  rules: [LateRule] = [], handled: Bool = false) -> Reminder {
            var r = Reminder(id: id, title: title, dueAt: now.addingTimeInterval(minutes * 60), createdAt: now.addingTimeInterval(-86_400), createdBy: sessionA)
            (r.action, r.command, r.auto, r.lateRules) = (action, command, true, rules)
            r.cwd = "~/Code/app"
            if action == .resume { r.sessionID = sessionA }
            if action == .resume || action == .new { r.prompt = "Check the result and report what changed since the reminder was set." }
            if handled { r.handledAt = now }
            return r
        }
        let tomorrow = Remind.Option.tomorrow.date(from: now).timeIntervalSince(now) / 60
        var failed = make("c0de0002", "Sync the staging snapshot", due: -0.5, .command, command: "./scripts/sync-snapshot.sh staging", handled: true)
        (failed.lastRunAt, failed.exitStatus) = (now.addingTimeInterval(-20), 23)
        var ran = make("c0de0005", "Rotate the build cache", due: -2, .command, command: "make clean-cache", handled: true)
        (ran.lastRunAt, ran.exitStatus) = (now.addingTimeInterval(-90), 0)
        ran = ran.ranCommand(status: 0, startedAt: now.addingTimeInterval(-90), now: now.addingTimeInterval(-60))
        var expired = make("c0de0006", "Post the weekly summary", due: -6 * 1440, .new, rules: [LateRule(after: 5 * 86_400, then: .expire)], handled: true)
        if case .success(let closed) = expired.closed(.expired, by: "rule", now: now.addingTimeInterval(-3600)) { expired = closed }
        store.change(nil) { list in
            list += [
                make("c0de0001", "Back up the notes folder", due: tomorrow, .command, command: "rsync -a ~/Notes/ ~/Backups/Notes/",
                     rules: [LateRule(after: 3600, then: .remind), LateRule(after: 86_400, then: .expire)]),
                failed,
                make("c0de0003", "Resume the deploy check by itself", due: -0.2, .resume, handled: true),
                make("c0de0004", "Re-run the nightly report", due: -130, .new, rules: [
                    LateRule(after: 3600, then: .remind),
                    LateRule(after: 86_400, then: .prompt, text: "The window passed; check the status and report instead."),
                    LateRule(after: 5 * 86_400, then: .expire),
                ], handled: true),
                ran,
                expired,
            ]
        }
        store.failures["c0de0002"] = LaunchFailure(message: "The command exited with status 23", automatic: true,
                                                   output: URL(fileURLWithPath: "/tmp/c0de0002.log"))
        return store
    }

    /// The group block: `count` (≤ 7) reminders that just came due, oldest first; the fifth is back from a snooze.
    static func groupStore(now: Date = Date(), count: Int = 7) -> Store {
        let store = Store(file: ReminderStore(url: nil), mode: .fixture)
        let all: [(String, String, Double, ReminderAction)] = [
            ("9a000001", "Check the deploy soak on staging", -9, .resume),
            ("9a000002", "Re-run the flaky integration suite", -8, .new),
            ("9a000003", "Renew the test certificate", -7, .remind),
            ("9a000004", "Back up the notes folder", -6, .command),
            ("9a000005", "Review the release notes draft", -5, .new),
            ("9a000006", "Look at the nightly benchmark trend", -3, .resume),
            ("9a000007", "Clean up old feature flags", -1, .remind),
        ]
        store.change(nil) { list in
            list = all.prefix(count).map { id, title, minutes, action in
                var r = Reminder(id: id, title: title, dueAt: now.addingTimeInterval(minutes * 60), createdAt: now.addingTimeInterval(-86_400), createdBy: sessionA)
                r.action = action
                r.cwd = "~/Code/app"
                if action == .resume { r.sessionID = sessionA }
                if action == .resume || action == .new { r.prompt = "Check the result and report what changed since the reminder was set." }
                if action == .command { r.command = "rsync -a ~/Notes/ ~/Backups/Notes/" }
                fromSession(&r, sessionA)
                if id == "9a000005" {  // snoozed an hour ago for 55 minutes: back now
                    r.dueAt = now.addingTimeInterval(-3600)
                    r.snoozedUntil = now.addingTimeInterval(minutes * 60)
                }
                return r
            }
        }
        return store
    }

    /// No reminders: the empty states.
    /// After automatic session runs: one waiting for its agent ("Automation ran"), one the agent marked seen with a note,
    /// one it marked done; Settings › Pop-ups › Show with the full pop-up after an automatic run off for every agent.
    static func marksStore(now: Date = Date()) -> Store {
        let store = automationStore(now: now)
        store.fixturePopupPrefs = PopupPrefs(["ran": false])
        func launched(_ id: String, _ title: String) -> Reminder {
            var r = Reminder(id: id, title: title, dueAt: now.addingTimeInterval(-120), createdAt: now.addingTimeInterval(-86_400), createdBy: sessionA)
            (r.action, r.sessionID, r.cwd, r.prompt, r.auto, r.sessionName) = (.resume, sessionA, "~/Code/app", "Check the soak and report.", true, "deploy-soak")
            return (try? r.launched(sessionID: sessionA, now: now.addingTimeInterval(-60), automatic: true).get()) ?? r
        }
        let seen = (try? launched("a9e00002", "Check the deploy soak on staging").markedSeen(by: sessionA, note: "on it: checking the error rate first", now: now).get())
        let done = (try? launched("a9e00003", "Rotate the staging keys").markedDone(by: sessionA, note: "keys rotated, old ones revoked", now: now).get())
        store.change(nil) { $0 += [launched("a9e00001", "Check the deploy soak on staging")] + [seen, done].compactMap { $0 } }
        return store
    }

    /// One card of each outcome, with the reminder it can still act on.
    static func historyStore(now: Date = Date()) -> Store {
        let store = emptyStore()
        func at(_ minutes: Double) -> Date { now.addingTimeInterval(60 * minutes) }
        func changed(_ id: String, due: Double, status: ReminderStatus = .scheduled,
                     _ change: (inout Reminder) -> Void = { _ in }) -> Reminder {
            var r = reminders(now: now).first { $0.id == id }!
            r.dueAt = at(due)
            r.status = status
            if status != .scheduled {
                r.closedAt = at(due + 5)
                r.closedBy = status == .expired ? "rule" : "user"
            }
            change(&r)
            return r
        }
        func step(_ minutes: Double, _ what: NoticeStep.What, _ who: NoticeStep.Who = .app,
                  _ code: String? = nil, name: String? = nil, until: Double? = nil) -> NoticeStep {
            NoticeStep(at: at(minutes), what: what, who: who, code: code, name: name, until: until.map(at))
        }
        func record(_ r: Reminder, _ steps: [NoticeStep]) {
            var entry = ReminderNotices.entry(r)
            entry.steps = steps
            store.history.beginNow(entry)
        }

        let dismissed = changed("1a2b3c4d", due: -76, status: .dismissed) { $0.closedAt = at(-2) }
        let agentDone = changed("7a3c9eb2", due: -144, status: .done) { $0.sessionName = "perf-watch" }
        let failed = changed("2b3c4d5e", due: -1_600) { $0.sessionName = "api" }
        let done = changed("3c4d5e6f", due: -336, status: .done)
        let missed = changed("8b4daf03", due: -506)
        let snoozed = changed("5e1a7c90", due: -547) {
            $0.sessionName = "site"
            $0.snoozedUntil = at(55)
        }
        let showing = changed("4d5e6f70", due: -680)
        let expired = changed("6f2b8da1", due: -2_940, status: .expired)
        let expiredAndPruned = Reminder(id: "f1f0f1f0", title: "Check the overnight export", dueAt: at(-45_000),
                                        createdAt: at(-45_060), createdBy: "user")
        store.change(nil) { $0 = [dismissed, agentDone, failed, done, missed, snoozed, showing, expired] }
        store.failures[failed.id] = LaunchFailure(message: "The folder could not be found.", error: .folderGone("~/Code/api"), automatic: true)
        record(dismissed, [step(-76, .shown, .app, "due"), step(-76, .phoneSent, .phone),
                           step(-74, .snoozed, .you, until: -14), step(-14, .shownAgain, .app, "returned"), step(-2, .dismissed, .you)])
        record(agentDone, [step(-144, .shown, .app, "due"), step(-141, .agentMark, .agent, "done", name: "Claude")])
        record(failed, [step(-1_600, .shown, .app, "due"), step(-1_598, .snoozed, .you, until: -148),
                        step(-148, .runFailed, .rule, "folder"), step(-148, .shown, .app, "failed")])
        record(done, [step(-336, .shown, .app, "due"), step(-331, .acted, .you, "done")])
        record(missed, [step(-506, .notShown, .app, "paused")])
        record(snoozed, [step(-547, .shown, .app, "due"), step(-545, .snoozed, .you, until: 55)])
        record(showing, [step(-680, .shown, .app, "due")])
        record(expired, [step(-2_940, .notShown, .rule, "expired")])
        record(expiredAndPruned, [step(-45_000, .notShown, .rule, "expired"), step(-840, .acted, .you, "copied")])
        store.recordUpdateNotice("0.9.0", event: .shown, at: at(-3_000))
        store.recordUpdateNotice("0.9.0", event: .closed, at: at(-2_999))
        store.history.flush()
        return store
    }

    static func emptyStore() -> Store { Store(file: ReminderStore(url: nil), mode: .fixture) }
}
