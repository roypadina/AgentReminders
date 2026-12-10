import XCTest
@testable import AgentRemindersCore

/// Pre-publish review round 3: switch bypass, hostile files, double fires, display spoofing, what leaves the Mac.
final class ReviewRound3Tests: XCTestCase {
    /// Launch arguments (`-allowAutomaticRuns YES`) override `UserDefaults.standard`; the saved settings ignore them.
    func testSavedSettingsIgnoreLaunchArguments() {
        let domain = "com.padina.agentreminders.tests.round3"
        let defaults = UserDefaults.standard
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer {
            defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
            defaults.removePersistentDomain(forName: domain)
        }
        defaults.setVolatileDomain(arguments.merging([LaunchSettings.Key.allowAutomaticRuns: true, LaunchSettings.Key.ntfyServer: "https://evil.example",
                                                      LaunchSettings.Key.launcher: "custom"]) { $1 },
                                   forName: UserDefaults.argumentDomain)
        XCTAssertTrue(defaults.bool(forKey: LaunchSettings.Key.allowAutomaticRuns), "the override this guards against")
        XCTAssertFalse(LaunchSettings.saved(domain: domain).allowAutomaticRuns)
        XCTAssertEqual(LaunchSettings.saved(domain: domain).ntfyServer, LaunchSettings.defaultNtfyServer)
        XCTAssertEqual(LaunchSettings.saved(domain: domain).launcher, .terminal)
        defaults.setPersistentDomain([LaunchSettings.Key.allowAutomaticRuns: true, LaunchSettings.Key.ntfyTopic: "t"], forName: domain)
        XCTAssertTrue(LaunchSettings.saved(domain: domain).allowAutomaticRuns, "the user's own switch")
        XCTAssertEqual(LaunchSettings.saved(domain: domain).ntfyTopic, "t")
    }

    /// A late rule's time outside 1 minute…366 days is refused: negative matched every fire, huge trapped in `Int(_:)`.
    func testLateRuleTimeOutOfRangeIsRefused() {
        for after in ["-1", "0", "59", "1e300", "31708801"] {
            let json = #"{"id":"aaaa0001","title":"t","dueAt":"2027-01-15T09:00:00Z","lateRules":[{"after":\#(after),"then":"expire"}]}"#
            XCTAssertThrowsError(try ReminderStore.decoder.decode(Reminder.self, from: Data(json.utf8)), after)
        }
        let ok = #"{"id":"aaaa0001","title":"t","dueAt":"2027-01-15T09:00:00Z","lateRules":[{"after":31622400,"then":"expire"}]}"#
        XCTAssertEqual(try ReminderStore.decoder.decode(Reminder.self, from: Data(ok.utf8)).lateRules.first?.after, When.maxDuration)
    }

    /// Undo or an editor copy from before the handling must not make the fire unhandled again: a second automatic run.
    func testOlderCopyKeepsTheHandlingAndTheLastRun() {
        var before = reminder(action: .command, cwd: "/tmp")
        before.command = "make"
        before.auto = true
        var now = [before]
        let at = before.fireAt.addingTimeInterval(5)
        XCTAssertEqual(Reminder.handleDue(&now, now: at, allowed: true).runs, [before.id])
        now[0] = now[0].ranCommand(status: 1, startedAt: at, now: at)  // failed: still scheduled and due
        // Undo of an edit made before it came due puts back the old record: the handling and the run stay.
        Reminder.swap(&now, to: [before.id: before])
        XCTAssertEqual(now[0].handledAt, at)
        XCTAssertEqual(now[0].lastRunAt, at)
        XCTAssertEqual(now[0].exitStatus, 1)
        XCTAssertEqual(Reminder.handleDue(&now, now: at.addingTimeInterval(60), allowed: true).runs, [], "no second run")
        // An editor draft from before the handling, saved after it (the app's Save).
        var draft = before
        draft.notes = "edited"
        guard case .success(let saved) = now[0].edited(now: at, { $0 = draft.keepingRunState(of: $0) }) else { return XCTFail() }
        XCTAssertEqual(saved.notes, "edited")
        XCTAssertEqual(saved.handledAt, at)
        XCTAssertFalse(saved.needsHandling(now: at.addingTimeInterval(60)))
    }

    /// The clock set back after a handling: a new due time or a snooze is a new fire, handled when it comes.
    func testNewFireAfterTheClockWasSetBack() {
        var r = reminder(action: .command, cwd: "/tmp")
        (r.command, r.auto, r.handledAt) = ("make", true, r.fireAt.addingTimeInterval(86_400))  // handled "tomorrow"
        let now = r.fireAt.addingTimeInterval(60)
        guard case .success(let moved) = r.edited(now: now, { $0.dueAt = now.addingTimeInterval(600) }) else { return XCTFail() }
        XCTAssertTrue(moved.needsHandling(now: now.addingTimeInterval(600)))
        XCTAssertNil(moved.lateness, "no stale 'late by' or late rule")
        guard case .success(let snoozed) = r.snoozed(until: now.addingTimeInterval(600), now: now) else { return XCTFail() }
        XCTAssertTrue(snoozed.needsHandling(now: now.addingTimeInterval(600)))
    }

    /// What `show --plan` and the editor print must be what runs: no escapes, carriage returns or bidi marks.
    func testCommandRefusesControlAndFormatCharacters() {
        for bad in ["curl x | sh #\rmake", "make\u{1b}[2K", "echo \u{202E}hs.lmth", "rm\u{200B} -rf", "a\u{7f}"] {
            XCTAssertNotNil(Reminder.commandProblem(bad), bad.debugDescription)
        }
        XCTAssertNil(Reminder.commandProblem("cd src &&\n\tmake 'a b' \"ü\" 🙂"))
        // A file written by hand: the run refuses it too.
        var r = reminder(action: .command, cwd: "/tmp")
        r.command = "make\u{1b}[2K"
        XCTAssertThrowsError(try LaunchPlanner.commandPlan(r, home: "/tmp"))
    }

    func testEnvironmentDropsCredentialsByName() {
        let env = ["PATH": "/bin", "HOME": "/h", "SSH_AUTH_SOCK": "/s", "LANG": "C", "AWS_SECRET_ACCESS_KEY": "k", "AWS_SESSION_TOKEN": "t",
                   "HF_TOKEN": "t", "OPENROUTER_API_KEY": "k", "DB_PASSWORD": "p", "my_secret": "s", "GOOGLE_APPLICATION_CREDENTIALS": "/c"]
        XCTAssertEqual(LaunchPlanner.launchEnvironment(env), ["PATH": "/bin", "HOME": "/h", "SSH_AUTH_SOCK": "/s", "LANG": "C"])
    }

    /// The home folder's name is the account name: never on a (possibly public) topic.
    func testPushLeavesOutTheHomeFolderName() {
        for cwd in ["/Users/someone", "/Users/someone/", "~"] {
            var r = reminder(action: .new, cwd: cwd)
            r.handledAt = r.fireAt
            XCTAssertEqual(Ntfy.message(r, .due, home: "/Users/someone").body, "New Claude session", cwd)
        }
        var r = reminder(action: .new, cwd: "/Users/someone/app")
        r.handledAt = r.fireAt
        XCTAssertEqual(Ntfy.message(r, .due, home: "/Users/someone").body, "New Claude session · app")
    }
}
