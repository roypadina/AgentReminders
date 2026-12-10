import AgentRemindersCore
import XCTest
@testable import AgentReminders

/// The main window's search: free words and the `session:` / `folder:` tokens the section headers fill in.
@MainActor
final class ReminderSearchTests: XCTestCase {
    private let all = Fixtures.reminders(now: Date())
    private func ids(_ query: String) -> [String] { all.filter { ReminderSearch.matches($0, query: query) }.map(\.id) }

    func test_words() {
        XCTAssertEqual(ids("DEPLOY soak"), ["1a2b3c4d", "7a3c9eb2"], "case-insensitive, every word; the session's name too")
        XCTAssertEqual(ids("db-migration-review"), ["4d5e6f70"], "the setting session's name")
        XCTAssertEqual(ids("orders table"), ["4d5e6f70"], "its subject")
        XCTAssertEqual(ids("7d2e9b40"), ["4d5e6f70"], "its id")
        XCTAssertEqual(ids("codex"), ["2b3c4d5e"], "the agent, only for agent actions")
        XCTAssertEqual(ids("wiki"), ["3c4d5e6f"], "notes")
        XCTAssertEqual(ids("").count, all.count)
    }

    func test_tokens() {
        XCTAssertEqual(ids("session:\(Fixtures.sessionB)"), ["4d5e6f70"])
        XCTAssertEqual(ids("session:7d2e9b40"), ["4d5e6f70"], "a prefix is enough")
        XCTAssertEqual(ids("folder:~/Code/app"), ["1a2b3c4d", "4d5e6f70", "7a3c9eb2"])
        XCTAssertEqual(ids("folder:~/Code/app nightly"), ["7a3c9eb2"], "token and words together")
        XCTAssertEqual(ids("folder:\"~/My Code\""), [], "quoted paths with spaces")
        XCTAssertEqual(ids("session:"), [], "an empty token matches nothing")
        XCTAssertEqual(ids("session:\(Fixtures.sessionA)"), ["1a2b3c4d", "7a3c9eb2"], "the session that set it, any action")
    }

    func test_headerToken() throws {
        let resume = try XCTUnwrap(all.first { $0.id == "1a2b3c4d" })
        XCTAssertEqual(ReminderSearch.token(for: resume, group: .session)?.query, "session:\(Fixtures.sessionA)")
        XCTAssertEqual(ReminderSearch.token(for: resume, group: .folder)?.query, "folder:~/Code/app")
        let remind = try XCTUnwrap(all.first { $0.id == "3c4d5e6f" })
        XCTAssertNil(ReminderSearch.token(for: remind, group: .session))
    }
}
