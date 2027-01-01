import XCTest
@testable import AgentRemindersCore

/// The guide an agent reads (`agent-reminders setup guide`): the copy in the binary is the public one, it names only commands and
/// options the CLI has, and install/uninstall touch only Agent Reminders' own file or block.
final class AgentSetupTests: XCTestCase {
    var home: FakeHome!

    override func setUpWithError() throws { home = try FakeHome() }
    override func tearDown() { home = nil }

    func testGuideMatchesDocs() throws {
        let docs = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/agent-usage.md")
        XCTAssertEqual(try String(contentsOf: docs, encoding: .utf8), AgentSetup.guide + "\n", "docs/agent-usage.md and AgentSetup.guide differ")
    }

    func testEveryCommandInTheGuideParses() throws {
        let commands = AgentSetup.guide.matches(of: #/agent-reminders ([a-z-]+)([^`\n#<]*)/#).map { (String($0.1), String($0.2)) }
        XCTAssertGreaterThanOrEqual(commands.count, 10)
        var checked = Set<String>()
        for (command, rest) in commands {
            XCTAssertTrue(CLI.help.contains("  \(command) ") || ["--help", "setup"].contains(command), "unknown command \(command)")
            checked.insert(command)
            for option in rest.split(separator: " ") where option.hasPrefix("--") {
                XCTAssertTrue(CLI.help.contains(String(option)), "agent-reminders \(command): no option \(option)")
            }
        }
        XCTAssertTrue(checked.isSuperset(of: ["add", "list", "show", "snooze", "edit", "done", "dismiss"]), "\(checked.sorted())")

        // The example add runs as written (stdin = the heredoc body) inside a Claude Code session.
        try home.transcript([FakeHome.cwdLine(home.app)])
        let store = ReminderStore(url: nil)
        let example = ["add", "--title", "Check the deploy soak", "--in", "3d", "--resume-self", "--session-name", "deploy-soak",
                       "--subject", "Shipping the deploy and watching its soak", "--close-when-done", "--json", "--prompt-file", "-"]
        XCTAssertTrue(AgentSetup.guide.contains(example.map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " ")))
        let result = CLI.run(example, store: store, env: home.env.merging(["CLAUDE_CODE_SESSION_ID": sessionA]) { $1 }, now: t0, stdin: { Data("Check it.\n".utf8) })
        XCTAssertEqual(result.status, 0, result.error)
        let id = store.load().reminders[0].id
        for args in [["list", "--session", "self", "--json"], ["show", id, "--json"], ["edit", id, "--in", "2d", "--json"], ["done", id, "--json"]] {
            let r = CLI.run(args, store: store, env: home.env.merging(["CLAUDE_CODE_SESSION_ID": sessionA]) { $1 }, now: t0)
            XCTAssertEqual(r.status, 0, "\(args): \(r.error)")
        }
    }

    func testGuideKeepsItsRules() {
        XCTAssertTrue(AgentSetup.guide.contains("Never set a reminder the user did not ask for or agree to."))
        XCTAssertTrue(AgentSetup.guide.contains("a session with no memory of today can act on it"))
        XCTAssertTrue(AgentSetup.guide.contains("Nothing runs without that click,\nunless the reminder is set to run automatically and the user has allowed automatic runs."))
        XCTAssertFalse(AgentSetup.guide.contains("agent-reminders run"), "there is no run command")
        XCTAssertTrue(AgentSetup.skill.hasPrefix("---\nname: agent-reminders\ndescription: "))
        XCTAssertTrue(AgentSetup.skill.hasSuffix(AgentSetup.guide + "\n"))
        XCTAssertEqual(AgentSetup.codexBlock.split(separator: "\n").count, 11)
    }

    /// Codex may write only in its workspace, and only Claude Code has `--resume-self`.
    func testCodexIsToldToAskForAccessAndToResumeItsOwnThread() {
        for text in [AgentSetup.guide, AgentSetup.skill, AgentSetup.codexBlock] {
            let text = text.replacingOccurrences(of: "\n", with: " ")
            XCTAssertTrue(text.contains("~/Library/Application Support/Agent Reminders"))
            XCTAssertTrue(text.contains(#"%LOCALAPPDATA%\AgentReminders"#))
            XCTAssertTrue(text.contains("ask the user for access to that folder"))
            XCTAssertTrue(text.contains("Never change the sandbox settings"))
            XCTAssertTrue(text.contains("CODEX_THREAD_ID"))
            XCTAssertTrue(text.contains("works only in Claude Code"))
        }
    }

    /// The note made the file, so it goes with it. A link and its target stay.
    func testCodexUninstallLeavesNoEmptyFile() throws {
        let codex = home.url.appendingPathComponent(".codex"), agents = codex.appendingPathComponent("AGENTS.md")
        try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
        try AgentSetup.installCodex(home: codex)
        try AgentSetup.uninstallCodex(home: codex)
        XCTAssertFalse(FileManager.default.fileExists(atPath: agents.path))
        let shared = home.url.appendingPathComponent("shared-AGENTS.md")
        try Data().write(to: shared)
        try FileManager.default.createSymbolicLink(at: agents, withDestinationURL: shared)
        try AgentSetup.installCodex(home: codex)
        try AgentSetup.uninstallCodex(home: codex)
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: agents.path))
        XCTAssertEqual(try Data(contentsOf: shared), Data())
    }

    func testGuideAndSetupTextsNameBothSystems() {
        let mac = "/Applications/AgentReminders.app/Contents/MacOS/AgentReminders"
        let windows = #"%LOCALAPPDATA%\Programs\AgentReminders\bin\agent-reminders.exe"#
        for text in [AgentSetup.guide, AgentSetup.skill, AgentSetup.prompt, AgentSetup.codexBlock] {
            XCTAssertTrue(text.contains(mac))
            XCTAssertTrue(text.contains(windows))
        }
        let description = AgentSetup.skill.split(separator: "\n").first { $0.hasPrefix("description: ") }
        XCTAssertTrue(description?.contains("Mac menu bar or the Windows system tray") == true)
        XCTAssertTrue(AgentSetup.guide.contains("/bin/zsh -l -c` on a Mac and PowerShell on Windows"))
        XCTAssertTrue(AgentSetup.guide.contains("PowerShell has no heredoc."))
        XCTAssertTrue(AgentSetup.guide.contains("Windows PowerShell 5.1 drops double quotes inside arguments"))
    }

    func testClaudeInstallIsIdempotentAndUninstallRemovesOnlyItsFolder() throws {
        let config = home.url.appendingPathComponent(".claude")
        XCTAssertThrowsError(try AgentSetup.installClaude(config: config), "no Claude Code folder: nothing is created")
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.path))
        try FileManager.default.createDirectory(at: config.appendingPathComponent("skills/other"), withIntermediateDirectories: true)
        try AgentSetup.installClaude(config: config)
        try AgentSetup.installClaude(config: config)
        let skill = config.appendingPathComponent("skills/agent-reminders/SKILL.md")
        XCTAssertEqual(try String(contentsOf: skill, encoding: .utf8), AgentSetup.skill)
        XCTAssertTrue(AgentSetup.isClaudeInstalled(config: config))
        try AgentSetup.uninstallClaude(config: config)
        try AgentSetup.uninstallClaude(config: config)
        XCTAssertFalse(AgentSetup.isClaudeInstalled(config: config))
        XCTAssertTrue(FileManager.default.fileExists(atPath: config.appendingPathComponent("skills/other").path))
    }

    func testRemovingClaudeSkillKeepsOtherFilesInItsFolder() throws {
        let config = home.url.appendingPathComponent("claude")
        let folder = AgentSetup.skillFolder(config)
        let fm = FileManager.default
        try fm.createDirectory(at: config, withIntermediateDirectories: true)
        try AgentSetup.installClaude(config: config)
        let extra = folder.appendingPathComponent("other.txt")
        let hidden = folder.appendingPathComponent(".other")
        try Data("keep".utf8).write(to: extra)
        try Data("keep too".utf8).write(to: hidden)
        try AgentSetup.uninstallClaude(config: config)
        XCTAssertFalse(AgentSetup.isClaudeInstalled(config: config))
        XCTAssertEqual(try Data(contentsOf: extra), Data("keep".utf8))
        XCTAssertEqual(try Data(contentsOf: hidden), Data("keep too".utf8))
        try fm.removeItem(at: extra)
        try fm.removeItem(at: hidden)
        try AgentSetup.uninstallClaude(config: config)
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
    }

    func testRemovingALinkedClaudeSkillRemovesOnlyTheLink() throws {
        let config = home.url.appendingPathComponent("claude"), own = home.url.appendingPathComponent("own")
        let folder = AgentSetup.skillFolder(config)
        let fm = FileManager.default
        try fm.createDirectory(at: own, withIntermediateDirectories: true)
        try fm.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: own.appendingPathComponent("SKILL.md"))
        try fm.createSymbolicLink(at: folder, withDestinationURL: own)
        try AgentSetup.uninstallClaude(config: config)
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: folder.path))
        XCTAssertEqual(try String(contentsOf: own.appendingPathComponent("SKILL.md"), encoding: .utf8), "mine")
    }

    func testCodexRefusesInvalidMarkersWithoutChangingTheFile() throws {
        let codex = home.url.appendingPathComponent("codex")
        let file = codex.appendingPathComponent("AGENTS.md")
        try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
        let start = AgentSetup.codexStart, end = AgentSetup.codexEnd
        let cases = [[start], [end], [end, start], [start, start, end], [start, end, end], [start, end, start, end]]
        for markers in cases {
            for command in ["install", "uninstall"] {
                let before = Data(("# My rules\r\n" + markers.joined(separator: "\r\n") + "\r\nKeep this café text.\r\n").utf8)
                try before.write(to: file)
                let result = CLI.run(["setup", command, "--codex"], store: ReminderStore(url: nil),
                                     env: ["HOME": home.path, "CODEX_HOME": codex.path], now: t0)
                XCTAssertEqual(result.status, 1, "\(markers)")
                XCTAssertTrue(result.error.contains("markers; nothing was changed"), result.error)
                XCTAssertFalse(AgentSetup.isCodexInstalled(home: codex))
                XCTAssertEqual(try Data(contentsOf: file), before, "\(markers)")
            }
        }
    }

    func testClaudeConfigFollowsEnvAndSymlinks() throws {
        XCTAssertEqual(AgentSetup.claudeConfig(env: ["HOME": "/h"]).path, "/h/.claude")
        XCTAssertEqual(AgentSetup.claudeConfig(env: ["HOME": "/h", "CLAUDE_CONFIG_DIR": "/p"]).path, "/p")
        let shared = home.url.appendingPathComponent("shared-skills"), profile = home.url.appendingPathComponent("profile2")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: profile.appendingPathComponent("skills"), withDestinationURL: shared)
        try AgentSetup.installClaude(config: profile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: shared.appendingPathComponent("agent-reminders/SKILL.md").path), "written through the link")
    }

    func testCodexBlockReplaceKeepsTheRest() throws {
        let codex = home.url.appendingPathComponent(".codex"), agents = codex.appendingPathComponent("AGENTS.md")
        XCTAssertEqual(AgentSetup.codexHome(env: ["HOME": home.path]), codex)
        XCTAssertThrowsError(try AgentSetup.installCodex(home: codex))
        try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
        let before = "# My rules\n\nBe kind.\n"
        try Data(before.utf8).write(to: agents)
        try AgentSetup.installCodex(home: codex)
        XCTAssertEqual(try String(contentsOf: agents, encoding: .utf8), before + "\n" + AgentSetup.codexBlock + "\n")
        try Data((try String(contentsOf: agents, encoding: .utf8) + "\nAfter.\n").utf8).write(to: agents)
        try AgentSetup.installCodex(home: codex)
        XCTAssertEqual(try String(contentsOf: agents, encoding: .utf8), before + "\n" + AgentSetup.codexBlock + "\n\nAfter.\n", "replaced in place, once")
        // An older block with other text is replaced, not appended.
        let old = try String(contentsOf: agents, encoding: .utf8).replacingOccurrences(of: "## Agent Reminders reminders", with: "## Old")
        try Data(old.utf8).write(to: agents)
        try AgentSetup.installCodex(home: codex)
        XCTAssertEqual(try String(contentsOf: agents, encoding: .utf8).components(separatedBy: "agent-reminders:start").count, 2)
        XCTAssertTrue(AgentSetup.isCodexInstalled(home: codex))
        try AgentSetup.uninstallCodex(home: codex)
        XCTAssertEqual(try String(contentsOf: agents, encoding: .utf8), before + "\nAfter.\n", "the blank line before the block went too")
        try AgentSetup.uninstallCodex(home: codex)
        XCTAssertFalse(AgentSetup.isCodexInstalled(home: codex))
        let fresh = home.url.appendingPathComponent("codex2")
        try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
        try AgentSetup.installCodex(home: fresh)
        XCTAssertEqual(try String(contentsOf: fresh.appendingPathComponent("AGENTS.md"), encoding: .utf8), AgentSetup.codexBlock + "\n")
    }

    func testCodexRefusesAnUnreadableFileAndKeepsASymlink() throws {
        let codex = home.url.appendingPathComponent(".codex"), agents = codex.appendingPathComponent("AGENTS.md")
        try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
        let latin1 = Data([0x23, 0x20, 0xE9, 0x0A])  // "# é" in Latin-1: not UTF-8
        try latin1.write(to: agents)
        XCTAssertThrowsError(try AgentSetup.installCodex(home: codex))
        XCTAssertThrowsError(try AgentSetup.uninstallCodex(home: codex))
        XCTAssertEqual(try Data(contentsOf: agents), latin1, "never clobbered")
        try FileManager.default.removeItem(at: agents)
        let shared = home.url.appendingPathComponent("shared-AGENTS.md")
        try Data("# Shared\n".utf8).write(to: shared)
        try FileManager.default.createSymbolicLink(at: agents, withDestinationURL: shared)
        try AgentSetup.installCodex(home: codex)
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: agents.path), "still a symlink")
        XCTAssertTrue(try String(contentsOf: shared, encoding: .utf8).contains(AgentSetup.codexStart))
        try AgentSetup.uninstallCodex(home: codex)
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: agents.path))
        XCTAssertEqual(try String(contentsOf: shared, encoding: .utf8), "# Shared\n", "install then uninstall: byte for byte")
    }

    func testCodexRefusesADanglingSymlinkAndAReadOnlyFile() throws {
        let fm = FileManager.default
        let codex = home.url.appendingPathComponent(".codex"), agents = codex.appendingPathComponent("AGENTS.md")
        try fm.createDirectory(at: codex, withIntermediateDirectories: true)
        let missing = home.url.appendingPathComponent("gone/AGENTS.md")
        try fm.createSymbolicLink(at: agents, withDestinationURL: missing)
        XCTAssertThrowsError(try AgentSetup.installCodex(home: codex))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: agents.path), missing.path, "still the same symlink")
        XCTAssertNoThrow(try AgentSetup.uninstallCodex(home: codex), "nothing to remove")
        try fm.removeItem(at: agents)
        try Data("# Mine\n".utf8).write(to: agents)
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: agents.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: agents.path) }
        XCTAssertThrowsError(try AgentSetup.installCodex(home: codex))
        XCTAssertNoThrow(try AgentSetup.uninstallCodex(home: codex), "no block: nothing to remove")
        XCTAssertEqual(try String(contentsOf: agents, encoding: .utf8), "# Mine\n", "a read-only file is never replaced")
    }
}
