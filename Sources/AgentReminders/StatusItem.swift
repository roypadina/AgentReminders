import AppKit
import AgentRemindersCore
import SwiftUI

/// The menu-bar icon. Left click toggles the status panel in a popover; right click or Control-click opens a menu
/// (MBX-13, MBX-14). AppKit, not `MenuBarExtra`: that has no right-click menu and can't be closed from code.
@MainActor
final class StatusItem: NSObject, NSPopoverDelegate {
    static let shared = StatusItem()
    private var store: Store?
    private var item: NSStatusItem?
    private let popover = NSPopover()
    /// While the popover is open: a click anywhere else or Escape closes it, even when the panel isn't key or focused
    /// (`.transient` and `onExitCommand` alone missed clicks in other apps and Escape without a focused view).
    private var closeMonitors: [Any] = []
    private var resignObserver: NSObjectProtocol?
    private var activeObserver: NSObjectProtocol?
    /// The packaged template glyph (phase 2B; the SF Symbol until then and when running unbundled): its dot shows only while
    /// a reminder is due (`glyphDue`).
    private static let base = NSImage(named: "menubar") ?? NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
    private let glyph = base.map { StatusItem.glyph($0, dot: false) }
    private let glyphDue = base.map { StatusItem.glyph($0, dot: true) }

    func install(store: Store) {
        self.store = store
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "Agent Reminders"
        item.behavior = .removalAllowed  // ⌘-drag out hides it; the app keeps running, reopening it shows the window (MBX-9)
        if let button = item.button {
            button.target = self
            button.action = #selector(clicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        }
        popover.behavior = .transient
        popover.delegate = self
        self.item = item
        render()
    }

    var popoverShown: Bool { popover.isShown }
    /// The icon's window, where a snoozed support card flies to; nil while the icon is hidden.
    var iconWindow: NSWindow? { item?.isVisible == true ? item?.button?.window : nil }

    /// Before any window opens (AccessoryWindows) and on Escape.
    func closePopover() {
        if popover.isShown { popover.performClose(nil) }
    }

    /// Shape carries the state (MBX-5): a dot and the count while reminders are due, dimmed while alerts are paused.
    private func render() {
        guard let store, let button = item?.button else { return }
        withObservationTracking {
            let due = store.due.count
            button.image = due > 0 ? glyphDue : glyph
            button.title = due > 0 && store.showCount ? "\(due)" : ""
            button.appearsDisabled = store.isPaused
            button.setAccessibilityLabel(store.menuBarLabel)
            // No toolTip: on macOS 27 a status-item tooltip can stick on screen and follow the pointer (stray banner).
        } onChange: { [weak self] in
            Task { @MainActor in self?.render() }  // fires once, before the change lands: re-read and re-subscribe
        }
    }

    /// `base`, plus a filled 5 pt dot with a cleared ring at (14.8, 3.4) of 18 × 18, top-down, when `dot`. A shape, not a
    /// colour: the bar tints the template (MBX-5).
    static func glyph(_ base: NSImage, dot: Bool) -> NSImage {
        let image = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            let centre = NSPoint(x: rect.width * 14.8 / 18, y: rect.height * (1 - 3.4 / 18))
            if dot {  // Agent Reminders' base has no dot of its own: clear a ring only around the drawn one
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: NSRect(x: centre.x - 3.2, y: centre.y - 3.2, width: 6.4, height: 6.4)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: centre.x - 2.5, y: centre.y - 2.5, width: 5, height: 5)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true { showMenu() } else { togglePopover(sender) }
    }

    private func togglePopover(_ button: NSStatusBarButton) {
        guard let store else { return }
        if popover.isShown { popover.performClose(nil); return }
        store.tick()  // the file may have changed since the last tick (an agent just added a reminder)
        let host = NSHostingController(rootView: StatusPanelView(store: store))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        // User click only: arrows and Return need a key window. Not `activate()`: on macOS 14+ that is a request the front app
        // (Ghostex, Mail…) never granted, so the first menu opened in the panel forced the activation, which closed that menu
        // (traced, 0.7.0 dev builds).
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        watchForClose()
    }

    private func watchForClose() {
        guard closeMonitors.isEmpty else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            Task { @MainActor in self?.closePopover() }  // another app, the desktop, another menu-bar item
        }) { closeMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53, let self, self.popover.isShown else { return event }  // 53 = Escape
            self.closePopover()
            return nil
        }) { closeMonitors.append(local) }
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.closePopover() }
        }
        // Activation lands after show(): key the panel then, or the first click only makes it key and dismisses the menu it opened.
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.makePanelKey() }
        }
    }

    private func makePanelKey() {
        guard popover.isShown, let window = popover.contentViewController?.view.window, !window.isKeyWindow else { return }
        window.makeKey()
    }

    func popoverDidShow(_ notification: Notification) {
        makePanelKey()
        SupportPrompt.shared.popoverShown()
    }

    /// A closed popover drops its SwiftUI view, so it stops re-rendering on every store change.
    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
        closeMonitors.forEach(NSEvent.removeMonitor)
        closeMonitors = []
        for observer in [resignObserver, activeObserver].compactMap({ $0 }) { NotificationCenter.default.removeObserver(observer) }
        resignObserver = nil
        activeObserver = nil
        SupportPrompt.shared.popoverClosed()
    }

    /// Order per MBX-11 and §7.1: the due reminders, actions, Pause, then Guide, Settings, updates, About, Quit last.
    /// Rebuilt per click so it shows the current state.
    private func showMenu() {
        guard let item, let menu = makeMenu() else { return }
        closePopover()
        // shortcut: set-then-clear `menu` is the community way to open a status menu (popUpStatusItemMenu is deprecated);
        // re-test on each macOS.
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    /// One due reminder's actions (MBX-22: everything a panel does): the status menu's submenu, the status panel's row menu
    /// (without the primary action, which is the row's button). An open menu does not follow the file, so each item that changes
    /// something first checks that `r` is still what it was (`Store.isCurrent`).
    static func reminderMenu(_ store: Store, _ r: Reminder, primary: Bool = true) -> NSMenu {
        let menu = NSMenu()
        if primary, r.effective.action != .remind {
            let run = ClosureMenuItem(title: r.effective.primaryTitle) { if store.isCurrent(r, runs: true) { store.run(r.id) } }
            run.isEnabled = !store.launching.contains(r.id)
            menu.addItem(run)
            if store.failures[r.id]?.error?.offersNewSession == true {
                let fresh = ClosureMenuItem(title: "Start New Session") { if store.isCurrent(r, runs: true) { store.run(r.id, startNew: true) } }
                fresh.isEnabled = run.isEnabled
                menu.addItem(fresh)
            }
        }
        let snooze = NSMenuItem(title: "Snooze", action: nil, keyEquivalent: "")
        snooze.submenu = SnoozeMenu.make(store, r)
        menu.addItem(snooze)
        menu.addItem(ClosureMenuItem(title: "Mark as Done") { if store.isCurrent(r) { store.close([r.id], .done, dueAt: r.dueAt) } })
        menu.addItem(ClosureMenuItem(title: "Dismiss") { if store.isCurrent(r) { store.close([r.id], .dismissed, dueAt: r.dueAt) } })
        if store.fileProblem != nil { menu.items.forEach { $0.isEnabled = false } }  // changes are off (`Store.fileProblem`)
        let copy = ClosureMenuItem(title: Store.copyForAgentTitle) { store.copyForAgent(r.id) }
        copy.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        copy.toolTip = Store.copyForAgentTip
        copy.isEnabled = store.canCopyForAgent(r.id)
        menu.addItem(copy)
        menu.addItem(ClosureMenuItem(title: "Show Details") { MainWindow.shared.show(select: r.id) })
        menu.autoenablesItems = false
        return menu
    }

    /// The right-click menu, also the panel's ⋯ menu, so both match.
    func makeMenu() -> NSMenu? {
        guard let store else { return nil }
        let menu = NSMenu()
        let due = store.due
        if !due.isEmpty {
            menu.addItem(.sectionHeader(title: due.count == 1 ? "1 Reminder Due" : "\(due.count) Reminders Due"))
            for r in due.prefix(8) {
                let entry = NSMenuItem(title: r.title, action: nil, keyEquivalent: "")
                entry.image = NSImage(systemSymbolName: r.actionSymbol, accessibilityDescription: nil)
                entry.submenu = Self.reminderMenu(store, r)
                menu.addItem(entry)
            }
            if due.count > 8 { menu.addItem(ClosureMenuItem(title: "\(due.count - 8) More in Agent Reminders…") { MainWindow.shared.show() }) }
            menu.addItem(.separator())
        }
        let new = ClosureMenuItem(title: "New Reminder…") { ReminderEditor.show(store: store, id: nil) }
        if store.fileProblem != nil { new.action = nil }  // auto-enabling greys out an item without an action
        menu.addItem(new)
        menu.addItem(ClosureMenuItem(title: "Open Agent Reminders") { MainWindow.shared.show() })
        menu.addItem(ClosureMenuItem(title: MainFilter.history.title, key: "y") { MainWindow.shared.show(history: true) })
        let pause = NSMenu()
        pause.autoenablesItems = false
        for (title, option) in [("1 Hour", Remind.Option.hour1), ("Until Tomorrow 9:00", .tomorrow)] {
            pause.addItem(ClosureMenuItem(title: title) { store.pause(until: option.date(from: Date())) })
        }
        pause.addItem(.separator())
        let resume = ClosureMenuItem(title: "Resume") { store.pause(until: nil) }
        resume.isEnabled = store.isPaused
        pause.addItem(resume)
        let pauseItem = NSMenuItem(title: "Pause Alerts", action: nil, keyEquivalent: "")
        pauseItem.submenu = pause
        menu.addItem(pauseItem)
        if store.isPaused, let until = store.pausedUntil {
            menu.addItem(NSMenuItem(title: "Paused until \(Remind.label(until, now: Date()))", action: nil, keyEquivalent: ""))
        }
        menu.addItem(.separator())
        if SupportPrompt.shared.feedbackShowing {  // the feedback card is mouse-only; same four answers here
            menu.addItem(.sectionHeader(title: "Feedback for Agent Reminders"))
            menu.addItem(ClosureMenuItem(title: "Report a Bug…") { FeedbackCardPanel.answer(.report(.bug)) })
            menu.addItem(ClosureMenuItem(title: "Request a Feature…") { FeedbackCardPanel.answer(.report(.feature)) })
            menu.addItem(ClosureMenuItem(title: "Not Now") { FeedbackCardPanel.answer(.notNow) })
            menu.addItem(ClosureMenuItem(title: "Don't Ask Again") { FeedbackCardPanel.answer(.never) })
            menu.addItem(.separator())
        }
        if SupportPrompt.shared.showing {  // the Ko-fi card is mouse-only too, and its announcement names this menu
            menu.addItem(.sectionHeader(title: "Support Agent Reminders"))
            menu.addItem(ClosureMenuItem(title: "Tip a Coffee ☕") { SupportPrompt.shared.answerFromMenu(.support) })
            menu.addItem(ClosureMenuItem(title: "Ask Me in 2 Weeks") { SupportPrompt.shared.answerFromMenu(.snooze) })
            menu.addItem(ClosureMenuItem(title: "Nope, Don't Ask Again") { SupportPrompt.shared.answerFromMenu(.never) })
            menu.addItem(.separator())
        }
        let guide = ClosureMenuItem(title: "Agent Reminders Guide") { GuideWindow.showTour() }
        guide.keyEquivalentModifierMask = []  // no modifier, so ⌥ swaps in the alternate below
        menu.addItem(guide)
        let allNews = ClosureMenuItem(title: "Show All What's New Pages") { GuideWindow.showAllNews() }  // unreleased ones too, for review
        allNews.keyEquivalentModifierMask = .option
        allNews.isAlternate = true
        menu.addItem(allNews)
        if GuideLauncher.hasNews {
            let news = ClosureMenuItem(title: "What's New in Agent Reminders") { GuideWindow.showNews() }
            if GuideLauncher.hasPendingNews { news.badge = NSMenuItemBadge(string: "New") }
            menu.addItem(news)
        }
        menu.addItem(ClosureMenuItem(title: "Settings…", key: ",") { SettingsWindow.shared.show() })
        let update = ClosureMenuItem(title: Updates.menuTitle) { Updates.menuAction() }
        if !Updates.notice.canCheck { update.action = nil }
        menu.addItem(update)
        let bug = ClosureMenuItem(title: FeedbackKind.bug.menuTitle) { FeedbackWindow.show(.bug) }
        bug.keyEquivalentModifierMask = []  // no modifier, so ⌥ swaps in the alternate below
        menu.addItem(bug)
        let preview = ClosureMenuItem(title: "Show Feedback Prompt Now") { SupportPrompt.shared.presentFeedback(record: false) }  // no ask recorded
        preview.keyEquivalentModifierMask = .option
        preview.isAlternate = true
        menu.addItem(preview)
        menu.addItem(ClosureMenuItem(title: FeedbackKind.feature.menuTitle) { FeedbackWindow.show(.feature) })
        menu.addItem(ClosureMenuItem(title: "About Agent Reminders") { AboutWindow.show() })
        menu.addItem(ClosureMenuItem(title: "Support on Ko-fi ☕") { SupportPrompt.shared.openKofi() })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Quit Agent Reminders", key: "q") { NSApp.terminate(nil) })
        return menu
    }
}
