import AppKit
import AgentRemindersCore
import Observation
import os
import ServiceManagement

/// The app's own `UserDefaults` keys (Settings › Sessions keys are `LaunchSettings.Key`, shared with the CLI).
enum DefaultsKey {
    static let pausedUntil = "pausedUntil", playSound = "playSound", showCount = "showCount", defaultSnooze = "defaultSnooze",
               remindersActedOn = "remindersActedOn", didShowWelcome = "didShowWelcome", settingsTab = "settingsTab",
               mainFilter = "mainFilter", mainGroup = "mainGroup", alertStyles = "alertStyles", groupRows = "groupRows",
               popupShow = "popupShow", historyDays = "historyDays", ntfyTokenServer = "ntfyTokenServer"
}

/// What the editor sheet opens on: New Reminder (`reminderID` nil, `template` nil), Duplicate (`template`), or an existing one.
struct EditorRequest: Identifiable {
    let id = UUID()
    var reminderID: String?
    var template: Reminder?
}

/// A launch that did not start: shown on the reminder's panel until the next try. `error` set (folder or transcript gone):
/// the panel also offers Start New Session.
struct LaunchFailure: Equatable {
    var message: String
    var error: LaunchError?
    /// It was an automatic run: the panel is the error card (nobody saw it start).
    var automatic = false
    /// A command's output log, for Show Output.
    var output: URL?
    /// A failed manual run of a closed occurrence has no pop-up, but can still be retried in history.
    var closedDue: Date?
}

/// Undo and Redo use up their step before it runs: with a busy file they must not begin.
final class PatientUndoManager: UndoManager {
    nonisolated(unsafe) var isReady: () -> Bool = { true }
    /// This step could not be undone yet. What it registered (a Redo) puts it back in its place.
    nonisolated(unsafe) var mustPutBack = false
    override func undo() {
        guard isReady() else { return }
        super.undo()
        guard mustPutBack else { return }
        mustPutBack = false
        super.redo()
    }
    override func redo() { if isReady() { super.redo() } }
}

/// The reminders the app shows: `reminders.json` (shared with the `agent-reminders` CLI, which writes it directly) re-read when its
/// modification date changes, plus the clock. Every change goes through `change`, under the file lock, with Undo.
@MainActor @Observable final class Store {
    enum Mode {
        /// The real app: timers, panels, sound, launches, `UserDefaults` writes.
        case app
        /// `AGENT_REMINDERS_DEMO=1`: timers, panels and sound, but nothing is launched and no setting is written.
        case demo
        /// Renders and tests: nothing runs, nothing is shown.
        case fixture
    }

    enum CopyFeedback { case menu, popup, editor }

    static let copyForAgentTitle = "Copy for Agent"
    static let copyForAgentTip = "Copy a prompt for an agent session that is already running"
    static let copyForAgentConfirmation = "Copied. Paste it into an agent's session."
    private(set) var copiedForAgent: String?
    private(set) var copyFeedback: CopyFeedback?
    @ObservationIgnored private var copyReset: Task<Void, Never>?
    @ObservationIgnored var writeCopiedPrompt: ((String) -> Void)?
    /// Tests: stands in for the clipboard; false = another program holds it.
    @ObservationIgnored var clipboard: ((String) -> Bool)?

    static let log = Logger(subsystem: "com.padina.agentreminders", category: "store")
    @ObservationIgnored let file: ReminderStore
    @ObservationIgnored let history: NoticeHistory
    @ObservationIgnored lazy var historyFeed = NoticeFeed(history: history)
    private(set) var historyDays = 7
    private(set) var historyOpens = 0
    private(set) var deletedHistoryReminders: Set<String> = []
    @ObservationIgnored private var heldNotices: [ReminderNotices.Fire: String] = [:]
    @ObservationIgnored private var lastHistoryTrim = Date.distantPast
    @ObservationIgnored let mode: Mode
    @ObservationIgnored let undoManager = PatientUndoManager()
    private(set) var reminders: [Reminder] = []
    private(set) var now = Date()
    /// The main window's selection (its list binds it); the Reminder menu acts on it.
    var selection: Set<String> = []
    /// `reveal` asks the main window to show this one (its sidebar switches to a row that lists it, the list scrolls to it).
    private(set) var revealed: String?
    /// Bumped by every `reveal`, so revealing the same reminder again still switches the sidebar.
    private(set) var reveals = 0
    /// The editor sheet on the main window; nil = closed.
    var editing: EditorRequest?
    /// Its fields have changes that are not saved: a quit asks first.
    @ObservationIgnored var hasUnsavedEditor = false
    /// Settings › General › Show the count: observed, so the status item re-renders on a change.
    var showCount = true {
        didSet { if mode == .app { UserDefaults.standard.set(showCount, forKey: DefaultsKey.showCount) } }
    }
    /// Launches in flight: their buttons are disabled, so a double click never launches twice.
    private(set) var launching: Set<String> = []
    /// The commands among them, as they were started: a quit ends them (`stopCommands`).
    @ObservationIgnored private var commands: [String: (notice: Reminder, automatic: Bool)] = [:]
    /// What runs now, as it was started.
    @ObservationIgnored private var running: [String: Reminder] = [:]
    @ObservationIgnored private(set) var record = RunRecord()
    @ObservationIgnored private var runIDs: [String: UUID] = [:]
    /// Automatic runs in flight (a subset of `launching` once started): no panel while they run.
    private(set) var runningAutomatically: Set<String> = []
    /// Automatic ones past a pass's cap (`Reminder.automaticRunsPerPass`): left to their panel, which says why.
    var skippedAutomatic: Set<String> = []
    /// Automatic runs waiting their turn: they run one at a time (a catch-up must not open N terminals or N commands at once).
    @ObservationIgnored private var automaticQueue: [(id: String, entry: UUID?)] = []
    @ObservationIgnored private var drainingAutomatic = false
    /// Tests: stands in for `run(id, automatic: true)`.
    @ObservationIgnored var automaticRunner: ((String) async -> Void)?
    /// Tests: substitute a launcher without starting an app or command.
    @ObservationIgnored var fixtureRun: ((Reminder) async -> String?)?
    @ObservationIgnored var fixtureLaunch: ((Reminder) async -> (error: String?, timedOut: Bool))?
    /// Tests: the time for the schedule, and what `notify` said (a test never opens a pop-up).
    @ObservationIgnored var date: () -> Date = Date.init
    @ObservationIgnored private(set) var fixtureNotes: [String] = []
    /// Tests: with `fixtureRun`, commands really run, with this home folder and their output beside the reminders file.
    @ObservationIgnored var fixtureHome: String?
    /// Renders and tests: Settings › Agents › Allow automatic runs.
    @ObservationIgnored var fixtureAllowsAutomaticRuns = false
    /// Renders and tests: Settings › Phone.
    @ObservationIgnored var fixturePhone = LaunchSettings()
    /// Renders and tests: Settings › Pop-ups › Show.
    @ObservationIgnored var fixturePopupPrefs = PopupPrefs()
    /// Watches the reminders folder: the CLI's atomic writes (rename) are read at once, not on the next tick.
    @ObservationIgnored private var folderWatch: DispatchSourceFileSystemObject?
    /// The last failed launch per reminder id (fixtures set one for the renders).
    var failures: [String: LaunchFailure] = [:] {
        didSet { if clock != nil { DispatchQueue.main.async { AlertPanels.shared.refit() } } }  // after SwiftUI has the new text
    }
    private(set) var pausedUntil: Date?
    /// `reminders.json` was left alone (a newer version, a read error) or a save failed (`ReminderStore.failure`, kept until
    /// the app restarts): every change is refused, so nothing is shown as saved that isn't; the main window and the popover
    /// show it in a banner.
    private(set) var fileProblem: String?
    @ObservationIgnored private var modified: Date?
    @ObservationIgnored private var clock: Timer?
    @ObservationIgnored private var fire: Timer?
    @ObservationIgnored private var lastPrune = Date.distantPast
    @ObservationIgnored private var lastCleanUp = Date.distantPast
    @ObservationIgnored private var markedInterrupted = false
    @ObservationIgnored private var shownFailure: String?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    /// Settings › Phone's secrets: the login keychain in the app only; memory in the demo, renders and tests.
    /// The access token belongs to the server it was typed for: another server neither shows nor gets it.
    var ntfyToken: String {
        get { token(for: phoneSettings) }
        set {
            guard newValue != ntfyToken else { return }
            storedToken = (newValue, phoneSettings.ntfyServer)
            guard mode == .app else { return }
            // The server last: after a failed keychain write the old token still belongs to the old server.
            if Keychain.set(Keychain.ntfyTokenService, newValue) { UserDefaults.standard.set(storedToken.server, forKey: DefaultsKey.ntfyTokenServer) }
        }
    }
    private var storedToken = (token: "", server: "")
    private func token(for settings: LaunchSettings) -> String { storedToken.server == settings.ntfyServer ? storedToken.token : "" }
    var ntfyFallbackURL = "" { didSet { if mode == .app { Keychain.set(Keychain.ntfyFallbackService, ntfyFallbackURL) } } }

    init(file: ReminderStore, mode: Mode) {
        self.file = file
        self.mode = mode
        history = NoticeHistory(url: mode == .fixture ? nil : ReminderNotices.historyURL(beside: file.url))
        if mode == .app {
            historyDays = ReminderNotices.days(from: UserDefaults.standard.object(forKey: DefaultsKey.historyDays))
            pausedUntil = UserDefaults.standard.object(forKey: DefaultsKey.pausedUntil) as? Date
            showCount = UserDefaults.standard.object(forKey: DefaultsKey.showCount) as? Bool ?? true
            // Saved before the server was kept with it: it is the current server's.
            let server = UserDefaults.standard.string(forKey: DefaultsKey.ntfyTokenServer) ?? phoneSettings.ntfyServer
            storedToken = (Keychain.get(Keychain.ntfyTokenService), server)
            UserDefaults.standard.set(server, forKey: DefaultsKey.ntfyTokenServer)
            ntfyFallbackURL = Keychain.get(Keychain.ntfyFallbackService)
        }
        load()
        undoManager.isReady = { [weak self] in
            guard let self, self.file.attempt({ _ in }) == nil else { return true }
            MainActor.assumeIsolated {
                self.fileProblem = self.fileProblem ?? self.file.failure
                if self.file.isBusy { self.notify(Self.busyTitle, Self.busyText) }
            }
            return false
        }
    }

    /// The main thread waits this long for a command that holds the reminders file.
    static let patience: TimeInterval = 0.5

    /// The running app: the real file, or `AGENT_REMINDERS_DEMO=1` with the fixtures in a scratch `AGENT_REMINDERS_STORE` (memory only when
    /// it is not set, so the demo never touches the real reminders).
    static func launch() -> Store {
        let env = ProcessInfo.processInfo.environment
        guard env["AGENT_REMINDERS_DEMO"] == "1" else { return Store(file: ReminderStore(url: ReminderStore.defaultURL, patience: patience), mode: .app) }
        let scratch = env["AGENT_REMINDERS_STORE"].map { !$0.isEmpty } ?? false
        let store = Store(file: ReminderStore(url: scratch ? ReminderStore.defaultURL : nil, patience: patience), mode: .demo)
        store.seedDemo(now: Date())
        return store
    }

    /// The demo's reminders, only into an empty file: the path can be one with somebody's own reminders.
    func seedDemo(now: Date) {
        guard reminders.isEmpty, !file.isBusy else { return }
        change(nil) { if $0.isEmpty { $0 = Fixtures.reminders(now: now) } }
        failures = Fixtures.failures
    }

    /// After launch: the folder watch, the 30 s tick, wake and activation re-read the file and re-check the clock (MBX-19).
    func start() {
        guard mode != .fixture else { return }
        startHistory(at: Date())
        let timer = Timer(timeInterval: 30, repeats: true) { _ in MainActor.assumeIsolated { self.tick() } }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
        watchFolder()
        let workspace = NSWorkspace.shared.notificationCenter
        observers = [(workspace, workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.tick() }
        }), (NotificationCenter.default, NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.tick() }
        })]
        tick()
    }

    /// `reminders.json`'s folder: any change there re-reads the file when its date changed (`tick`). O_EVTONLY never blocks
    /// the folder; the source lives as long as the app.
    private func watchFolder() {
        guard let dir = file.url?.deletingLastPathComponent() else { return }
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tick() } }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        folderWatch = source
    }

    // MARK: Derived

    func reminder(_ id: String) -> Reminder? { reminders.first { $0.id == id } }

    func canCopyForAgent(_ id: String) -> Bool {
        reminder(id) != nil && CopyForAgent.accepts(id)
    }

    func copyForAgent(_ id: String, feedback: CopyFeedback = .menu) {
        guard let r = reminder(id), let binary = Bundle.main.executablePath,
              let prompt = CopyForAgent.prompt(r, now: now, binary: binary) else { return }
        if let writeCopiedPrompt {
            writeCopiedPrompt(prompt)
        } else if mode != .fixture || clipboard != nil {
            let copied = clipboard?(prompt) ?? {
                NSPasteboard.general.clearContents()
                return NSPasteboard.general.setString(prompt, forType: .string)
            }()
            guard copied else {
                (copiedForAgent, copyFeedback) = (nil, nil)
                return notify("Nothing Was Copied", "Another program is using the clipboard. Try again in a moment.")
            }
            history.step(ReminderNotices.id(r), NoticeStep(what: .acted, who: .you, code: "copied"))
        }
        (copiedForAgent, copyFeedback) = (id, feedback)
        if mode != .fixture, let app = NSApp {
            NSAccessibility.post(element: app, notification: .announcementRequested,
                                 userInfo: [.announcement: "Copied", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
        copyReset?.cancel()
        copyReset = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.copiedForAgent = nil
            self?.copyFeedback = nil
        }
    }

    /// Due now, oldest first: the panels' order.
    var due: [Reminder] {
        reminders.filter { $0.state(now: now) == .due }.sorted { $0.fireAt < $1.fireAt }
    }

    /// Scheduled and not due yet (upcoming and snoozed), soonest first.
    var upcoming: [Reminder] {
        reminders.filter { $0.status == .scheduled && $0.state(now: now) != .due }.sorted { $0.fireAt < $1.fireAt }
    }

    var isPaused: Bool { pausedUntil.map { $0 > now } ?? false }

    /// Due ones with a panel: not while they run automatically, nor once an agent marked this fire seen, nor when Settings ›
    /// Pop-ups › Show turns their pop-up off (one that did not run automatically still shows; a failed run always does).
    var panelDue: [Reminder] {
        due.filter { wantsPanel($0, prefs: popupPrefs) }
    }

    private func wantsPanel(_ r: Reminder, prefs: PopupPrefs) -> Bool {
        let automatic = r.handling(lateness: r.lateness ?? now.timeIntervalSince(r.fireAt), allowed: allowsAutomaticRuns) == .run
        return !runningAutomatically.contains(r.id) &&
            (failures[r.id] != nil || (!r.seenThisFire && (prefs.shows(.due, for: r) || automatic || lateNote(r) != nil)))
    }

    /// Settings › Pop-ups › Show; fixtures' own in renders and tests.
    var popupPrefs: PopupPrefs {
        get { mode == .app ? PopupPrefs(raw: UserDefaults.standard.object(forKey: DefaultsKey.popupShow)) : fixturePopupPrefs }
        set {
            guard mode == .app else { return fixturePopupPrefs = newValue }
            UserDefaults.standard.set(newValue.values, forKey: DefaultsKey.popupShow)
            sync()
        }
    }

    /// Settings › Agents › Allow automatic runs: only the app's Settings writes it (the CLI reads it to warn).
    var allowsAutomaticRuns: Bool {
        mode == .app ? LaunchSettings.saved().allowAutomaticRuns : fixtureAllowsAutomaticRuns
    }

    /// The panel's and the row's line about how it was handled: how late and which rule, and an automatic run that did not
    /// happen because Allow automatic runs is off. nil = nothing to say.
    func lateNote(_ r: Reminder) -> String? {
        var parts: [String] = []
        if let lateness = r.lateness, let rule = r.lateRule(lateness: lateness) {
            parts.append("Late by \(When.firesIn(Date(timeIntervalSinceReferenceDate: lateness), now: Date(timeIntervalSinceReferenceDate: 0))) · rule: \(rule.summary)")
        }
        if r.status == .scheduled, r.runsAutomatically(under: r.appliedRule), !allowsAutomaticRuns {
            parts.append(parts.isEmpty ? "Set to run automatically — automatic runs are off (Settings)" : "automatic runs are off (Settings)")
        }
        if r.status == .scheduled, r.runsAutomatically(under: r.appliedRule), allowsAutomaticRuns, waitsForClick(r) {
            parts.append("Not run automatically: VS Code only fills in the prompt, so it waits for your click")
        }
        if r.status == .scheduled, r.handling(lateness: r.lateness ?? now.timeIntervalSince(r.fireAt), allowed: allowsAutomaticRuns) == .run,
           record.blockedByDoubt(r) {
            parts.append("Not run automatically: it may have run already")
        }
        if r.status == .scheduled, skippedAutomatic.contains(r.id) {
            parts.append("Not run automatically: too many were missed at once")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The last command run's log, when it is still there (fixtures: always).
    func outputLog(_ r: Reminder) -> URL? {
        guard let url = r.lastLogName.map({ AgentLauncher.runsDir.appendingPathComponent($0) }) else { return nil }
        return mode == .fixture || FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The status item's accessibility label (no tooltip: the macOS 27 sticky-tooltip bug).
    var menuBarLabel: String {
        let count = due.count
        let state = count > 0 ? "\(count) reminder\(count == 1 ? "" : "s") due"
            : upcoming.first.map { "next reminder \(Remind.label($0.fireAt, now: now))" } ?? "no reminders"
        return "Agent Reminders, \(state)" + (isPaused ? ", alerts paused" : "")
    }

    // MARK: File and clock

    private func load() {
        let old = reminders
        let loaded = file.load()
        guard !file.isBusy else { return }  // the next tick reads it
        reminders = loaded.reminders
        record = loaded.runs
        if !old.isEmpty, file.failure == nil, !file.repaired {
            let current = Set(reminders.map(\.id))
            deletedHistoryReminders.formUnion(old.lazy.map(\.id).filter { !current.contains($0) })
            deletedHistoryReminders.subtract(current)
        }
        // The CLI's marks (seen, done, dismissed by an agent): a small pop-up, or the open pop-up says so and goes.
        if clock != nil {
            for (id, mark) in Reminder.agentMarks(from: old, to: reminders, now: Date()) { AlertPanels.shared.showMark(id, mark, store: self) }
        }
        modified = file.modified
        fileProblem = fileProblem ?? file.failure
        if fileProblem != nil { undoManager.removeAllActions() }
    }

    /// Check only metadata while the history is open. Reload the reminders first so the live actions see a CLI edit.
    func refreshHistory() {
        refreshHistoryReminders()
        if history.changedOnDisk() { historyFeed.reload() }
    }

    func refreshHistoryReminders() {
        if fileDate() != modified { tick() }
    }

    func revealHistory() {
        selection = []
        if mode == .app { UserDefaults.standard.set(MainFilter.history.rawValue, forKey: DefaultsKey.mainFilter) }
        historyOpens += 1
    }

    private func fileDate() -> Date? {
        file.url.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
    }

    /// The tick, wake, activation and the popover opening: re-read the file when it changed (the CLI writes it), prune daily.
    func tick() {
        if file.url != nil, fileDate() != modified { load() }
        if mode == .app { markInterrupted() }
        if mode != .fixture, Date().timeIntervalSince(lastHistoryTrim) >= 86_400 { trimHistory(at: Date()) }
        if mode == .app, Date().timeIntervalSince(lastPrune) > 86_400 {
            lastPrune = Date()
            change(nil) { Reminder.prune(&$0, now: Date()) }
        }
        // Old prompts and output go also when nothing runs for weeks.
        if mode == .app || fixtureHome != nil, date().timeIntervalSince(lastCleanUp) > 86_400 {
            lastCleanUp = date()
            DispatchQueue.global(qos: .utility).async { [runsDir] in AgentLauncher.removeOldRuns(in: runsDir) }
        }
        sync()
        if mode == .app { UsageData.sendIfDue(installDate: SupportPrompt.installDate, settings: usageSettings()) }
    }

    /// Settings snapshot for the daily usage report: booleans, enums and buckets only. Never a command, the ntfy server or
    /// topic, a folder, or anything of a reminder (title, prompt, id, session).
    func usageSettings(launch s: LaunchSettings = .saved()) -> [String: String] {
        let d = UserDefaults.standard
        let styles = PopupCase.saved
        return [
            "launcher": s.launcher.rawValue,
            "customCommand": String(!s.customCommand.isEmpty),
            "claudeCommand": String(!s.claudeCommand.isEmpty),
            "codexCommand": String(!s.codexCommand.isEmpty),
            "closeInstruction": String(!s.closeInstruction.isEmpty),
            "reuseGhostex": String(s.reuseRunningGhostex),
            "automaticRuns": String(s.allowAutomaticRuns),
            "autoFocus": s.autoFocus.rawValue,
            "clickFocus": s.clickFocus.rawValue,
            "phonePush": String(s.phoneReady),
            "phoneSelfHosted": String(s.phoneReady && s.ntfyServer != LaunchSettings.defaultNtfyServer),
            "defaultSnooze": defaultSnooze.rawValue,
            "playSound": String(d.object(forKey: DefaultsKey.playSound) as? Bool ?? true),
            "showCount": String(showCount),
            "styleDue": PopupCase.due.style(in: styles).rawValue,
            "styleReturned": PopupCase.returned.style(in: styles).rawValue,
            "styleRan": PopupCase.ranAutomatically.style(in: styles).rawValue,
            "groupRows": GroupRows.saved.rawValue,
            "scheduled": UsageData.bucket(reminders.filter { $0.status == .scheduled }.count),
            "launchAtLogin": String(SMAppService.mainApp.status == .enabled),
            "popupDue": String(popupPrefs.all(.due)),
            "popupRan": String(popupPrefs.all(.ran)),
            "popupMarks": String(popupPrefs.all(.marks)),
            "popupOverrides": UsageData.bucket(popupPrefs.values.keys.filter { $0.contains(".") }.count),  // per-agent ones
            "mainFilter": MainFilter.usageValue(d.string(forKey: DefaultsKey.mainFilter)),
            "mainGroup": d.string(forKey: DefaultsKey.mainGroup).flatMap(MainGroup.init(rawValue:))?.rawValue ?? "default",
        ]
    }

    /// The bug report's "app and Mac details" lines (after the version line): on/off and the launcher's name only.
    func feedbackDiagnostics() -> [String] {
        let s = LaunchSettings.saved()
        return ["Launcher: \(s.launcher.rawValue)", "Automatic runs: \(s.allowAutomaticRuns ? "on" : "off")",
                "Phone push: \(s.phoneReady ? "on" : "off")"]
    }

    /// After every change and tick: the clock, the panels (none while paused), and the timer for the next fire.
    private func sync() {
        now = date()
        guard clock != nil else { return }  // fixtures, and before `start`: no panels or timers
        if let name = file.repairedName {
            file.repaired = false
            AlertPanels.shared.showNote(title: "Reminders File Was Unreadable",
                                        text: "Agent Reminders moved it to \(name) beside it and started with an empty list.", store: self)
        }
        if let lost = file.lostRuns {
            file.lostRuns = nil
            notify("List of Runs Was Lost", lost)
        }
        // A file left alone (a newer version, a read error) or a failed save: shown once, never repaired.
        if let failure = fileProblem, failure != shownFailure {
            shownFailure = failure
            AlertPanels.shared.showNote(title: "Reminders File Problem", text: failure + ".", store: self)
        }
        handleDue()
        showInterrupted()
        let due = due
        let kept = failures.filter { id, failure in
            if let dueAt = failure.closedDue {
                return reminder(id).map { $0.canRunFromHistory && ReminderNotices.sameTime($0.dueAt, dueAt) } ?? false
            }
            return due.contains { $0.id == id }
        }
        if kept != failures { failures = kept }
        let skipped = skippedAutomatic.filter { id in due.contains { $0.id == id } }
        if skipped != skippedAutomatic { skippedAutomatic = skipped }
        let prefs = popupPrefs
        let panels = due.filter { wantsPanel($0, prefs: prefs) }
        recordHeldNotices(due, panels: panels)
        AlertPanels.shared.sync(isPaused ? [] : panels, store: self)
        fire?.invalidate()
        // A repeat still open moves on at its next slot (`handleDue`).
        let rolls = reminders.filter { $0.status == .scheduled }.compactMap { r in r.repeating?.next(after: r.dueAt, now: r.fireAt) }
        let next = (reminders.filter { $0.status == .scheduled }.map(\.fireAt) + rolls + [pausedUntil].compactMap { $0 }).filter { $0 > now }.min()
        if let next {
            let timer = Timer(fire: next.addingTimeInterval(0.5), interval: 0, repeats: false) { _ in MainActor.assumeIsolated { self.sync() } }
            timer.tolerance = 1
            RunLoop.main.add(timer, forMode: .common)
            fire = timer
        }
    }

    /// VS Code only fills in the prompt, never sends it: a session reminder there is never run automatically.
    private func waitsForClick(_ r: Reminder) -> Bool {
        (r.action == .resume || r.action == .new) && mode == .app && LaunchSettings.saved().launcher == .vscode
    }

    /// Catch-up and late rules: each due fire is handled once, the first time the app sees it (on time, at launch, on wake,
    /// on the tick): marked, then expired by a rule, run automatically, or left to its panel. Alerts paused: it still runs.
    func handleDue() {
        let at = now, allowed = allowsAutomaticRuns
        // While one runs or waits for its turn, its next time (a repeat, a snooze, an edit) waits too.
        let leftAlone: (Reminder) -> Bool = { [launching, runningAutomatically] r in
            launching.contains(r.id) || runningAutomatically.contains(r.id)
        }
        let isPending: (Reminder) -> Bool = { !leftAlone($0) && ($0.needsHandling(now: at) || $0.needsRoll(now: at)) }
        guard mode == .app || fixtureRun != nil || fixtureLaunch != nil, fileProblem == nil, reminders.contains(where: isPending) else { return }
        var pending: [Reminder] = [], runs: [String] = [], skipped: [String] = []
        var queued: [String: UUID] = [:], interrupted: Set<String> = []
        let saved = change(nil, resync: false, by: .clock) { list in
            pending = list.filter(isPending)
            interrupted = Set(pending.filter { record.interruption(of: $0) != nil }.map(\.id))
            (runs, skipped) = Reminder.handleDue(&list, now: at, allowed: allowed, except: leftAlone, runs: record)
            for r in list where runs.contains(r.id) {
                if waitsForClick(r) { runs.removeAll { $0 == r.id } }
                else { queued[r.id] = record.begin(r, by: .app, result: .waiting, at: at) }
            }
        }
        guard saved else { return }
        var cutOff: [String] = []
        pending.removeAll { old in reminder(old.id).map { ReminderNotices.Fire($0) == ReminderNotices.Fire(old) && $0.handledAt == old.handledAt } ?? true }  // only its series ended
        for old in pending {
            if failures[old.id] != nil { failures[old.id] = nil }  // a new fire: not its failure
            if interrupted.contains(old.id), let r = reminder(old.id), !ReminderNotices.sameTime(r.dueAt, old.dueAt) {
                cutOff.append(old.title)
            }
        }
        skippedAutomatic.subtract(pending.map(\.id))
        skippedAutomatic.formUnion(skipped)
        runIDs.merge(queued) { _, new in new }
        queueAutomatic(runs)
        // An automatic run pushes its result instead (`finishAutomatic`).
        for old in pending where !runs.contains(old.id) {
            if let r = reminder(old.id), r.handledAt == at { push(r, r.status == .expired ? .expired : .due) }
        }
        if !cutOff.isEmpty {
            notify(cutOff.count == 1 ? "An Earlier Run Was Interrupted" : "Earlier Runs Were Interrupted",
                   "Agent Reminders closed before \(cutOff.count == 1 ? "it" : "they") ended. The next time has come: \(cutOff.joined(separator: ", "))")
        }
    }

    /// At the start: the runs that were waiting or running when the app ended. They never run again by themselves, for
    /// nobody knows how far they came; their pop-up says so, and a click runs them.
    func markInterrupted() {
        guard !markedInterrupted else { return }
        var cut: [ReminderNotices.Change] = []
        let saved = change(nil, resync: false, by: .clock) { list in
            let active = Set(runIDs.values)
            for run in record.runs where run.result == .waiting && !active.contains(run.id) {
                let current = list.first { $0.id == run.reminder }
                if current.map({ record.isWaiting(run.id, for: $0) }) != true { record.end(run.id, nil) }
            }
            let ended = record.cutOff(except: active)
            let at = date()
            cut = list.compactMap { r in
                guard r.status == .scheduled, ended.contains(where: { run in
                    record.root(run.reminder) == record.root(r.id) && run.due.map { ReminderNotices.sameTime($0, r.dueAt) } == true
                }), let result = record.interruption(of: r) else { return nil }
                return .init(r, NoticeStep(at: at, what: .runFailed, who: .rule, code: result.rawValue), startsEntry: true)
            }
            record.prune(list, now: at)
        }
        guard saved else { return }  // a busy file: the next tick
        markedInterrupted = true
        history.record(cut)
    }

    func showInterrupted() {
        for r in reminders where r.state(now: now) == .due && failures[r.id] == nil && !launching.contains(r.id) {
            guard let result = record.interruption(of: r) else { continue }
            failures[r.id] = LaunchFailure(message: result == .missed ? "Agent Reminders closed before this could run" : "Agent Reminders closed before the result was known", automatic: r.auto)
        }
    }

    /// Runs these automatically, one at a time, after any already waiting. No panel while they wait or run.
    func queueAutomatic(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        runningAutomatically.formUnion(ids)
        automaticQueue += ids.map { ($0, runIDs[$0]) }
        guard !drainingAutomatic else { return }
        drainingAutomatic = true
        Task {
            while !automaticQueue.isEmpty {
                let (id, entry) = automaticQueue.removeFirst()
                if let automaticRunner { await automaticRunner(id) }
                else if await takeTurn(id, entry: entry) { _ = await run(id, automatic: true)?.value }
            }
            drainingAutomatic = false
        }
    }

    /// A waiting run's turn has come: decided again, on the newest record. Meanwhile the switch can be off, a late rule can apply,
    /// an agent can have changed it, and the clock can have been set back. true = it runs now.
    private func takeTurn(_ id: String, entry: UUID?) async -> Bool {
        var yielded: Reminder?, started: UUID?
        let saved = await changeWhenFree(by: .clock) { list in
            (yielded, started) = (nil, nil)
            guard let waiting = runIDs[id], waiting == entry,
                  record.runs.contains(where: { $0.id == waiting && $0.result == .waiting }) else { return }
            defer { if started != waiting { record.end(waiting, nil) } }
            now = date()
            guard let i = list.firstIndex(where: { $0.id == id }), record.isWaiting(waiting, for: list[i]), !launching.contains(id) else { return }
            guard list[i].state(now: now) == .due else {  // the clock was set back: its time comes again
                list[i].handledAt = nil
                return
            }
            // It waited past its next time: one run for both.
            if list[i].needsRoll(now: now) { list[i].roll(now: now, calendar: .current, runs: record) }
            let handling = list[i].handling(lateness: now.timeIntervalSince(list[i].fireAt), allowed: allowsAutomaticRuns)
            list[i].handledAt = now
            if handling == .run, !waitsForClick(list[i]), !record.blocks(list[i], except: waiting) {
                if record.isWaiting(waiting, for: list[i]) {
                    record.end(waiting, .started)
                    started = waiting
                } else {
                    started = record.begin(list[i], by: .app, result: .started, at: now)
                }
                return
            }
            if handling == .expire, case .success(let expired) = list[i].closed(.expired, by: "rule", now: now) { list[i] = expired }
            yielded = list[i]
        }
        if saved, let started {
            runIDs[id] = started
            return true
        }
        if !launching.contains(id), runIDs[id] == entry {
            runIDs[id] = nil
            finishAutomatic(id)
        }
        if saved, let yielded { push(yielded, yielded.status == .expired ? .expired : .due) }
        return false
    }

    /// It runs by itself as soon as the run before it has ended.
    func isWaitingForItsTurn(_ id: String) -> Bool {
        guard runningAutomatically.contains(id), let r = reminder(id), let entry = runIDs[id] else { return false }
        return record.isWaiting(entry, for: r)
    }

    /// A run's turn and its result are not lost because a command holds the file just now.
    private func changeWhenFree(by origin: ReminderNotices.Origin, _ body: (inout [Reminder]) -> Void) async -> Bool {
        while !change(nil, resync: false, by: origin, body) {
            guard file.isBusy, fileProblem == nil else { return false }
            try? await Task.sleep(for: .seconds(1))
        }
        return true
    }

    private func discardRun(_ id: UUID, waitingOnly: Bool = false, notice: Reminder? = nil) {
        let discard: (inout [Reminder]) -> Void = { [self] list in
            if !waitingOnly || record.runs.contains(where: { $0.id == id && $0.result == .waiting }) { record.end(id, nil) }
            if let notice, let i = list.firstIndex(where: { sameRunTarget($0, as: notice, historyDue: nil) }) {
                settle(&list[i])
            }
        }
        if !change(nil, resync: false, discard), file.isBusy { Task { _ = await changeWhenFree(by: .app, discard) } }
    }

    /// Something a quit would cut off.
    var isRunning: Bool { !launching.isEmpty || !runningAutomatically.isEmpty }

    /// What a quit, also one for an update, should ask first; nil = nothing would be lost.
    var quitWarning: (title: String, text: String)? {
        let unsaved = "The reminder in the editor has changes that are not saved."
        guard isRunning else { return hasUnsavedEditor ? ("Quit Without Saving?", unsaved) : nil }
        let titles = reminders.filter { launching.contains($0.id) || runningAutomatically.contains($0.id) }.map { "“\($0.title)”" }
        return ("Quit While a Reminder Runs?", (titles.isEmpty ? "" : "Not finished: \(titles.joined(separator: ", ")). ")
                + "Quitting stops a running command and loses its result, and what still waits for its turn will not run by itself."
                + (hasUnsavedEditor ? " " + unsaved : ""))
    }

    /// The app ends, and its commands with it: nothing would stop them after 10 minutes or write down their result.
    func stopCommands() {
        guard !commands.isEmpty else { return }
        CommandRunner.endAll(closing: mode == .app)
        let cut = commands
        commands = [:]
        let stopped = cut.keys.compactMap { runIDs.removeValue(forKey: $0) }
        change(nil, resync: false, by: .clock) { _ in
            for id in stopped { record.end(id, .unknown) }
        }
        for (notice, automatic) in cut.values where reminder(notice.id) != nil {
            let step = NoticeStep(at: date(), what: .runFailed, who: automatic ? .rule : .you, code: RunRecord.Result.unknown.rawValue)
            history.record([.init(notice, step, startsEntry: automatic)], synchronously: true)
        }
    }

    /// A failed click at its time keeps its panel without starting an automatic run for the same fire.
    private func settle(_ r: inout Reminder) {
        if r.needsHandling(now: date()) { r.handledAt = r.fireAt }  // its repeat still goes on: a new time is not handled
    }

    /// Before a run by hand starts, save its entry so a quit cannot make this fire start again by itself.
    private func markStarted(_ notice: Reminder) -> Bool {
        var marked = false, started: UUID?
        let saved = change(nil, resync: false, by: .clock) { list in
            marked = false
            guard list.contains(where: { sameRunTarget($0, as: notice, historyDue: nil) && $0.status == notice.status }) else { return }
            if let waiting = runIDs[notice.id], record.runs.contains(where: { $0.id == waiting && $0.result == .waiting }) {
                guard !record.isWaiting(waiting, for: notice) else { return }
                record.end(waiting, nil)
            }
            started = record.begin(notice, by: .user, result: .started, at: date())
            marked = true
        }
        if saved, marked {
            automaticQueue.removeAll { $0.id == notice.id }
            runningAutomatically.remove(notice.id)
            runIDs[notice.id] = started
        }
        if saved, !marked { refused(notice) }  // a command has just changed it
        if !saved, file.isBusy { notify(Self.busyTitle, Self.busyText) }  // else the banner has the file's problem
        return saved && marked
    }

    /// An automatic run ended: its panel comes back on a failure; a success shows "Ran automatically". Either goes to the
    /// phone too when the reminder is set to send. `changed`: the reminder is not what ran any more (`earlierRunEnded`).
    private func finishAutomatic(_ id: String, ran: Bool = false, changed: Bool = false, notice: Reminder? = nil) {
        let wasAutomatic = runningAutomatically.remove(id) != nil
        if !launching.contains(id), let unused = runIDs.removeValue(forKey: id) {
            discardRun(unused, notice: notice)
        }
        guard wasAutomatic else { return }
        if changed, var notice {
            notice.push = reminder(id)?.push  // the user can have turned it off since
            push(notice, ran ? .ran : .failed)
        }
        if ran, !changed, !isPaused, mode != .fixture, let r = reminder(id), popupPrefs.shows(.ran, for: r) { AlertPanels.shared.showRan(id, store: self, notice: notice ?? r) }
        if !changed, let r = reminder(id), ran || failures[id] != nil { push(r, ran ? .ran : .failed, notice: notice) }
        sync()
    }

    // MARK: Notification history

    func recordUpdateNotice(_ version: String, event: UpdateNotice.Event, at date: Date = Date()) {
        let entry = NoticeEntry(id: NoticeHistory.id(from: "update@\(version)"), kind: "update",
                                title: "Version \(version) is ready", refs: ["version": version])
        switch event {
        case .shown: history.present(entry, code: "updateShown", at: date)
        case .later(let until):
            history.step(entry.id, NoticeStep(at: date, what: .snoozed, who: .you, code: "updateLater", until: until))
        case .closed: history.step(entry.id, NoticeStep(at: date, what: .closed, who: .you, code: "updateClosed"))
        case .openedWhatsNew: history.step(entry.id, NoticeStep(at: date, what: .acted, who: .you, code: "updateOpened"))
        }
    }

    private func trimHistory(at date: Date) {
        do {
            try history.trim(days: historyDays, now: date)
            lastHistoryTrim = date
        } catch { Self.log.error("could not trim the notification history: \(error.localizedDescription, privacy: .public)") }
    }

    func countOlderHistory(days: Int, at date: Date = Date()) -> Int? {
        history.count(olderThanDays: days, now: date)
    }

    func setHistoryDays(_ days: Int, at date: Date = Date()) -> String? {
        let days = ReminderNotices.days(from: days)
        if days < historyDays {
            do { try history.trim(days: days, now: date) }
            catch { return "Could not trim the notification history. \(error.localizedDescription)" }
        }
        historyDays = days
        if mode == .app { UserDefaults.standard.set(days, forKey: DefaultsKey.historyDays) }
        return nil
    }

    func startHistory(at date: Date) {
        trimHistory(at: date)
        let current = reminders.filter { $0.state(now: date) == .due }
        let fires = Dictionary(current.map { (ReminderNotices.id($0), $0) }, uniquingKeysWith: { first, _ in first })
        for entry in history.loadNow().entries {
            guard let r = fires[entry.id], let code = entry.outcomeStep?.code,
                  entry.outcomeStep?.what == .notShown, code == "paused" || code == "off",
                  entry.outcomeStep?.at ?? .distantPast >= r.fireAt else { continue }
            heldNotices[ReminderNotices.Fire(r)] = code
        }
        let ids = Set(fires.keys)
        history.interruptOpen(where: { entry in
            // The kit also accepts snoozed entries. Here only actual cards are interrupted.
            guard ids.contains(entry.id) else { return false }
            let last = entry.steps.last { $0.what != .phoneSent && $0.what != .phoneFailed && $0.what != .joined }
            return last?.what == .shown || last?.what == .shownAgain
        }, now: date)
    }

    func recordHeldNotices(_ due: [Reminder], panels: [Reminder]) {
        let active = Set(due.map(ReminderNotices.Fire.init))
        heldNotices = heldNotices.filter { active.contains($0.key) }
        let wouldShow = Set(panels.map(\.id))
        for r in due {
            guard let code = ReminderNotices.heldCode(paused: isPaused, wouldShow: wouldShow.contains(r.id),
                                                     running: runningAutomatically.contains(r.id),
                                                     seen: r.seenThisFire && failures[r.id] == nil),
                  heldNotices.updateValue(code, forKey: ReminderNotices.Fire(r)) != code else { continue }
            history.record([.init(r, NoticeStep(at: now, what: .notShown, who: .app, code: code), startsEntry: true)])
        }
    }

    func presentReminderNotice(_ r: Reminder) {
        heldNotices.removeValue(forKey: ReminderNotices.Fire(r))
        let code = ReminderNotices.shownCode(r, failed: failures[r.id] != nil, now: now)
        if code == "failed" {
            // The kit preserves failure as the outcome when its error card is shown with this step.
            history.record([.init(r, NoticeStep(at: now, what: .shown, who: .app, code: code), startsEntry: true)])
        } else {
            history.present(ReminderNotices.entry(r), code: code, at: now)
        }
    }

    // MARK: Phone (ntfy)

    /// Settings › Phone (and the rest of `LaunchSettings`); fixtures' own in the demo, renders and tests.
    var phoneSettings: LaunchSettings { mode == .app ? LaunchSettings.saved() : fixturePhone }

    func ntfyConfig(_ settings: LaunchSettings) -> NtfyConfig {
        NtfyConfig(server: settings.ntfyServer, topic: settings.ntfyTopic, token: token(for: settings), fallbackURL: ntfyFallbackURL)
    }

    /// Sends this reminder's event to the phone when it is set to send (its own flag only), not while
    /// alerts are paused. The app only: the demo, renders and tests never send.
    func push(_ r: Reminder, _ event: Ntfy.Event, notice: Reminder? = nil) {
        let settings = phoneSettings
        guard mode == .app, !isPaused, settings.pushes(r) else { return }
        let message = Ntfy.message(r, event), config = ntfyConfig(settings)
        UsageData.count("pushes")
        Self.log.info("phone push \(event.rawValue, privacy: .public) for \(r.id, privacy: .public): \(r.title, privacy: .private)")
        let id = ReminderNotices.id(notice ?? r)
        Task.detached { [history] in
            let sent = await Ntfy.send(message, config: config)
            // A fast phone response can arrive before the due panel finishes opening on the main actor.
            await MainActor.run { history.step(id, ReminderNotices.phoneResult(sent: sent)) }
        }
    }

    /// Settings › Phone › Send Test Notification. Nothing outside the app.
    func sendTestPush() async -> Bool {
        guard mode == .app else { return false }
        return await Ntfy.send(Ntfy.Message(title: "Agent Reminders", body: "Phone pushes work.", priority: 3, tags: ["white_check_mark"], flow: "test"),
                               config: ntfyConfig(phoneSettings))
    }

    // MARK: Changes (Undo: UND-1)

    /// Every change: under the file lock, then the panels follow. `undo` names the Undo item; nil = not undoable (a launch,
    /// the prune, the demo's fixtures). Undo puts back only the records this change touched, by id. false = nothing was saved.
    @discardableResult
    func change(_ undo: String?, resync: Bool = true, by origin: ReminderNotices.Origin = .app, deleting: Bool = false,
                _ body: (inout [Reminder]) -> Void) -> Bool {
        guard fileProblem == nil else { return false }
        var records: [String: Reminder?] = [:], expected: [String: Reminder?] = [:]
        var changes: [ReminderNotices.Change] = []
        var deleted: Set<String> = []
        var parents: [String: String] = [:]
        let oldRecord = record
        let saved = file.attempt { file in
            record = file.runs
            let before = file.reminders
            body(&file.reminders)
            parents = Reminder.followSeries(&file.reminders, now: date(), runs: record)  // a repeat closed: its next occurrence, in the same Undo
            for (child, parent) in parents { record.follow(child: child, parent: parent) }
            file.runs = record
            records = Reminder.changes(from: before, to: file.reminders)
            expected = Reminder.changes(from: file.reminders, to: before)
            for (id, current) in expected where current == nil { parents[id] = record.series[id] }
            changes = ReminderNotices.steps(from: before, to: file.reminders, by: origin, now: date())
            if deleting { deleted = Set(before.map(\.id)).subtracting(file.reminders.map(\.id)) }
            return file.reminders
        }
        guard let saved else {
            record = oldRecord
            fileProblem = fileProblem ?? file.failure
            if fileProblem != nil { undoManager.removeAllActions() }
            if undo != nil, file.isBusy { notify(Self.busyTitle, Self.busyText) }
            if resync { sync() }
            return false
        }
        reminders = saved
        modified = file.modified
        history.record(changes)
        let removed = removeHistory(deleted)
        deletedHistoryReminders.formUnion(deleted)
        if let undo, !records.isEmpty {
            registerUndo(records, expecting: expected, name: undo, deleting: deleted, restoring: removed, parents: parents)
        }
        if resync { sync() }
        return true
    }

    static let busyTitle = "Reminders File Is Busy"
    static let busyText = "An agent-reminders command is still using it, so nothing was changed. Try again in a moment."

    /// A note as a pop-up.
    func notify(_ title: String, _ text: String) {
        guard mode != .fixture else { return fixtureNotes.append("\(title): \(text)") }
        AlertPanels.shared.showNote(title: title, text: text, store: self)
    }

    private func removeHistory(_ ids: Set<String>) -> [NoticeEntry] {
        do { return try history.removeReminders(ids) }
        catch {
            Self.log.error("could not delete from the notification history: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// `expecting`: what the change left. One of them changed or deleted since then, by an agent mostly: nothing is undone.
    /// `parents`: the series links for children added or removed by the change.
    private func registerUndo(_ records: [String: Reminder?], expecting: [String: Reminder?], name: String, deleting: Set<String>, restoring: [NoticeEntry],
                              parents: [String: String]) {
        undoManager.registerUndo(withTarget: self) { store in
            guard store.fileProblem == nil else { return }
            // The next one of the series would go, and nobody knows yet whether it had its run.
            if store.undoManager.isUndoing, parents.keys.contains(where: { id in
                if case .some(.none) = records[id] { return store.running[id] != nil }
                return false
            }) {
                store.notify("Nothing Was Undone", "The next one of this series is still running. Try again when it has ended.")
                store.undoManager.mustPutBack = true
                return store.undoManager.registerUndo(withTarget: store) {
                    $0.registerUndo(records, expecting: expecting, name: name, deleting: deleting, restoring: restoring, parents: parents)
                }
            }
            var redo: [String: Reminder?] = [:], after: [String: Reminder?] = [:]
            var stale = false
            var changes: [ReminderNotices.Change] = []
            var removedIDs: Set<String> = []
            var restoredIDs: Set<String> = []
            let saved = store.file.attempt { file in
                let before = file.reminders
                stale = !Reminder.isUnchanged(before, since: expecting)
                guard !stale else { return file }
                redo = Reminder.swap(&file.reminders, to: records)
                let oldIDs = Set(before.map(\.id)), newIDs = Set(file.reminders.map(\.id))
                for (child, parent) in parents where newIDs.contains(child) && !oldIDs.contains(child) {
                    file.runs.follow(child: child, parent: parent)
                }
                let at = store.date()
                for i in file.reminders.indices {
                    var r = file.reminders[i]
                    guard case let old?? = records[r.id], r.status == .scheduled else { continue }
                    defer { file.reminders[i] = r }
                    let fire = ReminderNotices.Fire(r)
                    if let current = before.first(where: { $0.id == r.id }), ReminderNotices.Fire(current) != fire {
                        r.handledAt = old.handledAt
                        (r.seenAt, r.agentDoneAt, r.agentBy, r.agentNote) = (old.seenAt, old.agentDoneAt, old.agentBy, old.agentNote)
                    }
                    if let id = store.runIDs[r.id], file.runs.isWaiting(id, for: r) { continue }
                    let running = store.running[r.id].flatMap { ReminderNotices.Fire($0) == fire ? $0 : nil }
                    if running?.runsTheSame(as: r) == true { continue }
                    if before.contains(where: { $0.status == .scheduled && ReminderNotices.Fire($0) == fire && $0.runsTheSame(as: r) && $0.auto == r.auto }) { continue }
                    if running == nil, r.needsRoll(now: at) { r.roll(now: at, calendar: .current, runs: file.runs) }
                    guard r.needsHandling(now: at) else { continue }
                    let handling = r.handling(lateness: at.timeIntervalSince(r.fireAt), allowed: true)
                    if handling == .run || (handling == .panel && store.launching.contains(r.id)) { r.handledAt = at }
                }
                // A roll can bring an undone edit back to the same time. Redo still has to check that row.
                for id in redo.keys { after.updateValue(file.reminders.first { $0.id == id }, forKey: id) }
                changes = ReminderNotices.steps(from: before, to: file.reminders, by: .undo, now: Date())
                removedIDs = deleting.intersection(oldIDs.subtracting(newIDs))
                restoredIDs = deleting.intersection(newIDs.subtracting(oldIDs))
                return file
            }
            guard let saved else {
                store.fileProblem = store.file.failure
                if store.file.isBusy { store.notify(Self.busyTitle, Self.busyText) }
                store.sync()
                return
            }
            store.reminders = saved.reminders
            store.record = saved.runs
            store.modified = store.file.modified
            if stale {
                store.notify("Nothing Was Undone", "The reminder was changed or deleted after that, and the newer change stays.")
                for case let r? in expecting.values { store.refused(r) }
            } else {
                let removed = store.removeHistory(removedIDs)
                store.deletedHistoryReminders.formUnion(removedIDs)
                store.deletedHistoryReminders.subtract(restoredIDs)
                let restored = restoring.filter { $0.refs["reminder"].map(restoredIDs.contains) == true }
                do { try store.history.restore(restored) }
                catch { Self.log.error("could not restore the notification history: \(error.localizedDescription, privacy: .public)") }
                store.history.record(changes)
                // A restored reminder can have several past notices. Each returns with one Undo step.
                let changedIDs = Set(changes.map { $0.entry.id })
                for entry in restored where !changedIDs.contains(entry.id) {
                    store.history.step(entry.id, NoticeStep(what: .acted, who: .you, code: "undone"))
                }
                store.registerUndo(redo, expecting: after, name: name, deleting: deleting, restoring: removed, parents: parents)
            }
            store.sync()
        }
        undoManager.setActionName(name)
    }

    /// The history of a click that did nothing, for the reminder was not what the button showed any more.
    private func refused(_ r: Reminder) {
        history.step(ReminderNotices.id(r), NoticeStep(at: date(), what: .interrupted, who: .you, code: "refused"))
    }

    /// `op` on each of `ids`; a refusal (not due, closed already) leaves that one as it is.
    @discardableResult
    private func apply(_ ids: some Collection<String>, _ undo: String, dueAt: Date? = nil, _ op: (Reminder) -> Result<Reminder, Reminder.Refusal>) -> Bool {
        change(undo) { list in
            for i in list.indices where ids.contains(list[i].id) && dueAt.map({ ReminderNotices.sameTime($0, list[i].dueAt) }) ?? true {
                if case .success(let changed) = op(list[i]) { list[i] = changed }
            }
        }
    }

    func snooze(_ ids: some Collection<String>, _ option: Remind.Option, dueAt: Date? = nil) {
        let at = option.date(from: date())
        guard apply(ids, "Snooze", dueAt: dueAt, { $0.snoozed(until: at, now: date()) }) else { return }
        UsageData.count("snoozed")
    }

    /// The Snooze button's plain click: Settings › General › Default snooze (1 hour until set).
    var defaultSnooze: Remind.Option {
        UserDefaults.standard.string(forKey: DefaultsKey.defaultSnooze).flatMap(Remind.Option.init(rawValue:)) ?? .hour1
    }

    /// Mark as Done (`.done`) or Dismiss (`.dismissed`). false = nothing was saved.
    @discardableResult
    func close(_ ids: some Collection<String>, _ status: ReminderStatus, dueAt: Date? = nil) -> Bool {
        let failed = ids.contains { failures[$0] != nil }  // read first: apply() prunes the failures of reminders no longer due
        guard apply(ids, status == .done ? "Mark as Done" : "Dismiss", dueAt: dueAt, { $0.closed(status, by: "user", now: date()) }) else { return false }
        UsageData.count(status == .done ? "done" : "dismissed")
        // Done on a reminder whose launch failed counts but never arms the Ko-fi card (a stressful moment).
        if status == .done { countActed(automatic: failed) }
        return true
    }

    func reopen(_ ids: some Collection<String>, dueAt: Date? = nil) { apply(ids, "Reopen", dueAt: dueAt) { $0.reopened() } }

    func delete(_ ids: some Collection<String>) { change("Delete", deleting: true) { $0.removeAll { ids.contains($0.id) } } }

    func pause(until date: Date?) {
        pausedUntil = date
        if mode == .app { UserDefaults.standard.set(date, forKey: DefaultsKey.pausedUntil) }
        sync()
    }

    /// The main window shows this reminder: selected, its sidebar row chosen, scrolled to.
    func reveal(_ id: String) {
        selection = [id]
        revealed = id
        reveals += 1
    }

    /// The editor's Save for a new reminder (and Duplicate): a fresh id, created by the user; refused past 500 scheduled.
    /// Returns the new id, or nil when refused.
    @discardableResult
    func add(_ draft: Reminder) -> String? {
        guard fileProblem == nil, reminders.filter({ $0.status == .scheduled }).count < Reminder.maxScheduled else { return nil }
        var r = draft
        r.id = Reminder.newID(existing: Set(reminders.map(\.id)))
        r.createdAt = Date()
        r.createdBy = "user"
        r.status = .scheduled
        (r.snoozedUntil, r.closedAt, r.closedBy, r.launchedAt, r.launchedSessionID) = (nil, nil, "", nil, nil)
        (r.handledAt, r.lastRunAt, r.exitStatus) = (nil, nil, nil)  // Duplicate: the copy has not fired or run
        r.clearAgentMarks()
        let new = r
        guard change("New Reminder", { $0.append(new) }) else { return nil }
        UsageData.count("remindersCreated")
        return new.id
    }

    /// The editor's Save for an existing scheduled reminder (a new due time clears its snooze), on the newest record. `draft`:
    /// what the user changed, nil = everything. Returns why it was refused.
    func save(_ r: Reminder, draft: Reminder.Draft? = nil) -> String? {
        if let fileProblem { return fileProblem }
        var refusal: String?
        let saved = change("Edit Reminder") { list in
            guard let i = list.firstIndex(where: { $0.id == r.id }) else { return refusal = "The reminder is gone." }
            let edited = (draft?.merged(r, onto: list[i]) ?? .success(r.keepingRunState(of: list[i])))  // handled or run while the editor was open
                .flatMap { new in list[i].edited(now: date()) { $0 = new } }
            switch edited {
            case .success(let edited): list[i] = edited
            case .failure(let why): refusal = why.localizedDescription
            }
        }
        return saved ? refusal : fileProblem ?? Self.busyText
    }

    /// The reminder is still what a button or menu item showed when it was drawn; `runs`: what it would run is too. An agent can have
    /// changed it since, so the file is read first. false = the click must do nothing, which the history says.
    func isCurrent(_ shown: Reminder, runs: Bool = false) -> Bool {
        refreshHistoryReminders()
        guard fileDate() == modified else {  // not read: another command holds the file
            notify(Self.busyTitle, Self.busyText)
            return false
        }
        if let r = reminder(shown.id), r.status == shown.status, ReminderNotices.Fire(r) == ReminderNotices.Fire(shown),
           !runs || (r.runsTheSame(as: shown) && (r.title, r.notes) == (shown.title, shown.notes)) { return true }  // the prompt has title and notes
        refused(shown)
        return false
    }

    /// The Ko-fi prompt's value moment: reminders acted on (launched or done). An automatic run counts but never arms
    /// the prompt: it asks only after the user's own action.
    private func countActed(automatic: Bool = false) {
        guard mode == .app else { return }
        if !automatic { SupportPrompt.shared.acted() }
        UserDefaults.standard.set(UserDefaults.standard.integer(forKey: DefaultsKey.remindersActedOn) + 1, forKey: DefaultsKey.remindersActedOn)
    }

    // MARK: Launch (§6)

    /// Resume Session / Start Session / Run Command / Run Now, with a late rule's prompt or command in place. `startNew`:
    /// the failure's Start New Session (a new session with the same prompt, in the home folder when the folder is gone;
    /// never saved). `automatic`: the handling started it (no click). Success marks the reminder done by "launch"; failure
    /// keeps it and shows the error on its panel. Returns the launch in flight, whose value is its error (nil = launched);
    /// nil when it ended at once (`failures[id]` says why, if it failed). The editor's Run Now waits on it.
    @discardableResult
    func run(_ id: String, startNew: Bool = false, automatic: Bool = false, historyDue: String? = nil) -> Task<String?, Never>? {
        guard fileProblem == nil, let notice = reminder(id), !launching.contains(id),
              historyDue.map({ !automatic && $0 == String(ReminderNotices.seconds(notice.dueAt)) }) ?? true else {
            if automatic { finishAutomatic(id) }
            return nil
        }
        if !automatic, isWaitingForItsTurn(id) {
            notify("It Runs by Itself", "“\(notice.title)” waits for the run before it to end, and starts then.")
            return nil
        }
        func noStart() {
            if automatic { finishAutomatic(id) }
            else if runningAutomatically.remove(id) != nil {
                automaticQueue.removeAll { $0.id == id }
                if let waiting = runIDs.removeValue(forKey: id) { discardRun(waiting, waitingOnly: true) }
            }
        }
        let fromClosed = historyDue != nil && notice.canRunFromHistory
        // Snoozed while it waited for its turn: it runs when it comes back.
        guard automatic ? notice.state(now: date()) == .due : notice.status == .scheduled || fromClosed else {
            noStart()
            return nil
        }
        var r = notice.effective
        guard r.action != .remind else {
            noStart()
            return nil
        }
        var unavailable: String?
        if startNew, let error = failures[id]?.error, let fallback = LaunchPlanner.fallback(r, after: error, home: NSHomeDirectory()) {
            r = fallback.reminder
            unavailable = fallback.unavailable
        }
        let closedDue = fromClosed ? notice.dueAt : nil
        guard automatic || mode == .demo || markStarted(notice) else { return nil }
        if mode == .fixture, fixtureRun != nil || fixtureLaunch != nil {
            failures[id] = nil
            if r.action == .command, fixtureHome != nil { return runCommand(r, notice: notice, automatic: automatic, historyDue: historyDue) }
            return launchSession(r, notice: notice, automatic: automatic, historyDue: historyDue, sessionID: r.sessionID) {
                if let fixtureLaunch = self.fixtureLaunch { return await fixtureLaunch(r) }
                return (await self.fixtureRun?(r), false)
            }
        }
        guard mode == .app else {
            if let entry = runIDs.removeValue(forKey: id) { discardRun(entry) }
            failures[id] = LaunchFailure(message: "The demo never starts a session.", closedDue: closedDue)
            return nil
        }
        failures[id] = nil
        if r.action == .command { return runCommand(r, notice: notice, automatic: automatic, historyDue: historyDue) }
        let plan: LaunchPlan
        do {
            let env = ProcessInfo.processInfo.environment
            try LaunchPlanner.preflight(r, env: env)
            plan = try LaunchPlanner.plan(r, settings: LaunchSettings.saved(), runID: UUID().uuidString,
                                          runsDir: AgentLauncher.runsDir, home: NSHomeDirectory(), newSessionID: LaunchPlanner.newSessionID(for: r),
                                          now: Date(), installed: { $0.isInstalled }, unavailable: unavailable, automatic: automatic)
        } catch {
            SupportPrompt.shared.failed(); failures[id] = LaunchFailure(message: error.localizedDescription, error: error as? LaunchError, automatic: automatic, closedDue: closedDue)
            recordLaunchFailure(notice, automatic: automatic, error: error as? LaunchError)
            finishAutomatic(id, notice: notice)
            return nil
        }
        let resumed = r.action == .resume ? r.sessionID : nil
        return launchSession(r, notice: notice, automatic: automatic, historyDue: historyDue,
                             sessionID: plan.newSessionID ?? resumed) {
            let result = await AgentLauncher.launch(plan)
            return (result.error, result.timedOut)
        }
    }

    private func launchSession(_ r: Reminder, notice: Reminder, automatic: Bool, historyDue: String?,
                               sessionID: String?, perform: @escaping () async -> (error: String?, timedOut: Bool)) -> Task<String?, Never> {
        let id = r.id
        let fromClosed = historyDue != nil && notice.canRunFromHistory
        launching.insert(id)
        running[id] = notice
        let entry = runIDs[id]
        return Task {
            let (launchError, timedOut) = await perform()
            var committedTarget = false
            let saved = await changeWhenFree(by: .launch(notice, action: r.action, automatic: automatic, timedOut: timedOut)) { list in
                committedTarget = false
                if let entry { record.end(entry, launchError == nil ? .ran : timedOut ? .doubt : nil) }
                guard let i = list.firstIndex(where: { sameRunTarget($0, as: notice, historyDue: historyDue) }) else { return }
                if launchError != nil {
                    settle(&list[i])
                } else if case .success(let done) = list[i].launched(sessionID: sessionID, now: date(), automatic: automatic, fromClosed: fromClosed, before: notice) {
                    list[i] = done
                    committedTarget = true
                }
            }
            let error = saved ? launchError : fileProblem ?? launchError
            launching.remove(id)
            running[id] = nil
            runIDs[id] = nil
            let same = reminder(id).map { committedTarget || sameRunTarget($0, as: notice, historyDue: historyDue) }
            let changed = same == false && historyDue == nil
            defer { if !automatic { sync() } }
            if let error {
                if mode == .app { SupportPrompt.shared.failed() }
                if same == true {
                    failures[id] = LaunchFailure(message: error, automatic: automatic, closedDue: fromClosed ? notice.dueAt : nil)
                }
                recordLaunchFailure(notice, automatic: automatic)
                if changed { earlierRunEnded(notice, error: error) }
                finishAutomatic(id, changed: same == false, notice: notice)
                return error
            }
            if historyDue != nil || changed, !committedTarget, fileProblem == nil {
                history.record([.init(notice, ReminderNotices.runStarted(notice, action: r.action, automatic: automatic, now: date()), startsEntry: automatic)])
            }
            if changed { earlierRunEnded(notice, error: nil) }
            UsageData.count(automatic ? "autoRuns" : "launched")
            countActed(automatic: automatic)
            finishAutomatic(id, ran: true, changed: same == false, notice: notice)
            return nil
        }
    }

    /// A run can finish after a snooze, a CLI edit or a repeat rolls. Its result must stay on the occurrence and the action that ran.
    private func sameRunTarget(_ current: Reminder, as notice: Reminder, historyDue: String?) -> Bool {
        ReminderNotices.Fire(current) == ReminderNotices.Fire(notice) && current.runsTheSame(as: notice) && (historyDue == nil || current.status == notice.status)
    }

    /// The reminder was changed while it ran: it stays as it is now, and a note tells what became of the run.
    private func earlierRunEnded(_ notice: Reminder, error: String?) {
        guard !isPaused else { return }  // the history has it
        let scheduled = reminder(notice.id)?.status == .scheduled
        notify("Earlier Run Finished", error.map { "“\(notice.title)” failed, and the reminder was changed meanwhile. \($0)" }
               ?? "“\(notice.title)” ran as it was before the reminder was changed.\(scheduled ? " The changed one is still scheduled." : "")")
    }

    private var home: String { fixtureHome ?? NSHomeDirectory() }
    private var runsDir: URL { file.runsDirectory ?? AgentLauncher.runsDir }

    /// A command reminder's run (`CommandRunner`): up to 10 minutes off the main thread, its output in `runs/`. Exit 0 marks
    /// it done; anything else keeps it due with the error, the status recorded on the reminder either way.
    private func runCommand(_ r: Reminder, notice: Reminder, automatic: Bool, historyDue: String?) -> Task<String?, Never>? {
        let id = r.id, start = date()
        let fromClosed = historyDue != nil && notice.canRunFromHistory
        let closedDue = fromClosed ? notice.dueAt : nil
        let plan: (cwd: String, command: String)
        let log: URL
        do {
            plan = try LaunchPlanner.commandPlan(r, home: home)
            guard let name = Reminder.logName(id: id, at: start) else { throw LaunchError.badCommand("The reminder's id is not valid") }
            try FileManager.default.createDirectory(at: runsDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            log = runsDir.appendingPathComponent(name)
        } catch {
            if mode == .app { SupportPrompt.shared.failed() }
            failures[id] = LaunchFailure(message: error.localizedDescription, automatic: automatic, closedDue: closedDue)
            recordLaunchFailure(notice, automatic: automatic, error: error as? LaunchError)
            finishAutomatic(id, notice: notice)
            return nil
        }
        launching.insert(id)
        running[id] = notice
        commands[id] = (notice, automatic)
        let entry = runIDs[id]
        AgentLauncher.log.info("running the command of \(id, privacy: .public)\(automatic ? " automatically" : "", privacy: .public)")
        return Task { [home, runsDir] in
            var env = ProcessInfo.processInfo.environment
            if fixtureHome != nil { env["HOME"] = home }
            let began = ReminderNotices.Change(notice, ReminderNotices.runStarted(notice, action: .command, automatic: automatic, now: start), startsEntry: automatic)
            let result = await withCheckedContinuation { [env] continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    AgentLauncher.removeOldRuns(in: runsDir)
                    continuation.resume(returning: Result {
                        try CommandRunner.run(plan.command, cwd: plan.cwd, env: env, log: log) {
                            // Deleted meanwhile: its history must not come back.
                            DispatchQueue.main.async { MainActor.assumeIsolated { if self.reminder(id) != nil { self.history.record([began]) } } }
                        }
                    })
                }
            }
            var error: String?
            var savedOutcome = false
            switch result {
            case .success(let ran):
                error = ran.timedOut ? CommandRunner.timeoutMessage : ran.status == 0 ? nil : "The command exited with status \(ran.status)"
                let at = date()
                let failed: RunRecord.Result? = automatic || start >= notice.fireAt || at >= notice.fireAt ? .failed : nil
                let outcome: RunRecord.Result? = error == nil ? .ran : failed
                if fromClosed, error != nil {
                    if let entry, runIDs[id] == entry {
                        let finish: (inout [Reminder]) -> Void = { [self] _ in record.end(entry, outcome) }
                        if !change(nil, resync: false, finish), file.isBusy {
                            Task { _ = await changeWhenFree(by: .app, finish) }
                        }
                    }
                } else {
                    _ = await changeWhenFree(by: .launch(notice, action: .command, automatic: automatic, timedOut: ran.timedOut)) { list in
                        if let entry, runIDs[id] == entry { record.end(entry, outcome) }
                        savedOutcome = false
                        guard let i = list.firstIndex(where: { sameRunTarget($0, as: notice, historyDue: historyDue) }) else { return }
                        list[i] = list[i].ranCommand(status: ran.status, startedAt: start, now: at, fromClosed: fromClosed, before: notice)
                        settle(&list[i])
                        savedOutcome = true
                    }
                }
                if error != nil, !savedOutcome, fileProblem == nil {
                    history.step(ReminderNotices.id(notice), NoticeStep(what: .runFailed, who: automatic ? .rule : .you, code: "exit"))
                }
            case .failure(let failure):
                error = "Couldn't start the command: \(failure.localizedDescription)"
                if let entry, runIDs[id] == entry {
                    if fromClosed { discardRun(entry) }
                    else {
                        _ = await changeWhenFree(by: .clock) { list in
                            record.end(entry, nil)
                            if let i = list.firstIndex(where: { sameRunTarget($0, as: notice, historyDue: historyDue) }) { settle(&list[i]) }
                        }
                    }
                }
                recordLaunchFailure(notice, automatic: automatic, error: failure as? LaunchError)
            }
            launching.remove(id)
            running[id] = nil
            commands[id] = nil
            runIDs[id] = nil
            error = fileProblem ?? error
            if case .success(let ran) = result, ran.outputLost {
                notify("Output Is Not Complete", "The output of “\(notice.title)” could not be written to the disk, which may be full. The command itself was not stopped.")
            }
            let same = reminder(id).map { savedOutcome || sameRunTarget($0, as: notice, historyDue: historyDue) }
            let changed = same == false && historyDue == nil
            defer { if !automatic { sync() } }
            if changed { earlierRunEnded(notice, error: error) }
            if let error {
                if mode == .app { SupportPrompt.shared.failed() }
                if same == true {
                    failures[id] = LaunchFailure(message: error, automatic: automatic,
                                                 output: FileManager.default.fileExists(atPath: log.path) ? log : nil,
                                                 closedDue: closedDue)
                }
                finishAutomatic(id, changed: same == false, notice: notice)
                return error
            }
            UsageData.count(automatic ? "autoRuns" : "launched")
            countActed(automatic: automatic)
            finishAutomatic(id, ran: true, changed: same == false, notice: notice)
            return nil
        }
    }

    private func recordLaunchFailure(_ r: Reminder, automatic: Bool, error: LaunchError? = nil) {
        guard reminder(r.id) != nil else { return }  // the launcher may answer after Delete
        let step = NoticeStep(what: .runFailed, who: automatic ? .rule : .you, code: ReminderNotices.failureCode(error))
        history.record([.init(r, step, startsEntry: automatic)])
    }
}

extension LaunchFailure {
    init(message: String) { self.init(message: message, error: nil) }
}
