import AppKit
import AgentRemindersCore
import PadinaDesignSystem
import SwiftUI
import XCTest
@testable import AgentReminders

/// Dev-only: renders the alert panels (each pop-up style) and the status panel offscreen from `Fixtures` (generic data only), light and dark.
/// Nothing is shown on screen: the views go into an unordered borderless window. Skipped unless RENDER_DIR=<output dir>:
///   RENDER_DIR=$TMPDIR/agent-reminders-renders swift test --filter ScreenshotRenderTests
@MainActor
final class ScreenshotRenderTests: XCTestCase {
    // Give native switches their active appearance in the offscreen Welcome render.
    private final class FrontWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override var canBecomeKey: Bool { true }
        @objc func _hasActiveAppearance() -> Bool { true }
        @objc func _hasKeyAppearance() -> Bool { true }
        @objc func _hasMainAppearance() -> Bool { true }
        @objc func hasKeyAppearance() -> Bool { true }
        @objc func hasMainAppearance() -> Bool { true }
    }

    override func setUp() {
        PDApp.icon = NSImage(contentsOf: Self.repo.appendingPathComponent("Assets/icons/AppIcon-1024.png"))  // a renderer has no app icon
        PDApp.name = "Agent Reminders"
    }

    func test_renderCopyForAgent() throws {
        guard let path = ProcessInfo.processInfo.environment["RENDER_COPY_FOR_AGENT"] else { throw XCTSkip("set RENDER_COPY_FOR_AGENT to render") }
        let dir = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for dark in [false, true] {
            func save(_ name: String, _ view: some View, _ size: NSSize) throws {
                try render(view, size: size, dark: dark, to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
            }
            for copied in [false, true] {
                let suffix = copied ? "-copied" : ""
                for style in PopupStyle.allCases {
                    let store = Fixtures.sampleStore()
                    let id = "1a2b3c4d"
                    if copied { store.copyForAgent(id, feedback: .popup) }
                    let panel = popup(store, .reminder(id), style: style, open: true)
                    try save("\(style.rawValue)\(suffix)", panel.view, panel.size)

                    // Exercise the worst case: both recovery actions are present.
                    let failed = "4d5e6f70"
                    store.failures[failed]?.output = dir.appendingPathComponent("sample-output.log")
                    if copied { store.copyForAgent(failed, feedback: .popup) }
                    let failure = popup(store, .reminder(failed), style: style, open: true)
                    try save("\(style.rawValue)-failed\(suffix)", failure.view, NSSize(width: failure.size.width, height: 320))
                }
                let store = Fixtures.groupStore(count: 3)
                if copied { store.copyForAgent("9a000001", feedback: .popup) }
                let block = PDNoticeBlock(compact: true)
                block.expanded = "reminder-9a000001"
                let group = AlertBlock(store: store, items: (1...3).map { .reminder("9a00000\($0)") }, note: nil,
                                       block: block, state: PopupState(.hairline)) { _ in }
                try save("group\(suffix)", group.padding(.top, 20), NSSize(width: Self.popupWidth, height: 330))

                let editor = Fixtures.sampleStore()
                if copied { editor.copyForAgent("1a2b3c4d", feedback: .editor) }
                try save("editor\(suffix)", ReminderEditorView(store: editor, request: EditorRequest(reminderID: "1a2b3c4d"),
                                                               home: dir.path, recent: { [] }), NSSize(width: 480, height: 730))
            }

            let store = Fixtures.sampleStore()
            store.failures["4d5e6f70"]?.output = dir.appendingPathComponent("sample-output.log")
            let group = AlertBlock(store: store, items: [.reminder("4d5e6f70"), .reminder("1a2b3c4d")], note: nil,
                                   block: PDNoticeBlock(compact: true), state: PopupState(.hairline)) { _ in }
            try save("group-failed", group.padding(.top, 20), NSSize(width: Self.popupWidth, height: 380))

            store.copyForAgent("1a2b3c4d")
            try save("status-panel-copied", StatusPanelView(store: store), NSSize(width: StatusPanelView.width, height: 684))
            store.copyForAgent("1a2b3c4d")
            try save("main-window-copied", MainView(store: store, filter: .all, group: .session, sidebarHighlight: false),
                     NSSize(width: 820, height: 640))

            let model = GuideModel(pages: GuideApp.news, labels: GuideApp.news.map { GuidePageLabel(badge: GuideSchedule.badge($0, seen: "0").text) }, isNews: true)
            model.page = try XCTUnwrap(GuideApp.news.firstIndex { $0.id == "copy-for-agent" })
            try save("whats-new", GuideView(model: model, close: {}), NSSize(width: 560, height: 520))
        }
    }

    func test_renderNotificationHistory() throws {
        guard let path = ProcessInfo.processInfo.environment["RENDER_DIR"] else { throw XCTSkip("set RENDER_DIR=<dir> to render") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Date()
        let size = NSSize(width: 820, height: 780)
        for dark in [false, true] {
            func save(_ name: String, _ view: some View, size requested: NSSize? = nil) throws {
                try render(view, size: requested ?? size, dark: dark, to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
            }
            for (name, id, search) in [
                ("history", "1a2b3c4d", ""), ("history-failed", "2b3c4d5e", "flaky integration suite"),
                ("history-snoozed", "5e1a7c90", "release notes draft")
            ] {
                let store = Fixtures.historyStore(now: now)
                store.historyFeed.openID = ReminderNotices.id(try XCTUnwrap(store.reminder(id)))
                try renderHistoryWindow(store, search: search, size: size, dark: dark,
                                        to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
            }
            try renderHistoryWindow(Fixtures.emptyStore(), search: "", size: size, dark: dark,
                                    to: dir.appendingPathComponent("history-empty-\(dark ? "dark" : "light").png"))
            let store = Fixtures.historyStore(now: now)
            let count = try XCTUnwrap(store.countOlderHistory(days: 1, at: now))
            XCTAssertGreaterThan(count, 0)
            try save("history-days", PDPane {
                HistorySettingsGroup(store: store, exampleQuestion: .init(days: 1, count: count))
            }.windowLook(), size: NSSize(width: SettingsRoot.paneWidth, height: 210))
            for (news, pages) in [(false, GuideApp.tour), (true, GuideApp.news)] {
                let model = GuideModel(pages: pages, isNews: news)
                model.page = try XCTUnwrap(pages.firstIndex { $0.id == "notification-history" })
                try save(news ? "news-notification-history" : "tour-notification-history",
                         GuideView(model: model, close: {}), size: NSSize(width: 560, height: 520))
            }
        }
    }

    private func renderHistoryWindow(_ store: Store, search: String, size: NSSize, dark: Bool, to url: URL) throws {
        let host = NSHostingController(rootView: MainView(store: store, filter: .history, search: search, sidebarHighlight: false))
        host.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -16_000, y: -16_000), size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.toolbarStyle = .unified
        window.title = MainFilter.history.title
        window.contentViewController = host
        window.setContentSize(size)
        defer { window.close() }
        let frame = try XCTUnwrap(host.view.superview)
        frame.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        XCTAssertTrue(window.toolbar?.items.contains { $0 is NSSearchToolbarItem } == true)
        let bounds = frame.bounds
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2),
                                                     pixelsHigh: Int(bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = bounds.size
        frame.cacheDisplay(in: bounds, to: bitmap)
        try Self.stripMetadata(XCTUnwrap(bitmap.representation(using: .png, properties: [:]))).write(to: url)
    }

    func test_renderPanels() throws {
        guard let dir = ProcessInfo.processInfo.environment["RENDER_DIR"] else { throw XCTSkip("set RENDER_DIR=<dir> to render") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let store = Fixtures.sampleStore()
        for dark in [false, true] {
            func save(_ name: String, _ view: some View, _ size: NSSize) throws {
                try render(view, size: size, dark: dark, to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)\(dark ? "-dark" : "").png"))
            }
            // Each in its default style: the resume one just came due (a closed Capsule), the rest are older (Hairline).
            for (name, id) in [("alert-resume", "1a2b3c4d"), ("alert-new", "2b3c4d5e"), ("alert-remind", "3c4d5e6f"), ("alert-error", "4d5e6f70")] {
                let p = popup(store, .reminder(id))
                try save(name, p.view, p.size)
            }
            let open = popup(store, .reminder("1a2b3c4d"), open: true)
            try save("alert-resume-open", open.view, NSSize(width: open.size.width, height: 200))
            let group = AlertBlock(store: Fixtures.groupStore(count: 3), items: (1...3).map { .reminder("9a00000\($0)") }, note: nil,
                                   block: PDNoticeBlock(compact: true), state: PopupState(.hairline)) { _ in }
            try save("alert-group", group.padding(.top, 20), NSSize(width: Self.popupWidth, height: 360))
            try save("status-panel", StatusPanelView(store: store), NSSize(width: StatusPanelView.width, height: 684))
            try save("status-panel-open", StatusPanelView(store: store, startExpanded: "4d5e6f70"), NSSize(width: StatusPanelView.width, height: 684))
            try save("status-panel-empty", StatusPanelView(store: Fixtures.emptyStore()), NSSize(width: StatusPanelView.width, height: 390))
        }
    }

    /// Every style × case (closed and open for Capsule) × light/dark, a launch error and the summary in each style, the
    /// default ladder, Settings › Pop-ups and the Guide page, with an index.html: RENDER_DIR=<dir>/popup-styles.
    func test_renderPopupStyles() throws {
        guard let base = ProcessInfo.processInfo.environment["RENDER_DIR"] else { throw XCTSkip("set RENDER_DIR=<dir> to render") }
        let dir = base.hasSuffix("popup-styles") ? URL(fileURLWithPath: base) : URL(fileURLWithPath: base).appendingPathComponent("popup-styles")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = Fixtures.sampleStore()
        // 5e1a7c90 is snoozed 3 h; a store whose clock is 3 h ahead of its fixtures shows it back from the snooze.
        let back = Fixtures.sampleStore(now: Date().addingTimeInterval(-3 * 3600 - 60))
        var sections: [String] = []
        func row(_ title: String, _ cells: [(name: String, view: AnyView, size: NSSize)]) throws {
            var figures: [String] = []
            for cell in cells {
                for dark in [false, true] {
                    let file = "\(cell.name)-\(dark ? "dark" : "light").png"
                    try render(cell.view, size: cell.size, dark: dark, to: dir.appendingPathComponent(file))
                    figures.append("<figure class=\"\(dark ? "dark" : "light")\"><img src=\"\(file)\" width=\"\(Int(cell.size.width))\"><figcaption>\(file)</figcaption></figure>")
                }
            }
            sections.append("<h3>\(title)</h3><div class=\"row\">\(figures.joined())</div>")
        }
        let long = Fixtures.sampleStore()
        long.change(nil) { list in list[list.firstIndex { $0.id == "1a2b3c4d" }!].title = "Quarterly planning sync with the whole customer integrations team" }
        func cell(_ name: String, _ s: Store, _ item: AlertItem, style: PopupStyle? = nil, open: Bool = false) -> (name: String, view: AnyView, size: NSSize) {
            let p = popup(s, item, style: style, open: open)
            return (name, AnyView(p.view), p.size)
        }
        try row("Default ladder", [cell("ladder-due", store, .reminder("1a2b3c4d")), cell("ladder-returned", back, .reminder("5e1a7c90"))])
        for style in PopupStyle.allCases {
            for (popupCase, s, id) in [(PopupCase.due, store, "1a2b3c4d"), (.returned, back, "5e1a7c90")] {
                let forms = style == .capsule ? [false, true] : [false]
                try row("\(style.title) · \(popupCase.rawValue)", forms.map {
                    cell("\(style.rawValue)-\(popupCase.rawValue)-\($0 ? "open" : style == .capsule ? "closed" : "card")", s, .reminder(id), style: style, open: $0)
                })
            }
            try row("\(style.title) · launch error (opens fully)", [cell("\(style.rawValue)-error", store, .reminder("4d5e6f70"), style: style)])
            try row("\(style.title) · remind-only", [cell("\(style.rawValue)-remind", store, .reminder("3c4d5e6f"), style: style, open: true)])
            try row("\(style.title) · long title", [false, true].map { cell("\(style.rawValue)-long-\($0 ? "open" : style == .capsule ? "closed" : "card")", long, .reminder("1a2b3c4d"), style: style, open: $0) })
        }
        try row("Settings › Pop-ups", [("settings-popups", AnyView(PopupsTab(store: store)), NSSize(width: SettingsRoot.paneWidth, height: 700))])
        let index = try XCTUnwrap(GuideApp.tour.firstIndex { $0.id == "popup-styles" })
        let model = GuideModel(pages: GuideApp.tour)
        model.page = index
        try row("Guide page", [("guide-popup-styles", AnyView(GuideView(model: model, close: {})), NSSize(width: 560, height: 520))])
        let html = """
            <!doctype html><meta charset="utf-8"><title>Agent Reminders pop-up styles</title>
            <style>body{font:13px -apple-system,sans-serif;margin:24px;background:#f4f4f6}h3{margin:28px 0 8px}
            .row{display:flex;flex-wrap:wrap;gap:16px}figure{margin:0;padding:16px;border-radius:10px}
            .light{background:#dfe4ec}.dark{background:#1c1f26;color:#ccc}figcaption{margin-top:6px;font:11px ui-monospace,monospace}</style>
            <h1>Agent Reminders pop-up styles</h1><p>Default ladder: a Capsule when a reminder comes due, a Hairline card when it
            comes back (from a snooze, or still due after 10 minutes). A single Capsule opens on hover or by its pin, and on its own
            when the reminder came back or its launch failed. Made-up data.</p>
            \(sections.joined(separator: "\n"))
            """
        try html.write(to: dir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    }

    /// Automatic runs, command reminders and late rules: the editor (a command set to run automatically, and late rules),
    /// the list and the status panel with Automatic badges, the ran-automatically Capsule, the failed-run Hairline, the
    /// automatic-runs-off and late pop-ups, Settings and the Guide page, light and dark, with an index.html:
    /// RENDER_DIR=<dir>/automation.
    func test_renderAutomation() throws {
        guard let base = ProcessInfo.processInfo.environment["RENDER_DIR"] else { throw XCTSkip("set RENDER_DIR=<dir> to render") }
        let dir = base.hasSuffix("automation") ? URL(fileURLWithPath: base) : URL(fileURLWithPath: base).appendingPathComponent("automation")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let home = NSTemporaryDirectory() + "agent-reminders-render-home"
        try FileManager.default.createDirectory(atPath: home + "/Code/app", withIntermediateDirectories: true)
        let store = Fixtures.automationStore(), off = Fixtures.automationStore(allowed: false)
        var figures: [String] = []
        func save(_ name: String, _ caption: String, _ view: some View, _ size: NSSize) throws {
            for dark in [false, true] {
                let file = "\(name)-\(dark ? "dark" : "light").png"
                try render(view, size: size, dark: dark, to: dir.appendingPathComponent(file))
                figures.append("<figure class=\"\(dark ? "dark" : "light")\"><img src=\"\(file)\" width=\"\(Int(size.width))\"><figcaption>\(caption) · \(file)</figcaption></figure>")
            }
        }
        func pop(_ name: String, _ caption: String, _ s: Store, _ item: AlertItem, open: Bool = false) throws {
            let p = popup(s, item, open: open)
            try save(name, caption, p.view, p.size)
        }
        try save("editor-command-auto", "Editor: a command, Run automatically, late rules",
                 ReminderEditorView(store: store, request: EditorRequest(reminderID: "c0de0001"), home: home, recent: { [] }), NSSize(width: 480, height: 1100))
        try save("editor-late-rules", "Editor: a new session with three late rules",
                 ReminderEditorView(store: store, request: EditorRequest(reminderID: "c0de0004"), home: home, recent: { [] }), NSSize(width: 480, height: 1400))
        try save("main-window", "Main window: Automatic badges, Expired in the sidebar",
                 MainView(store: store, filter: .all, group: .none, sidebarHighlight: false), NSSize(width: 820, height: 640))
        try save("status-panel", "Status panel", StatusPanelView(store: store), NSSize(width: StatusPanelView.width, height: 684))
        try pop("ran-capsule", "Ran automatically (Capsule, closed)", store, .ran("c0de0005"))
        try pop("ran-capsule-open", "Ran automatically (Capsule, open)", store, .ran("c0de0005"), open: true)
        try pop("failed-run", "Automatic run failed (Hairline)", store, .reminder("c0de0002"))
        try pop("auto-off", "Automatic runs off (opens fully)", off, .reminder("c0de0003"))
        try pop("late-rule", "Late by 2h · rule: remind only", store, .reminder("c0de0004"))
        try save("settings-agents", "Settings › Agents: Allow automatic runs", AgentsTab(preview: .init(onPath: true, claude: true, codex: false)),
                 NSSize(width: SettingsRoot.paneWidth, height: 470))
        try save("settings-popups", "Settings › Pop-ups", PopupsTab(store: store), NSSize(width: SettingsRoot.paneWidth, height: 700))
        let index = try XCTUnwrap(GuideApp.tour.firstIndex { $0.id == "automatic-runs" })
        let model = GuideModel(pages: GuideApp.tour)
        model.page = index
        try save("guide-automatic-runs", "Guide page", GuideView(model: model, close: {}), NSSize(width: 560, height: 520))
        let html = """
            <!doctype html><meta charset="utf-8"><title>Agent Reminders automatic runs</title>
            <style>body{font:13px -apple-system,sans-serif;margin:24px;background:#f4f4f6}.row{display:flex;flex-wrap:wrap;gap:16px}
            figure{margin:0;padding:16px;border-radius:10px}.light{background:#dfe4ec}.dark{background:#1c1f26;color:#ccc}
            figcaption{margin-top:6px;font:11px ui-monospace,monospace}</style>
            <h1>Agent Reminders: automatic runs, commands, late rules</h1><p>Made-up data. Material renders flat offscreen.</p>
            <div class="row">\(figures.joined())</div>
            """
        try html.write(to: dir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    }

    /// Agent marks: the "Automation ran" notice of a session run, the small pop-ups (seen with a note, done, dismissed) and
    /// Settings › Pop-ups with its Show grid, light and dark, with an index.html: RENDER_DIR=<dir>/agent-marks.
    func test_renderAgentMarks() throws {
        guard let base = ProcessInfo.processInfo.environment["RENDER_DIR"] else { throw XCTSkip("set RENDER_DIR=<dir> to render") }
        let dir = URL(fileURLWithPath: base).appendingPathComponent("agent-marks")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Date(), session = "0f3c2a1e-4b5d-4c6e-8f70-1a2b3c4d5e6f"
        let store = Fixtures.automationStore(now: now)
        store.fixturePopupPrefs = PopupPrefs(["ran": false, "codex.due": false])
        var r = Reminder(id: "a9e00001", title: "Check the deploy soak on staging", dueAt: now.addingTimeInterval(-60), createdAt: now.addingTimeInterval(-86_400), createdBy: session)
        (r.action, r.sessionID, r.cwd, r.prompt, r.auto, r.sessionName) = (.resume, session, "~/Code/app", "Check the soak.", true, "deploy-soak")
        r = try XCTUnwrap(try? r.launched(sessionID: session, now: now, automatic: true).get())
        var seen = try XCTUnwrap(try? r.markedSeen(by: session, note: "on it: checking the error rate first", now: now).get())
        seen.id = "a9e00002"
        var done = try XCTUnwrap(try? r.markedDone(by: session, note: "soak clean, old version removed", now: now).get())
        done.id = "a9e00003"
        store.change(nil) { $0 += [r, seen, done] }
        var figures: [String] = []
        func save(_ name: String, _ caption: String, _ view: some View, _ size: NSSize) throws {
            for dark in [false, true] {
                let file = "\(name)-\(dark ? "dark" : "light").png"
                try render(view, size: size, dark: dark, to: dir.appendingPathComponent(file))
                figures.append("<figure class=\"\(dark ? "dark" : "light")\"><img src=\"\(file)\" width=\"\(Int(size.width))\"><figcaption>\(caption) · \(file)</figcaption></figure>")
            }
        }
        let ran = popup(store, .ran("a9e00001"), open: true)
        try save("ran-session", "Automation ran, waiting for the agent (Capsule, open)", ran.view, ran.size)
        for (id, mark) in [("a9e00002", Reminder.AgentMark.seen), ("a9e00003", .done), ("a9e00003", .dismissed)] {
            let notice = AlertContent.markNotice(try XCTUnwrap(store.reminder(id)), mark, close: {})
            try save("mark-\(mark.rawValue)", "Small pop-up: \(AlertContent.markWord(mark))",
                     MarkToast(notice: notice, state: PopupState(.hairline)).padding(20), NSSize(width: MarkToast.width + 40, height: 120))
        }
        try save("settings-popups", "Settings › Pop-ups: Show grid", PopupsTab(store: store), NSSize(width: SettingsRoot.paneWidth, height: 700))
        let html = """
            <!doctype html><meta charset="utf-8"><title>Agent Reminders agent marks</title>
            <style>body{font:13px -apple-system,sans-serif;margin:24px;background:#f4f4f6}.row{display:flex;flex-wrap:wrap;gap:16px}
            figure{margin:0;padding:16px;border-radius:10px}.light{background:#dfe4ec}.dark{background:#1c1f26;color:#ccc}
            figcaption{margin-top:6px;font:11px ui-monospace,monospace}</style>
            <h1>Agent Reminders: automation ran, agent marks, Show settings</h1><p>Made-up data. Material renders flat offscreen.</p>
            <div class="row">\(figures.joined())</div>
            """
        try html.write(to: dir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    }

    /// The group block on the top-right of a made-up screen: 2, 4 and 7 due (collapsed, one row open, Always expanded),
    /// the single Capsule closed and open, Settings › Pop-ups and the Guide page, light and dark, with an index.html:
    /// RENDER_DIR=<dir>/group-block.
    func test_renderGroupBlock() throws {
        guard let base = ProcessInfo.processInfo.environment["RENDER_DIR"] else { throw XCTSkip("set RENDER_DIR=<dir> to render") }
        let dir = base.hasSuffix("group-block") ? URL(fileURLWithPath: base) : URL(fileURLWithPath: base).appendingPathComponent("group-block")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let screen = NSSize(width: 840, height: 900), menuBar: CGFloat = 24
        let visible = NSRect(x: 0, y: 0, width: screen.width, height: screen.height - menuBar)
        let frame = PopupLayout.frame(.group, in: visible)
        /// `view` placed at `frame` (AppKit coordinates) on a wallpaper under a menu bar.
        func desk(_ view: some View, _ frame: NSRect) -> some View {
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Color(red: 0.36, green: 0.45, blue: 0.62), Color(red: 0.62, green: 0.52, blue: 0.66)], startPoint: .top, endPoint: .bottom)
                Rectangle().fill(.bar).frame(height: menuBar)
                view.frame(width: frame.width, height: frame.height, alignment: .top).clipped()
                    .offset(x: frame.minX, y: screen.height - frame.maxY)
            }
            .frame(width: screen.width, height: screen.height)
            .clipped()
        }
        var sections: [String] = []
        func row(_ title: String, _ cells: [(name: String, caption: String, view: AnyView, size: NSSize)]) throws {
            var figures: [String] = []
            for cell in cells {
                for dark in [false, true] {
                    let file = "\(cell.name)-\(dark ? "dark" : "light").png"
                    try render(cell.view, size: cell.size, dark: dark, to: dir.appendingPathComponent(file))
                    figures.append("<figure class=\"\(dark ? "dark" : "light")\"><img src=\"\(file)\" width=\"\(Int(cell.size.width / 1.25))\"><figcaption>\(cell.caption) · \(file)</figcaption></figure>")
                }
            }
            sections.append("<h3>\(title)</h3><div class=\"row\">\(figures.joined())</div>")
        }
        for count in [2, 4, 7] {
            let store = Fixtures.groupStore(count: count)
            let items: [AlertItem] = store.due.map { .reminder($0.id) }
            var cells: [(String, String, AnyView, NSSize)] = []
            for (mode, caption) in [("collapsed", "Click to expand, all closed"), ("one-open", "Click to expand, row 2 clicked open"),
                                    ("always", "Always expanded")] {
                let block = PDNoticeBlock(compact: true)
                block.room = frame.height - PDNoticeStyle.group.inset
                block.always = mode == "always"
                if mode == "one-open" { block.expanded = items[1].key }
                let view = AlertBlock(store: store, items: items, note: nil, block: block, state: PopupState(.hairline)) { _ in }
                cells.append(("block-\(count)-\(mode)", caption, AnyView(desk(view, frame)), screen))
            }
            try row("\(count) reminders due", cells)
        }
        // Mixed: a failed automatic run, a launch failure, a ran-automatically notice and a file note (all but the notice urgent).
        let automation = Fixtures.automationStore()
        let mixedItems: [AlertItem] = [.reminder("c0de0002"), .reminder("1a2b3c4d"), .ran("c0de0005"), .note]
        let mixedBlock = PDNoticeBlock(compact: true)
        mixedBlock.room = frame.height - PDNoticeStyle.group.inset
        let mixed = AlertBlock(store: automation, items: mixedItems, note: ("Reminders File Problem", "Agent Reminders could not read reminders.json: the file is from a newer version. It was left alone; nothing was saved."),
                               block: mixedBlock, state: PopupState(.hairline)) { _ in }
        try row("Mixed: failed run, due, ran automatically, file note", [("block-mixed", "Urgent rows open; the notice collapsed",
            AnyView(desk(mixed, frame)), screen)])
        let longGroup = Fixtures.groupStore(count: 3)
        longGroup.change(nil) { $0[0].title = "Quarterly planning sync with the whole customer integrations team" }
        let longBlock = PDNoticeBlock(compact: true)
        longBlock.room = frame.height - PDNoticeStyle.group.inset
        let longView = AlertBlock(store: longGroup, items: longGroup.due.map { .reminder($0.id) }, note: nil, block: longBlock, state: PopupState(.hairline)) { _ in }
        try row("Long title in a row", [("block-long", "A long title truncates in its row",
            AnyView(desk(longView, frame)), screen)])
        let single = Fixtures.groupStore(count: 1)
        var capsules: [(String, String, AnyView, NSSize)] = []
        for open in [false, true] {
            let state = PopupState(.capsule)
            state.pinned = open
            let frame = PopupLayout.frame(.capsule, in: visible)
            let view = AlertContent(store: single, item: .reminder("9a000001"), note: nil, state: state, onClose: {})
            capsules.append(("single-capsule-\(open ? "open" : "closed")", open ? "Pinned open" : "Closed (hover or its pin opens it)",
                             AnyView(desk(view, frame)), NSSize(width: screen.width, height: 260)))
        }
        try row("One reminder due: the Capsule", capsules)
        let store = Fixtures.sampleStore()
        try row("Settings › Pop-ups", [("settings-popups", "Settings › Pop-ups", AnyView(PopupsTab(store: store)),
                                        NSSize(width: SettingsRoot.paneWidth, height: 700))])
        let index = try XCTUnwrap(GuideApp.tour.firstIndex { $0.id == "popup-styles" })
        let model = GuideModel(pages: GuideApp.tour)
        model.page = index
        try row("Guide page", [("guide-popup-styles", "Choose how reminders look", AnyView(GuideView(model: model, close: {})), NSSize(width: 560, height: 520))])
        let html = """
            <!doctype html><meta charset="utf-8"><title>Agent Reminders group block</title>
            <style>body{font:13px -apple-system,sans-serif;margin:24px;background:#f4f4f6}h3{margin:28px 0 8px}
            .row{display:flex;flex-wrap:wrap;gap:16px}figure{margin:0;padding:16px;border-radius:10px}
            .light{background:#dfe4ec}.dark{background:#1c1f26;color:#ccc}figcaption{margin-top:6px;font:11px ui-monospace,monospace}</style>
            <h1>Agent Reminders: due reminders in one block</h1><p>Two or more due: one card, top-right, its top edge fixed. A row
            opens by a click (the open one closes) and the card grows downward; nothing moves on hover.
            At most 5 rows, then "+N more". A row back from a snooze starts open. Made-up data.</p>
            \(sections.joined(separator: "\n"))
            """
        try html.write(to: dir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    }

    /// The notice stack with "Dismiss All" in the header and a ✕ on every row, light and dark, in one small index.html:
    /// RENDER_DIR=<dir>/dismiss-controls.
    func test_renderDismissControls() throws {
        guard let base = ProcessInfo.processInfo.environment["RENDER_DIR"] else { throw XCTSkip("set RENDER_DIR=<dir> to render") }
        let dir = base.hasSuffix("dismiss-controls") ? URL(fileURLWithPath: base) : URL(fileURLWithPath: base).appendingPathComponent("dismiss-controls")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = Fixtures.groupStore(count: 2)
        let block = PDNoticeBlock(compact: true)
        let view = AlertBlock(store: store, items: store.due.map { .ran($0.id) }, note: nil, block: block, state: PopupState(.hairline)) { _ in }
        let size = NSSize(width: Self.popupWidth, height: 270)
        var figures: [String] = []
        for dark in [false, true] {
            let file = "stack-\(dark ? "dark" : "light").png"
            try render(view.padding(.top, 20), size: size, dark: dark, to: dir.appendingPathComponent(file))
            figures.append("<figure class=\"\(dark ? "dark" : "light")\"><img src=\"\(file)\" width=\"\(Int(size.width))\"><figcaption>\(dark ? "Dark" : "Light")</figcaption></figure>")
        }
        let html = """
            <!doctype html><meta charset="utf-8"><title>Agent Reminders: dismiss controls</title>
            <style>body{font:13px -apple-system,sans-serif;margin:24px;background:#f4f4f6}.row{display:flex;flex-wrap:wrap;gap:16px}
            figure{margin:0;padding:16px;border-radius:10px}.light{background:#dfe4ec}.dark{background:#1c1f26;color:#ccc}
            figcaption{margin-top:6px;font:11px ui-monospace,monospace}</style>
            <h1>Agent Reminders: notice stack</h1><p>"Dismiss All" in the header clears every notice; each row has its own ✕
            (VoiceOver reads the action and the title). Dismissing the last row closes the pop-up. Made-up data; offscreen render.</p>
            <div class="row">\(figures.joined())</div>
            """
        try html.write(to: dir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    }

    /// Session details: main window rows (ungrouped and by session), the editor's From session, a Capsule and a group block
    /// row, light and dark, in one index.html: RENDER_DIR=<dir>/session-details.
    func test_renderSessionDetails() throws {
        guard let base = ProcessInfo.processInfo.environment["RENDER_DIR"] else { throw XCTSkip("set RENDER_DIR=<dir> to render") }
        let dir = base.hasSuffix("session-details") ? URL(fileURLWithPath: base) : URL(fileURLWithPath: base).appendingPathComponent("session-details")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let home = NSTemporaryDirectory() + "agent-reminders-render-home"
        try FileManager.default.createDirectory(atPath: home + "/Code/app", withIntermediateDirectories: true)
        let store = Fixtures.sampleStore()
        var figures: [String] = []
        func save(_ name: String, _ caption: String, _ view: some View, _ size: NSSize) throws {
            for dark in [false, true] {
                let file = "\(name)-\(dark ? "dark" : "light").png"
                try render(view, size: size, dark: dark, to: dir.appendingPathComponent(file))
                figures.append("<figure class=\"\(dark ? "dark" : "light")\"><img src=\"\(file)\" width=\"\(Int(size.width))\"><figcaption>\(caption) · \(file)</figcaption></figure>")
            }
        }
        try save("main-rows", "Main window, All: action · session name · folder", MainView(store: store, filter: .all, sidebarHighlight: false),
                 NSSize(width: 820, height: 560))
        try save("main-by-session", "Group By › Session: by the session's name", MainView(store: store, filter: .all, group: .session, sidebarHighlight: false),
                 NSSize(width: 820, height: 640))
        try save("editor-from-session", "Details: From session", ReminderEditorView(store: store, request: EditorRequest(reminderID: "4d5e6f70"), home: home, recent: { [] }),
                 NSSize(width: 480, height: 1900))
        let capsule = popup(store, .reminder("1a2b3c4d"), open: true)
        try save("popup-capsule-open", "One due: the Capsule's meta line", capsule.view, capsule.size)
        let group = Fixtures.groupStore(count: 3)
        let block = PDNoticeBlock(always: true, compact: true)
        try save("popup-block-rows", "Group block, Always expanded: each row's meta line",
                 AlertBlock(store: group, items: group.due.map { .reminder($0.id) }, note: nil, block: block, state: PopupState(.hairline)) { _ in }.padding(.top, 20),
                 NSSize(width: Self.popupWidth, height: 620))
        let html = """
            <!doctype html><meta charset="utf-8"><title>Agent Reminders session details</title>
            <style>body{font:13px -apple-system,sans-serif;margin:24px;background:#f4f4f6}.row{display:flex;flex-wrap:wrap;gap:16px}
            figure{margin:0;padding:16px;border-radius:10px;background:#dfe4ec}.dark{background:#1c1f26;color:#ccc}
            figcaption{margin-top:6px;font:11px ui-monospace,monospace}</style>
            <h1>Agent Reminders: every reminder carries its session</h1><p>Made-up data. Material and shadows render flat offscreen.</p>
            <div class="row">\(figures.joined())</div>
            """
        try html.write(to: dir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    }

    /// Phone pushes: Settings › Phone, the editor's Send to phone and the Guide page, light and dark, in one index.html:
    /// RENDER_DIR=<dir>/ntfy-stack. Settings read a scratch defaults domain, removed after; the made-up token and fallback URL stay in memory.
    func test_renderPhone() throws {
        guard let base = ProcessInfo.processInfo.environment["RENDER_DIR"] else { throw XCTSkip("set RENDER_DIR=<dir> to render") }
        let dir = base.hasSuffix("ntfy-stack") ? URL(fileURLWithPath: base) : URL(fileURLWithPath: base).appendingPathComponent("ntfy-stack")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let home = NSTemporaryDirectory() + "agent-reminders-render-home"
        try FileManager.default.createDirectory(atPath: home + "/Code/app", withIntermediateDirectories: true)
        let suite = "agent-reminders-render-phone"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("https://ntfy.example.com", forKey: LaunchSettings.Key.ntfyServer)
        defaults.set("agent-reminders-phone", forKey: LaunchSettings.Key.ntfyTopic)
        let store = Fixtures.automationStore()
        store.fixturePhone.ntfyTopic = "agent-reminders-phone"
        store.ntfyToken = "tk_madeup"
        store.ntfyFallbackURL = "https://ntfy.sh/made-up-fallback"
        var figures: [String] = []
        func save(_ name: String, _ caption: String, _ view: some View, _ size: NSSize) throws {
            for dark in [false, true] {
                let file = "\(name)-\(dark ? "dark" : "light").png"
                try render(view, size: size, dark: dark, to: dir.appendingPathComponent(file))
                figures.append("<figure class=\"\(dark ? "dark" : "light")\"><img src=\"\(file)\" width=\"\(Int(size.width))\"><figcaption>\(caption) · \(file)</figcaption></figure>")
            }
        }
        try save("settings-phone", "Settings › Phone", PhoneTab(store: store, defaults: defaults), NSSize(width: SettingsRoot.paneWidth, height: 400))
        try save("editor-send-to-phone", "Editor: Send to phone (and the tightened late-rule rows)",
                 ReminderEditorView(store: store, request: EditorRequest(reminderID: "c0de0004"), home: home, recent: { [] }), NSSize(width: 480, height: 1500))
        let index = try XCTUnwrap(GuideApp.tour.firstIndex { $0.id == "phone" })
        let model = GuideModel(pages: GuideApp.tour)
        model.page = index
        try save("guide-phone", "Guide page", GuideView(model: model, close: {}), NSSize(width: 560, height: 520))
        let html = """
            <!doctype html><meta charset="utf-8"><title>Agent Reminders phone pushes</title>
            <style>body{font:13px -apple-system,sans-serif;margin:24px;background:#f4f4f6}.row{display:flex;flex-wrap:wrap;gap:16px}
            figure{margin:0;padding:16px;border-radius:10px;background:#dfe4ec}.dark{background:#1c1f26;color:#ccc}
            figcaption{margin-top:6px;font:11px ui-monospace,monospace}</style>
            <h1>Agent Reminders: phone pushes</h1><p>Made-up data. Material and shadows render flat offscreen.</p>
            <h2>Phone</h2><div class="row">\(figures.joined())</div>
            """
        try html.write(to: dir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    }

    /// A closed Capsule paints nothing where only the open shape goes: clicks there pass through to the window below.
    func test_closedCapsuleIsTransparentBelowItsPill() throws {
        let state = PopupState(.capsule), size = PDNoticeStyle.capsule.windowSize
        let view = AlertContent(store: Fixtures.sampleStore(), item: .reminder("1a2b3c4d"), note: nil, state: state, onClose: {})
        let rep = try bitmap(view, size: size, dark: false, background: false)
        func alpha(_ x: CGFloat, _ y: CGFloat) -> CGFloat { rep.colorAt(x: Int(x * 2), y: Int(y * 2))?.alphaComponent ?? 1 }
        XCTAssertGreaterThan(alpha(size.width / 2, 28), 0.5, "the pill itself is drawn")
        XCTAssertEqual(alpha(size.width / 2, 200), 0, "below the pill and its shadow")
        XCTAssertEqual(alpha(PDNoticeStyle.capsule.inset + 40, 250), 0)
    }

    /// The windows: main window grouped by session, the editor (resume and remind-only), the Settings pages, About and
    /// Welcome, light and dark. Nothing reads this Mac: fixed login and agent states, a scratch home for folder checks, the
    /// repo's icon and a fixed version.
    func test_renderWindows() throws {
        guard let dir = ProcessInfo.processInfo.environment["RENDER_DIR"] else { throw XCTSkip("set RENDER_DIR=<dir> to render") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let home = NSTemporaryDirectory() + "agent-reminders-render-home"
        for folder in ["app", "api", "site"] {
            try FileManager.default.createDirectory(atPath: home + "/Code/" + folder, withIntermediateDirectories: true)
        }
        let icon = try XCTUnwrap(NSImage(contentsOf: Self.repo.appendingPathComponent("Assets/icons/AppIcon-1024.png")))
        let store = Fixtures.sampleStore()
        let endpoint = UsageData.endpoint
        UsageData.endpoint = { "http://127.0.0.1:8787" }
        defer { UsageData.endpoint = endpoint }
        for dark in [false, true] {
            func save(_ name: String, _ view: some View, _ size: NSSize, active: Bool = false) throws {
                try render(view, size: size, dark: dark, to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)\(dark ? "-dark" : "").png"), active: active)
            }
            try save("main-window", MainView(store: store, filter: .all, group: .session, sidebarHighlight: false), NSSize(width: 820, height: 640))
            try save("editor-resume", ReminderEditorView(store: store, request: EditorRequest(reminderID: "7a3c9eb2"), home: home, recent: { [] }),
                     NSSize(width: 480, height: 1220))
            try save("editor-remind", ReminderEditorView(store: store, request: EditorRequest(reminderID: "8b4daf03"), home: home, recent: { [] }),
                     NSSize(width: 480, height: 700))
            try save("settings-general", GeneralTab(store: store, loginStatus: .notRegistered), NSSize(width: SettingsRoot.paneWidth, height: 730))
            try save("settings-popups", PopupsTab(store: store), NSSize(width: SettingsRoot.paneWidth, height: 700))
            try save("settings-sessions", SessionsTab(installed: { _ in true }), NSSize(width: SettingsRoot.paneWidth, height: 640))
            try save("settings-agents", AgentsTab(preview: .init(onPath: true, claude: true, codex: false)),
                     NSSize(width: SettingsRoot.paneWidth, height: 470))
            try save("about", AboutView(icon: icon, version: "0.1.0 (1)"), NSSize(width: 380, height: 640))
            try save("welcome", WelcomeView(onSetUpAgents: {}, onDone: {}, icon: icon, loginStatus: .notRegistered), NSSize(width: 480, height: 630), active: true)
            try save("main-empty", MainView(store: Fixtures.emptyStore(), filter: .upcoming, sidebarHighlight: false), NSSize(width: 820, height: 560))
        }
    }

    /// Every Guide page, light and dark, as the guide window shows it (560 × 520), into RENDER_GUIDE
    /// (default: $TMPDIR/guide-renders/AgentReminders).
    func test_renderGuide() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["RENDER_GUIDE"] ?? NSTemporaryDirectory() + "guide-renders/AgentReminders")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let size = NSSize(width: 560, height: 520)
        for dark in [false, true] {
            let suffix = dark ? "-dark" : ""
            for (i, page) in GuideApp.tour.enumerated() {
                let model = GuideModel(pages: GuideApp.tour)
                model.page = i
                try render(GuideView(model: model, close: {}), size: size, dark: dark,
                           to: dir.appendingPathComponent("tour-\(page.id)\(suffix).png"))
            }
            let labels = GuideApp.news.map { GuidePageLabel(badge: GuideSchedule.badge($0, seen: "0").text) }
            for (i, page) in GuideApp.news.enumerated() {
                let model = GuideModel(pages: GuideApp.news, labels: labels, isNews: true)
                model.page = i
                try render(GuideView(model: model, close: {}), size: size, dark: dark,
                           to: dir.appendingPathComponent("news-\(page.id)\(suffix).png"))
            }
        }
    }

    private static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The packaged status glyph, idle and due, enlarged 8× (no status item is created).
    /// The Ko-fi card, fully printed, light and dark: RENDER_DIR=<dir>/support-prompt.
    func test_renderSupportPrompt() throws {
        guard let base = ProcessInfo.processInfo.environment["RENDER_DIR"] else { throw XCTSkip("set RENDER_DIR=<dir> to render") }
        let dir = URL(fileURLWithPath: base).appendingPathComponent("support-prompt")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let since = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-02T09:00:00Z"))
        for dark in [false, true] {
            try render(SupportPromptView(acted: 12, since: since, settled: true), size: NSSize(width: 400, height: 560), dark: dark,
                       to: dir.appendingPathComponent("support-prompt\(dark ? "-dark" : "").png"))
        }
    }

    func test_renderGlyph() throws {
        guard let dir = ProcessInfo.processInfo.environment["RENDER_DIR"] else { throw XCTSkip("set RENDER_DIR=<dir> to render") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let asset = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Assets/icons/menubar@2x.png")
        let base = try XCTUnwrap(NSImage(contentsOf: asset))
        base.size = NSSize(width: 18, height: 18)  // the @2x file at its point size, as the bundle loads it
        for dot in [false, true] {
            let glyph = StatusItem.glyph(base, dot: dot)
            let view = Image(nsImage: glyph).resizable().interpolation(.none).frame(width: glyph.size.width * 8, height: glyph.size.height * 8).padding(8)
            try render(view, size: NSSize(width: glyph.size.width * 8 + 16, height: glyph.size.height * 8 + 16), dark: false,
                       to: URL(fileURLWithPath: dir).appendingPathComponent(dot ? "glyph-due.png" : "glyph.png"))
        }
    }

    /// The popover's first layout pass vs the settled one: equal means it opens at its final height.
    func test_statusPanelFirstHeight() throws {
        guard ProcessInfo.processInfo.environment["RENDER_DIR"] != nil else { throw XCTSkip("set RENDER_DIR=<dir> to render") }
        let host = NSHostingView(rootView: StatusPanelView(store: Fixtures.sampleStore()))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: StatusPanelView.width, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = host  // never ordered on screen
        host.layoutSubtreeIfNeeded()
        let first = host.fittingSize
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        print("status panel height: first \(first.height), settled \(host.fittingSize.height)")
    }

    private static let popupWidth = PDNoticeStyle.group.windowSize.width

    /// A pop-up as it shows alone, in its case's style unless `style` is given.
    private func popup(_ store: Store, _ item: AlertItem, style: PopupStyle? = nil, open: Bool = false) -> (view: some View, size: NSSize) {
        let resolved = AlertPanels.resolve(item, store: store, styles: [:])
        let state = PopupState(style ?? resolved.style)
        (state.forced, state.pinned) = (resolved.forced, open)
        let height: CGFloat = state.style == .capsule && !open && !resolved.forced ? 130 : 270
        return (AlertContent(store: store, item: item, note: nil, state: state, onClose: {}).padding(.top, 20), NSSize(width: Self.popupWidth, height: height))
    }

    /// Review renders of the feedback card and form (light + dark): RENDER_FEEDBACK_DIR=<dir>.
    func test_renderFeedback() throws {
        guard let dir = ProcessInfo.processInfo.environment["RENDER_FEEDBACK_DIR"] else { throw XCTSkip("set RENDER_FEEDBACK_DIR=<dir> to render") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let app = FeedbackApp(name: "Agent Reminders", slug: "agentreminders", repo: "roypadina/AgentReminders",
                              compiledEndpoint: "http://127.0.0.1:8787",
                              diagnostics: { ["Launcher: ghostex", "Automatic runs: off", "Phone push: on"] },
                              supporterNote: "Tipped on Ko-fi? Add your Ko-fi name and your request goes to the front of my queue.")
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            func save(_ name: String, _ view: some View, _ size: NSSize) throws {
                try render(view, size: size, dark: dark, to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(mode).png"))
            }
            try save("card", FeedbackCardView(appName: "Agent Reminders", accent: Look.theme.accent, onAccent: Look.theme.onAccent), NSSize(width: 396, height: 250))
            for kind in FeedbackKind.allCases {
                let model = FeedbackFormModel(app: app, kind: kind)
                if kind == .bug { model.title = "Resume does nothing in VS Code"; model.details = "The pop-up closes but no session opens." }
                try save("form-\(kind.rawValue)", FeedbackForm(model: model), NSSize(width: 500, height: 420))
            }
            let sent = FeedbackFormModel(app: app, kind: .bug)
            sent.phase = .sent(42, URL(string: "https://github.com/roypadina/AgentReminders/issues/42")!)
            try save("form-sent", FeedbackForm(model: sent), NSSize(width: 500, height: 220))
            UsageData.endpoint = { "https://relay.example" }  // the Usage Data section shows only with a relay compiled in
            defer { UsageData.endpoint = { "" } }
            try save("settings-general", GeneralTab(store: Fixtures.sampleStore(), loginStatus: .notRegistered),
                     NSSize(width: SettingsRoot.paneWidth, height: 730))
        }
    }

    private func render(_ view: some View, size: NSSize, dark: Bool, to url: URL, active: Bool = false) throws {
        let png = try XCTUnwrap(bitmap(view, size: size, dark: dark, active: active).representation(using: .png, properties: [:]))
        try Self.stripMetadata(png).write(to: url)
    }

    /// `background`: the window colour behind the view (cacheDisplay skips the window's own); off for transparency checks.
    private func bitmap(_ view: some View, size: NSSize, dark: Bool, background: Bool = true, active: Bool = false) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height, alignment: .top)
            .background(background ? Color(nsColor: .windowBackgroundColor) : .clear)
            .environment(\.pdTheme, Look.theme)
            .environment(\.controlActiveState, .key))
        host.frame = NSRect(origin: .zero, size: size)
        let win = active
            ? FrontWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            : NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        win.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let scale = 2
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    /// PNG chunks IHDR, IDAT and IEND only: no timestamps or colour profiles that would leak the machine.
    static func stripMetadata(_ png: Data) -> Data {
        var out = png.prefix(8)
        var offset = 8
        let bytes = [UInt8](png)
        while offset + 8 <= bytes.count {
            let length = Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16 | Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            let type = String(decoding: bytes[offset + 4..<offset + 8], as: UTF8.self)
            let end = offset + 12 + length
            if ["IHDR", "IDAT", "IEND"].contains(type) { out.append(contentsOf: bytes[offset..<end]) }
            offset = end
        }
        return out
    }
}
