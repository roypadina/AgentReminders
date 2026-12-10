import XCTest
@testable import AgentRemindersCore

/// Answers every request from `handler`, records it with its body: the network is never touched.
final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: (URLRequest) -> Int = { _ in 200 }
    nonisolated(unsafe) static var requests: [(request: URLRequest, body: Data)] = []

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {  // URLSession hands the body over as a stream
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                body.append(buffer, count: n)
            }
            stream.close()
        }
        Self.requests.append((request, body))
        let status = Self.handler(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"id":"abc"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class NtfyTests: XCTestCase {
    override func setUp() {
        StubProtocol.requests = []
        StubProtocol.handler = { _ in 200 }
    }

    /// One reminder per action with every private field set to something recognisable.
    func secretive(_ action: ReminderAction) -> Reminder {
        var r = reminder(title: "Check the soak", action: action, cwd: "/Users/someone/Code/private-client/app")
        r.prompt = action == .resume || action == .new ? "PROMPT-SECRET look at the dashboard" : ""
        r.command = action == .command ? "COMMAND-SECRET ./deploy.sh" : ""
        r.notes = "NOTES-SECRET in the wiki"
        r.sessionID = action == .resume ? sessionA : nil
        r.configDir = "/Users/someone/.claude-work"
        r.lateRules = [LateRule(after: 3600, then: action == .resume || action == .new ? .prompt : .command, text: "RULE-SECRET instead")]
        r.handledAt = r.fireAt.addingTimeInterval(2 * 3600 + 600)
        (r.sessionName, r.subject, r.originSessionID, r.originCwd) = ("NAME-SECRET ticket-77", "SUBJECT-SECRET migration", sessionB, "/Users/someone/Code/origin-folder")
        return r
    }

    func testMessageNeverCarriesPrivateText() {
        for action in ReminderAction.allCases {
            for event in Ntfy.Event.allCases {
                let r = secretive(action)
                let m = Ntfy.message(r, event)
                let sent = Ntfy.payload(m, topic: "t", event: "e")
                let all = [sent.title, sent.message] + sent.tags
                for secret in ["SECRET", "/Users/someone", "private-client", sessionA, String(sessionA.prefix(8)), ".claude-work", "dashboard", "deploy.sh",
                               "ticket-77", sessionB, String(sessionB.prefix(8)), "origin-folder"] {
                    XCTAssertFalse(all.contains { $0.contains(secret) }, "\(action) \(event): \(secret) in \(all)")
                }
                XCTAssertEqual(sent.title, "Agent Reminders · Check the soak")
                XCTAssertEqual(sent.tags.first, "agent-reminders")
                XCTAssertTrue(sent.message.contains("Late by 2h 10m · rule: "), sent.message)
                if action != .remind { XCTAssertTrue(sent.message.contains(" · app"), "the folder's name: \(sent.message)") }
            }
        }
        // on time: no late line; a command reminder says so
        var onTime = reminder(action: .command, cwd: "/tmp/work")
        onTime.command = "make"
        onTime.handledAt = onTime.fireAt
        XCTAssertEqual(Ntfy.message(onTime, .due).body, "Run a command · work")
        XCTAssertEqual(Ntfy.message(reminder(), .due).body, "Reminder")
    }

    func testPriorities() {
        let r = reminder(action: .new, cwd: "/tmp/app")
        XCTAssertEqual(Ntfy.message(r, .due).priority, 3)
        XCTAssertEqual(Ntfy.message(r, .ran).priority, 3)
        XCTAssertEqual(Ntfy.message(r, .failed).priority, 4)
        XCTAssertEqual(Ntfy.message(r, .expired).priority, 2)
        XCTAssertTrue(Ntfy.Event.allCases.allSatisfy { Ntfy.message(r, $0).priority < 5 }, "never urgent")
        XCTAssertEqual(Ntfy.Message(title: "t", body: "b", priority: 5, tags: [], flow: "f").priority, 4)
    }

    func testPublishWithToken() async throws {
        let ok = await Ntfy.send(Ntfy.message(reminder(), .due), config: NtfyConfig(server: "https://ntfy.example.com", topic: "reminders", token: "tk_1", fallbackURL: ""),
                                 session: StubProtocol.session(), now: t0)
        XCTAssertTrue(ok)
        XCTAssertEqual(StubProtocol.requests.count, 1)
        let (request, body) = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://ntfy.example.com")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tk_1")
        let sent = try JSONDecoder().decode(Ntfy.Publish.self, from: body)
        XCTAssertEqual(sent.topic, "reminders")
        XCTAssertEqual(sent.tags, ["agent-reminders", "alarm_clock"])
        XCTAssertTrue(sent.message.hasPrefix("Reminder\n\nsender: agent-reminders@mac\nflow:"))
        XCTAssertTrue(sent.message.contains("\nflow: reminder-due\nevent: \(Ntfy.eventID(t0).prefix(15))"))
        XCTAssertTrue(sent.message.hasSuffix("\nlog: macOS log, subsystem com.padina.agentreminders"))
    }

    /// The host name (often the owner's first name) never goes to a topic, public ones included.
    func testNoHostNameInAnyMessage() {
        let host = ProcessInfo.processInfo.hostName, short = String(host.split(separator: ".").first ?? "")
        for event in Ntfy.Event.allCases {
            let sent = Ntfy.payload(Ntfy.message(reminder(), event), topic: "t", event: Ntfy.eventID(t0))
            XCTAssertTrue(sent.message.contains("\nsender: agent-reminders@mac\n"))
            for text in [sent.title, sent.message] + sent.tags where short.count > 3 {
                XCTAssertFalse(text.localizedCaseInsensitiveContains(short), "host name in \(event)")
            }
        }
    }

    func testFallbackOnFailureWithoutToken() async throws {
        StubProtocol.handler = { $0.url?.host() == "ntfy.example.com" ? 500 : 200 }
        let config = NtfyConfig(server: "https://ntfy.example.com", topic: "reminders", token: "tk_1", fallbackURL: "https://ntfy.sh/backup-topic")
        let ok = await Ntfy.send(Ntfy.message(reminder(), .failed), config: config, session: StubProtocol.session())
        XCTAssertTrue(ok)
        XCTAssertEqual(StubProtocol.requests.count, 2)
        let fallback = StubProtocol.requests[1]
        XCTAssertEqual(fallback.request.url?.absoluteString, "https://ntfy.sh")
        XCTAssertNil(fallback.request.value(forHTTPHeaderField: "Authorization"), "never the token to the fallback")
        XCTAssertEqual(try JSONDecoder().decode(Ntfy.Publish.self, from: fallback.body).topic, "backup-topic")

        StubProtocol.requests = []
        StubProtocol.handler = { _ in 500 }
        let failed = await Ntfy.send(Ntfy.message(reminder(), .due), config: NtfyConfig(server: "https://ntfy.example.com", topic: "reminders", token: "", fallbackURL: ""),
                                     session: StubProtocol.session())
        XCTAssertFalse(failed)
        XCTAssertEqual(StubProtocol.requests.count, 1, "one try, no fallback set")
    }

    func testSendDecision() {
        var settings = LaunchSettings()
        var r = reminder()
        XCTAssertFalse(settings.pushes(r), "nothing until set up")
        settings.ntfyTopic = "reminders"
        XCTAssertFalse(settings.pushes(r), "no flag, no push, even with a topic")
        r.push = true
        XCTAssertTrue(settings.pushes(r), "flag on + topic")
        r.push = false
        XCTAssertFalse(settings.pushes(r), "a reminder set to off is never sent")
        r.push = true
        settings.ntfyServer = "not a url"
        XCTAssertFalse(settings.pushes(r))
        // the removed Settings › Phone switch, still stored: ignored
        let read = LaunchSettings { ["pushToPhone": true, "ntfyTopic": "x", "ntfyServer": ""][$0] }
        XCTAssertEqual(read.ntfyServer, "https://ntfy.sh", "empty = the default server")
        XCTAssertTrue(read.phoneReady)
        XCTAssertFalse(read.pushes(reminder()), "old stored global switch = ignored")
        r.push = true
        XCTAssertTrue(read.pushes(r))
    }

    func testOldFilesDecodeAndPushRoundTrips() throws {
        let old = #"{"version":1,"reminders":[{"id":"aaaa0001","title":"Old","dueAt":"2027-01-15T08:00:00Z"}]}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertNil(try decoder.decode(ReminderFile.self, from: Data(old.utf8)).reminders[0].push)
        var r = reminder()
        r.push = false
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(Reminder.self, from: encoder.encode(r)).push, false)
    }

    /// The seam: tests never run `/usr/bin/security`. The secret goes in on stdin, as hex, never in the arguments.
    func testKeychainSeam() {
        let saved = Keychain.security
        defer { Keychain.security = saved }
        var calls: [([String], String?)] = []
        var stored: String?
        Keychain.security = { args, stdin in
            calls.append((args, stdin))
            if args.first == "find-generic-password" { return stored.map { "keychain: \"login\"\npassword: \"\($0)\"\n" } }
            if args == ["-i"] { stored = "tk_secret" }
            if args.first == "delete-generic-password" { stored = nil }
            return ""
        }
        XCTAssertEqual(Keychain.get(Keychain.ntfyTokenService), "")
        XCTAssertTrue(Keychain.set(Keychain.ntfyTokenService, "tk_secret"))
        XCTAssertFalse(calls.contains { $0.0.joined(separator: " ").contains("tk_secret") }, "never on argv")
        let hex = Data("tk_secret".utf8).map { String(format: "%02x", $0) }.joined()
        XCTAssertTrue(calls.contains { $0.1?.contains("-X \(hex)") == true })
        XCTAssertEqual(Keychain.get(Keychain.ntfyTokenService), "tk_secret")
        XCTAssertTrue(Keychain.set(Keychain.ntfyTokenService, ""))
        XCTAssertEqual(Keychain.get(Keychain.ntfyTokenService), "")
        XCTAssertEqual(Keychain.password("password: 0x746B"), "tk")
    }
}
