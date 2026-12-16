import AppKit
import AgentRemindersCore
import SwiftUI

/// What a pop-up shows: a due reminder, a note (the reminders file was unreadable), a reminder that ran automatically,
/// Settings' preview of a case, or the group block of several.
enum AlertItem: Hashable {
    case reminder(String), note, ran(String), preview(PopupCase), block
    /// The launched agent marked it seen or done (or dismissed it): the small pop-up, for a few seconds.
    case mark(String)

    /// A group block row's id.
    var key: String {
        switch self {
        case .reminder(let id): "reminder-\(id)"
        case .ran(let id): "ran-\(id)"
        case .mark(let id): "mark-\(id)"
        case .note: "note"
        case .preview(let c): "preview-\(c.rawValue)"
        case .block: "block"
        }
    }
}

/// Which part of a due reminder's life its pop-up is in; each has its own style (Settings › Pop-ups).
enum PopupCase: String, CaseIterable {
    /// It just came due.
    case due
    /// Back from a snooze, or still not handled after `unhandledAfter`.
    case returned
    /// It ran by itself (Run automatically); a failed run is a due reminder's error card instead.
    case ranAutomatically

    static let unhandledAfter: TimeInterval = 600

    static func of(_ r: Reminder, now: Date) -> PopupCase {
        r.snoozedUntil != nil || now.timeIntervalSince(r.fireAt) >= unhandledAfter ? .returned : .due
    }

    /// The ladder: a quiet pill when it comes due (or ran by itself), the full card when it comes back.
    var defaultStyle: PopupStyle { self == .returned ? .hairline : .capsule }

    var label: String {
        switch self {
        case .due: "When a reminder comes due"
        case .returned: "When it comes back"
        case .ranAutomatically: "After an automatic run"
        }
    }

    func style(in styles: [PopupCase: PopupStyle]) -> PopupStyle { styles[self] ?? defaultStyle }

    /// The sparse `alertStyles` map (case → style, both raw strings). Lenient: a wrong type, an unknown case or an unknown
    /// style is dropped and that case keeps its default; never throws.
    static func styles(from raw: Any?) -> [PopupCase: PopupStyle] {
        guard let map = raw as? [String: Any] else { return [:] }
        return Dictionary(uniqueKeysWithValues: map.compactMap { key, value in
            PopupCase(rawValue: key).flatMap { c in (value as? String).flatMap(PopupStyle.init(rawValue:)).map { (c, $0) } }
        })
    }

    static var saved: [PopupCase: PopupStyle] {
        get { styles(from: UserDefaults.standard.object(forKey: DefaultsKey.alertStyles)) }
        set {
            if newValue.isEmpty { return UserDefaults.standard.removeObject(forKey: DefaultsKey.alertStyles) }
            UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: newValue.map { ($0.key.rawValue, $0.value.rawValue) }),
                                      forKey: DefaultsKey.alertStyles)
        }
    }
}

/// Custom chrome on purpose (§5): a reminder must not take focus or activate the app, and `UNUserNotificationCenter` would
/// need a permission prompt. Never key (no `canBecomeKey` override), so typing in another app can never act on a panel;
/// every action also lives in the status menu (MBX-22). No keyboard shortcuts on the panel.
private final class AlertNSPanel: NSPanel {}

/// Clicks reach the buttons even though the panel never becomes key.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// One pop-up window top-right: one item alone takes its case's style (`PopupCase`); two or more (due reminders, then
/// automatic-run notices, then a file note) are one group block (`AlertBlock`) whose rows open on a click, or are always
/// open (Settings › Pop-ups › Reminders in a group). Nothing in the block moves on hover; a single Capsule opens. `sync` follows the Store: a row goes as soon as
/// its reminder is no longer due. Settings' Preview takes the window alone until it is closed.
@MainActor
final class AlertPanels {
    static let shared = AlertPanels()

    private struct Entry {
        /// An item alone, or `.block`.
        let item: AlertItem
        let panel: NSPanel
        let state: PopupState
    }

    private var entry: Entry?
    /// What should show, in order (without the preview).
    private var items: [AlertItem] = []
    /// The block's rows; held under the pointer like a restyle (`target`).
    private var rows: [AlertItem] = []
    private var note: (title: String, text: String)?
    /// Reminders that ran automatically, oldest first, until closed.
    private var ran: [String] = []
    /// Agent marks shown now (reminder id → the mark and when it showed), oldest first; each goes after a few seconds.
    private(set) var marks: [(id: String, mark: Reminder.AgentMark, at: Date)] = []
    private var preview: PopupCase?
    private weak var store: Store?
    let block = PopupBlockState()
    /// Reminder id → the `fireAt` its sound played for: once per reminder per fire.
    private var sounded: [String: Date] = [:]
    private var lastSound = Date.distantPast
    private var nextAnnouncement = Date.distantPast
    private var reflowQueued = false

    var isEmpty: Bool { entry == nil }

    private init() { block.onChange = { [weak self] in self?.queueReflow() } }

    /// `due`: oldest first, empty while alerts are paused.
    func sync(_ due: [Reminder], store: Store) {
        self.store = store
        // Deleted since it ran, or its agent answered while the app was writing (a mark no read saw).
        ran.removeAll { id in store.reminder(id).map { $0.seenAt != nil || $0.agentDoneAt != nil } ?? true }
        marks.removeAll { store.reminder($0.id) == nil }
        let new = due.filter { !items.contains(.reminder($0.id)) }
        items = due.map { AlertItem.reminder($0.id) } + ran.map { .ran($0) } + marks.map { .mark($0.id) } + (note == nil ? [] : [.note])
        new.forEach(chime)
        if !new.isEmpty { preview = nil }  // a made-up pop-up never hides a real one
        if let first = new.first { announce(due.count == 1 ? "Reminder due: \(first.title)" : "\(due.count) reminders due") }
        apply()
    }

    /// Re-reads each item's case (a reminder left unhandled turns `returned`, a launch failed) and re-measures.
    func refit() {
        updateStates()
        queueReflow()
    }

    /// Settings › Pop-ups changed: the open pop-up follows (under the pointer, once it leaves).
    func stylesChanged() { refit() }

    /// Settings' Preview: a made-up reminder in `popupCase`'s style whose buttons only close it. Never goes through the
    /// Store: nothing is saved, launched or sounded.
    func showPreview(_ popupCase: PopupCase, store: Store) {
        self.store = store
        preview = popupCase
        apply()
    }

    /// "Ran automatically · <title>": a quiet pop-up (or a row) after an automatic run that worked, until closed.
    func showRan(_ id: String, store: Store) {
        ran.removeAll { $0 == id }
        ran.append(id)
        if ran.count > 3 { ran.removeFirst() }
        sync(store.isPaused ? [] : store.panelDue, store: store)
        announce("Ran automatically: \(store.reminder(id)?.title ?? "")")
    }

    /// The launched agent marked `id` (the CLI): its open pop-up turns into the small one, which goes after a few seconds;
    /// with none open, the small one shows when Settings › Pop-ups › Show allows it.
    func showMark(_ id: String, _ mark: Reminder.AgentMark, store: Store) {
        guard let r = store.reminder(id) else { return }
        let open = items.contains(.reminder(id)) || items.contains(.ran(id))
        ran.removeAll { $0 == id }
        guard open || (!store.isPaused && store.popupPrefs.shows(.marks, for: r)) else { return apply() }
        marks.removeAll { $0.id == id }
        marks.append((id, mark, Date()))
        self.store = store
        sync(store.isPaused ? [] : store.panelDue, store: store)
        announce("\(AlertContent.markWord(mark)): \(r.title)")
        expireMarks(after: PopupPrefs.markSeconds)
    }

    /// Drops the marks past their time; one under the pointer waits until it leaves.
    private func expireMarks(after delay: TimeInterval) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !marks.isEmpty else { return }
            let held = entry?.state.pointerInside == true
            let before = marks.count
            marks.removeAll { PopupPrefs.markExpired(shownAt: $0.at, now: Date(), held: held) }
            if marks.count != before, let store { sync(store.isPaused ? [] : store.panelDue, store: store) }
            if !marks.isEmpty { expireMarks(after: 1) }
        }
    }

    /// A note (the unreadable file): stays until dismissed; a newer note replaces it.
    func showNote(title: String, text: String, store: Store) {
        note = (title, text)
        items.removeAll { $0 == .note }
        items.append(.note)
        self.store = store
        apply()
        announce("\(title). \(text)")
    }

    /// What the window shows: nothing, one item alone or `.block`. `held` (the pointer is over it): one pop-up never turns
    /// into the block or back under the pointer (a restyle); it does once the pointer leaves.
    static func target(_ items: [AlertItem], current: AlertItem?, held: Bool) -> AlertItem? {
        let wanted: AlertItem? = items.count > 1 ? .block : items.first
        guard held, let current, let wanted, (current == .block) != (wanted == .block) else { return wanted }
        if current == .block { return items.contains { if case .preview = $0 { true } else { false } } ? wanted : .block }
        return items.contains(current) ? current : wanted
    }

    private func apply() {
        guard let store else { return }
        let shown = preview.map { [AlertItem.preview($0)] } ?? items
        let target = Self.target(shown, current: entry?.item, held: entry?.state.pointerInside == true)
        rows = target == .block ? shown : []
        if let expanded = block.expanded, !rows.contains(where: { $0.key == expanded }) { block.expanded = nil }
        if entry?.item != target {
            if let entry { remove(entry) }
            entry = target.flatMap { add($0, store: store) }
        } else if let entry, let host = entry.panel.contentView as? FirstMouseHostingView<AnyView> {
            host.rootView = root(entry.item, store: store, state: entry.state)  // the rows, a newer note
        }
        refit()
    }

    private func close(_ item: AlertItem) {
        switch item {
        case .preview: preview = nil
        case .ran(let id): ran.removeAll { $0 == id }; items.removeAll { $0 == item }
        case .mark(let id): marks.removeAll { $0.id == id }; items.removeAll { $0 == item }
        case .note: note = nil; items.removeAll { $0 == .note }
        case .reminder, .block: return
        }
        apply()
    }

    private func root(_ item: AlertItem, store: Store, state: PopupState) -> AnyView {
        if item == .block {
            // Top-aligned: while the window animates to a new height the card stays put under the menu bar.
            return AnyView(AlertBlock(store: store, items: rows, note: note, marks: marks, block: block, state: state) { [weak self] in self?.close($0) }
                .frame(maxHeight: .infinity, alignment: .top))
        }
        if case .mark = item {
            return AnyView(MarkToast(content: AlertContent(store: store, item: item, note: note, state: state, marks: marks) { [weak self] in self?.close(item) }.content,
                                     state: state))
        }
        return AnyView(AlertContent(store: store, item: item, note: note, state: state, marks: marks) { [weak self] in self?.close(item) })
    }

    /// The style an item takes now, and whether it must open fully (it came back, its launch failed, a note to read).
    static func resolve(_ item: AlertItem, store: Store, styles: [PopupCase: PopupStyle]) -> (style: PopupStyle, forced: Bool) {
        switch item {
        case .reminder(let id):
            guard let r = store.reminder(id) else { return (.hairline, false) }
            // A failed automatic run is the error card: nobody saw it start.
            if store.failures[id]?.automatic == true { return (.hairline, true) }
            let popupCase = PopupCase.of(r, now: store.now)
            return (popupCase.style(in: styles), popupCase == .returned || store.failures[id] != nil || store.lateNote(r) != nil)
        case .ran: return (PopupCase.ranAutomatically.style(in: styles), false)
        case .mark: return (.hairline, false)
        case .preview(let popupCase): return (popupCase.style(in: styles), popupCase == .returned)
        case .note: return (.hairline, true)
        case .block: return (.hairline, false)
        }
    }

    private func updateStates() {
        guard let store, let entry else { return }
        block.always = GroupRows.saved == .always
        let (style, forced) = Self.resolve(entry.item, store: store, styles: PopupCase.saved)
        entry.state.target = style
        entry.state.forced = forced
    }

    private func add(_ item: AlertItem, store: Store) -> Entry? {
        SupportPrompt.shared.makeWay()  // a new panel comes first: a support card on screen counts as a snooze
        guard let screen = Self.screenUnderMouse() else { return nil }
        let resolved = Self.resolve(item, store: store, styles: PopupCase.saved)
        let state = PopupState(resolved.style)
        state.forced = resolved.forced
        let panel = AlertNSPanel(contentRect: NSRect(x: 0, y: 0, width: state.style.width, height: PopupStyle.capsuleClosed),
                                 styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false  // owned by `entry`; avoids AppKit double release on close()
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hasShadow = state.style.inset == 0  // a compact style draws its own shadow inside its transparent inset
        panel.backgroundColor = .clear
        panel.isOpaque = false
        let host = FirstMouseHostingView(rootView: root(item, store: store, state: state))
        host.sizingOptions = []
        panel.contentView = host
        // Next turn: the hosting view measures new content only after SwiftUI has updated it.
        state.onStyleChange = { [weak self] in self?.queueReflow() }
        state.onOpenChange = { [weak self] in self?.queueReflow() }
        state.onPointerLeft = { [weak self] in self?.apply() }  // a held change to or from the block
        let entry = Entry(item: item, panel: panel, state: state)
        block.room = screen.visibleFrame.height - 2 * PopupBlockLayout.margin
        panel.setFrame(frame(entry, in: screen.visibleFrame), display: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25  // a fade only: no slide, so Reduce Motion needs no special case
            panel.animator().alphaValue = 1
        }
        return entry
    }

    private func remove(_ entry: Entry) {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            entry.panel.animator().alphaValue = 0
        }, completionHandler: {
            // close, not orderOut: a hidden panel keeps its SwiftUI view alive (a CPU leak).
            entry.panel.contentView = nil
            entry.panel.close()
        })
    }

    /// The window's frame: a Capsule's is fixed (its open shape and transparent inset), a card's is its content's height.
    private func frame(_ entry: Entry, in visible: NSRect) -> NSRect {
        let style = entry.state.style
        if entry.item != .block, style == .capsule {
            return PopupBlockLayout.frame(width: style.width, inset: style.inset, height: PopupStyle.capsuleOpen + style.inset, in: visible)
        }
        let height = store.map { Self.height(root(entry.item, store: $0, state: entry.state)) } ?? 0
        let width = entry.item == .block ? PopupBlockLayout.width : { if case .mark = entry.item { MarkToast.width } else { style.width } }()
        return PopupBlockLayout.frame(width: width, height: height, in: visible)
    }

    /// The content's height. A separate host: the panel's own has `sizingOptions = []` (so it never resizes the window
    /// itself), and with that its `fittingSize` is 0, which left every Hairline pop-up and the block 0 high.
    static func height(_ root: AnyView) -> CGFloat { ceil(NSHostingView(rootView: root).fittingSize.height) }

    private func queueReflow() {
        guard !reflowQueued else { return }
        reflowQueued = true
        DispatchQueue.main.async { [weak self] in
            self?.reflowQueued = false
            self?.reflow()
        }
    }

    /// Size the window to its content, its top edge fixed; a new height animates (instant under Reduce Motion).
    // shortcut: follows the screen under the mouse now; per-screen placement if it matters.
    private func reflow() {
        guard let entry, let screen = Self.screenUnderMouse() else { return }
        let room = screen.visibleFrame.height - 2 * PopupBlockLayout.margin
        if block.room != room {
            block.room = room
            return queueReflow()  // the fold changed: measure after SwiftUI has redrawn
        }
        let shadow = entry.state.style.inset == 0
        if entry.panel.hasShadow != shadow { entry.panel.hasShadow = shadow }
        let frame = frame(entry, in: screen.visibleFrame)
        guard frame != entry.panel.frame else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.2
            entry.panel.animator().setFrame(frame, display: true)
        }, completionHandler: { entry.panel.invalidateShadow() })
    }

    /// "Glass", once per reminder per fire, at most once per 5 s; Settings › General can turn it off.
    private func chime(_ r: Reminder) {
        guard sounded[r.id] != r.fireAt else { return }
        sounded[r.id] = r.fireAt
        guard UserDefaults.standard.object(forKey: DefaultsKey.playSound) as? Bool ?? true, Date().timeIntervalSince(lastSound) >= 5 else { return }
        lastSound = Date()
        NSSound(named: "Glass")?.play()
    }

    /// The panel is never key and the app never active, so VoiceOver gets an announcement (A11Y-6), ≤ 1 per 0.5 s.
    private func announce(_ text: String) {
        let at = max(Date(), nextAnnouncement)
        nextAnnouncement = at.addingTimeInterval(0.5)
        Task {
            try? await Task.sleep(for: .seconds(max(0, at.timeIntervalSinceNow)))
            AccessibilityNotification.Announcement(text).post()
        }
    }

    private static func screenUnderMouse() -> NSScreen? {
        let location = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(location) } ?? NSScreen.main ?? NSScreen.screens.first
    }
}

/// Two or more pop-ups as one card (`PopupBlockView`) in the app's words: "N reminders due", a row per item, "+N more"
/// opens the main window. A row that came back, failed or is a note is urgent: always open.
struct AlertBlock: View {
    let store: Store
    let items: [AlertItem]
    let note: (title: String, text: String)?
    var marks: [(id: String, mark: Reminder.AgentMark, at: Date)] = []
    let block: PopupBlockState
    let state: PopupState
    let close: (AlertItem) -> Void

    var body: some View {
        let due = items.filter { if case .reminder = $0 { true } else { false } }.count
        let word = due == 0 ? "\(items.count) notices" : due == 1 ? "1 reminder due" : "\(due) reminders due"
        PopupBlockView(
            header: PopupContent(title: word, meta: "", stateWord: word, stateSymbol: "bell.badge", level: .accent),
            rows: items.map { item in
                PopupRow(id: item.key, content: AlertContent(store: store, item: item, note: note, state: state, marks: marks) { close(item) }.content,
                         urgent: AlertPanels.resolve(item, store: store, styles: [:]).forced)
            },
            more: PopupAction(title: "Open Agent Reminders", symbol: "macwindow", help: "Open the window with every reminder") {
                MainWindow.shared.show()
            },
            block: block, state: state)
    }
}

/// Settings › Pop-ups › Reminders in a group: a row opens on a click (one at a time), or every row is open.
enum GroupRows: String, CaseIterable {
    case click, always

    var title: String { self == .click ? "Click to expand" : "Always expanded" }

    /// Lenient: anything unknown is Click to expand.
    static var saved: GroupRows {
        get { UserDefaults.standard.string(forKey: DefaultsKey.groupRows).flatMap(GroupRows.init) ?? .click }
        set {
            if newValue == .click { return UserDefaults.standard.removeObject(forKey: DefaultsKey.groupRows) }
            UserDefaults.standard.set(newValue.rawValue, forKey: DefaultsKey.groupRows)
        }
    }
}

/// The Snooze choices (§3.1) for the panel's chevron, the status menu and the status panel's row menu. AppKit: a SwiftUI
/// `Menu` does not open reliably in a panel that is never key. Custom… opens the editor (phase 2B).
enum SnoozeMenu {
    @MainActor static func make(_ store: Store, _ id: String) -> NSMenu {
        let menu = NSMenu()
        for option in Remind.Option.snooze { menu.addItem(ClosureMenuItem(title: option.title) { store.snooze([id], option) }) }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Custom…") { ReminderEditor.show(store: store, id: id) })
        return menu
    }
}

extension Reminder {
    /// The one button that acts: Resume Session / Start Session, or Done for a remind-only reminder.
    var primaryTitle: String {
        switch action {
        case .resume: "Resume Session"
        case .new: "Start Session"
        case .command: "Run Command"
        case .remind: "Done"
        }
    }

    /// The status panel's short button.
    var shortTitle: String {
        switch action {
        case .resume: "Resume"
        case .new: "Start"
        case .command: "Run"
        case .remind: "Done"
        }
    }

    /// VoiceOver for the action glyph.
    var actionLabel: String {
        switch action {
        case .resume: "Resumes a session"
        case .new: "Starts a session"
        case .command: "Runs a command"
        case .remind: "Reminder only"
        }
    }

    var primarySymbol: String { action == .remind ? "checkmark" : "play.fill" }

    /// The list glyph per action (§7.2).
    var actionSymbol: String {
        switch action {
        case .resume: "arrow.uturn.backward"
        case .new: "plus.bubble"
        case .command: "terminal"
        case .remind: "bell"
        }
    }

    var folder: String { (cwd ?? "").isEmpty ? "" : ((cwd ?? "") as NSString).abbreviatingWithTildeInPath }

    /// The folder the reminder was set in (`agent-reminders add`'s folder), else the one it runs in; "~/…".
    var originFolder: String { originCwd.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? folder }

    /// What a click runs, before the click: agent, session prefix, folder; the notes' first line for remind-only. The
    /// setting session's name goes last (first for remind-only, with the folder's name, so long notes can't cut it off).
    var context: String {
        let base = switch action {
        case .resume: "Resume \(agent.title) session \((sessionID ?? "").prefix(4))… · \(folder)"
        case .new: "New \(agent.title) session · \(folder)"
        case .command: "Run \(command.split(separator: "\n").first.map(String.init) ?? "") · \(folder)"
        case .remind: notes.split(separator: "\n").first.map(String.init) ?? "Reminder only"
        }
        guard let sessionName else { return base }
        guard action == .remind else { return "\(base) · \(sessionName)" }
        return ([sessionName, (originFolder as NSString).lastPathComponent, base].filter { !$0.isEmpty }).joined(separator: " · ")
    }

    /// Who marked it seen or done: the setting session's name when it is that session (or the one it started), else a short id.
    var agentWho: String {
        guard let by = agentBy else { return "The agent" }
        if [launchedSessionID, sessionID, originSessionID].contains(by) { return sessionName ?? "The agent" }
        return by.count > 8 && LaunchPlanner.isValidSessionID(by) ? "Agent session \(by.prefix(8))…" : by
    }

    /// After a launch, where the agent is: "Automation ran · waiting for the agent", "Agent on it: <note>", "Done by agent".
    var agentLine: String? {
        let note = agentNote.map { ": \($0)" } ?? ""
        switch agentPhase {
        case .started?: return "Session started · waiting for the agent"
        case .ran?: return "Automation ran · waiting for the agent"
        case .seen?: return "Agent on it (\(agentWho))\(note)"
        case .done?: return "Done by agent (\(agentWho))\(note)"
        case nil: return nil
        }
    }

    /// "now" in its first minute, then "was due 2h 10m ago".
    func dueLine(now: Date) -> String {
        now.timeIntervalSince(fireAt) < 60 ? "now" : "was due \(When.firesIn(now, now: fireAt)) ago"
    }
}

/// One panel's content (§5) in the app's words, drawn by `PopupView` in the panel's style: the state word and the due
/// line, the title, what a click runs (or the launch error), the buttons.
struct AlertContent: View {
    let store: Store
    let item: AlertItem
    let note: (title: String, text: String)?
    let state: PopupState
    /// The agent marks shown now (`.mark` items).
    var marks: [(id: String, mark: Reminder.AgentMark, at: Date)] = []
    /// The note's and the preview's ✕ (every preview button too).
    let onClose: () -> Void

    var body: some View { PopupView(content: content, state: state) }

    var content: PopupContent {
        switch item {
        case .reminder(let id):
            return store.reminder(id).map(reminderContent) ?? PopupContent(title: "", meta: "", stateWord: "", stateSymbol: "bell", level: .accent)
        case .note:
            return PopupContent(title: note?.title ?? "", meta: note?.text ?? "", metaLines: 3, stateWord: "File problem",
                                stateSymbol: "exclamationmark.triangle", level: .warn,
                                close: PopupAction(title: "Dismiss", symbol: "xmark", help: "Dismiss this note", run: onClose))
        case .ran(let id):
            guard let r = store.reminder(id) else { return PopupContent(title: "", meta: "", stateWord: "", stateSymbol: "bolt.circle", level: .good) }
            let look = Self.state(.ranAutomatically, snoozed: false)
            var actions: [PopupAction] = []
            if let log = store.outputLog(r) {
                actions.append(PopupAction(title: "Show Output", symbol: "doc.text", help: "Open the command's output", prominent: true) {
                    NSWorkspace.shared.open(log)
                })
            }
            actions.append(PopupAction(title: "Details", symbol: "info.circle", help: "Show the reminder") { MainWindow.shared.show(select: r.id) })
            return PopupContent(title: r.title, meta: r.agentPhase == .ran ? "Waiting for the agent · \(r.effective.context)" : r.effective.context, metaTruncation: .middle,
                                stateWord: r.agentPhase == nil ? look.word : "Automation ran", stateSymbol: look.symbol,
                                level: look.level, badge: r.launchedAt.map { Remind.label($0, now: store.now) }, actions: actions,
                                close: PopupAction(title: "Close", symbol: "xmark", help: "Close this note", run: onClose))
        case .mark(let id):
            guard let r = store.reminder(id), let mark = marks.last(where: { $0.id == id })?.mark else {
                return PopupContent(title: "", meta: "", stateWord: "", stateSymbol: "eye", level: .good)
            }
            return Self.markContent(r, mark, close: onClose)
        case .preview(let popupCase):
            return Self.preview(popupCase, close: onClose)
        case .block:
            return PopupContent(title: "", meta: "", stateWord: "", stateSymbol: "bell", level: .accent)
        }
    }

    static func markWord(_ mark: Reminder.AgentMark) -> String {
        switch mark {
        case .seen: "Agent on it"
        case .done: "Done by agent"
        case .dismissed: "Dismissed by agent"
        }
    }

    /// The small pop-up: what the agent marked, the title, and the agent's note (else who marked it).
    static func markContent(_ r: Reminder, _ mark: Reminder.AgentMark, close: @escaping () -> Void) -> PopupContent {
        let symbol = switch mark {
        case .seen: "eye"
        case .done: "checkmark.circle"
        case .dismissed: "xmark.circle"
        }
        return PopupContent(title: r.title, meta: r.agentNote ?? r.agentWho, stateWord: markWord(mark), stateSymbol: symbol,
                            level: mark == .dismissed ? .warn : .good,
                            close: PopupAction(title: "Close", symbol: "xmark", help: "Close this note", run: close))
    }

    /// The case's state word, symbol and level: "Reminder due" in the accent; "Back from snooze" or "Still due" in amber.
    static func state(_ popupCase: PopupCase, snoozed: Bool) -> (word: String, symbol: String, level: PopupLevel) {
        switch popupCase {
        case .due: ("Reminder due", "clock.arrow.circlepath", .accent)
        case .returned: snoozed ? ("Back from snooze", "arrow.uturn.backward.circle", .warn) : ("Still due", "exclamationmark.circle", .warn)
        case .ranAutomatically: ("Ran automatically", "bolt.circle", .good)
        }
    }

    private func reminderContent(_ r: Reminder) -> PopupContent {
        let failure = store.failures[r.id]
        let busy = store.launching.contains(r.id)
        let blocked = store.fileProblem != nil
        let run = r.effective  // a late rule's prompt or command in place
        let note = store.lateNote(r)
        var look = Self.state(PopupCase.of(r, now: store.now), snoozed: r.snoozedUntil != nil)
        if failure?.automatic == true {
            look = ("Automatic run failed", "bolt.trianglebadge.exclamationmark", .critical)
        } else if note != nil {
            look = r.appliedRule != nil ? ("Late", "clock.badge.exclamationmark", .warn) : ("Not run automatically", "bolt.slash", .warn)
        }
        let done = PopupAction(title: "Done", symbol: "checkmark", help: "Mark as Done: it happened", prominent: run.action == .remind,
                               disabled: blocked) { store.close([r.id], .done) }
        var actions: [PopupAction] = []
        if run.action == .remind {
            actions.append(done)
        } else {
            let command = run.action == .command
            actions.append(PopupAction(title: busy ? (command ? "Running…" : "Starting…") : failure == nil ? run.primaryTitle : command ? "Run Again" : "Try Again",
                                       symbol: failure == nil ? run.primarySymbol : "arrow.clockwise", help: "\(run.primaryTitle): \(run.context)",
                                       prominent: true, disabled: blocked || busy) { store.run(r.id) })
            if let log = failure?.output {
                actions.append(PopupAction(title: "Show Output", symbol: "doc.text", help: "Open the command's output") { NSWorkspace.shared.open(log) })
            }
            if failure?.error?.offersNewSession == true {
                actions.append(PopupAction(title: "Start New Session", symbol: "plus.bubble", help: "Start a new session with the same prompt",
                                           disabled: blocked || busy) { store.run(r.id, startNew: true) })
            }
        }
        let option = store.defaultSnooze
        actions.append(PopupAction(title: "Snooze", symbol: "moon.zzz", help: "Snooze for \(option.title.lowercased())", disabled: blocked,
                                   run: { store.snooze([r.id], option) }, menu: { SnoozeMenu.make(store, r.id) }))
        if run.action != .remind { actions.append(done) }
        actions.append(PopupAction(title: "Details", symbol: "info.circle", help: "Show the reminder and its full prompt") {
            MainWindow.shared.show(select: r.id)
        })
        return PopupContent(
            title: r.title, meta: failure?.message ?? note.map { "\($0)\n\(run.context)" } ?? run.context, metaLevel: failure == nil ? nil : .critical,
            metaLines: failure == nil && note == nil ? 1 : 2,
            metaTruncation: failure == nil && note == nil && run.action != .remind ? .middle : .tail, metaLabel: failure.map { "Launch failed: \($0.message)" },
            stateWord: look.word, stateSymbol: look.symbol, level: look.level, badge: r.dueLine(now: store.now), actions: actions,
            close: PopupAction(title: "Dismiss Reminder", symbol: "xmark", help: "Dismiss Reminder: it will not happen", disabled: blocked || busy) {
                store.close([r.id], .dismissed)
            })
    }

    /// Settings' Preview: made-up data, every button closes it.
    static func preview(_ popupCase: PopupCase, close: @escaping () -> Void) -> PopupContent {
        let look = state(popupCase, snoozed: true)
        if popupCase == .ranAutomatically {
            return PopupContent(title: "Back up the notes folder", meta: "Run rsync -a ~/Notes/ ~/Backups/Notes/ · ~/Code/app", metaTruncation: .middle,
                                stateWord: look.word, stateSymbol: look.symbol, level: look.level, badge: "now",
                                actions: [PopupAction(title: "Show Output", symbol: "doc.text", help: "Preview: closes it", prominent: true, run: close),
                                          PopupAction(title: "Details", symbol: "info.circle", help: "Preview: closes it", run: close)],
                                close: PopupAction(title: "Close Preview", symbol: "xmark", help: "Close the preview", run: close))
        }
        let menu = {
            let menu = NSMenu()
            for option in Remind.Option.snooze { menu.addItem(ClosureMenuItem(title: option.title, run: close)) }
            return menu
        }
        return PopupContent(
            title: "Check the deploy soak on staging", meta: "Resume Claude session 0f3c… · ~/Code/app", metaTruncation: .middle,
            stateWord: look.word, stateSymbol: look.symbol, level: look.level, badge: popupCase == .due ? "now" : "was due 1h ago",
            actions: [PopupAction(title: "Resume Session", symbol: "play.fill", help: "Preview: closes it", prominent: true, run: close),
                      PopupAction(title: "Snooze", symbol: "moon.zzz", help: "Preview: closes it", run: close, menu: menu),
                      PopupAction(title: "Done", symbol: "checkmark", help: "Preview: closes it", run: close),
                      PopupAction(title: "Details", symbol: "info.circle", help: "Preview: closes it", run: close)],
            close: PopupAction(title: "Close Preview", symbol: "xmark", help: "Close the preview", run: close))
    }
}

/// The status panel's filled button. The app is never active, so system `.borderedProminent` buttons would draw in their
/// grey inactive look and lose the hue: this fills with the deep accent under white text, in light and dark.
struct SignalButtonStyle: ButtonStyle {
    /// Horizontal; icon-only buttons go narrower.
    var padding: CGFloat = 10

    func makeBody(configuration: Configuration) -> some View {
        SignalButtonBody(cfg: configuration, padding: padding)
    }

    private struct SignalButtonBody: View {
        let cfg: Configuration
        let padding: CGFloat
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            cfg.label
                .font(.callout.weight(.semibold))
                .padding(.horizontal, padding)
                .padding(.vertical, 4)
                .foregroundStyle(.white)
                .contentShape(Rectangle())
                .background { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.accentFill) }
                .opacity(!enabled ? 0.5 : hover ? 0.92 : 1)  // never brighten the fill: white text would lose contrast
                .scaleEffect(cfg.isPressed ? 0.97 : 1)
                .onHover { hover = $0 }
        }
    }
}
