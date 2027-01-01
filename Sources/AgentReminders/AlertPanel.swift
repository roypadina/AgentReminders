import AppKit
import AgentRemindersCore
import PadinaDesignSystem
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
private final class AlertNSPanel: PopupMovePanel {}

/// One pop-up window top-right: one item alone takes its case's style (`PopupCase`); two or more (due reminders, then
/// automatic-run notices, then a file note) are one group block (`AlertBlock`) whose rows open on a click, or are always
/// open (Settings › Pop-ups › Reminders in a group). `sync` follows the Store: a row goes as soon as
/// its reminder is no longer due. Settings' Preview takes the window alone until it is closed.
@MainActor
final class AlertPanels {
    static let shared = AlertPanels()

    private struct Entry {
        /// An item alone, or `.block`.
        let item: AlertItem
        let panel: AlertNSPanel
        let state: PopupState
    }

    enum Presentation: Hashable {
        case due(ReminderNotices.Fire), ran(ReminderNotices.Fire)
    }

    private var presented: Set<Presentation> = []
    /// The fire that ran, even if an edit changes the reminder before the launcher returns.
    private var receipts: [String: Reminder] = [:]

    private var entry: Entry?
    private var move = PopupMove()
    private var previewMove = PopupMove()
    private var replacingPanel = false
    private var revision = 0
    private var drawn: [AlertItem] = []
    /// What should show, in order (without the preview).
    private var items: [AlertItem] = []
    /// The block's rows; held under the pointer like a restyle (`target`).
    private var rows: [AlertItem] = []
    private var note: (title: String, text: String)?
    /// Reminders that ran automatically, oldest first, until closed.
    private var ran: [String] = []
    /// Oldest first. A mark may wait beyond the visible rows of the group.
    private var markQueue: [(id: String, mark: Reminder.AgentMark, at: Date, shownAt: Date?)] = []
    var marks: [(id: String, mark: Reminder.AgentMark, at: Date)] { markQueue.map { ($0.id, $0.mark, $0.at) } }
    private var markTimer: Task<Void, Never>?
    private var replacementHold: PopupReplacementHold?
    private var preview: PopupCase?
    private weak var store: Store?
    let block = PDNoticeBlock(compact: true)
    /// The tooltips and the Snooze menu of the pop-up on screen.
    private let floats = PDFloatPanels(theme: Look.theme)
    /// Reminder id → the `fireAt` its sound played for: once per reminder per fire.
    private(set) var sounded: [String: Date] = [:]
    private var lastSound = Date.distantPast
    private var nextAnnouncement = Date.distantPast

    var isEmpty: Bool { entry == nil }

    func isShowing(_ r: Reminder) -> Bool {
        drawn.contains(.reminder(r.id))
    }

    private let screen: () -> NSScreen?
    private let playChime: () -> Void

    init(screen: (() -> NSScreen?)? = nil, playChime: (() -> Void)? = nil) {
        self.screen = screen ?? Self.screenUnderMouse
        self.playChime = playChime ?? { NSSound(named: "Glass")?.play() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }
    }

    /// `due`: oldest first, empty while alerts are paused.
    func sync(_ due: [Reminder], store: Store) {
        self.store = store
        // Deleted since it ran, or its agent answered while the app was writing (a mark no read saw).
        ran.removeAll { id in store.reminder(id).map { $0.seenAt != nil || $0.agentDoneAt != nil } ?? true }
        receipts = receipts.filter { ran.contains($0.key) }
        markQueue.removeAll { store.reminder($0.id) == nil }
        let new = due.filter { !items.contains(.reminder($0.id)) }
        items = due.map { AlertItem.reminder($0.id) } + ran.map { .ran($0) } + markQueue.map { .mark($0.id) } + (note == nil ? [] : [.note])
        if !new.isEmpty { preview = nil }  // a made-up pop-up never hides a real one
        if let first = new.first { announce(due.count == 1 ? "Reminder due: \(first.title)" : "\(due.count) reminders due") }
        apply()
    }

    /// Re-reads each item's case (a reminder left unhandled turns `returned`, a launch failed) and places the window.
    func refit() {
        updateStates()
        place()
    }

    /// Settings › Pop-ups changed: the open pop-up follows (under the pointer, once it leaves).
    func stylesChanged() { refit() }

    /// Settings' Preview: a made-up reminder in `popupCase`'s style whose buttons only close it. Never goes through the
    /// Store: nothing is saved, launched or sounded.
    func showPreview(_ popupCase: PopupCase, store: Store) {
        self.store = store
        replacementHold = nil
        preview = popupCase
        apply()
    }

    /// "Ran automatically · <title>": a quiet pop-up (or a row) after an automatic run that worked, until closed.
    func showRan(_ id: String, store: Store, notice: Reminder) {
        endReceipt(id, store: store, what: .replaced, who: .app, code: "newer")
        ran.removeAll { $0 == id }
        ran.append(id)
        receipts[id] = notice
        if ran.count > 3 {
            endReceipt(ran.removeFirst(), store: store, what: .replaced, who: .app, code: "newer")
        }
        sync(store.isPaused ? [] : store.panelDue, store: store)
        announce("Ran automatically: \(store.reminder(id)?.title ?? "")")
    }

    /// The launched agent marked `id` (the CLI): its open pop-up turns into the small one, which goes after a few seconds;
    /// with none open, the small one shows when Settings › Pop-ups › Show allows it.
    func showMark(_ id: String, _ mark: Reminder.AgentMark, store: Store) {
        guard let r = store.reminder(id) else { return }
        let open = items.contains(.reminder(id)) || items.contains(.ran(id))
        ran.removeAll { $0 == id }
        receipts.removeValue(forKey: id)
        guard open || (!store.isPaused && store.popupPrefs.shows(.marks, for: r)) else { return apply() }
        let markedAt: Date?
        switch mark {
        case .seen: markedAt = r.seenAt
        case .done: markedAt = r.agentDoneAt
        case .dismissed: markedAt = r.closedAt
        }
        markQueue.removeAll { $0.id == id }
        markQueue.append((id, mark, markedAt ?? Date(), nil))
        self.store = store
        sync(store.isPaused ? [] : store.panelDue, store: store)
        announce("\(AlertContent.markWord(mark)): \(r.title)")
    }

    private func scheduleMarkExpiry() {
        markTimer?.cancel()
        let held = entry?.state.pointerInside == true
        let deadlines = markQueue.compactMap { mark -> Date? in
            if let shownAt = mark.shownAt {
                return held ? nil : shownAt.addingTimeInterval(PopupPrefs.markSeconds)
            }
            return mark.at.addingTimeInterval(PopupPrefs.undrawnMarkSeconds)
        }
        guard let next = deadlines.min() else { markTimer = nil; return }
        markTimer = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow))) } catch { return }
            self?.apply()
        }
    }

    func removeExpiredMarks(now: Date, held: Bool) {
        markQueue.removeAll { mark in
            if let shownAt = mark.shownAt { return PopupPrefs.markExpired(shownAt: shownAt, now: now, held: held) }
            return now.timeIntervalSince(mark.at) >= PopupPrefs.undrawnMarkSeconds
        }
        let remaining = Set(markQueue.map(\.id))
        items.removeAll {
            if case .mark(let id) = $0 { return !remaining.contains(id) }
            return false
        }
    }

    /// A note (the unreadable file): stays until dismissed; a newer note replaces it.
    func showNote(title: String, text: String, store: Store) {
        func isFileNote(_ title: String) -> Bool { title.hasPrefix("Reminders File") }
        if let note, isFileNote(note.title), !isFileNote(title) { return }  // news about a run never covers a file problem
        preview = nil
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
        guard held, let current, let wanted else { return wanted }
        if case .preview = wanted { return wanted }
        if case .preview = current { return wanted }
        if current == .block || items.contains(current) { return current }
        switch current {
        case .reminder(let id), .ran(let id):
            if items.contains(.mark(id)) { return .mark(id) }
        default: break
        }
        return nil
    }

    var presentationItems: [AlertItem] { preview.map { [AlertItem.preview($0)] } ?? items }

    private func apply() {
        guard !replacingPanel, let store else { return }
        let held = entry?.state.pointerInside == true
        removeExpiredMarks(now: Date(), held: held)
        let shown = presentationItems
        var target = preview == nil && isWaitingForPointer() ? nil : Self.target(shown, current: entry?.item, held: held)
        if target == nil, held, let entry {
            if entry.panel.frame.contains(NSEvent.mouseLocation) { holdReplacement(in: entry.panel.frame) }
            else { target = Self.target(shown, current: entry.item, held: false) }  // the pointer has left already
        }
        rows = target == .block ? shown : []
        let keys = Set(rows.map(\.key))
        if let expanded = block.expanded, !keys.contains(expanded) { block.expanded = nil }
        if !block.closed.isSubset(of: keys) { block.closed.formIntersection(keys) }
        revision += 1
        if entry?.item != target {
            drawn = []
            replacingPanel = true
            if let entry { remove(entry) }
            if case .preview = entry?.item, preview == nil { previewMove = PopupMove() }
            entry = target.flatMap { add($0, store: store) }
            replacingPanel = false
        } else if let entry, let host = entry.panel.contentView as? PDFirstMouseHostingView<AnyView> {
            host.rootView = root(entry.item, store: store, state: entry.state)  // the rows, a newer note
        }
        if items.isEmpty, move.hasPlacement { move = PopupMove() }
        refit()
        // Prune removed occurrences now. The view reports its drawn cards separately.
        recordPresentations(store, onScreen: [])
        scheduleMarkExpiry()
    }

    private func isWaitingForPointer() -> Bool {
        guard replacementHold?.isHolding(pointer: NSEvent.mouseLocation, now: .now) == true else {
            replacementHold = nil
            return false
        }
        return true
    }

    private func holdReplacement(in frame: NSRect) {
        let hold = PopupReplacementHold(frame: frame, closedAt: .now)
        replacementHold = hold
        Task { @MainActor [weak self] in
            while self?.replacementHold == hold {
                let next = ContinuousClock.now.advanced(by: .milliseconds(50))
                try? await Task.sleep(until: min(next, hold.until), clock: .continuous)
                guard let self, replacementHold == hold else { return }
                if !isWaitingForPointer() { apply(); return }
            }
        }
    }

    /// Keep a card's identity while a preview masks it or the window is being replaced. Only an actual
    /// row that has never appeared in this stretch of visibility is a new presentation.
    nonisolated static func presentations(previous: Set<Presentation>, wanted: Set<Presentation>, visible: [Presentation])
        -> (keeping: Set<Presentation>, appeared: [Presentation]) {
        let appeared = visible.filter { !previous.contains($0) }
        return (previous.intersection(wanted).union(visible), appeared)
    }

    func recordPresentations(_ store: Store, onScreen: [AlertItem], now: Date = Date()) {
        func reminder(_ item: AlertItem) -> (Presentation, Reminder)? {
            switch item {
            case .reminder(let id): return store.reminder(id).map { (.due(ReminderNotices.Fire($0)), $0) }
            case .ran(let id): return receipts[id].map { (.ran(ReminderNotices.Fire($0)), $0) }
            default: return nil
            }
        }
        let wanted = Set(items.compactMap { reminder($0)?.0 })
        let visible = onScreen.compactMap(reminder)
        let result = Self.presentations(previous: presented, wanted: wanted, visible: visible.map { $0.0 })
        presented = result.keeping
        for (key, r) in visible where result.appeared.contains(key) {
            switch key {
            case .due:
                store.presentReminderNotice(r)
                chime(r, now: now)
            case .ran: store.history.step(ReminderNotices.id(r), NoticeStep(what: .shown, who: .app, code: "ran"))
            }
        }
        for index in markQueue.indices where markQueue[index].shownAt == nil {
            let mark = markQueue[index]
            guard onScreen.contains(.mark(mark.id)), now.timeIntervalSince(mark.at) < PopupPrefs.undrawnMarkSeconds else { continue }
            markQueue[index].shownAt = now
        }
    }

    private func endReceipt(_ id: String, store: Store, what: NoticeStep.What, who: NoticeStep.Who, code: String? = nil) {
        guard let r = receipts.removeValue(forKey: id), presented.remove(.ran(ReminderNotices.Fire(r))) != nil else { return }
        store.history.step(ReminderNotices.id(r), NoticeStep(what: what, who: who, code: code))
    }

    private func close(_ item: AlertItem) {
        switch item {
        case .preview: preview = nil
        case .ran(let id):
            if let store { endReceipt(id, store: store, what: .closed, who: .you) }
            ran.removeAll { $0 == id }
            items.removeAll { $0 == item }
        case .mark(let id): markQueue.removeAll { $0.id == id }; items.removeAll { $0 == item }
        case .note: note = nil; items.removeAll { $0 == .note }
        case .reminder, .block: return
        }
        apply()
    }

    /// A later sync may replace this view before SwiftUI lays it out. Only the current view can report delivery.
    private func root(_ item: AlertItem, store: Store, state: PopupState) -> AnyView {
        let close: (AlertItem) -> Void = { [weak self] in self?.close($0) }
        let revision = self.revision
        let didDraw: ([AlertItem]) -> Void = { [weak self, weak state] visible in
            Task { @MainActor [weak self, weak state] in
                guard let self, let state, let store = self.store, self.revision == revision,
                      let entry, entry.state === state, entry.panel.isVisible else { return }
                drawn = visible
                recordPresentations(store, onScreen: visible)
                // One below the last drawn row still sounds: the card that counts it is there.
                for case .reminder(let id) in rows { if let r = store.reminder(id) { chime(r, now: Date()) } }
                scheduleMarkExpiry()
            }
        }
        let view = if item == .block {
            AnyView(AlertBlock(store: store, items: rows, note: note, marks: marks, block: block, state: state,
                               revision: revision, didDraw: didDraw, close: close))
        } else {
            AnyView(AlertContent(store: store, item: item, note: note, state: state, marks: marks) { close(item) }
                .onChange(of: revision, initial: true) { didDraw([item]) })
        }
        return AnyView(view.environment(\.pdFloats, floats.floats).environment(\.pdTheme, Look.theme))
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

    func mover(for item: AlertItem) -> PopupMove {
        if case .preview = item { return previewMove }
        return move
    }

    private func add(_ item: AlertItem, store: Store) -> Entry? {
        guard let screen = screen() else { return nil }
        let resolved = Self.resolve(item, store: store, styles: PopupCase.saved)
        let state = PopupState(resolved.style)
        state.forced = resolved.forced
        let move = mover(for: item)
        let panel = AlertNSPanel(contentRect: Self.placedFrame(for: item, state, in: screen.visibleFrame, move: move, block: block),
                                 styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false  // owned by `entry`; avoids AppKit double release on close()
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hasShadow = false  // the card draws its own, inside the window's transparent edge
        panel.backgroundColor = .clear
        panel.isOpaque = false
        let host = PDFirstMouseHostingView(rootView: root(item, store: store, state: state))
        host.sizingOptions = []
        panel.contentView = host
        state.onStyleChange = { [weak self] in self?.place() }
        state.onPointerLeft = { [weak self] in self?.apply() }  // a held change to or from the block
        panel.popupMove = move
        move.attach(to: panel, card: { size in Self.card(for: item, state, width: size.width) }, onDragChange: { [weak self] dragging in
            state.dragging = dragging
            if !dragging { self?.place() }
        })
        let entry = Entry(item: item, panel: panel, state: state)
        SupportPrompt.shared.makeWay()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        floats.attach(panel) { [weak state] in state?.onMenu = $0 }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25  // a fade only: no slide, so Reduce Motion needs no special case
            panel.animator().alphaValue = 1
        }
        return entry
    }

    private func remove(_ entry: Entry) {
        entry.panel.popupMove?.detach()
        entry.panel.popupMove = nil
        floats.detach(entry.panel)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            entry.panel.animator().alphaValue = 0
        }, completionHandler: {
            // close, not orderOut: a hidden panel keeps its SwiftUI view alive (a CPU leak).
            entry.panel.contentView = nil
            entry.panel.close()
        })
    }

    private static func shape(_ item: AlertItem, _ state: PopupState) -> PDNoticeStyle { item == .block ? .group : state.style.notice }

    /// The window where its style's goes; the card opens and closes inside it, so nothing here follows the content.
    // shortcut: follows the screen under the mouse now; per-screen placement if it matters.
    private func place() {
        guard !replacingPanel, let entry, let move = entry.panel.popupMove, let screen = screen() else { return }
        let frame = Self.placedFrame(for: entry.item, entry.state, in: screen.visibleFrame, move: move, block: block)
        if frame != entry.panel.frame { move.setFrame(frame, on: entry.panel) }
    }

    static func placedFrame(for item: AlertItem, _ state: PopupState, in visible: NSRect, move: PopupMove, block: PDNoticeBlock) -> NSRect {
        let style = Self.shape(item, state)
        let fallback = PopupLayout.frame(style, in: visible)
        let card = Self.card(for: item, state, width: fallback.width)
        if item == .block {
            let defaultRoom = fallback.height - style.inset
            let room = min(defaultRoom, move.roomBelow(defaultRoom, card: card, bottomMargin: PopupLayout.margin))
            if block.room != room { block.room = room }
        }
        return move.placed(fallback, card: card)
    }

    static func card(for item: AlertItem, _ state: PopupState, width: CGFloat) -> PopupMove.Card {
        let inset = shape(item, state).inset
        if case .mark = item {
            return PopupMove.Card(width: MarkToast.width, leftInset: width - inset - MarkToast.width)
        }
        return PopupMove.Card(width: PDNoticeStyle.width, leftInset: inset)
    }

    /// "Glass", once per reminder per fire, at most once per 5 s; Settings › General can turn it off.
    private func chime(_ r: Reminder, now: Date) {
        guard sounded[r.id] != r.fireAt else { return }
        sounded[r.id] = r.fireAt
        guard UserDefaults.standard.object(forKey: DefaultsKey.playSound) as? Bool ?? true, now.timeIntervalSince(lastSound) >= 5 else { return }
        lastSound = now
        playChime()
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

/// Two or more pop-ups as one card in the app's words: "N reminders due", a row per item, and the button to the main window. A row that came back,
/// failed or is a note is urgent: it starts open.
struct AlertBlock: View {
    let store: Store
    let items: [AlertItem]
    let note: (title: String, text: String)?
    var marks: [(id: String, mark: Reminder.AgentMark, at: Date)] = []
    let block: PDNoticeBlock
    let state: PopupState
    var revision = 0
    var didDraw: ([AlertItem]) -> Void = { _ in }
    let close: (AlertItem) -> Void

    var body: some View {
        let notice = notice
        let visible = visibleItems(for: notice)
        // "Dismiss All" runs every row's ✕ itself; the window goes with the last row (`AlertPanels.sync`).
        PDNoticeView(notice, style: .group, block: block, onDismiss: {}, onHover: { state.onCard = $0 })
            .onChange(of: revision, initial: true) { didDraw(visible) }
            .onChange(of: visible) { didDraw(visible) }
    }

    var visibleItems: [AlertItem] { visibleItems(for: notice) }

    private func visibleItems(for notice: PDNotice) -> [AlertItem] {
        Array(items.prefix(block.shown(notice.rows)))
    }

    var notice: PDNotice {
        let due = items.filter { if case .reminder = $0 { true } else { false } }.count
        let word = due == 0 ? "\(items.count) notices" : due == 1 ? "1 reminder due" : "\(due) reminders due"
        var group = PDNotice(word, role: due == 0 ? .news : .turn, symbol: "bell.badge")
        group.behavior = .alwaysOpen
        let urgent = state.rowUrgency(Dictionary(items.map {
            ($0, AlertPanels.resolve($0, store: store, styles: [:]).forced)
        }, uniquingKeysWith: { first, _ in first }))
        group.rows = items.map { item in
            var row = AlertContent(store: store, item: item, note: note, state: state, marks: marks) { close(item) }.notice(row: true)
            row.id = item.key
            row.urgent = urgent[item] == true
            return row
        }
        group.primary = PDNoticeAction("Open Agent Reminders", symbol: "macwindow", prominent: true, tip: "Open the window with every reminder") { MainWindow.shared.show() }
        group.close = PDNoticeAction("Dismiss All", tip: "Dismiss every reminder here: they will not happen. Reopen them from Dismissed.")
        group.close?.disabled = group.rows.contains { $0.close?.disabled == true }
        return group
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

/// The Snooze choices (§3.1) for the pop-up's button beside Snooze (`items`), the status menu and the status panel's row menu. Custom… opens the editor (phase 2B).
enum SnoozeMenu {
    @MainActor static func choices(_ store: Store, _ id: String, dueAt: Date? = nil) -> [(id: String, title: String, run: () -> Void)] {
        Remind.Option.snooze.map { option in (option.rawValue, option.title, { store.snooze([id], option, dueAt: dueAt) }) }
            + [("custom", "Custom…", { ReminderEditor.show(store: store, id: id) })]
    }

    @MainActor static func items(_ store: Store, _ id: String) -> [PDMenuItem] {
        let choices = choices(store, id)
        return choices.dropLast().map { PDMenuItem($0.title, run: $0.run) }
            + [.divider] + choices.suffix(1).map { PDMenuItem($0.title, run: $0.run) }
    }

    @MainActor static func make(_ store: Store, _ r: Reminder) -> NSMenu {
        let menu = NSMenu()
        for option in Remind.Option.snooze { menu.addItem(ClosureMenuItem(title: option.title) { if store.isCurrent(r) { store.snooze([r.id], option, dueAt: r.dueAt) } }) }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Custom…") { ReminderEditor.show(store: store, id: r.id) })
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

    /// Where a line has little room: `listLine`, but a command keeps its text.
    var summary: String { action == .command ? context : listLine }

    /// "Resume Claude 0f3c… · deploy-soak · app".
    var listLine: String {
        [actionText, sessionName ?? (createdBy == "user" ? "by you" : "by agent"), (originFolder as NSString).lastPathComponent].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var actionText: String {
        switch action {
        case .resume: "Resume \(agent.title) \((sessionID ?? "").prefix(4))…"
        case .new: "New \(agent.title) session"
        case .remind: "Reminder only"
        case .command: "Run a command"
        }
    }

    /// What a click runs, before the click: agent, session prefix, folder; the notes' first line for remind-only. The
    /// setting session's name goes last (first for remind-only, with the folder's name, so long notes can't cut it off).
    var context: String {
        let base = action == .remind ? notes.split(separator: "\n").first.map(String.init) ?? "Reminder only" : runs
        guard let sessionName else { return base }
        guard action == .remind else { return "\(base) · \(sessionName)" }
        return ([sessionName, (originFolder as NSString).lastPathComponent, base].filter { !$0.isEmpty }).joined(separator: " · ")
    }

    /// What a click runs, without the setting session's name.
    var runs: String {
        switch action {
        case .resume: "Resume \(agent.title) session \((sessionID ?? "").prefix(4))… · \(folder)"
        case .new: "New \(agent.title) session · \(folder)"
        case .command: "Run \(command.split(separator: "\n").first.map(String.init) ?? "") · \(folder)"
        case .remind: "Reminder only"
        }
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

/// One pop-up's content (§5) in the app's words, drawn by the design system in the pop-up's style: the state word and the due
/// line, the title, what a click runs, the launch error or the notes, the buttons. An agent's mark is the small one (`MarkToast`).
struct AlertContent: View {
    let store: Store
    let item: AlertItem
    let note: (title: String, text: String)?
    let state: PopupState
    /// The agent marks shown now (`.mark` items).
    var marks: [(id: String, mark: Reminder.AgentMark, at: Date)] = []
    /// The note's and the preview's ✕ (every preview button too).
    let onClose: () -> Void

    var body: some View {
        let notice = notice()
        if case .mark = item {
            MarkToast(notice: notice, state: state)
                .padding(.horizontal, PDNoticeStyle.hairline.inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        } else {
            PDNoticeView(notice, style: state.style.notice, compact: true, pinned: state.pinned, onDismiss: { notice.close?.run?() },
                         onPin: { state.pinned.toggle() }, onHover: { state.onCard = $0 })
        }
    }

    /// `row`: in the group block, where the title is a row's. Alone, the title is the pop-up's biggest line. An open Capsule has a line for what a
    /// click runs and one for the time and session; the others say it in one.
    func notice(row: Bool = false) -> PDNotice {
        var n = content(oneLine: row || state.style == .hairline)
        if case .mark = item { return n }
        if !row {
            (n.headline, n.title) = (n.title, nil)
            if state.style == .capsule {
                (n.title, n.place) = (n.place, nil)
                n.subtitle = Self.line(n.who, n.subtitle)
            }
        }
        if state.forced { n.behavior = .alwaysOpen }
        return n
    }

    private static func line(_ parts: String?...) -> String? {
        let words = parts.compactMap { $0 }.filter { !$0.isEmpty }
        return words.isEmpty ? nil : words.joined(separator: " · ")
    }

    private func content(oneLine: Bool) -> PDNotice {
        switch item {
        case .reminder(let id):
            return store.reminder(id).map { reminderNotice($0, oneLine: oneLine) } ?? PDNotice("", role: .turn, symbol: "bell")
        case .note:
            var n = PDNotice("File problem", role: .fix, symbol: "exclamationmark.triangle")
            (n.title, n.place, n.quote, n.quoteLines) = (note?.title ?? "", "reminders.json", note?.text, 5)
            if note?.title.hasPrefix("Reminders File") == false {  // news about a reminder (`Store.notify`), no file problem
                n = PDNotice("Notice", role: .news, symbol: "info.circle")
                (n.title, n.quote, n.quoteLines) = (note?.title ?? "", note?.text, 5)
            }
            n.close = PDNoticeAction("Dismiss", symbol: "xmark", tip: "Dismiss this note", run: onClose)
            return n
        case .ran(let id):
            guard let r = store.reminder(id) else { return PDNotice("", role: .news, symbol: "bolt.circle") }
            let look = Self.state(.ranAutomatically, snoozed: false)
            var n = PDNotice(r.agentPhase == nil ? look.word : "Automation ran", role: look.role, symbol: look.symbol)
            n.kind = PDKind("", icon: PDIcon(r.actionSymbol))
            (n.title, n.place, n.who) = (r.title, oneLine ? r.effective.summary : r.effective.runs, r.launchedAt.map { Remind.label($0, now: store.now) })
            n.subtitle = Self.line(r.agentPhase == .ran ? "Waiting for the agent" : nil, oneLine ? nil : r.sessionName)
            if let log = store.outputLog(r) {
                n.primary = PDNoticeAction("Show Output", symbol: "doc.text", prominent: true, tip: "Open the command's output", short: "Output") { NSWorkspace.shared.open(log) }
            }
            n.actions = [PDNoticeAction("Details", symbol: "info.circle", display: .title, tip: "Show the reminder") { MainWindow.shared.show(select: r.id) }]
            n.close = PDNoticeAction("Close", symbol: "xmark", tip: "Close this note", run: onClose)
            return n
        case .mark(let id):
            guard let r = store.reminder(id), let mark = marks.last(where: { $0.id == id })?.mark else { return PDNotice("", role: .news, symbol: "eye") }
            return Self.markNotice(r, mark, close: onClose)
        case .preview(let popupCase):
            return Self.preview(popupCase, close: onClose)
        case .block:
            return PDNotice("", role: .turn, symbol: "bell")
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
    static func markNotice(_ r: Reminder, _ mark: Reminder.AgentMark, close: @escaping () -> Void) -> PDNotice {
        let (symbol, role): (String, PDRole) = switch mark {
        case .seen: ("eye", .waiting)
        case .done: ("checkmark.circle", .done)
        case .dismissed: ("xmark.circle", .quiet)
        }
        var n = PDNotice(markWord(mark), role: role, symbol: symbol)
        (n.title, n.quote) = (r.title, r.agentNote ?? r.agentWho)
        n.close = PDNoticeAction("Close", symbol: "xmark", tip: "Close this note", run: close)
        return n
    }

    /// The case's state word, symbol and role: the user's turn while it is due, news once it ran by itself.
    static func state(_ popupCase: PopupCase, snoozed: Bool) -> (word: String, symbol: String, role: PDRole) {
        switch popupCase {
        case .due: ("Reminder due", "clock.arrow.circlepath", .turn)
        case .returned: snoozed ? ("Back from snooze", "arrow.uturn.backward.circle", .turn) : ("Still due", "exclamationmark.circle", .turn)
        case .ranAutomatically: ("Ran automatically", "bolt.circle", .news)
        }
    }

    private func reminderNotice(_ r: Reminder, oneLine: Bool) -> PDNotice {
        let failure = store.failures[r.id]
        let run = r.effective  // a late rule's prompt or command in place
        let late = store.lateNote(r)
        var look = Self.state(PopupCase.of(r, now: store.now), snoozed: r.snoozedUntil != nil)
        if let failure {
            look = failure.automatic ? ("Automatic run failed", "bolt.trianglebadge.exclamationmark", .fix) : (Look.failed(run).text, "exclamationmark.triangle", .fix)
        } else if late != nil {
            look = r.appliedRule != nil ? ("Late", "clock.badge.exclamationmark", .turn) : ("Not run automatically", "bolt.slash", .turn)
        }
        var n = PDNotice(look.word, role: look.role, symbol: look.symbol)
        n.kind = PDKind("", icon: PDIcon(run.actionSymbol))
        (n.title, n.place, n.who) = (r.title, oneLine ? run.summary : run.runs, r.dueLine(now: store.now))
        if !oneLine { n.subtitle = Self.line(r.sessionName, run.action == .remind && r.sessionName != nil ? (r.originFolder as NSString).lastPathComponent : nil) }
        let quote = [failure?.message ?? late, run.action == .remind && !run.notes.isEmpty ? run.notes : nil].compactMap { $0 }
        n.quote = quote.isEmpty ? nil : quote.joined(separator: "\n")

        let buttons = Self.reminderButtons(r, store: store, style: state.style)
        n.primary = buttons.first?.action
        n.actions = buttons.dropFirst().dropLast().map(\.action)
        n.close = buttons.last?.action
        return n
    }

    enum ReminderButton: String {
        case run, done, output, startNew, snooze, snoozeOptions, details, copy, dismiss
    }

    /// In pop-up order: the primary action, then the row's buttons, then the close button.
    static func reminderButtons(_ r: Reminder, store: Store, style: PopupStyle, fromHistory: Bool = false) -> [(id: ReminderButton, action: PDNoticeAction)] {
        let failure = store.failures[r.id]
        let busy = store.launching.contains(r.id)
        let blocked = store.fileProblem != nil
        let run = r.effective
        let dueAt = fromHistory ? r.dueAt : nil
        let historyDue = dueAt.map { String(ReminderNotices.seconds($0)) }

        func off(_ action: PDNoticeAction, _ disabled: Bool = false) -> PDNoticeAction {
            var action = action
            action.disabled = blocked || disabled
            return action
        }
        let done = off(PDNoticeAction("Done", symbol: "checkmark", display: run.action == .remind ? .titleAndIcon : .title, prominent: run.action == .remind,
                                      tip: "Mark as Done: it happened", short: run.action == .remind ? "Done" : nil) { store.close([r.id], .done, dueAt: dueAt) })
        var buttons: [(id: ReminderButton, action: PDNoticeAction)] = []
        if run.action == .remind {
            buttons.append((.done, done))
        } else {
            let command = run.action == .command, again = command ? "Run Again" : "Try Again", starting = command ? "Running…" : "Starting…"
            buttons.append((.run, off(PDNoticeAction(busy ? starting : failure == nil ? run.primaryTitle : again, symbol: failure == nil ? run.primarySymbol : "arrow.clockwise", prominent: true,
                                           tip: "\(run.primaryTitle): \(run.context)", short: busy ? starting : failure == nil ? run.shortTitle : again) { store.run(r.id, historyDue: historyDue) }, busy)))
            if let log = failure?.output {
                buttons.append((.output, PDNoticeAction("Show Output", symbol: "doc.text", display: .title, tip: "Open the command's output") { NSWorkspace.shared.open(log) }))
            }
            if failure?.error?.offersNewSession == true {
                buttons.append((.startNew, off(PDNoticeAction("Start New Session", symbol: "plus.bubble", display: .title, tip: "Start a new session with the same prompt") { store.run(r.id, startNew: true, historyDue: historyDue) }, busy)))
            }
        }
        let option = store.defaultSnooze
        buttons.append((.snooze, off(PDNoticeAction("Snooze", symbol: "moon.zzz", display: .title, tip: "Snooze for \(option.title.lowercased())", inMenu: true) { store.snooze([r.id], option, dueAt: dueAt) })))
        buttons.append((.snoozeOptions, off(PDNoticeAction("Snooze Options", symbol: "moon.zzz", display: .icon, tip: "Snooze until another time", menu: SnoozeMenu.items(store, r.id)))))
        if run.action != .remind { buttons.append((.done, done)) }
        // An icon on Hairline and when Start New Session needs the room.
        buttons.append((.details, PDNoticeAction("Details", symbol: "info.circle", display: style == .hairline || failure?.error?.offersNewSession == true ? .icon : .title, tip: "Show the reminder and its full prompt") { MainWindow.shared.show(select: r.id) }))
        let feedback: Store.CopyFeedback = fromHistory ? .menu : .popup
        let copied = store.copiedForAgent == r.id && store.copyFeedback == feedback
        var copy = PDNoticeAction(copied ? "Copied" : Store.copyForAgentTitle, symbol: copied ? "checkmark" : "doc.on.doc",
                                  display: .icon, tip: Store.copyForAgentTip) { store.copyForAgent(r.id, feedback: feedback) }
        copy.disabled = !store.canCopyForAgent(r.id)
        buttons.append((.copy, copy))
        buttons.append((.dismiss, off(PDNoticeAction("Dismiss Reminder", symbol: "xmark", tip: "Dismiss Reminder: it will not happen") { store.close([r.id], .dismissed, dueAt: dueAt) }, busy)))
        return buttons
    }

    /// Settings' Preview: made-up data, every button closes it.
    static func preview(_ popupCase: PopupCase, close: @escaping () -> Void) -> PDNotice {
        let look = state(popupCase, snoozed: true), tip = "Preview: closes it", ran = popupCase == .ranAutomatically
        var n = PDNotice(look.word, role: look.role, symbol: look.symbol)
        n.kind = PDKind("", icon: ran ? "terminal" : "arrow.uturn.backward")
        n.title = ran ? "Back up the notes folder" : "Check the deploy soak on staging"
        n.place = ran ? "Run rsync -a ~/Notes/ ~/Backups/Notes/ · ~/Code/app" : "Resume Claude session 0f3c… · ~/Code/app"
        n.who = popupCase == .returned ? "was due 1h ago" : "now"
        if ran {
            n.primary = PDNoticeAction("Show Output", symbol: "doc.text", prominent: true, tip: tip, short: "Output", run: close)
        } else {
            n.primary = PDNoticeAction("Resume Session", symbol: "play.fill", prominent: true, tip: tip, short: "Resume", run: close)
            n.actions = [PDNoticeAction("Snooze", symbol: "moon.zzz", display: .title, tip: tip, run: close),
                         PDNoticeAction("Snooze Options", symbol: "moon.zzz", display: .icon, tip: tip, menu: Remind.Option.snooze.map { PDMenuItem($0.title, run: close) }),
                         PDNoticeAction("Done", symbol: "checkmark", display: .title, tip: tip, run: close)]
        }
        n.actions.append(PDNoticeAction("Details", symbol: "info.circle", display: .title, tip: tip, run: close))
        n.close = PDNoticeAction("Close Preview", symbol: "xmark", tip: "Close the preview", run: close)
        return n
    }
}
