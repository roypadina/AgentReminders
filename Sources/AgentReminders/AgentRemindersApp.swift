import AppKit
import AgentRemindersCore
import SwiftUI

/// Not `@main`: `main.swift` runs the `agent-reminders` CLI first.
struct AgentRemindersApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    // Plain let, not @State: a @State read in init() is not the installed value, so a Store built there
    // would be a throwaway (MeetAlert lesson).
    private let store: Store

    init() {
        let store = Store.launch()
        self.store = store
        AppDelegate.store = store
        MainWindow.shared.store = store
        SettingsWindow.shared.store = store
        AccessoryWindows.shared.undoManager = store.undoManager
    }

    var body: some Scene {
        // The status item is AppKit (`StatusItem`); this never-inserted scene only carries the main menu commands.
        // Not a `Settings` scene: SwiftUI opens that one as an empty "Agent Reminders Settings" window on reopen.
        MenuBarExtra("Agent Reminders", isInserted: .constant(false)) { EmptyView() }
            .commands { AppCommands(store: store) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var store: Store?

    @MainActor func applicationDidFinishLaunching(_ notification: Notification) {
        guard let store = Self.store else { return }
        let quietLaunch = GuideLauncher.launchedAtLogin  // guide: read while launching (Open at Login = SMAppService)
        // Ran before: the first GUI launch sets it (below). Read before that.
        let existingInstall = UserDefaults.standard.bool(forKey: DefaultsKey.didShowWelcome)
        StatusItem.shared.install(store: store)
        FeedbackWindow.app = FeedbackApp(
            name: "Agent Reminders", slug: "agentreminders", repo: "roypadina/AgentReminders",
            diagnostics: { store.feedbackDiagnostics() },
            present: { AccessoryWindows.shared.show($0) },
            supporterNote: "Tipped on Ko-fi? Add your Ko-fi name and your request goes to the front of my queue.",
            onBugSent: { SupportPrompt.shared.recordBugSent() })
        UsageData.slug = "agentreminders"
        UsageData.endpoint = { FeedbackWindow.app.endpoint }
        if store.mode != .app {  // the demo promises no writes and no network: no usage data, reports open GitHub instead
            UsageData.blocked = true
            FeedbackWindow.app.compiledEndpoint = ""
        }
        UsageData.start()
        Updates.notice.observer = { [weak store] version, event in store?.recordUpdateNotice(version, event: event) }
        _ = Updates.controller  // starts the daily update check
        store.start()  // the tick, wake and activation; shows what is due (missed ones too)
        // The demo promises no settings writes: no Welcome, guide or Ko-fi bookkeeping (opening them by hand still writes).
        guard store.mode == .app else { return }
        SupportPrompt.shared.start()
        if !existingInstall {  // first launch only (MBX-18)
            UserDefaults.standard.set(true, forKey: DefaultsKey.didShowWelcome)
            WelcomeWindow.show()
        }
        GuideLauncher.start(existingInstall: existingInstall, quietLaunch: quietLaunch)  // waits for Welcome
    }

    /// Every quit comes here, also the one that installs an update.
    @MainActor func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store = Self.store, store.mode == .app, let warning = store.quitWarning else { return .terminateNow }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = (warning.title, warning.text)
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    @MainActor func applicationWillTerminate(_ notification: Notification) {
        Self.store?.stopCommands()
        Self.store?.history.flush()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening Agent Reminders again (Finder, Raycast) shows the main window: the way in when the icon is hidden (MBX-8).
    @MainActor func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { MainWindow.shared.show() }
        if Self.store?.mode == .app { GuideLauncher.userOpenedApp() }  // opens what a login launch held back
        return false  // handled; `true` lets SwiftUI open a window of its own
    }
}

/// Menu bar while a window is open (§7.3, policy `.regular`). The Reminder menu acts on the main window's selection and is
/// dimmed without one (MNU-8); the Edit menu keeps its default groups with Undo and Redo (MNU-5).
struct AppCommands: Commands {
    let store: Store

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Agent Reminders") { AboutWindow.show() }
        }
        CommandGroup(after: .appInfo) {
            Button(MainFilter.history.title) { MainWindow.shared.show(history: true) }.keyboardShortcut("y")
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { SettingsWindow.shared.show() }.keyboardShortcut(",")
        }
        CommandGroup(replacing: .newItem) {
            Button("New Reminder") { ReminderEditor.show(store: store, id: nil) }.keyboardShortcut("n").disabled(store.fileProblem != nil)
        }
        CommandMenu("Reminder") { ReminderMenuItems(store: store, ids: store.selection) }
        CommandGroup(replacing: .help) {
            Button("Agent Reminders Guide") { GuideWindow.showTour() }
            if GuideLauncher.hasNews { Button("What's New in Agent Reminders") { GuideWindow.showNews() } }
            // ⌥ Show All What's New Pages stays in the status menu: SwiftUI menus have no Option alternates.
        }
    }
}

/// The Reminder menu (§7.3); phase 2B's row context menu reuses it. Each item applies to every selected reminder it fits.
struct ReminderMenuItems: View {
    let store: Store
    let ids: Set<String>

    static func copyID(_ store: Store, ids: Set<String>) -> String? {
        guard ids.count == 1, let id = ids.first, store.canCopyForAgent(id) else { return nil }
        return id
    }

    /// ⌘D or ⌘↩ pressed while text is being typed (Search): the reminder selected behind it is not meant. A click in the menu is.
    static func isTyping(_ event: NSEvent?, in responder: NSResponder?) -> Bool {
        event?.type == .keyDown && event?.modifierFlags.contains(.command) == true && responder is NSTextView
    }
    private var isTyping: Bool { Self.isTyping(NSApp.currentEvent, in: NSApp.keyWindow?.firstResponder) }

    /// A not-due reminder has no panel to show a failed launch on: it shows in an alert.
    private func runNow(_ r: Reminder) {
        let due = r.state(now: store.now) == .due
        let launch = store.run(r.id)
        guard !due else { return }
        Task {
            let error = if let launch { await launch.value } else { store.failures[r.id]?.message }
            guard let error else { return }
            let alert = NSAlert()
            alert.messageText = "Run Now Failed"
            alert.informativeText = error
            alert.runModal()
        }
    }

    var body: some View {
        let ids = store.fileProblem == nil ? ids : []  // changes are off (`Store.fileProblem`): nothing selected, every item off
        let selected = ids.compactMap(store.reminder)
        let one = selected.count == 1 ? selected.first : nil
        let scheduled = selected.filter { $0.status == .scheduled }
        let due = !selected.isEmpty && selected.allSatisfy { $0.state(now: store.now) == .due }
        Button(one.map { $0.state(now: store.now) == .due ? $0.primaryTitle : "Run Now" } ?? "Run Now") { if !isTyping { one.map(runNow) } }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(one.map { $0.status != .scheduled || $0.action == .remind } ?? true)
        Menu("Snooze") {
            ForEach(Remind.Option.snooze, id: \.self) { option in Button(option.title) { store.snooze(ids, option) } }
            Divider()
            Button("Custom…") { ReminderEditor.show(store: store, id: one?.id) }.disabled(one == nil)
        }
        .disabled(!due)
        Button("Mark as Done") { if !isTyping { store.close(ids, .done) } }.keyboardShortcut("d").disabled(scheduled.isEmpty)
        Button("Dismiss") {
            // ⌘⌫ deletes to line start while typing in a text field (KBD-6).
            if let text = NSApp.keyWindow?.firstResponder as? NSTextView { text.deleteToBeginningOfLine(nil) } else { store.close(ids, .dismissed) }
        }
        .keyboardShortcut(.delete, modifiers: .command).disabled(scheduled.isEmpty)
        Button("Reopen") { store.reopen(ids) }
            .keyboardShortcut("r", modifiers: [.command, .shift]).disabled(!selected.contains { $0.status != .scheduled })
        Divider()
        Button("Edit…") { ReminderEditor.show(store: store, id: one?.id) }.keyboardShortcut("e").disabled(one?.status != .scheduled)
        Button("Copy ID") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(selected.map(\.id).joined(separator: "\n"), forType: .string)
        }
        .disabled(selected.isEmpty)
        let copyID = Self.copyID(store, ids: self.ids)
        Button(Store.copyForAgentTitle, systemImage: "doc.on.doc") {
            if let copyID { store.copyForAgent(copyID) }
        }
        .help(Store.copyForAgentTip)
        .keyboardShortcut("c", modifiers: [.command, .shift])
        .disabled(copyID == nil)
        // No ⌫ here: a menu key equivalent would take Delete from text fields; phase 2B's list handles it (onDeleteCommand).
        Button("Delete") { store.delete(ids) }.disabled(selected.isEmpty)
    }
}
