import AppKit
import AgentRemindersCore
import PadinaDesignSystem
import SwiftUI

/// The app's side of the guide kit (GuideState.swift + GuideWindow.swift are vendored and identical everywhere): the
/// adapter, the pages and their pictures. A change users can see updates this file in the same change: a `news` page
/// stamped NEXT (or, for a feature that has one, an updated stamp of NEXT plus a changed line), every `tour` page
/// that describes it, and the CHANGELOG.
@MainActor
enum GuideApp {
    static let name = "Agent Reminders"
    /// The shared look with the app's accent: the guide window's colours.
    static let theme = Look.theme
    /// The app's site page, else its GitHub releases.
    static let releaseNotes = URL(string: "https://apps.roypadina.synology.me/apps/agent-reminders/")!
    /// Marketing version (CFBundleShortVersionString).
    static var version: String { AppVersion.current }
    /// Other windows the guide waits for: Welcome, the Ko-fi card, the menu-bar panel, a sheet (the editor).
    /// Alert panels don't count: a reminder stays until you act on it and would hold the guide back.
    static var isBusy: Bool {
        WelcomeWindow.isShowing || SupportPrompt.shared.showing || SupportPrompt.shared.feedbackShowing || StatusItem.shared.popoverShown
            || NSApp.windows.contains { $0.attachedSheet != nil }
    }
    /// Like every other Agent Reminders window: Dock icon while open, brought to the front.
    static func present(_ window: NSWindow) {
        AccessoryWindows.shared.show(window)
    }

    /// A release with Added/Changed entries that deliberately gets no What's New page: set to that version.
    static let reviewedFor = "0.6.2"
    /// A release whose fixes nobody saw (they never shipped broken), so the fixes page stays as it is.
    static let fixesReviewedFor = "0.6.1"

    static let tour: [GuidePage] = [
        GuidePage(tour: "agents-set", introduced: "0.1.0",
                  title: "Reminders your agents set",
                  text: "An agent that has to come back later leaves a reminder here instead of asking you to remember. It runs agent-reminders add with a time and the prompt its next session needs.",
                  picture: "A terminal where an agent adds a reminder to resume its own session in 3 days.", art: .agentsSet),
        GuidePage(tour: "menu-bar", introduced: "0.1.0",
                  title: "It waits in the menu bar",
                  text: "The icon shows a dot and a count when something is due. Click it for the panel: what is due, and what comes next. Right-click it for the menu, where Agent Reminders Guide opens this guide again.",
                  picture: "The Agent Reminders panel with due reminders and the upcoming ones.", art: .menuBar),
        GuidePage(tour: "resume", introduced: "0.1.0", updated: "0.1.1", changed: "Sessions can now open in cmux or VS Code too: pick one in Settings › Sessions",
                  title: "One click brings the session back",
                  text: "Resume Session reopens the same conversation with the agent's own note; Start Session opens a fresh one. The panel names the agent and the session before you click, Details also the folder. Settings › Sessions picks where it opens.",
                  picture: "A due reminder's Capsule, open, with Resume Session, Snooze, Done and Details.", art: .resume),
        GuidePage(tour: "snooze-done-dismiss", introduced: "0.1.0",
                  title: "Snooze, done or dismiss",
                  text: "Snooze brings it back later, Done means it happened, and Dismiss means it will not. Everything is also in the window and the menus, and agents can do the same with the agent-reminders command.",
                  picture: "A reminder-only panel with Done, Snooze and Details, and the Snooze choices.", art: .snooze),
        GuidePage(tour: "popup-styles", introduced: "0.1.0",
                  title: "Choose how reminders look",
                  text: "A reminder that comes due is a one-line Capsule; point at it to open it. One back from a snooze, or still due after 10 minutes, is a full Hairline card. Two or more share one card: five rows, then “+n more”. Settings › Pop-ups changes each.",
                  picture: "Three cases: a Capsule when a reminder comes due, a Hairline card when it comes back, one card with rows when several are due.", art: .ladder),
        GuidePage(tour: "notification-history", introduced: "NEXT",
                  title: "See what happened to every reminder",
                  text: "Open Notification History (⌘Y) to see what was shown, snoozed, missed or run. Open a card for the timeline and the actions that are still available. Settings › General chooses how many days to keep on this Mac.",
                  picture: "Notification History with an open timeline for a dismissed reminder, and the actions Resume Session, Reopen and Copy for Agent.", art: .history),
        GuidePage(tour: "add-your-own", introduced: "0.1.0",
                  title: "Add your own",
                  text: "New Reminder takes a time, a folder and a prompt; or just a title to remind yourself. Open Agent Reminders lists your reminders, grouped by session, agent or folder, and has a Notification History page.",
                  picture: "The New Reminder sheet: a title, quick times and the four actions.", art: .add),
        GuidePage(tour: "teach-agents", introduced: "0.1.0",
                  title: "Teach your agents",
                  text: "Settings › Agents installs a small skill so Claude Code and Codex know the agent-reminders command. Nothing runs by itself unless you allow it.",
                  picture: "Settings, Agents: the command on the PATH, the Claude Code skill installed, the Codex note not yet.", art: .agents),
        GuidePage(tour: "automatic-runs", introduced: "0.1.0", updated: "0.5.0", changed: "Sessions it starts no longer come to the front",
                  title: "Let reminders run on their own",
                  text: "With Settings › Agents › Allow automatic runs on, a reminder set to run automatically starts without coming to the front (Settings › Sessions). The newest three “Automation ran” stay until the agent answers. Late rules handle missed ones.",
                  picture: "A Capsule saying a backup ran automatically, and a late reminder whose rule turned it into a plain reminder.", art: .automatic),
        GuidePage(tour: "phone", introduced: "0.1.0",
                  title: "Get reminders on your phone",
                  text: "Reminders set to Send to phone (by an agent or in the editor) go to the ntfy app, set up in Settings › Phone: your own server with a token, or a public ntfy.sh topic. Never the prompt or the command.",
                  picture: "Two phone notifications from Agent Reminders: a reminder that came due late, and an automatic run that worked.", art: .phone)
    ]

    /// What's New pages, one per feature worth showing after an update.
    static let news: [GuidePage] = [
        GuidePage(news: "repeats", introduced: "0.4.0",
                  title: "Reminders that repeat",
                  text: "Ask your agent for a reminder every 12 hours, every day or on weekday mornings, with an end date if you like. When one is done, the next is set. Dismiss ends the series.",
                  picture: "A terminal where an agent sets a digest for weekday mornings, then checks its schedule.", art: .repeats),
        GuidePage(news: "agent-marks", introduced: "0.4.0",
                  title: "Automation ran, then the agent answers",
                  text: "A reminder that runs a session by itself says Automation ran until that session answers. The agent marks it seen with a short note, then done, and a small pop-up shows each mark for a few seconds.",
                  picture: "The Automation ran notice, then two small pop-ups: Agent on it with the agent's note, and Done by agent.", art: .agentMarks),
        GuidePage(news: "popup-show", introduced: "0.4.0",
                  title: "Choose which pop-ups show",
                  text: "Settings › Pop-ups › Show turns the full pop-up when a reminder comes due, the one after an automatic run, and the small agent pop-up on or off. Set Claude or Codex apart from all agents.",
                  picture: "Settings, Pop-ups, Show: three switches for all agents and Same, On or Off for Claude and Codex.", art: .popupShow),
        GuidePage(news: "new-look", introduced: "0.6.0",
                  title: "A new look",
                  text: "The panel says how many reminders need you, and each due one is a card. Click a card for its other actions. Done or Dismiss on a card can be taken back with Undo.",
                  picture: "The Agent Reminders panel with due reminders and the upcoming ones.", art: .menuBar),
        GuidePage(news: "update-choice", introduced: "0.7.0",
                  title: "Choose when to hear about updates",
                  text: "In Settings › General › Updates, choose when a pop-up tells you about a new version: when it is out, once a week or never. Settings and the menu always show it. You can still check any time with Check for Updates.",
                  picture: "The Updates settings with Once a week selected and a new version ready.", art: .updates),
        GuidePage(news: "move-reminders", introduced: "0.7.0",
                  title: "Move your reminder pop-ups",
                  text: "Drag a reminder pop-up to put it where you want. Choose Snooze to bring the reminder back later if it is still due.",
                  picture: "A reminder pop-up with the Snooze menu open.", art: .snooze, guide: "snooze-done-dismiss"),
        GuidePage(news: "copy-for-agent", introduced: "NEXT",
                  title: "Copy for Agent",
                  text: "The last button on a reminder pop-up copies a short prompt. Paste it into an agent session you already have open, and the agent reads the reminder. Copy for Agent is also in the right-click menu and the editor.",
                  picture: "An open reminder pop-up with the Copy for Agent button after Details.", art: .copyForAgent),
        GuidePage(news: "notification-history", introduced: "NEXT",
                  title: "See what happened to every reminder",
                  text: "Notification History (⌘Y) shows what happened, even if you missed the pop-up. Search the list, look at just the missed notifications, or resume a session directly from a dismissed reminder.",
                  picture: "Notification History with an open timeline for a dismissed reminder.", art: .history, guide: "notification-history"),
        GuidePage(news: "fixes", introduced: "0.3.1", updated: "0.6.2", changed: "Lists the fixes in this update",
                  title: "Fixes in this update",
                  text: "A report or a request you typed but did not send is back when you open its window again, also after a quit, an update or a crash.",
                  picture: "The Agent Reminders panel with due reminders and the upcoming ones.", art: .menuBar)
    ]
}

/// One picture per page; a What's New page adds its case here and its view in `GuidePicture`.
enum GuideArt: CaseIterable { case updates, agentsSet, menuBar, resume, snooze, ladder, add, agents, automatic, phone, agentMarks, popupShow, repeats, copyForAgent, history }

/// One page's picture: the app's own views with made-up, fixed data (stable renders), inert, fits 512 × 250.
struct GuidePicture: View {
    let art: GuideArt
    private static let store = Fixtures.sampleStore()

    var body: some View {
        switch art {
        case .updates:
            UpdateSettingsRows(checks: .constant(true), choice: .constant(.weekly), automaticInstall: false,
                               version: "2.7.0", canCheck: true, showWhatsNew: {}, openReleaseNotes: {}, check: {})
                .frame(width: 440)
        case .agentsSet:
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: "$ agent-reminders add --title \"Check the deploy soak\" --in 3d \\\n    --resume-self --session-name deploy-soak \\\n    --subject \"Watching the deploy\" --prompt-file - <<'EOF'")
                Text(verbatim: "Look at the staging error rate since the deploy.\nRoll back if it is above 1%.\nEOF").foregroundStyle(.white.opacity(0.7))
                Text(verbatim: "Reminder 1a2b3c4d set for Sat 12 Dec, 9:00 (in 3d):\nresume this session.").foregroundStyle(Color(red: 1, green: 0.54, blue: 0.83))
            }
            .modifier(GuideTerminal())
        case .menuBar:
            StatusPanelView(store: Self.store)
                .clipShape(RoundedRectangle(cornerRadius: PDRadius.card))
                .scaleEffect(0.42, anchor: .top)
                .frame(width: StatusPanelView.width * 0.42, height: 250, alignment: .top)
                .clipped()
        case .history:
            HistoryGuidePicture()
        case .copyForAgent:
            Self.popup("1a2b3c4d", .capsule, open: true).frame(width: PDNoticeStyle.width, height: 180, alignment: .top)
        case .resume:
            Self.popup("1a2b3c4d", .capsule, open: true).frame(width: PDNoticeStyle.width, height: 160, alignment: .top)
        case .snooze:
            HStack(alignment: .top, spacing: 10) {
                Self.popup("3c4d5e6f", .hairline).scaleEffect(0.75, anchor: .topLeading).frame(width: 330, height: 130, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Remind.Option.snooze, id: \.self) { Text($0.title) }
                    Divider()
                    Text("Custom…")
                }
                .font(.callout)
                .padding(10)
                .frame(width: 150, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            }
        case .ladder:
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                ForEach([PopupCase.due, .returned], id: \.self) { popupCase in
                    GridRow {
                        Self.ladderLabel(popupCase == .due ? "Comes due" : "Comes back", popupCase.defaultStyle.title)
                        Self.popup(popupCase == .due ? "1a2b3c4d" : "5e1a7c90", popupCase.defaultStyle)
                            .scaleEffect(0.48, anchor: .topLeading)
                            .frame(width: 210, height: popupCase == .due ? 42 : 72, alignment: .topLeading)
                    }
                }
                GridRow {
                    Self.ladderLabel("Several due", "One card")
                    AlertBlock(store: Fixtures.groupStore(count: 2), items: [.reminder("9a000001"), .reminder("9a000002")], note: nil,
                               block: PDNoticeBlock(compact: true), state: PopupState(.hairline)) { _ in }
                        .padding([.horizontal, .bottom], -PDNoticeStyle.group.inset)
                        .environment(\.pdTheme, Look.theme)
                        .allowsHitTesting(false)
                        .scaleEffect(0.48, anchor: .topLeading)
                        .frame(width: 210, height: 112, alignment: .topLeading)
                }
            }
        case .add:
            ReminderEditorPreview()
        case .agents:
            AgentsTab(preview: .init(onPath: true, claude: true, codex: false))
                .windowLook()
                .frame(width: SettingsRoot.paneWidth, height: 300, alignment: .top)
                .scaleEffect(0.75)
                .frame(width: 437, height: 225)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .allowsHitTesting(false)
        case .automatic:
            VStack(alignment: .leading, spacing: 10) {
                Self.popup(.ran("c0de0005"), .capsule).scaleEffect(0.8, anchor: .topLeading).frame(width: 336, height: 66, alignment: .topLeading)
                Self.popup(.reminder("c0de0004"), .hairline).scaleEffect(0.8, anchor: .topLeading).frame(width: 336, height: 128, alignment: .topLeading)
            }
        case .phone:
            VStack(spacing: 8) {
                Self.notification(Ntfy.message(Self.automation.reminder("c0de0004")!, .due), when: "now")
                Self.notification(Ntfy.message(Self.automation.reminder("c0de0005")!, .ran), when: "2m ago")
            }
            .padding(14)
            .frame(width: 400)
            .background(LinearGradient(colors: [Color(red: 0.2, green: 0.24, blue: 0.4), Color(red: 0.45, green: 0.3, blue: 0.5)],
                                       startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 26))
            .environment(\.colorScheme, .dark)
        case .agentMarks:
            VStack(alignment: .leading, spacing: 8) {
                Self.popup(.ran("a9e00001"), .capsule, from: Self.marks).scaleEffect(0.8, anchor: .topLeading).frame(width: 486, height: 70, alignment: .topLeading)
                HStack(alignment: .top, spacing: 10) {
                    Self.mark("a9e00002", .seen)
                    Self.mark("a9e00003", .done)
                }
                .scaleEffect(0.74, anchor: .topLeading)
                .frame(width: 486, height: 70, alignment: .topLeading)
            }
        case .popupShow:
            PopupsTab(store: Self.marks)
                .windowLook()
                .frame(width: SettingsRoot.paneWidth, height: 200, alignment: .top)  // the Show group
                .scaleEffect(0.8)
                .frame(width: 466, height: 160)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .allowsHitTesting(false)
        case .repeats:
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: "$ agent-reminders add --title \"Morning digest\" \\\n    --cron \"0 9 * * 1-5\" --until 2027-06-30 --auto \\\n    --resume-self --prompt \"Run the digest.\" \\\n    --session-name digest --subject \"Daily digest\"")
                Text(verbatim: "Reminder e277641e set for Tue, 22 Dec at 9:00 (in 1h):\nresume this session.").foregroundStyle(Color(red: 1, green: 0.54, blue: 0.83))
                Text(verbatim: "$ agent-reminders show e277 | grep repeats").padding(.top, 4)
                Text(verbatim: "repeats: cron 0 9 * * 1-5, until 30 Jun, 23:59").foregroundStyle(Color(red: 1, green: 0.54, blue: 0.83))
            }
            .modifier(GuideTerminal())
        }
    }
}

/// The dark terminal card of the `agent-reminders` pictures.
private struct GuideTerminal: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(.white)
            .padding(14)
            .frame(width: 470, alignment: .leading)
            .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 10))
            .environment(\.colorScheme, .dark)
    }
}

extension GuidePicture {
    /// A real reminder pop-up from the fixtures in `style`, inert, without the transparent edge at its sides: frame it to
    /// the card's height, top-aligned (under the card its window is empty). `5e1a7c90` (snoozed, not due) is drawn as it looks when it comes back.
    static func popup(_ id: String, _ style: PopupStyle, open: Bool = false) -> some View {
        popup(.reminder(id), style, open: open)
    }

    static func popup(_ item: AlertItem, _ style: PopupStyle, open: Bool = false, from store: Store? = nil) -> some View {
        let state = PopupState(style)
        state.forced = open
        let fixture: Store = if case .reminder(let id) = item { Self.store(for: id) } else { automation }
        let from = store ?? fixture
        return AlertContent(store: from, item: item, note: nil, state: state, onClose: {})
            .padding(.horizontal, -style.notice.inset)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.pdTheme, Look.theme)
            .allowsHitTesting(false)
    }

    /// The snoozed fixture as it looks once its snooze is over: a store whose clock is past it; the automation fixtures.
    private static func store(for id: String) -> Store {
        id == "5e1a7c90" ? Fixtures.sampleStore(now: Date().addingTimeInterval(-3 * 3600 - 60)) : id.hasPrefix("c0de") ? automation : store
    }

    private static let automation = Fixtures.automationStore()
    private static let marks = Fixtures.marksStore()

    /// An agent's small pop-up (`MarkToast`) for a `marksStore` reminder, inert.
    private static func mark(_ id: String, _ mark: Reminder.AgentMark) -> some View {
        MarkToast(notice: AlertContent.markNotice(marks.reminder(id)!, mark, close: {}), state: PopupState(.hairline)).environment(\.pdTheme, Look.theme).allowsHitTesting(false)
    }

    private static func ladderLabel(_ title: String, _ style: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.callout.weight(.semibold))
            Text(style).font(.callout).foregroundStyle(.secondary)
        }
    }

    /// A phone notification as the ntfy app shows one (the trace footer left out).
    private static func notification(_ m: Ntfy.Message, when: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "bell.badge.fill").font(.system(size: 15)).foregroundStyle(.white)
                .frame(width: 30, height: 30).background(Color(red: 0.2, green: 0.55, blue: 0.5), in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(verbatim: m.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(when).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text(verbatim: m.body).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

/// The editor's top half, drawn with the same controls: a picture for the guide (the real sheet is too tall for 250 pt).
private struct ReminderEditorPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent("Title") { Text("Renew the test certificate").foregroundStyle(.primary) }
            LabeledContent("When") { Text(Remind.label(Remind.Option.days3.date(from: Date()), now: Date())) }
            HStack {
                ForEach(Remind.Option.quick, id: \.self) { Button($0.quickTitle) {}.controlSize(.small) }
            }
            Picker("Action", selection: .constant(ReminderAction.resume)) {
                Text("Just remind me").tag(ReminderAction.remind)
                Text("Resume a session").tag(ReminderAction.resume)
                Text("Start a new session").tag(ReminderAction.new)
            }
            .pickerStyle(.radioGroup)
        }
        .padding(16)
        .frame(width: 440)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.12)))
    }
}
