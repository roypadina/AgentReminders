import XCTest
@testable import AgentRemindersCore

/// A fake Claude config dir under a temp HOME: never the real ~/.claude.
final class ClaudeSessionsTests: XCTestCase {
    var home: FakeHome!
    var env: [String: String] { ["HOME": home.path] }

    override func setUpWithError() throws { home = try FakeHome() }
    override func tearDown() { home = nil }

    func cwdLine(_ path: String) -> String { FakeHome.cwdLine(path) }

    func testFirstCwdAfterACwdLessLine() throws {
        try home.transcript([#"{"type":"summary","summary":"Hi"}"#, "not json", cwdLine("/Users/alice/Code"), cwdLine("/elsewhere")])
        try home.transcript([cwdLine("/other")], id: "someone-else", slug: "-other")
        XCTAssertEqual(ClaudeSessions.launchDirectory(sessionID: sessionA, env: env), "/Users/alice/Code")
        XCTAssertNil(ClaudeSessions.launchDirectory(sessionID: "unknown-id", env: env))
        XCTAssertNil(ClaudeSessions.launchDirectory(sessionID: "../\(sessionA)", env: env))  // never a path
    }

    func testPrefersClaudeConfigDir() throws {
        try home.transcript([cwdLine("/from/home")])
        try home.transcript([cwdLine("/from/config")], config: "profile2")
        XCTAssertEqual(ClaudeSessions.launchDirectory(sessionID: sessionA, env: env.merging(["CLAUDE_CONFIG_DIR": home.path + "/profile2"]) { $1 }),
                       "/from/config")
        XCTAssertEqual(ClaudeSessions.launchDirectory(sessionID: sessionA, env: env.merging(["CLAUDE_CONFIG_DIR": home.path + "/empty"]) { $1 }),
                       "/from/home")  // not in that config: ~/.claude next
    }

    func testReadsOnlyTheFirstLines() throws {
        let filler = #"{"type":"user","message":"\#(String(repeating: "x", count: 50_000))"}"#
        try home.transcript(Array(repeating: #"{"type":"summary"}"#, count: 20) + [cwdLine("/late")] + Array(repeating: filler, count: 20))  // ≈ 1 MB
        XCTAssertNil(ClaudeSessions.launchDirectory(sessionID: sessionA, env: env))
        try home.transcript([#"{"type":"summary"}"#, cwdLine("/early")] + Array(repeating: filler, count: 20))
        XCTAssertEqual(ClaudeSessions.launchDirectory(sessionID: sessionA, env: env), "/early")
    }

    func testTranscriptPath() throws {
        try home.transcript([cwdLine("/x")], id: "someone-else")
        XCTAssertEqual(ClaudeSessions.transcriptPath(sessionID: "someone-else", env: env), home.path + "/.claude/projects/-Code-app/someone-else.jsonl")
        XCTAssertNil(ClaudeSessions.transcriptPath(sessionID: sessionA, env: env))
        XCTAssertNil(ClaudeSessions.transcriptPath(sessionID: "../someone-else", env: env))
    }

    /// Profiles that share one `projects/` through a symlink count once.
    func testProjectDirectoriesDedupeSymlinks() throws {
        try home.transcript([cwdLine("/x")])
        try FileManager.default.createDirectory(at: home.url.appendingPathComponent("profile2"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.url.appendingPathComponent("profile2/projects"),
                                                   withDestinationURL: home.url.appendingPathComponent(".claude/projects"))
        XCTAssertEqual(ClaudeSessions.projectDirectories(env: env.merging(["CLAUDE_CONFIG_DIR": home.path + "/profile2"]) { $1 }),
                       [home.path + "/profile2/projects"])
    }

    func testRecentNewestFirstWithFolderAndTitle() throws {
        let fm = FileManager.default
        for (i, id) in [sessionA, sessionB, "thread-3", "bad id"].enumerated() {
            try home.transcript([#"{"type":"summary","summary":"Session\n\#(i)"}"#, cwdLine("/f\(i)")], id: id, slug: "-p\(i % 2)")
            let path = ClaudeSessions.transcriptPath(sessionID: id, env: env) ?? home.path + "/.claude/projects/-p\(i % 2)/\(id).jsonl"
            try fm.setAttributes([.modificationDate: t0.addingTimeInterval(Double(i) * 60)], ofItemAtPath: path)
        }
        try Data().write(to: home.url.appendingPathComponent(".claude/projects/-p0/notes.txt"))
        let recent = ClaudeSessions.recent(limit: 2, env: env)
        XCTAssertEqual(recent.map(\.sessionID), ["thread-3", sessionB], "newest first; a name that is no session id is skipped")
        XCTAssertEqual(recent.first, ClaudeSessions.Recent(sessionID: "thread-3", cwd: "/f2", title: "Session 2", modifiedAt: t0.addingTimeInterval(120)))
        XCTAssertEqual(ClaudeSessions.recent(env: env).count, 3)
        XCTAssertEqual(ClaudeSessions.recent(env: ["HOME": home.path + "/nowhere"]), [])
    }
}
