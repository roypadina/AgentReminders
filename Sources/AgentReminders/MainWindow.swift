import AppKit
import OSLog
import SwiftUI

/// Real windows from a menu-bar-only app (MBX-15): Dock icon and menu bar while one is open, back to
/// `.accessory` when the last one closes. Alert panels can't become main, so they don't count.
@MainActor
final class AccessoryWindows: NSObject, NSWindowDelegate {
    static let shared = AccessoryWindows()
    static let log = Logger(subsystem: "com.padina.agentreminders", category: "activation")
    /// The Store's manager, so Edit > Undo reaches every reminder change from any window.
    var undoManager: UndoManager?

    func show(_ window: NSWindow) {
        StatusItem.shared.closePopover()  // every window entry point: status panel, menus, links, Welcome
        window.delegate = self
        NSApp.setActivationPolicy(.regular)
        // Forceful, as the status panel: a user action, and macOS 14+ often refused the `activate()` request (window behind).
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        keepFront(window)
    }

    /// shortcut: ~0.5 s after the .accessory → .regular switch macOS hands activation back to the previous app (traced:
    /// Settings behind Ghostex, no click). Take it back once, within 1.5 s of the show, and only if there was no click or key
    /// press anywhere since (asked of the window server when activation goes, so no event monitor can lose the race: a click in
    /// Edge stole focus back, traced); drop when macOS stops.
    private func keepFront(_ window: NSWindow) {
        let shown = Date()
        var done = false
        let observer = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let elapsed = Date().timeIntervalSince(shown)
                let input = [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
                    .map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0
                guard !done, elapsed < 1.5, input > elapsed, window.isVisible else { return }
                done = true
                Self.log.notice("keepFront: took activation back from \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-", privacy: .public) \(Int(elapsed * 1000)) ms after showing \(window.title, privacy: .public)")
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { NotificationCenter.default.removeObserver(observer) }
    }

    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        let others = NSApp.windows.contains { $0 !== closing && $0.isVisible && $0.canBecomeMain }
        if !others { NSApp.setActivationPolicy(.accessory) }
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { undoManager }
}

/// The main window: AppKit-hosted so it opens from the status panel, the alert panels and a Finder reopen
/// without a SwiftUI scene. Closing keeps the window (`isReleasedWhenClosed = false`), so it reopens as left.
@MainActor
final class MainWindow {
    static let shared = MainWindow()
    var store: Store?  // set once at launch
    private var window: NSWindow?
    var isVisible: Bool { window?.isVisible == true }
    /// The window while it is key: a sheet's parent.
    var keyWindow: NSWindow? { window?.isKeyWindow == true ? window : nil }

    func show(select id: String? = nil, history: Bool = false) {
        guard let store else { return }
        if history { store.revealHistory() }
        else if let id { store.reveal(id) }
        if window == nil {
            let host = NSHostingController(rootView: MainView(store: store, filter: history ? .history : nil))
            host.sceneBridgingOptions = [.toolbars, .title]  // SwiftUI .toolbar / .navigationTitle drive the NSWindow
            let w = RemindersWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            w.toolbarStyle = .unified
            w.title = "Agent Reminders"
            w.isReleasedWhenClosed = false
            w.contentMinSize = NSSize(width: 640, height: 400)
            w.setContentSize(NSSize(width: 780, height: 520))
            w.center()
            w.setFrameAutosaveName("main")
            window = w
        }
        if let window { AccessoryWindows.shared.show(window) }
    }
}

/// The toolbar search is native AppKit chrome, so Command-F also works when no SwiftUI card has focus.
/// `characters` with Command held is Latin on a Hebrew or Russian keyboard layout too.
final class RemindersWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
        if modifiers == .command, event.characters?.lowercased() == "f",
           let search = toolbar?.items.lazy.compactMap({ $0 as? NSSearchToolbarItem }).first {
            search.beginSearchInteraction()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
