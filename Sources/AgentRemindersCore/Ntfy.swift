import Foundation
import os

/// Where phone pushes go. The token and the fallback URL come from the keychain, never UserDefaults or logs.
public struct NtfyConfig: Sendable {
    public var server: String
    public var topic: String
    public var token: String
    /// Full topic URL (`https://host/topic`), published to without the token when the server fails.
    public var fallbackURL: String

    public init(server: String, topic: String, token: String, fallbackURL: String) {
        self.server = server; self.topic = topic; self.token = token; self.fallbackURL = fallbackURL
    }
}

/// Phone pushes through an ntfy server, JSON publish (https://docs.ntfy.sh/publish/#publish-as-json). Adapted from PullPing.
public enum Ntfy {
    static let log = Logger(subsystem: "com.padina.agentreminders", category: "ntfy")

    public struct Message: Sendable, Equatable {
        public var title: String
        public var body: String
        /// 1–4; never 5 (urgent).
        public var priority: Int
        /// After the `agent-reminders` sender tag.
        public var tags: [String]
        /// The trace footer's `flow`.
        public var flow: String

        public init(title: String, body: String, priority: Int, tags: [String], flow: String) {
            self.title = title; self.body = body; self.priority = min(priority, 4); self.tags = tags; self.flow = flow
        }
    }

    /// What happened to a reminder.
    public enum Event: String, Sendable, CaseIterable {
        /// It came due (on time, or late after sleep or a closed app).
        case due
        /// An automatic run worked.
        case ran
        /// An automatic run failed.
        case failed
        /// A late rule expired it.
        case expired
    }

    /// A reminder's push. Topics on a public server are readable by anyone who knows the name, so it carries the title,
    /// what kind of action it is, the folder's name and how late — never the prompt, the command, a full path, a session
    /// id or the notes. The home folder's name is the account name: left out.
    public static func message(_ reminder: Reminder, _ event: Event, home: String = NSHomeDirectory()) -> Message {
        let r = reminder.effective  // a late rule's command in place of a session
        var what: String
        switch r.action {
        case .remind: what = "Reminder"
        case .resume: what = "Resume \(r.agent.title) session"
        case .new: what = "New \(r.agent.title) session"
        case .command: what = "Run a command"
        }
        if let cwd = r.cwd, !cwd.isEmpty, r.action != .remind,
           (LaunchPlanner.expand(cwd, home: home) as NSString).standardizingPath != (home as NSString).standardizingPath {
            let folder = (cwd as NSString).lastPathComponent
            if !folder.isEmpty, folder != "/" { what += " · \(folder)" }
        }
        var lines: [String]
        switch event {
        case .due: lines = [what]
        case .ran: lines = ["Ran automatically: \(what)"]
        case .failed: lines = ["Automatic run failed: \(what)"]
        case .expired: lines = ["Expired by its late rule: \(what)"]
        }
        if let lateness = reminder.lateness, lateness >= 60 {
            let late = "Late by \(When.firesIn(Date(timeIntervalSinceReferenceDate: lateness), now: Date(timeIntervalSinceReferenceDate: 0)))"
            lines.append(reminder.appliedRule.map { "\(late) · rule: \($0.summary)" } ?? late)
        }
        let (priority, tag, flow): (Int, String, String) = switch event {
        case .due: (3, "alarm_clock", "reminder-due")
        case .ran: (3, "white_check_mark", "automatic-run")
        case .failed: (4, "warning", "automatic-run")
        case .expired: (2, "hourglass", "reminder-expired")
        }
        return Message(title: "Agent Reminders · \(reminder.title)", body: lines.joined(separator: "\n"), priority: priority, tags: [tag], flow: flow)
    }

    struct Publish: Codable, Equatable {
        let topic: String
        let title: String
        let message: String
        let priority: Int
        let tags: [String]
    }

    /// Posts to the server root; on a timeout or non-2xx, to the fallback topic URL (no token) when one is set.
    /// true = one of them took it. `session`: tests pass one with a stub `URLProtocol`.
    public static func send(_ message: Message, config: NtfyConfig, session: URLSession = .shared, now: Date = Date()) async -> Bool {
        let event = eventID(now)
        if !config.topic.isEmpty, let server = URL(string: config.server), server.host() != nil,
           await post(payload(message, topic: config.topic, event: event), to: server, token: config.token,
                      event: event, logTopic: "primary", session: session) { return true }
        guard let fallback = fallbackTarget(config.fallbackURL) else { return false }
        // Topic names are secrets (on ntfy.sh the topic is the only key): never logged.
        return await post(payload(message, topic: fallback.topic, event: event), to: fallback.root, token: "",
                          event: event, logTopic: "fallback", session: session)
    }

    /// `agent-reminders` is always the first tag; the body ends with the trace footer.
    static func payload(_ m: Message, topic: String, event: String) -> Publish {
        Publish(topic: topic, title: m.title, message: m.body + footer(flow: m.flow, event: event), priority: m.priority,
                tags: ["agent-reminders"] + m.tags)
    }

    /// Trace footer: sender / flow / event / log. Never the host name: it often carries the owner's name, and topics can be
    /// public.
    static func footer(flow: String, event: String) -> String {
        "\n\nsender: agent-reminders@mac\nflow: \(flow)\nevent: \(event)\nlog: macOS log, subsystem com.padina.agentreminders"
    }

    /// `YYYYMMDD-HHMMSS-<4 hex>`, local time.
    static func eventID(_ now: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "\(formatter.string(from: now))-\(String(format: "%04x", UInt16.random(in: 0...UInt16.max)))"
    }

    /// Splits a full topic URL (`https://host[:port]/topic`) into the server root and the topic.
    static func fallbackTarget(_ s: String) -> (root: URL, topic: String)? {
        guard let u = URL(string: s), let scheme = u.scheme, let host = u.host(), !u.lastPathComponent.isEmpty,
              u.lastPathComponent != "/",
              let root = URL(string: "\(scheme)://\(host)\(u.port.map { ":\($0)" } ?? "")") else { return nil }
        return (root, u.lastPathComponent)
    }

    /// One log line per attempt with the footer's event id. Never the token, the topic or the title.
    private static func post(_ payload: Publish, to url: URL, token: String, event: String, logTopic: String, session: URLSession) async -> Bool {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try? JSONEncoder().encode(payload)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let reply = try? await session.data(for: request)
        let status = (reply?.1 as? HTTPURLResponse)?.statusCode
        let id = reply.flatMap { (try? JSONDecoder().decode(Reply.self, from: $0.0))?.id } ?? "-"
        log.notice("ntfy event=\(event, privacy: .public) topic=\(logTopic, privacy: .public) http=\(status.map(String.init) ?? "timeout", privacy: .public) id=\(id, privacy: .public)")
        return status.map { (200...299).contains($0) } ?? false
    }

    private struct Reply: Decodable { let id: String? }
}
