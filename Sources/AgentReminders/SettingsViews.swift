import AppKit
import AgentRemindersCore
import PadinaDesignSystem
import ServiceManagement
import SwiftUI

// MARK: General

struct GeneralTab: View {
    static var height: CGFloat { UsageData.endpoint().isEmpty ? 610 : 730 }  // +Usage Data section
    @Bindable var store: Store
    /// Renders: a fixed login state (the test runner has no login item).
    var loginStatus: SMAppService.Status?
    @AppStorage(DefaultsKey.playSound) private var playSound = true
    @AppStorage(DefaultsKey.defaultSnooze) private var defaultSnooze = Remind.Option.hour1
    // Sparkle's own key; read here so opening Settings never starts the updater (renders, tests).
    @State private var autoChecks = UserDefaults.standard.object(forKey: "SUEnableAutomaticChecks") as? Bool ?? true
    @State private var usageData = UsageData.enabled

    var body: some View {
        Form {
            Section {
                LaunchAtLoginToggle(preview: loginStatus)
                Toggle("Show the count when reminders are due", isOn: $store.showCount)
                Toggle("Play a sound when a reminder is due", isOn: $playSound)
                Picker("Default snooze", selection: $defaultSnooze) {
                    ForEach(Remind.Option.snooze, id: \.self) { Text($0.title).tag($0) }
                }
            } footer: {
                Text("Default snooze is what a click on Snooze does; its menu has the other times. Agent Reminders can alert you only while it is open.").formFooter()
            }
            Section("Guide") {
                Button("Agent Reminders Guide") { GuideWindow.showTour() }
                    .help("A short tour: reminders from agents, the panel, one-click resume, and setting up your agents")
            }
            Section("Updates") {
                Toggle("Check for updates automatically", isOn: $autoChecks)
                    .onChange(of: autoChecks) { Updates.controller.updater.automaticallyChecksForUpdates = autoChecks }
                Button("Check for Updates…") { Updates.check() }
            }
            if !UsageData.endpoint().isEmpty {  // builds without a relay send nothing, so no switch either
                Section {
                    Toggle("Share anonymous usage data", isOn: $usageData)
                        .onChange(of: usageData) { UsageData.enabled = usageData }
                } header: {
                    Text("Usage Data")
                } footer: {
                    Text("Once a day: app version, macOS version, how the app was installed, its update settings, which settings are on and counts such as reminders created, run or snoozed, launches and Settings opened, with a random ID that isn't tied to you or your Mac. Never reminder text, session names, ids, folders, commands or your ntfy topic. Turning this off deletes the ID.").formFooter()
                }
            }
            Section("About") {
                HStack {
                    Button("About Agent Reminders…") { AboutWindow.show() }
                    Button("Support on Ko-fi ☕") { SupportPrompt.shared.openKofi() }
                }
            }
        }
        .formStyle(.grouped).windowLook(ink: false)
        .onAppear { usageData = UsageData.enabled }
    }
}

// MARK: Pop-ups

/// One style per case (`PopupCase`), each with a Preview; Restore Defaults brings back the ladder. How a group's rows open.
struct PopupsTab: View {
    static let height: CGFloat = 700
    @Bindable var store: Store
    @State private var styles = PopupCase.saved
    @State private var groupRows = GroupRows.saved
    @State private var show: PopupPrefs?

    var body: some View {
        Form {
            Section {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        Text("")
                        Text("All agents").font(PDType.meta).foregroundStyle(Look.theme.secondaryInk)
                        ForEach(AgentKind.allCases, id: \.self) { Text($0.title).font(PDType.meta).foregroundStyle(Look.theme.secondaryInk) }
                    }
                    ForEach(PopupPrefs.Kind.allCases, id: \.self) { kind in
                        GridRow {
                            Text(kind.title)
                            Toggle(kind.title, isOn: Binding(get: { prefs.all(kind) }, set: { setShow(kind, nil, $0) })).labelsHidden()
                            ForEach(AgentKind.allCases, id: \.self) { agent in
                                Picker("\(kind.title), \(agent.title)", selection: Binding(get: { prefs.override(kind, agent) },
                                                                                            set: { setShow(kind, agent, $0) })) {
                                    Text("Same").tag(Bool?.none)
                                    Text("On").tag(Bool?.some(true))
                                    Text("Off").tag(Bool?.some(false))
                                }
                                .labelsHidden()
                                .fixedSize()
                            }
                        }
                    }
                }
            } header: {
                Text("Show")
            } footer: {
                Text("Turn a pop-up off for every agent, or set one agent's reminders apart (Same follows All agents). With the full pop-up off, a reminder still counts in the menu bar; one that failed or did not run by itself always shows. The small pop-up says an agent has a reminder it started, or finished it, with the agent's note, and goes after a few seconds; an open pop-up for that reminder does the same.").formFooter()
            }
            Section {
                ForEach(PopupCase.allCases, id: \.self) { popupCase in
                    LabeledContent(popupCase.label) {
                        HStack(spacing: 8) {
                            Picker(popupCase.label, selection: style(popupCase)) {
                                ForEach(PopupStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                            Button("Preview") { AlertPanels.shared.showPreview(popupCase, store: store) }
                                .help("Show a made-up reminder in this style; its buttons only close it")
                        }
                    }
                }
                HStack {
                    Spacer()
                    Button("Restore Defaults") { setStyles([:]) }
                        .disabled(PopupCase.allCases.allSatisfy { $0.style(in: styles) == $0.defaultStyle })
                }
            } header: {
                Text("Pop-ups")
            } footer: {
                Text("Capsule is one line that opens when you point at it; its pin keeps it open. Hairline is a full card. A reminder back from a snooze, or still due after 10 minutes, comes back; a Capsule then opens fully. After an automatic run, a pop-up says it ran; a failed one is a Hairline card.").formFooter()
            }
            Section {
                Picker("Reminders in a group", selection: Binding(get: { groupRows }, set: setGroupRows)) {
                    ForEach(GroupRows.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } footer: {
                Text("Two or more at once share one card, a row each. Click to expand opens one row at a time on a click, never on hover; one that came back or failed starts open.").formFooter()
            }
        }
        .formStyle(.grouped).windowLook(ink: false)
    }

    private var prefs: PopupPrefs { show ?? store.popupPrefs }

    /// Saved at once (never in renders: `Store.popupPrefs` keeps fixtures in memory); the pop-ups follow.
    private func setShow(_ kind: PopupPrefs.Kind, _ agent: AgentKind?, _ on: Bool?) {
        var new = prefs
        new.set(kind, agent, on)
        show = new
        store.popupPrefs = new
    }

    /// Saved at once (never in renders); the open block follows.
    private func setGroupRows(_ new: GroupRows) {
        groupRows = new
        guard store.mode == .app else { return }
        GroupRows.saved = new
        AlertPanels.shared.stylesChanged()
    }

    private func style(_ popupCase: PopupCase) -> Binding<PopupStyle> {
        Binding(get: { popupCase.style(in: styles) }, set: { styles[popupCase] = $0 == popupCase.defaultStyle ? nil : $0; setStyles(styles) })
    }

    /// Saved at once (never in renders); open panels follow, a hovered one when the pointer leaves.
    private func setStyles(_ new: [PopupCase: PopupStyle]) {
        styles = new
        guard store.mode == .app else { return }
        PopupCase.saved = new
        AlertPanels.shared.stylesChanged()
    }
}

// MARK: Phone

/// ntfy pushes (PullPing's model): server and topic in settings, the access token and the fallback URL in the keychain.
/// A private self-hosted server with a token, or a topic on the public ntfy.sh as the server or as the fallback.
struct PhoneTab: View {
    static let height: CGFloat = 400
    @Bindable var store: Store
    @AppStorage private var server: String
    @AppStorage private var topic: String
    @State private var sending = false
    @State private var testResult: Bool?

    /// `defaults`: renders pass a scratch domain.
    init(store: Store, defaults: UserDefaults = .standard) {
        self.store = store
        _server = AppStorage(wrappedValue: LaunchSettings.defaultNtfyServer, LaunchSettings.Key.ntfyServer, store: defaults)
        _topic = AppStorage(wrappedValue: "", LaunchSettings.Key.ntfyTopic, store: defaults)
    }

    var body: some View {
        Form {
            Section {
                TextField("Server", text: $server, prompt: Text(verbatim: LaunchSettings.defaultNtfyServer))
                TextField("Topic", text: $topic, prompt: Text("Empty = nothing goes to the phone"))
                SecureField("Access token (optional)", text: $store.ntfyToken)
                SecureField("Fallback topic URL (optional)", text: $store.ntfyFallbackURL, prompt: Text(verbatim: "https://ntfy.sh/…"))
                HStack {
                    Button("Send Test Notification") { test() }
                        .disabled(topic.trimmingCharacters(in: .whitespaces).isEmpty || sending)
                    if sending {
                        ProgressView().controlSize(.small)
                    } else if let ok = testResult {
                        Label {
                            Text(ok ? "Sent. Check your phone." : "Couldn't send. Check the server, topic and token, then try again.")
                        } icon: {
                            Image(systemName: ok ? "checkmark.circle" : "exclamationmark.triangle.fill").foregroundStyle(Look.theme.tone(ok ? .ready : .fix).ink)
                        }
                        .font(.callout)
                    }
                }
            } header: {
                Text("ntfy")
            } footer: {
                Text("Only reminders set to Send to phone (by an agent or in the editor) go to the phone. They go when they come due or run late, with an automatic run's result, and when a late rule expires; nothing while alerts are paused. Your own server with an access token, or a topic on the public ntfy.sh; subscribe to the same topic in the ntfy phone app. Anyone who knows a public topic can read it, so pick a long random name. The phone gets the title, the kind of action, the folder's name and how late — never the prompt, the command, paths or session ids. The token and the fallback topic URL (used without the token when the server can't be reached) are kept in your login keychain.").formFooter()
            }
        }
        .formStyle(.grouped).windowLook(ink: false)
    }

    private func test() {
        sending = true
        testResult = nil
        Task {
            testResult = await store.sendTestPush()
            sending = false
        }
    }
}

// MARK: Sessions

/// Where a reminder's session opens (§6.1). The keys are `LaunchSettings.Key`, which the CLI's `show --plan` reads too.
struct SessionsTab: View {
    static let height: CGFloat = 640
    /// Which launchers can be picked; renders pass a fixed answer.
    var installed: (Launcher) -> Bool = { $0.isInstalled }
    @AppStorage(LaunchSettings.Key.launcher) private var launcher = Launcher.terminal
    @AppStorage(LaunchSettings.Key.reuseRunningGhostex) private var reuseGhostex = true
    @AppStorage(LaunchSettings.Key.clickFocus) private var clickFocus = OpenFocus.show
    @AppStorage(LaunchSettings.Key.autoFocus) private var autoFocus = OpenFocus.keep
    @AppStorage(LaunchSettings.Key.customCommand) private var customCommand = ""
    @AppStorage(LaunchSettings.Key.claudeCommand) private var claudeCommand = ""
    @AppStorage(LaunchSettings.Key.codexCommand) private var codexCommand = ""
    @AppStorage(LaunchSettings.Key.closeInstruction) private var closeInstruction = ""

    var body: some View {
        Form {
            Section {
                Picker("Open sessions in", selection: $launcher) {
                    ForEach(Launcher.allCases.filter { installed($0) || $0 == launcher }, id: \.self) { Text($0.title).tag($0) }
                }
                if launcher == .ghostex {
                    Toggle("Reuse the session when it is already running", isOn: $reuseGhostex)
                }
                if launcher == .custom {
                    TextField(text: $customCommand, prompt: Text("wezterm start -- {script}")) { Text("Custom command").font(.body).fontDesign(.rounded) }
                        .font(.body.monospaced()).fontDesign(.monospaced)
                }
            } footer: {
                if launcher == .custom {
                    Text(customCommand.contains("{script}") || customCommand.isEmpty
                         ? "Runs in a login shell. {script} is the launch script and must be there; {cwd}, {title} and {prompt_file} are optional. Each is inserted already quoted."
                         : "The command needs {script}, the launch script it runs.")
                        .formFooter()
                } else if launcher == .vscode {
                    Text("Opens the reminder's folder in VS Code, then the session in the Claude Code extension with the prompt filled in: press Return to send it. Codex reminders can't open here, reminders set to run automatically wait for your click, and the Claude command below isn't used.").formFooter()
                } else {
                    Text("Only Ghostex can find a session that is still open. With other terminals, Resume opens the session in a new window even if it is open elsewhere.").formFooter()
                }
            }
            Section {
                if OpenFocus.supported(launcher) {
                    Picker("When you click", selection: $clickFocus) {
                        ForEach(OpenFocus.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Picker("Automatic runs", selection: $autoFocus) {
                        ForEach(OpenFocus.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
            } header: {
                Text("Showing the session")
            } footer: {
                Text(showingFooter).formFooter()
            }
            Section {
                TextField(text: $claudeCommand, prompt: Text("claude")) { Text("Claude command").font(.body).fontDesign(.rounded) }.font(.body.monospaced()).fontDesign(.monospaced)
                TextField(text: $codexCommand, prompt: Text("codex")) { Text("Codex command").font(.body).fontDesign(.rounded) }.font(.body.monospaced()).fontDesign(.monospaced)
            } footer: {
                Text("A wrapper or shell function you start the agent with. Empty runs the agent itself.").formFooter()
            }
            Section {
                TextField("When done", text: $closeInstruction, prompt: Text("Built-in text"), axis: .vertical)
                    .lineLimit(2...4)
            } footer: {
                Text("Added to the prompt of a reminder set to close the session when done. Outside Ghostex it is an instruction: the agent stops, and you close the window. Empty uses: “\(LaunchPlanner.builtInClose(launcher))”").formFooter()
            }
        }
        .formStyle(.grouped).windowLook(ink: false)
    }

    private var showingFooter: String {
        switch launcher {
        case .custom: "A custom command opens as its line says."
        case .vscode: "VS Code always comes to the front: the session waits for you to press Return."
        case .ghostex: "Open Without Showing starts the session, or sends the reminder to the one already running, and leaves you where you are."
        default: "Open Without Showing opens the window without bringing \(launcher.title) to the front. If \(launcher.title) is already in front, the new window still takes the keyboard."
        }
    }
}

// MARK: Agents

/// What agents need to know `agent-reminders` (§4.4): the CLI on PATH, the Claude Code skill, the Codex note. Install is the user's
/// click, never automatic.
struct AgentsTab: View {
    static let height: CGFloat = 470
    struct Status: Equatable {
        var onPath = false, claude = false, codex = false
    }

    /// Renders pass a fixed status, so the picture never reflects this Mac.
    var preview: Status?
    @State private var status = Status()
    @State private var error: String?
    @State private var copied = false
    /// Only this switch turns automatic runs on: the `agent-reminders` command reads it but has no way to write it.
    @AppStorage(LaunchSettings.Key.allowAutomaticRuns) private var allowAutomaticRuns = false

    static let cliPath = "/Applications/AgentReminders.app/Contents/MacOS/AgentReminders"

    var body: some View {
        let status = preview ?? status
        Form {
            Section {
                LabeledContent("agent-reminders command") {
                    if status.onPath {
                        Label("On PATH", systemImage: "checkmark.circle.fill").foregroundStyle(Look.theme.secondaryInk)
                    } else {
                        HStack {
                            Text("Not on PATH: use the full path").foregroundStyle(Look.theme.secondaryInk)
                            Button("Copy") { copy(Self.cliPath) }
                        }
                    }
                }
                row("Claude Code skill", installed: status.claude,
                    install: { try AgentSetup.installClaude(config: AgentSetup.claudeConfig(env: Self.env)) },
                    remove: { try AgentSetup.uninstallClaude(config: AgentSetup.claudeConfig(env: Self.env)) })
                row("Codex AGENTS.md note", installed: status.codex,
                    install: { try AgentSetup.installCodex(home: AgentSetup.codexHome(env: Self.env)) },
                    remove: { try AgentSetup.uninstallCodex(home: AgentSetup.codexHome(env: Self.env)) })
            } footer: {
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Look.theme.tone(.fix).ink).formFooter()
                } else {
                    Text("The skill is a file in your Claude Code skills folder; the note is a marked block in Codex's AGENTS.md. Remove takes out exactly what Install added.").formFooter()
                }
            }
            Section {
                HStack {
                    Button(copied ? "Copied" : "Copy Setup Prompt") { copy(AgentSetup.prompt) }
                    Button("Show Agent Guide") { AgentGuideWindow.show() }
                }
            } footer: {
                Text("Agents add reminders with the `agent-reminders` command.").formFooter()
            }
            Section {
                Toggle(isOn: $allowAutomaticRuns) { Label("Allow automatic runs", systemImage: "bolt.fill") }
            } header: {
                Text("Automatic runs")
            } footer: {
                Text("A reminder set to run automatically resumes its session, starts one or runs its shell command by itself when it is due, and shows that it ran. Off: it waits for your click, like every other reminder. Agents can set reminders to run automatically, but no agent-reminders command turns this on.").formFooter()
            }
        }
        .formStyle(.grouped).windowLook(ink: false)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private static var env: [String: String] { ProcessInfo.processInfo.environment }

    private func row(_ title: String, installed: Bool, install: @escaping () throws -> Void, remove: @escaping () throws -> Void) -> some View {
        LabeledContent(title) {
            HStack {
                Text(installed ? "Installed" : "Not installed").foregroundStyle(Look.theme.secondaryInk)
                Button(installed ? "Remove" : "Install") { run(installed ? remove : install) }
            }
        }
    }

    private func run(_ action: () throws -> Void) {
        do {
            try action()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        refresh()
    }

    private func refresh() {
        guard preview == nil else { return }
        // A Finder-opened app has a short PATH: also look where Homebrew links the cask's `agent-reminders`.
        let dirs = (Self.env["PATH"] ?? "").split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"]
        status = Status(onPath: dirs.contains { FileManager.default.isExecutableFile(atPath: $0 + "/agent-reminders") },
                        claude: AgentSetup.isClaudeInstalled(config: AgentSetup.claudeConfig(env: Self.env)),
                        codex: AgentSetup.isCodexInstalled(home: AgentSetup.codexHome(env: Self.env)))
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = text == AgentSetup.prompt
    }
}

/// Show Agent Guide: the text `agent-reminders setup guide` prints, in a plain window.
@MainActor
enum AgentGuideWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let text = ScrollView {
                Text(AgentSetup.guide).font(.body.monospaced()).fontDesign(.monospaced).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
            .frame(minWidth: 560, idealWidth: 680, minHeight: 360, idealHeight: 560)
            let w = NSWindow(contentViewController: NSHostingController(rootView: text))
            w.title = "Agent Reminders Agent Guide"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        if let window { AccessoryWindows.shared.show(window) }
    }
}
