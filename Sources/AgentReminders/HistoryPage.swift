import AppKit
@_exported import AgentRemindersCore
import PadinaDesignSystem
import SwiftUI

struct HistoryPage: View {
    let store: Store
    var search: Binding<String>? = nil
    @ObservedObject private var updates = Updates.notice

    var body: some View {
        NoticeHistoryPage(feed: store.historyFeed, app: NoticeHistoryApp(
            live: { entry in
                if entry.kind == "update" {
                    return HistoryActions.update(entry, offered: updates.offeredVersion, canOpen: updates.canCheck,
                                                 open: { updates.showWhatsNew() })
                }
                return HistoryActions.reminder(entry, store: store)
            },
            words: HistoryActions.words,
            icon: HistoryActions.icon,
            reload: { store.refreshHistoryReminders() }
        ), days: store.historyDays, search: search)
        .task {
            guard store.mode != .fixture else { return }
            while !Task.isCancelled {
                if store.mode != .app || MainWindow.shared.isVisible { store.refreshHistory() }  // a closed window keeps its view
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }
}

@MainActor enum HistoryActions {
    static func reminder(_ entry: NoticeEntry, store: Store) -> NoticeLive {
        guard let id = entry.refs["reminder"], let r = store.reminder(id) else {
            let deleted = entry.refs["reminder"].map(store.deletedHistoryReminders.contains) == true
            return NoticeLive(why: deleted ? "The reminder was deleted." : "The reminder is no longer kept.")
        }
        let details = NoticeButton(id: "details", title: "Details", symbol: "info.circle", tip: "Show the reminder and its full prompt") {
            store.refreshHistoryReminders()
            if store.reminder(id) != nil { MainWindow.shared.show(select: id) }
        }
        guard let due = entry.refs["due"], due == String(ReminderNotices.seconds(r.dueAt)) else {
            let moved = entry.steps.last { $0.what == .replaced || $0.code == "rescheduled" }?.code == "nextTime"
            return NoticeLive(buttons: [details], why: moved ? "It has moved on to its next time." : "Its time was changed.")
        }

        // Waiting for its turn or running: the pop-up is hidden then too, and a snooze would not stop it.
        guard !store.runningAutomatically.contains(id) else { return NoticeLive(buttons: [details], why: "It is running automatically.") }

        let state = r.state(now: store.now)
        let busy = store.launching.contains(id)
        let blocked = store.fileProblem != nil
        let failure = store.failures[id]
        let failed = !busy && failure != nil && (state == .due || failure?.closedDue != nil)
        let missed = entry.outcome(showing: false) == .missed

        // The kit asks again at the click. A CLI edit can also land between polls.
        func checked(_ run: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
            {
                store.refreshHistoryReminders()
                guard let current = store.reminder(id), ReminderNotices.Fire(current) == ReminderNotices.Fire(r),
                      current.state(now: store.now) == state else { return }
                run()
            }
        }

        if state == .due {
            let style = PopupCase.of(r, now: store.now).style(in: PopupCase.saved)
            let actions = AlertContent.reminderButtons(r, store: store, style: style, fromHistory: true)
            let buttons = actions.compactMap { id, action -> NoticeButton? in
                if id == .details { return details }
                if id == .snoozeOptions {
                    if action.disabled {
                        return NoticeButton(id: id.rawValue, title: action.title, symbol: action.symbol,
                                            tip: action.tip, disabled: true) {}
                    }
                    let choices = SnoozeMenu.choices(store, r.id, dueAt: r.dueAt).map {
                        NoticeButton.MenuItem(id: $0.id, title: $0.title, run: checked($0.run))
                    }
                    return NoticeButton(id: id.rawValue, title: action.title, symbol: action.symbol, tip: action.tip, menu: choices)
                }
                guard let run = action.run else { return nil }
                return NoticeButton(id: id.rawValue, title: action.title, symbol: action.symbol, tip: action.tip,
                                    prominent: action.prominent && (missed || failed), disabled: action.disabled, run: checked(run))
            }
            return NoticeLive(buttons: buttons, showing: store.mode == .fixture
                              ? !store.isPaused && store.panelDue.contains(where: { $0.id == id })
                              : AlertPanels.shared.isShowing(r),
                              currentFailure: failed && !blocked)
        }

        let copied = store.copiedForAgent == id && store.copyFeedback == .menu
        let copy = NoticeButton(id: "copy", title: copied ? "Copied" : Store.copyForAgentTitle,
                                symbol: copied ? "checkmark" : "doc.on.doc", tip: Store.copyForAgentTip,
                                disabled: !store.canCopyForAgent(id), run: checked { store.copyForAgent(id) })
        let reopen = NoticeButton(id: "reopen", title: "Reopen", symbol: "arrow.counterclockwise", tip: "Reopen the reminder",
                                  disabled: blocked || busy, run: checked { store.reopen([id], dueAt: r.dueAt) })
        switch state {
        case .snoozed, .dismissed, .expired:
            let run = r.effective
            var buttons: [NoticeButton] = []
            if run.action != .remind {
                buttons.append(NoticeButton(id: "run", title: failed ? "Try Again" : run.primaryTitle,
                                            symbol: failed ? "arrow.clockwise" : run.primarySymbol,
                                            tip: "\(run.primaryTitle): \(run.context)", prominent: failed,
                                            disabled: blocked || busy, run: checked { store.run(id, historyDue: due) }))
            }
            if state == .snoozed {
                buttons.append(NoticeButton(id: "done", title: "Done", symbol: "checkmark", tip: "Mark as Done: it happened",
                                            disabled: blocked || busy, run: checked { store.close([id], .done, dueAt: r.dueAt) }))
            } else {
                buttons.append(reopen)
            }
            return NoticeLive(buttons: buttons + [copy, details], currentFailure: failed && !blocked)
        case .done:
            var buttons = [reopen, copy, details]
            if let log = store.outputLog(r) {
                buttons.append(NoticeButton(id: "output", title: "Show Output", symbol: "doc.text",
                                            tip: "Open the command's output", run: checked { NSWorkspace.shared.open(log) }))
            }
            return NoticeLive(buttons: buttons)
        case .upcoming, .due:
            return NoticeLive(buttons: [details])
        }
    }

    static func update(_ entry: NoticeEntry, offered: String?, canOpen: Bool,
                       open: @escaping @MainActor () -> Void) -> NoticeLive {
        guard let version = entry.refs["version"], version == offered else { return NoticeLive() }
        return NoticeLive(buttons: [
            NoticeButton(id: "whatsNew", title: "What's New…", symbol: "sparkles", tip: "See what changed in version \(version)",
                         disabled: !canOpen, run: open)
        ])
    }

    static func words(_ step: NoticeStep) -> String? {
        switch step.code {
        case "updateShown": return "Shown: the update was ready"
        case "updateOpened": return "You opened What’s New"
        case "updateClosed": return "You closed the update notice"
        case "updateLater":
            guard let until = step.until else { return "You chose Later" }
            return "You chose Later, until \(until.formatted(date: .abbreviated, time: .shortened))"
        default: return ReminderNotices.words(step)
        }
    }

    static func icon(_ kind: String) -> PDIcon {
        switch kind {
        case "resume": "arrow.uturn.backward"
        case "new": "plus.bubble"
        case "command": "terminal"
        case "update": "arrow.down.circle"
        default: "bell"
        }
    }
}

struct HistoryGuidePicture: View {
    @State private var store = Fixtures.historyStore()

    var body: some View {
        HistoryPage(store: store, search: .constant("deploy soak"))
            .windowLook()
            .frame(width: 680, height: 390, alignment: .top)
            .scaleEffect(0.64, anchor: .top)
            .frame(width: 436, height: 250, alignment: .top)
            .clipShape(RoundedRectangle(cornerRadius: PDRadius.card))
            .allowsHitTesting(false)
            .onAppear {
                store.historyFeed.openID = store.reminder("1a2b3c4d").map(ReminderNotices.id)
            }
    }
}
