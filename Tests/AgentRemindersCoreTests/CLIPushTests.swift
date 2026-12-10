import XCTest
@testable import AgentRemindersCore

/// `--push on|off`: the agent picks phone pushes per reminder; the server, topic and token are Settings only.
extension CLITests {
    var phoneReady: LaunchSettings {
        var settings = LaunchSettings()
        settings.ntfyTopic = "reminders"
        return settings
    }

    func testPushOnOffAndJSON() throws {
        appRunning = true
        let added = run(["add", "--title", "Soak", "--in", "1h", "--push", "on", "--json"], settings: phoneReady)
        XCTAssertEqual(added.status, 0, added.error)
        let json = try object(added.output)
        XCTAssertEqual(json["push"] as? Bool, true)
        XCTAssertEqual(json["sends_to_phone"] as? Bool, true)
        XCTAssertNil(json["warning"])
        let id = try XCTUnwrap(json["id"] as? String)
        XCTAssertEqual(store.load().reminders[0].push, true)

        XCTAssertEqual(run(["edit", id, "--push", "off", "--json"], settings: phoneReady).status, 0)
        XCTAssertEqual(store.load().reminders[0].push, false)
        let shown = try object(run(["show", id, "--json"], settings: phoneReady).output)
        XCTAssertEqual(shown["push"] as? Bool, false)
        XCTAssertEqual(shown["sends_to_phone"] as? Bool, false)
        XCTAssertTrue(run(["show", id], settings: phoneReady).output.contains("\nphone: off (not sent)"))
        let listed = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(run(["list", "--json"], settings: phoneReady).output.utf8)) as? [[String: Any]])
        XCTAssertEqual(listed.first?["push"] as? Bool, false)

        // no --push: off, nothing goes to the phone
        let plain = try object(run(["add", "--title", "Plain", "--in", "1h", "--json"], settings: phoneReady).output)
        XCTAssertEqual(plain["push"] as? Bool, false)
        XCTAssertEqual(plain["sends_to_phone"] as? Bool, false, "no flag, no push, even with a topic")
        XCTAssertTrue(run(["show", try XCTUnwrap(plain["id"] as? String)], settings: phoneReady).output.contains("\nphone: off (not sent)"))
    }

    func testPushWarnsWhenThePhoneIsNotSetUpAndRefusesOtherValues() throws {
        let added = run(["add", "--title", "Soak", "--in", "1h", "--push", "on"])
        XCTAssertEqual(added.status, 0, added.error)
        XCTAssertTrue(added.output.contains(CLI.phoneOffWarning), "a warning, not an error")
        let json = try object(run(["add", "--title", "Soak", "--in", "1h", "--push", "on", "--json"]).output)
        XCTAssertEqual(json["warning"] as? String, "\(CLI.notRunningWarning) \(CLI.phoneOffWarning)")
        XCTAssertFalse(run(["add", "--title", "Off", "--in", "1h", "--push", "off"]).output.contains(CLI.phoneOffWarning))
        let bad = run(["add", "--title", "x", "--in", "1h", "--push", "yes"])
        XCTAssertEqual(bad.status, 2)
        XCTAssertTrue(bad.error.contains("--push takes on or off, not 'yes'"))
        for option in ["--server", "--topic", "--token"] {
            XCTAssertEqual(run(["add", "--title", "x", "--in", "1h", option, "x"]).status, 2, "\(option): Settings only")
        }
    }
}
