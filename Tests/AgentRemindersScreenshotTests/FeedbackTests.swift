import AgentRemindersCore
import XCTest
@testable import AgentReminders

final class FeedbackPromptTests: XCTestCase {
    private let day: TimeInterval = 86400
    private let install = Date(timeIntervalSince1970: 1_800_000_000)

    private func may(_ s: FeedbackPromptState, days: Double, uses: Int = 20, other: Date? = nil) -> Bool {
        s.mayAsk(now: install.addingTimeInterval(days * day), installDate: install, uses: uses, otherCardShownAt: other)
    }

    func testFirstAskNeedsSevenDaysAndTenUses() {
        let s = FeedbackPromptState()
        XCTAssertFalse(may(s, days: 6.9))
        XCTAssertFalse(may(s, days: 8, uses: 9))
        XCTAssertTrue(may(s, days: 7, uses: 10))
    }

    func testSentBugHoldsTipAskUntilNewVersionOrThirtyDays() throws {
        var s = FeedbackPromptState()
        XCTAssertFalse(s.holdsSupportAsk(now: install, appVersion: "0.2.0"))
        s.recordBugSent(now: install, appVersion: "0.2.0")
        XCTAssertTrue(s.holdsSupportAsk(now: install.addingTimeInterval(29 * day), appVersion: "0.2.0"))
        XCTAssertFalse(s.holdsSupportAsk(now: install.addingTimeInterval(30 * day), appVersion: "0.2.0"))
        XCTAssertFalse(s.holdsSupportAsk(now: install.addingTimeInterval(day), appVersion: "0.2.1"))
        let decoded = try JSONDecoder().decode(FeedbackPromptState.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(decoded, s)
        XCTAssertNil(try JSONDecoder().decode(FeedbackPromptState.self, from: Data("{}".utf8)).bugSentAt)
    }

    func testSixtyDaysBetweenAsksAndQuietAfterAnswers() {
        var s = FeedbackPromptState()
        let shown = install.addingTimeInterval(8 * day)
        s.recordShown(shown)
        s.record(.notNow, now: shown)
        XCTAssertFalse(may(s, days: 8 + 59))
        XCTAssertTrue(may(s, days: 8 + 60))
        s.record(.report(.bug), now: shown)
        XCTAssertFalse(may(s, days: 8 + 119))
        XCTAssertTrue(may(s, days: 8 + 120))
    }

    func testNeverIsForeverAndThreeAsksPerInstall() {
        var s = FeedbackPromptState()
        s.record(.never, now: install)
        XCTAssertFalse(may(s, days: 5000))
        s = FeedbackPromptState()
        for i in 0..<3 { s.recordShown(install.addingTimeInterval(Double(10 + i * 100) * day)) }
        XCTAssertFalse(may(s, days: 1000))
    }

    func testFourteenDaysAwayFromTheOtherCard() {
        let other = install.addingTimeInterval(10 * day)
        XCTAssertFalse(may(FeedbackPromptState(), days: 23.9, other: other))
        XCTAssertTrue(may(FeedbackPromptState(), days: 24, other: other))
    }

    func testGitHubFallbackStaysShortForHebrewAndEmoji() {
        let app = FeedbackApp(name: "Agent Reminders", slug: "agentreminders", repo: "roypadina/AgentReminders")
        let url = FeedbackClient.githubURL(app, kind: .bug, title: "באג", details: String(repeating: "תזכורת 🔔 ", count: 600), diagnostics: ["v1"])
        XCTAssertLessThanOrEqual(url.absoluteString.utf8.count, 6000)
        XCTAssertTrue(url.absoluteString.contains("what-happened="))
    }

    func testGitHubFallbackPrefillsTheTemplateField() {
        let app = FeedbackApp(name: "Agent Reminders", slug: "agentreminders", repo: "roypadina/AgentReminders")
        let url = FeedbackClient.githubURL(app, kind: .feature, title: "Cmux & Ghostex", details: "x", diagnostics: ["v1"])
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(items.first { $0.name == "template" }?.value, "feature_request.yml")
        XCTAssertEqual(items.first { $0.name == "title" }?.value, "Cmux & Ghostex")
        XCTAssertEqual(items.first { $0.name == "problem" }?.value, "x\n\nv1")
    }

    func testBugPromptNamesNoApp() {
        XCTAssertEqual(FeedbackKind.bug.titlePrompt, "Short summary of the problem")
    }
}

/// Which card the settled moment gets: the feedback card first, the two ≥ 14 days apart, a sent bug holds the Ko-fi card.
@MainActor
final class CardChoiceTests: XCTestCase {
    private let day: TimeInterval = 86400
    private let install = Date(timeIntervalSince1970: 1_800_000_000)

    private func next(_ days: Double, acted: Int, feedback: FeedbackPromptState = .init(), support: SupportPromptState = .init(),
                      version: String = "0.2.0") -> SupportPrompt.Card? {
        SupportPrompt.nextCard(now: install.addingTimeInterval(days * day), installDate: install, acted: acted, appVersion: version,
                               feedback: feedback, support: support)
    }

    func testFeedbackCardComesFirstWhenBothMayAsk() {
        XCTAssertEqual(next(10, acted: 10), .feedback)
    }

    func testKofiCardWhenTooFewUsesForFeedback() {
        XCTAssertEqual(next(10, acted: 5), .support)
        XCTAssertNil(next(10, acted: 4))
    }

    func testNoKofiCardWithinFourteenDaysOfTheFeedbackCard() {
        var f = FeedbackPromptState()
        f.recordShown(install.addingTimeInterval(10 * day))
        XCTAssertNil(next(23.9, acted: 10, feedback: f))
        XCTAssertEqual(next(24, acted: 10, feedback: f), .support)
    }

    func testNoFeedbackCardWithinFourteenDaysOfTheKofiCard() {
        var s = SupportPromptState()
        s.recordShown(install.addingTimeInterval(10 * day))
        XCTAssertNotEqual(next(23.9, acted: 10, support: s), .feedback)
        XCTAssertEqual(next(24, acted: 10, support: s), .feedback)
    }

    func testSentBugHoldsOnlyTheKofiCard() {
        var f = FeedbackPromptState()
        f.recordBugSent(now: install, appVersion: "0.2.0")
        f.record(.never, now: install)  // no feedback card either
        XCTAssertNil(next(20, acted: 10, feedback: f))
        XCTAssertEqual(next(20, acted: 10, feedback: f, version: "0.2.1"), .support)
        XCTAssertEqual(next(31, acted: 10, feedback: f), .support)
    }
}

@MainActor
final class UsageDataTests: XCTestCase {
    func testNeverSendsOrCountsUnderXCTest() {
        XCTAssertTrue(UsageData.blocked)
    }

    /// The report is the whole list of what is ever sent: this pins its keys and the settings snapshot's values.
    func testReportHoldsOnlyTheDocumentedKeys() throws {
        var launch = LaunchSettings()
        launch.customCommand = "/Users/someone/bin/secret-launcher {script}"
        launch.claudeCommand = "secret-claude-wrapper"
        launch.codexCommand = "secret-codex-wrapper"
        launch.closeInstruction = "secret close text"
        launch.ntfyTopic = "secret-topic"
        launch.ntfyServer = "https://ntfy.example.org"
        let settings = Fixtures.sampleStore().usageSettings(launch: launch)
        let report = UsageData.report(installDate: Date(timeIntervalSinceNow: -10 * 86400), settings: settings,
                                      counts: ["launched": 3], now: Date())
        XCTAssertEqual(Set(report.keys), ["app", "install", "day", "version", "build", "os", "arch", "lang",
                                          "installAge", "settings", "counts", "otherApps"])
        XCTAssertEqual(Set(settings.keys), ["launcher", "customCommand", "claudeCommand", "codexCommand", "closeInstruction",
                                            "reuseGhostex", "automaticRuns", "autoFocus", "clickFocus", "phonePush", "phoneSelfHosted", "defaultSnooze",
                                            "playSound", "showCount", "styleDue", "styleReturned", "styleRan", "groupRows",
                                            "scheduled", "launchAtLogin", "autoUpdateChecks", "popupDue", "popupRan",
                                            "popupMarks", "popupOverrides", "mainFilter", "mainGroup"])
        XCTAssertEqual(settings["phonePush"], "true")
        XCTAssertEqual(settings["phoneSelfHosted"], "true")
        XCTAssertEqual(settings["customCommand"], "true")
        XCTAssertEqual(report["installAge"] as? String, "8-30")
        let text = String(data: try JSONSerialization.data(withJSONObject: report), encoding: .utf8)!
        for secret in ["secret", "someone", "example.org", "Users"] { XCTAssertFalse(text.contains(secret), secret) }
        XCTAssertTrue(settings.values.allSatisfy { $0.count <= 16 }, "settings carry enums/bools/buckets only")
    }

    func testDiagnosticsHoldOnlyOnOffAndTheLauncher() {
        let lines = Fixtures.sampleStore().feedbackDiagnostics()
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines.allSatisfy { $0.hasPrefix("Launcher: ") || $0.hasSuffix(": on") || $0.hasSuffix(": off") })
    }

    func testBuckets() {
        XCTAssertEqual(UsageData.bucket(0), "0")
        XCTAssertEqual(UsageData.bucket(4), "3-5")
        XCTAssertEqual(UsageData.bucket(50), "11+")
    }
}
