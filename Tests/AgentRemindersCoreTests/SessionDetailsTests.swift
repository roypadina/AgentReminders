import XCTest
@testable import AgentRemindersCore

/// Every reminder an agent sets carries its session's name, subject, id and folder (SESSION-DETAILS-BRIEF).
final class SessionDetailsTests: XCTestCase {
    var home: FakeHome!
    var store: ReminderStore!

    override func setUpWithError() throws {
        home = try FakeHome()
        store = ReminderStore(url: nil)
    }

    override func tearDown() { home = nil }

    func run(_ args: [String], _ env: [String: String]) -> (output: String, error: String, status: Int32) {
        CLI.run(args, store: store, env: home.env.merging(env) { $1 }, now: t0)
    }

    func testNameAndSubjectAreRequiredInsideAnAgent() {
        let add = ["add", "--title", "Check the soak", "--in", "1h"]
        for env in [["CLAUDE_CODE_SESSION_ID": sessionA], ["CODEX_THREAD_ID": "thread-1"]] {
            let none = run(add, env)
            XCTAssertEqual(none.status, 2)
            XCTAssertTrue(none.error.contains("needs --session-name and --subject"), none.error)
            let noSubject = run(add + ["--session-name", "deploy"], env)
            XCTAssertEqual(noSubject.status, 2)
            XCTAssertTrue(noSubject.error.contains("needs --subject:"), noSubject.error)
            XCTAssertTrue(run(add + ["--subject", "x"], env).error.contains("needs --session-name:"))
            XCTAssertTrue(run(add + ["--session-name", "\u{200B}\u{7}", "--subject", "x"], env).error.contains("needs --session-name:"),
                          "an invisible name is missing")
        }
        XCTAssertTrue(store.load().reminders.isEmpty, "nothing was saved")
    }

    func testOptionalOutsideAnAgent() throws {
        let plain = run(["add", "--title", "Check the soak", "--in", "1h", "--json"], ["CLAUDE_CODE_SESSION_ID": ""])
        XCTAssertEqual(plain.status, 0, plain.error)
        let r = store.load().reminders[0]
        XCTAssertNil(r.sessionName)
        XCTAssertNil(r.originSessionID)
        XCTAssertEqual(r.originCwd, home.other, "the folder is recorded anyway")
        let link = home.path + "/link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: home.other)
        XCTAssertEqual(run(["add", "--title", "x", "--in", "1h"], ["PWD": link]).status, 0)
        XCTAssertEqual(store.load().reminders[1].originCwd, home.other, "resolved")
    }

    func testRemindOnlyRecordsTheSessionAndTheFolder() throws {
        let added = run(["add", "--title", "Check the soak", "--in", "1h", "--session-name", "deploy\u{202E}-soak", "--subject", "Watching the\tdeploy",
                         "--json"], ["CLAUDE_CODE_SESSION_ID": sessionA])
        XCTAssertEqual(added.status, 0, added.error)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(added.output.utf8)) as? [String: Any])
        XCTAssertEqual(json["session_name"] as? String, "deploy-soak", "cleaned like a title")
        XCTAssertEqual(json["subject"] as? String, "Watching the deploy")
        XCTAssertEqual(json["session_id"] as? String, sessionA)
        XCTAssertEqual(json["origin_cwd"] as? String, home.other)
        XCTAssertEqual(json["origin_agent"] as? String, "claude")
        XCTAssertNil(json["session"], "remind-only: no session to resume")
        XCTAssertNil(json["cwd"])
        let id = try XCTUnwrap(json["id"] as? String)
        let shown = run(["show", id], [:]).output
        for line in ["session: deploy-soak", "subject: Watching the deploy", "session id: \(sessionA) (Claude)", "set in folder: \(home.other)"] {
            XCTAssertTrue(shown.contains(line), "\(line) in \(shown)")
        }
        XCTAssertTrue(run(["list"], [:]).output.hasSuffix("Check the soak  · deploy-soak"))
        XCTAssertEqual(try ids(run(["list", "--session", sessionA, "--json"], [:]).output), [id])
    }

    func testCodexThreadAndSessionIDOverride() throws {
        let named = ["--session-name", "n", "--subject", "s"]
        XCTAssertEqual(run(["add", "--title", "x", "--in", "1h"] + named, ["CODEX_THREAD_ID": "thread-1"]).status, 0)
        XCTAssertEqual(store.load().reminders[0].originSessionID, "thread-1")
        XCTAssertEqual(store.load().reminders[0].originAgent, .codex)
        XCTAssertEqual(store.load().reminders[0].agent, .claude, "the action's agent is unchanged")
        XCTAssertEqual(run(["add", "--title", "x", "--in", "1h", "--session-id", "other-1"] + named, ["CLAUDE_CODE_SESSION_ID": sessionA]).status, 0)
        XCTAssertEqual(store.load().reminders[1].originSessionID, "other-1")
        for bad in ["-x", "--dangerously-bypass-approvals-and-sandbox", ".h"] {
            XCTAssertEqual(run(["add", "--title", "x", "--in", "1h", "--session-id=\(bad)"] + named, [:]).status, 2, bad)
        }
        XCTAssertEqual(run(["add", "--title", "x", "--in", "1h"] + named, ["CODEX_THREAD_ID": "-x"]).status, 2, "a bad env id is refused")
        XCTAssertEqual(store.load().reminders.count, 2)
        XCTAssertEqual(run(["edit", store.load().reminders[0].id, "--session-id", "y"], [:]).status, 2, "edit can't change the id")
    }

    func testEditChangesNameAndSubject() throws {
        XCTAssertEqual(run(["add", "--title", "x", "--in", "1h", "--session-name", "n", "--subject", "s"], ["CLAUDE_CODE_SESSION_ID": sessionA]).status, 0)
        let id = store.load().reminders[0].id
        XCTAssertEqual(run(["edit", id, "--session-name", "renamed", "--subject", "new\u{1B}[31m line"], [:]).status, 0)
        XCTAssertEqual(store.load().reminders[0].sessionName, "renamed")
        XCTAssertEqual(store.load().reminders[0].subject, "new [31m line")
        XCTAssertEqual(run(["edit", id, "--session-name", ""], [:]).status, 2)
        XCTAssertEqual(String(repeating: "a", count: 200).prefix(Reminder.sessionNameMax).count, 80)
        XCTAssertEqual(run(["edit", id, "--session-name", String(repeating: "a", count: 200)], [:]).status, 0)
        XCTAssertEqual(store.load().reminders[0].sessionName?.count, Reminder.sessionNameMax)
    }

    func testOldAndHostileFilesDecode() throws {
        let old = try ReminderStore.decoder.decode(Reminder.self, from: Data(#"{"id":"aaaa0001","title":"t","dueAt":"2027-01-15T09:00:00Z"}"#.utf8))
        XCTAssertNil(old.sessionName)
        XCTAssertNil(old.subject)
        XCTAssertNil(old.originSessionID)
        XCTAssertNil(old.originCwd)
        XCTAssertNil(old.originAgent)
        let hostile = try ReminderStore.decoder.decode(Reminder.self, from: Data(#"""
            {"id":"aaaa0001","title":"t","dueAt":"2027-01-15T09:00:00Z","sessionName":"a\u0007b​c","subject":42,
             "originSessionID":"--evil","originCwd":"relative/path","originAgent":"gemini"}
            """#.utf8))
        XCTAssertEqual(hostile.sessionName, "a bc")
        XCTAssertNil(hostile.subject)
        XCTAssertNil(hostile.originSessionID)
        XCTAssertNil(hostile.originCwd)
        XCTAssertNil(hostile.originAgent)
        var r = reminder()
        (r.sessionName, r.subject, r.originSessionID, r.originCwd, r.originAgent) = ("n", "s", sessionB, "/tmp/x", .codex)
        XCTAssertEqual(try ReminderStore.decoder.decode(Reminder.self, from: ReminderStore.encoder.encode(r)), r)
    }

    func ids(_ output: String) throws -> [String] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [[String: Any]]).compactMap { $0["id"] as? String }
    }
}
