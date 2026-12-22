// Agent Reminders demo: the app's REAL views over its own fake data. PopupView + AlertContent (the due reminder's Capsule pop-up), StatusPanelView
// (the status item popover) and StatusItem.glyph (the menu-bar icon with its due dot) are compiled from Sources/AgentReminders unchanged, as are
// Store, Fixtures, Reminder, Remind, When and LaunchPlanner.promptText; this file only draws them into bitmaps and composes the scenes. Nothing is
// ever shown on screen, no keychain item or reminders file is read, no session is launched, the installed app is never started: every Store here
// is the memory-only fixture store (Fixtures.sampleStore: ReminderStore(url: nil), mode .fixture), and no action closure is ever called.
import AppKit
import SwiftUI
import AgentRemindersCore
@testable import AgentReminders

private let W = Demo.size.width, H = Demo.size.height

// MARK: - bitmap helpers

private func context(_ w: Int, _ h: Int) -> CGContext {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    return c
}

private final class ActiveWindow: NSWindow {  // controls draw their grey "inactive" look in a window that is not key; claim to be key
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

/// The status panel has a ScrollView whose height arrives a run-loop turn later (onGeometryChange) and AppKit-backed buttons: host it in a
/// borderless window that is never ordered front and cacheDisplay it at its fitting height, as the app's own ScreenshotRenderTests do.
@MainActor private func capture<V: View>(_ view: V, width: CGFloat) -> CGImage {
    func settle(_ seconds: Double) { RunLoop.current.run(until: Date(timeIntervalSinceReferenceDate: CFAbsoluteTimeGetCurrent() + seconds)) }
    let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark).environment(\.controlActiveState, .key))
    let w = ActiveWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
    w.appearance = NSAppearance(named: .darkAqua)
    w.isOpaque = false; w.backgroundColor = .clear
    w.contentView = host
    host.frame = CGRect(x: 0, y: 0, width: width, height: 600)
    settle(0.5); host.layoutSubtreeIfNeeded(); settle(0.5)
    let size = CGSize(width: width, height: ceil(host.fittingSize.height))
    host.frame = CGRect(origin: .zero, size: size)
    settle(0.5); host.layoutSubtreeIfNeeded(); settle(0.3)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((size.width * Demo.scale).rounded()), pixelsHigh: Int((size.height * Demo.scale).rounded()),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    host.cacheDisplay(in: host.bounds, to: rep)
    return rep.cgImage!
}

/// Rect (points, relative to the image) of the pixels in the dark accent (PopupTheme.swift nativeGlass dark .accent = #B48CFA) in `rows` (points)
/// of the right half: the Capsule's one filled button, Resume Session (the state word "Reminder due" shares the hue but sits on the left).
private func accentRect(_ img: CGImage, rows: ClosedRange<CGFloat>) -> CGRect {
    let c = context(img.width, img.height)
    c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
    let p = c.data!.assumingMemoryBound(to: UInt8.self), bpr = c.bytesPerRow
    var (minX, maxX, minY, maxY) = (Int.max, -1, Int.max, -1)
    for y in Int(rows.lowerBound * Demo.scale)..<min(img.height, Int(rows.upperBound * Demo.scale)) {
        for x in img.width / 2..<img.width {
            let o = y * bpr + x * 4  // CGContext rows run top-down in memory
            if p[o + 3] > 245, abs(Int(p[o]) - 0xB4) < 14, abs(Int(p[o + 1]) - 0x8C) < 14, abs(Int(p[o + 2]) - 0xFA) < 14 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
    }
    precondition(maxX >= 0, "no filled Resume Session button found in the rendered Capsule")
    return CGRect(x: CGFloat(minX) / Demo.scale, y: CGFloat(minY) / Demo.scale, width: CGFloat(maxX - minX + 1) / Demo.scale, height: CGFloat(maxY - minY + 1) / Demo.scale)
}

// MARK: - the timeline's dates (pinned, so every text is the same on every render) and the reminder the agent sets

private func day(_ d: Int) -> Date { Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: d, hour: 9, minute: 0))! }
private let setAt = day(9), dueAt = day(12)  // Wed Dec 9 9:00 → `--in 3d` → Sat Dec 12 9:00 (GuideContent.swift:94-96 uses the same 3 days)
private let clockSet = "Wed Dec 9 9:00 AM", clockDue = "Sat Dec 12 9:00 AM"  // the kit's clock format (DemoKit.swift Demo.clock) at setAt / dueAt

// The agent's command, verbatim from the guide's "Reminders your agents set" picture (GuideContent.swift:94-95); the CLI accepts it inside an
// agent session (--session-name and --subject are required there, CLI.swift:195; --resume-self needs a prompt, CLI.swift:19).
private let title = "Check the deploy soak", subject = "Watching the deploy"
private let prompt = "Look at the staging error rate since the deploy.\nRoll back if it is above 1%."
private let command = "$ agent-reminders add --title \"Check the deploy soak\" --in 3d \\\n    --resume-self --session-name deploy-soak \\\n    --subject \"Watching the deploy\" --prompt-file - <<'EOF'"

/// CLI.swift:222-223: `add`'s reply, with the same formatter, at the pinned dates ("resume this session": CLI.swift:602, --resume-self).
private var addReply: String {
    let when = dueAt.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    return "Reminder 1a2b3c4d set for \(when) (in \(When.firesIn(dueAt, now: setAt))): resume this session."
}

// MARK: - fake data: the app's own Fixtures (made-up sessions, ~/Code/… folders), trimmed to one reminder that comes due

enum Phase { case set, due, resumed }

/// Fixtures.sampleStore with the guide's reminder in place of 1a2b3c4d's text (same id, session deploy-soak, ~/Code/app), the three other due
/// ones removed (two or more due would be the group block, not a lone Capsule: AlertPanels.target), and the upcoming ones at fixed times tomorrow so their
/// labels (Remind.label) read the same on every render. `.set`: 1a2b3c4d is 3 days out; `.due`: it came due 18 s ago (the fixture's -0.3 min);
/// `.resumed`: Resume Session worked, so Store.run marked it done by "launch" (Reminder.launched, Store.swift run()).
@MainActor private func makeStore(_ phase: Phase) -> Store {
    let now = Date()
    let store = Fixtures.sampleStore(now: now)
    store.failures = [:]
    let tomorrow = Remind.Option.tomorrow.date(from: now)
    store.change(nil) { list in
        list.removeAll { ["2b3c4d5e", "3c4d5e6f", "4d5e6f70"].contains($0.id) }
        for i in list.indices {
            switch list[i].id {
            case "1a2b3c4d":
                (list[i].title, list[i].prompt, list[i].subject) = (title, prompt, subject)
                if phase == .set { list[i].dueAt = now.addingTimeInterval(3 * 86_400) }
                if phase == .resumed, case .success(let done) = list[i].launched(sessionID: Fixtures.sessionA, now: now) { list[i] = done }
            case "5e1a7c90": list[i].snoozedUntil = tomorrow                             // snoozed until tomorrow 9:00
            case "7a3c9eb2": list[i].dueAt = tomorrow.addingTimeInterval(3600)           // tomorrow 10:00
            case "8b4daf03": list[i].dueAt = tomorrow.addingTimeInterval(5.5 * 3600)    // tomorrow 2:30 PM
            default: break
            }
        }
    }
    return store
}

// MARK: - status item: StatusItem.swift render() = the packaged template glyph (Assets/icons/menubar@2x.png) with the due dot
// (StatusItem.glyph(_:dot:)) while a reminder is due, then the due count (showCount is on by default)

private func glyphSlot(_ width: CGFloat) -> String {  // reserves the glyph's width in the kit's status item; the glyph is drawn over it
    var s = ""
    while (s as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width < width { s += " " }
    return s
}

private let glyphSize: CGFloat = 18  // menubar@2x.png is 18 x 18 pt

@MainActor private func glyph(dot: Bool) -> CGImage {  // tinted like a menu bar template image
    let base = NSImage(contentsOfFile: ProcessInfo.processInfo.environment["AGENT_REMINDERS_ASSETS"]! + "/menubar@2x.png")!
    base.size = NSSize(width: glyphSize, height: glyphSize)  // the @2x file at its point size, as the bundle loads it
    let image = AgentReminders.StatusItem.glyph(base, dot: dot)
    let px = Int(glyphSize * Demo.scale)
    let ctx = context(px, px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    image.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
    NSGraphicsContext.restoreGraphicsState()
    ctx.setBlendMode(.sourceIn); ctx.setFillColor(CGColor(gray: 1, alpha: 0.95)); ctx.fill(CGRect(x: 0, y: 0, width: px, height: px))
    return ctx.makeImage()!
}

@MainActor private func drawBar(_ c: Canvas, glyphs: (plain: CGImage, dot: CGImage), due: Int, clock: String, terminal: Bool, active: Bool = false) -> CGRect {
    let text = due > 0 ? "\(due)" : ""  // StatusItem.swift render(): button.title = due > 0 && store.showCount ? "\(due)" : ""
    let f = c.menuBar(app: StatusItem(text: glyphSlot(glyphSize + (due > 0 ? 4 : 0)) + text), appActive: active, clock: clock,
                      appName: terminal ? "Terminal" : "Finder", menus: terminal ? ["Shell", "Edit", "View", "Window", "Help"] : ["File", "Edit", "View", "Go", "Window", "Help"])
    c.draw(due > 0 ? glyphs.dot : glyphs.plain, in: CGRect(x: f.minX + 8, y: (Demo.barHeight - glyphSize) / 2, width: glyphSize, height: glyphSize))
    return f
}

// MARK: - the two terminal windows (typed by hand: a terminal is not part of the app)

private let mono = Font.system(size: 11.5, design: .monospaced)
private let pink = Color(red: 1, green: 0.54, blue: 0.83)  // GuideContent.swift:96, the reply's colour in the guide picture

/// Scene 1: the agent's shell call and the CLI's reply (hidden until it "returns", same layout).
private struct SetTerminal: View {
    let replied: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: command)
            Text(verbatim: prompt + "\nEOF").foregroundStyle(.white.opacity(0.7))  // the heredoc: GuideContent.swift:95
            Text(verbatim: addReply).foregroundStyle(pink).opacity(replied ? 1 : 0)
        }
        .font(mono).foregroundStyle(.white)
        .padding(14)
        .frame(width: 560, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(white: 0.11))
    }
}

/// Scene 4: the resumed Claude Code session (LaunchPlanner.plan runs `claude --resume <session> "<prompt file>"` in ~/Code/app); the prompt is
/// LaunchPlanner.promptText, the real function, at the pinned dates. The agent's first line is made up.
private struct ResumedTerminal: View {
    let promptText: String
    let answered: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "~/Code/app").foregroundStyle(.white.opacity(0.5))  // the reminder's folder (Fixtures.swift: cwd "~/Code/app")
            HStack(alignment: .top, spacing: 6) {
                Text(verbatim: ">").foregroundStyle(.white.opacity(0.6))
                Text(verbatim: promptText.trimmingCharacters(in: .whitespacesAndNewlines)).foregroundStyle(.white.opacity(0.85))
            }
            .padding(8)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
            Text(verbatim: "⏺ Looking at the staging error rate since the deploy…").foregroundStyle(.white).opacity(answered ? 1 : 0)
        }
        .font(mono)
        .padding(14)
        .frame(width: 600, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(white: 0.11))
    }
}

// MARK: - scenes

@MainActor func agentRemindersScenes() -> [Scene] {
    let setStore = makeStore(.set), dueStore = makeStore(.due), doneStore = makeStore(.resumed)
    precondition(setStore.due.isEmpty && doneStore.due.isEmpty, "only the due phase has a due reminder")
    precondition(dueStore.due.map(\.id) == ["1a2b3c4d"], "exactly one due reminder: a lone pop-up, not the group block")
    let r = dueStore.reminder("1a2b3c4d")!
    precondition(PopupCase.of(r, now: dueStore.now) == .due && r.dueLine(now: dueStore.now) == "now", "it just came due")
    let resolved = AlertPanels.resolve(.reminder(r.id), store: dueStore, styles: [:])  // Settings › Pop-ups at its defaults
    precondition(resolved.style == .capsule && !resolved.forced, "a reminder that just came due is a closed Capsule")
    precondition(doneStore.reminder("1a2b3c4d")?.status == .done, "Resume Session marked it done")
    let glyphs = (plain: glyph(dot: false), dot: glyph(dot: true))

    // The Capsule (PopupView via AlertContent, the panel's own root view): closed; open because the pointer is over it (PopupState.isOpen:
    // a Capsule under the pointer; not `forced`, which would hide the chevron); and right after the click, while the launch is in flight:
    // AlertPanel.swift:533/535, `busy` = "Starting…" and disabled.
    // ImageRenderer's first passes come out "cold" (measured: they differ from the settled form, and vary when the Mac is busy): render, let the
    // run loop settle, render again until two settled passes agree, so every run of render.sh gives the same bytes.
    func popup(_ content: PopupContent, open: Bool) -> CGImage {
        func once() -> CGImage {
            let state = PopupState(.capsule)
            state.pointerInside = open
            return renderView(PopupView(content: content, state: state))!
        }
        func bytes(_ i: CGImage) -> Data {
            let c = context(i.width, i.height)
            c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
            return Data(bytes: c.data!, count: c.bytesPerRow * i.height)
        }
        var last = once()
        for _ in 0..<4 {
            RunLoop.current.run(until: Date(timeIntervalSinceReferenceDate: CFAbsoluteTimeGetCurrent() + 0.5))
            let next = once()
            if bytes(next) == bytes(last) { return next }
            last = next
        }
        preconditionFailure("the Capsule renders differently on every pass")
    }
    let content = AlertContent(store: dueStore, item: .reminder(r.id), note: nil, state: PopupState(.capsule), onClose: {}).content
    precondition(content.actions.first?.title == "Resume Session" && content.actions.first?.prominent == true)
    var starting = content
    (starting.actions[0].title, starting.actions[0].disabled) = ("Starting…", true)
    let closed = popup(content, open: false), opened = popup(content, open: true), launching = popup(starting, open: true)
    let inset = PopupStyle.capsule.inset
    precondition(abs(CGFloat(closed.width) / Demo.scale - (PopupStyle.capsule.width + 2 * inset)) < 1, "Capsule frame is its width plus the inset")
    // PopupBlockLayout.frame: top right, 12 pt under the menu bar; the panel includes the transparent inset (its own shadow).
    let popOrigin = CGPoint(x: W - PopupBlockLayout.margin - PopupStyle.capsule.width - inset, y: Demo.barHeight + PopupBlockLayout.margin)
    let resume = accentRect(opened, rows: 0...PopupStyle.capsuleClosed).offsetBy(dx: popOrigin.x, dy: popOrigin.y)
    let resumeAt = CGPoint(x: resume.midX, y: resume.midY)
    let hoverAt = CGPoint(x: popOrigin.x + inset + 250, y: popOrigin.y + PopupStyle.capsuleClosed / 2)  // over the title

    // The terminals.
    let termOrigin = CGPoint(x: W * 0.06, y: H * 0.25)
    let resumedSize = CGSize(width: 600, height: 400), resumedOrigin = CGPoint(x: W * 0.06, y: H * 0.13)  // the prompt with its seen/done lines
    let setTitle = "~/Code/app — claude"  // made up: the agent's terminal
    // the windows are sized by hand: their content must fit (the reply and the agent's line would clip silently)
    precondition(NSHostingView(rootView: SetTerminal(replied: true).fixedSize()).fittingSize.height <= 190, "scene 1 terminal content too tall")
    precondition(NSHostingView(rootView: ResumedTerminal(promptText: LaunchPlanner.promptText(r, settings: LaunchSettings(), now: dueAt), answered: true).fixedSize()).fittingSize.height <= resumedSize.height,
                 "scene 4 terminal content too tall")
    let typed = captureWindow(SetTerminal(replied: false), size: CGSize(width: 560, height: 190), title: setTitle)!
    let replied = captureWindow(SetTerminal(replied: true), size: CGSize(width: 560, height: 190), title: setTitle)!
    var pinned = r
    (pinned.createdAt, pinned.dueAt) = (setAt, dueAt)
    let promptText = LaunchPlanner.promptText(pinned, settings: LaunchSettings(), now: dueAt)
    let resumedTitle = "Agent Reminders: \(r.title)"  // LaunchPlanner.swift:209, the window title of every launch
    let resumedA = captureWindow(ResumedTerminal(promptText: promptText, answered: false), size: resumedSize, title: resumedTitle)!
    let resumedB = captureWindow(ResumedTerminal(promptText: promptText, answered: true), size: resumedSize, title: resumedTitle)!

    // The status panel after the launch: nothing due, Upcoming only (StatusPanelView, the popover a left click opens: StatusItem.togglePopover).
    let panel = capture(StatusPanelView(store: doneStore), width: 360)
    let panelSize = CGSize(width: CGFloat(panel.width) / Demo.scale, height: CGFloat(panel.height) / Demo.scale)
    let item = Canvas(background: nil).menuBar(app: StatusItem(text: glyphSlot(glyphSize)), clock: clockDue, appName: "Terminal",
                                               menus: ["Shell", "Edit", "View", "Window", "Help"])
    let panelOrigin = CGPoint(x: min(item.midX - panelSize.width / 2, W - panelSize.width - 8), y: Demo.barHeight + 6)  // NSPopover under the item
    let itemAt = CGPoint(x: item.midX, y: Demo.barHeight / 2)

    // 1. the agent sets a reminder for itself: its shell call, then the CLI's reply. The icon stays plain: nothing is due yet.
    let reply = 1.0
    let s1 = Scene(name: "set", duration: 2.6, caption: "Your agent sets a reminder to come back") { t in
        let c = Canvas()
        _ = drawBar(c, glyphs: glyphs, due: setStore.due.count, clock: clockSet, terminal: true)
        c.window(t >= reply ? replied : typed, at: termOrigin)
        return c.image
    }

    // 2. three days later it comes due: the dot and the count, and the Capsule fades in (AlertPanels.add: 0.25 s, no slide). The pointer moves
    //    over it and it opens (a single Capsule opens on hover).
    let arrive = 0.35, hovered = 1.75
    let path2 = CursorPath(start: CGPoint(x: W * 0.42, y: H * 0.55), moves: [.init(t0: 1.15, t1: hovered, to: hoverAt)])
    let s2 = Scene(name: "due", duration: 2.4, caption: "Three days later, it pops up on time") { t in
        let c = Canvas()
        _ = drawBar(c, glyphs: glyphs, due: t >= arrive ? dueStore.due.count : setStore.due.count, clock: clockDue, terminal: false)
        let a = ramp(t, arrive, arrive + 0.25)
        if a > 0 { c.draw(closed, at: popOrigin, alpha: CGFloat(a)) }
        let o = ramp(t, hovered, hovered + 0.2)
        if o > 0 { c.draw(opened, at: popOrigin, alpha: CGFloat(o)) }
        c.cursor(at: path2.position(t), alpha: CGFloat(ramp(t, 1.05, 1.25)))
        return c.image
    }

    // 3. click Resume Session: the button says "Starting…" and is disabled while the launch is in flight.
    let click3 = 0.9
    let path3 = CursorPath(start: hoverAt, moves: [.init(t0: 0.1, t1: 0.7, to: resumeAt)], clicks: [click3])
    let s3 = Scene(name: "resume", duration: 2.2, caption: "One click resumes the same agent session") { t in
        let c = Canvas()
        _ = drawBar(c, glyphs: glyphs, due: dueStore.due.count, clock: clockDue, terminal: false)
        c.draw(t >= click3 ? launching : opened, at: popOrigin)
        let k = path3.click(t)
        c.cursor(at: path3.position(t), press: k.press, pulse: k.pulse)
        return c.image
    }

    // 4. the launch worked: the reminder is done, so the pop-up goes (AlertPanels.remove: 0.15 s fade) and the dot and count clear; Terminal
    //    opens the same session with the reminder's prompt.
    let launched = 0.3, answer = 1.4
    let s4 = Scene(name: "resumed", duration: 2.8, caption: "The agent picks up where it left off") { t in
        let c = Canvas()
        let done = t >= launched
        _ = drawBar(c, glyphs: glyphs, due: done ? doneStore.due.count : dueStore.due.count, clock: clockDue, terminal: done)
        let w = ramp(t, launched, launched + 0.25)
        if w > 0 { c.window(t >= answer ? resumedB : resumedA, at: resumedOrigin, alpha: CGFloat(w)) }
        let p = 1 - ramp(t, launched, launched + 0.15)
        if p > 0 { c.draw(launching, at: popOrigin, alpha: CGFloat(p)) }
        c.cursor(at: resumeAt, alpha: CGFloat(1 - ramp(t, 0.45, 0.75)))
        return c.image
    }

    // 5. a click on the icon opens the status panel: nothing due now, what comes next.
    let open5 = 0.95
    let path5 = CursorPath(start: CGPoint(x: W * 0.80, y: H * 0.42), moves: [.init(t0: 0.25, t1: 0.80, to: itemAt)], clicks: [open5])
    let s5 = Scene(name: "panel", duration: 2.4, caption: "What comes next waits in the menu bar") { t in
        let c = Canvas()
        let opened = t >= open5
        _ = drawBar(c, glyphs: glyphs, due: doneStore.due.count, clock: clockDue, terminal: true, active: opened)
        c.window(resumedB, at: resumedOrigin)
        if opened { c.panel(panel, at: panelOrigin, radius: 16, alpha: CGFloat(ramp(t, open5, open5 + 0.12))) }
        let k = path5.click(t)
        c.cursor(at: path5.position(t), alpha: CGFloat(ramp(t, 0.1, 0.3)), press: k.press, pulse: k.pulse)
        return c.image
    }
    return [s1, s2, s3, s4, s5]
}

@main struct AgentRemindersDemo {
    @MainActor static func main() {
        // The pop-up's source tag: a renderer has no app icon.
        PopupSourceTag.iconOverride = NSImage(contentsOf: URL(fileURLWithPath: ProcessInfo.processInfo.environment["AGENT_REMINDERS_ASSETS"]!).appendingPathComponent("AppIcon.icns"))
        Demo.run(scenes: agentRemindersScenes())
    }
}
