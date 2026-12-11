import Foundation

public enum AgentKind: String, Codable, Sendable, CaseIterable { case claude, codex }
/// Terminal apps with a confirmed "new window running this script" command (`LaunchPlanner.plan`), in picker order.
/// Others (WezTerm, kitty, Alacritty, Warp) go through `.custom`. VS Code: Claude only, through the Claude Code extension's link.
public enum Launcher: String, Codable, Sendable, CaseIterable { case terminal, iterm2, ghostty, ghostex, cmux, vscode, custom }

extension AgentKind {
    /// "Claude" / "Codex": context lines, `agent-reminders` output, the prompt's preamble.
    public var title: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        }
    }
}

extension Launcher {
    /// Settings, `agent-reminders show --plan` and a launch failure.
    public var title: String {
        switch self {
        case .terminal: "Terminal"
        case .iterm2: "iTerm2"
        case .ghostty: "Ghostty"
        case .ghostex: "Ghostex"
        case .cmux: "cmux"
        case .vscode: "VS Code (Claude only)"
        case .custom: "Custom command"
        }
    }

    /// The app that must be installed, any one of these ids (the app checks with NSWorkspace); empty = Custom, the user's own line.
    public var bundleIDs: [String] {
        switch self {
        case .terminal: ["com.apple.Terminal"]
        case .iterm2: ["com.googlecode.iterm2"]
        case .ghostty: ["com.mitchellh.ghostty"]
        case .ghostex: ["com.madda.ghostex.host", "com.madda.ghostex.gpui"]  // .host since Ghostex 11.5
        case .cmux: ["com.cmuxterm.app"]
        case .vscode: ["com.microsoft.VSCode"]
        case .custom: []
        }
    }
}

/// Settings › Sessions (`UserDefaults`, domain `com.padina.agentreminders`): one launcher for every reminder.
public struct LaunchSettings: Sendable, Equatable {
    /// The `UserDefaults` keys, shared by the app's Settings and the CLI's `show --plan`.
    public enum Key {
        public static let launcher = "launcher", customCommand = "customCommand", reuseRunningGhostex = "reuseRunningGhostex",
                          claudeCommand = "claudeCommand", codexCommand = "codexCommand", closeInstruction = "closeInstruction",
                          allowAutomaticRuns = "allowAutomaticRuns", ntfyServer = "ntfyServer",
                          ntfyTopic = "ntfyTopic"
    }

    public var launcher = Launcher.terminal
    /// `.custom` only; must contain `{script}`. `{cwd}`, `{title}`, `{prompt_file}` are inserted already shell-quoted.
    public var customCommand = ""
    /// Ghostex: a resume focuses the session when it already runs there.
    public var reuseRunningGhostex = true
    /// Replaces the leading word (a wrapper or shell function); empty = `\claude` / `\codex`.
    public var claudeCommand = ""
    public var codexCommand = ""
    /// Appended for Close When Done; empty = the built-in text for the launcher (`LaunchPlanner.builtInClose`).
    public var closeInstruction = ""
    /// Settings › Agents › Allow automatic runs: the user's switch, off by default. The CLI only reads it (to warn); nothing
    /// in `agent-reminders` writes it.
    public var allowAutomaticRuns = false
    /// Settings › Phone: the ntfy server and topic (the token and the fallback URL are in the keychain). The CLI only reads
    /// whether a topic is set, never prints it.
    public var ntfyServer = defaultNtfyServer
    public var ntfyTopic = ""
    public static let defaultNtfyServer = "https://ntfy.sh"

    /// A topic on a server URL: pushes can go out.
    public var phoneReady: Bool {
        !ntfyTopic.trimmingCharacters(in: .whitespaces).isEmpty && URL(string: ntfyServer)?.host() != nil
    }

    /// This reminder goes to the phone: only when it is set to send (`Reminder.push` true), once the phone is set up. A
    /// stored `pushToPhone` (the removed Settings › Phone switch) is ignored.
    public func pushes(_ r: Reminder) -> Bool { phoneReady && r.push == true }

    public init(launcher: Launcher = .terminal, customCommand: String = "", reuseRunningGhostex: Bool = true,
                claudeCommand: String = "", codexCommand: String = "", closeInstruction: String = "") {
        self.launcher = launcher
        self.customCommand = customCommand
        self.reuseRunningGhostex = reuseRunningGhostex
        self.claudeCommand = claudeCommand
        self.codexCommand = codexCommand
        self.closeInstruction = closeInstruction
    }

    /// From stored values (`saved`); missing or odd = default.
    public init(read: (String) -> Any?) {
        self.init()
        if let raw = read(Key.launcher) as? String, let launcher = Launcher(rawValue: raw) { self.launcher = launcher }
        customCommand = read(Key.customCommand) as? String ?? ""
        reuseRunningGhostex = read(Key.reuseRunningGhostex) as? Bool ?? true
        claudeCommand = read(Key.claudeCommand) as? String ?? ""
        codexCommand = read(Key.codexCommand) as? String ?? ""
        closeInstruction = read(Key.closeInstruction) as? String ?? ""
        allowAutomaticRuns = read(Key.allowAutomaticRuns) as? Bool ?? false
        ntfyServer = (read(Key.ntfyServer) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? Self.defaultNtfyServer
        ntfyTopic = read(Key.ntfyTopic) as? String ?? ""
    }

    /// The user's saved settings only (`domain`'s preferences file), never the launch arguments: `-allowAutomaticRuns YES`
    /// on the app's command line overrides `UserDefaults.standard`, so whoever starts the app could turn on automatic runs,
    /// pick the launcher or send the phone token to another server.
    public static func saved(domain: String = "com.padina.agentreminders", defaults: UserDefaults = .standard) -> LaunchSettings {
        let values = defaults.persistentDomain(forName: domain) ?? [:]
        return LaunchSettings { values[$0] }
    }

    public func command(for agent: AgentKind) -> String { agent == .claude ? claudeCommand : codexCommand }
}
