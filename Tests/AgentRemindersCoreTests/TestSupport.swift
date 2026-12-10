import Foundation
@testable import AgentRemindersCore

let t0 = Date(timeIntervalSince1970: 1_800_000_000)  // whole seconds: survives ISO-8601 round trips
let sessionA = "1a2b3c4d-0000-4000-8000-000000000001"
let sessionB = "5e6f7a8b-0000-4000-8000-000000000002"

/// A temp HOME with `Code/app` and `Code/other` folders and a fake Claude config: never the real ~/.claude.
final class FakeHome {
    let url: URL
    var path: String { url.path }
    var app: String { path + "/Code/app" }
    var other: String { path + "/Code/other" }
    var env: [String: String] { ["HOME": path, "PWD": other] }

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("agent-reminders-tests-" + UUID().uuidString).resolvingSymlinksInPath()
        for folder in ["Code/app", "Code/other"] {
            try FileManager.default.createDirectory(at: url.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    /// `<config>/projects/<slug>/<id>.jsonl` with these lines.
    func transcript(_ lines: [String], id: String = sessionA, config: String = ".claude", slug: String = "-Code-app") throws {
        let folder = url.appendingPathComponent(config).appendingPathComponent("projects").appendingPathComponent(slug)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(lines.joined(separator: "\n").utf8).write(to: folder.appendingPathComponent("\(id).jsonl"))
    }

    static func cwdLine(_ path: String) -> String { #"{"type":"user","cwd":"\#(path)","sessionId":"x"}"# }
}

/// A scheduled reminder due at `due` (default 1 h after t0).
func reminder(_ id: String = "aaaa0001", title: String = "Check the soak", due: Date = t0.addingTimeInterval(3600),
              action: ReminderAction = .remind, cwd: String? = nil) -> Reminder {
    var r = Reminder(id: id, title: title, dueAt: due, createdAt: t0, createdBy: sessionA)
    r.action = action
    r.cwd = cwd
    if action != .remind { r.prompt = "Look at the dashboard." }
    if action == .resume { r.sessionID = sessionA }
    return r
}
