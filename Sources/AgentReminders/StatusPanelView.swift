import AppKit
import AgentRemindersCore
import PadinaDesignSystem
import SwiftUI

/// Status item popover (§7.2): how many need you, what is due with its one-click action, and what comes next. Height follows the content; the
/// rows scroll beyond `maxRows`. A due row opens in place; the popover forgets it when it closes.
struct StatusPanelView: View {
    static let width: CGFloat = 400
    let store: Store
    /// Renders: the row that is open.
    var startExpanded: String?
    @State private var rowsHeight: CGFloat = 0
    @State private var expanded: String?
    /// The last reminder closed here, and the Undo item's name: Undo takes the footer's place for ten seconds.
    @State private var closed: (text: String, undo: String)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Less on a low screen: the header, the footer and the menu bar need their room.
    private static var maxRows: CGFloat { min(520, (NSScreen.main?.visibleFrame.height ?? 900) - 200) }

    var body: some View {
        let due = store.due, upcoming = store.upcoming
        VStack(spacing: 0) {
            header
            if store.fileProblem != nil { FileProblemBanner(store: store).padding(.horizontal, PDSpace.edge).padding(.top, 10) }
            Group {
                if due.isEmpty && upcoming.isEmpty {
                    PDEmpty("No reminders", text: "Your agents add them with agent-reminders add, or add one yourself.", icon: "clock.arrow.circlepath", role: .news) {
                        Button("New Reminder", systemImage: "plus") { ReminderEditor.show(store: store, id: nil) }.pdButton(.filled, tip: "Add a reminder yourself")
                    }
                } else {
                    ScrollView {
                        rows(due: due, upcoming: upcoming)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowsHeight = $0 }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: min(max(rowsHeight, 1), Self.maxRows))
                }
            }
            .disabled(store.fileProblem != nil)
            footer(more: upcoming.count - 5)
        }
        .frame(width: Self.width)
        .background(Look.theme.window)
        .windowLook()
        .onAppear { expanded = startExpanded }
        .onExitCommand { StatusItem.shared.closePopover() }
    }

    private var header: some View {
        let all = Standing(store)
        return PDHeader(all.sentence, counts: all.counts, tip: all.tip,
                        status: store.isPaused ? PDStatus("Alerts paused" + (store.pausedUntil.map { " until \(Remind.label($0, now: store.now))" } ?? "")) : nil) {
            Text("Agent Reminders").font(PDType.heading).foregroundStyle(Look.theme.accent)
        } more: {
            HStack(spacing: 10) {
                Button { ReminderEditor.show(store: store, id: nil) } label: { icon("plus.circle", "New Reminder") }
                    .buttonStyle(.plain).pdTip("New Reminder").disabled(store.fileProblem != nil)
                PDMenuButton(menu: { StatusItem.shared.makeMenu() ?? NSMenu() }) { icon("ellipsis.circle", "More") }  // a menu, not Settings: no gear (SYM-2)
                    .pdTip("More: Pause Alerts, Settings, Quit")
            }
        }
    }

    private func icon(_ symbol: String, _ label: String) -> some View {
        Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(Look.theme.accent).contentShape(Rectangle()).accessibilityLabel(label)
    }

    private func rows(due: [Reminder], upcoming: [Reminder]) -> some View {
        VStack(alignment: .leading, spacing: PDSpace.gap) {
            ForEach(due) { r in
                DueRow(store: store, reminder: r, first: r.id == due.first?.id, stepFilled: !due.contains { $0.id == expanded }, open: expanded == r.id, close: { close(r, $0) }) {
                    withAnimation(PDMotion.open(reduceMotion)) { expanded = expanded == r.id ? nil : r.id }
                }
            }
            if !upcoming.isEmpty {
                PDHeading("Upcoming", count: upcoming.count)
                VStack(spacing: 0) {
                    ForEach(upcoming.prefix(5)) { r in
                        if r.id != upcoming.first?.id { PDHairline() }
                        PDRow(upcomingRow(r), size: .slim, expands: false) { MainWindow.shared.show(select: r.id) }
                    }
                }
                .pdCard()
            }
        }
        .padding(.horizontal, PDSpace.card).padding(.vertical, 12)
    }

    private func upcomingRow(_ r: Reminder) -> PDRowContent {
        let snoozed = r.snoozedUntil != nil
        var row = PDRowContent(r.title, role: .waiting, kind: PDKind(snoozed ? "Snoozed" : r.actionLabel, icon: PDIcon(snoozed ? "moon.zzz" : r.actionSymbol)))
        (row.age, row.place, row.owner) = (Remind.label(r.fireAt, now: store.now), r.effective.summary, r.extras)
        return row
    }

    /// Done or Dismiss on a row, with Undo.
    private func close(_ r: Reminder, _ status: ReminderStatus) {
        store.close([r.id], status)
        guard store.fileProblem == nil else { return }
        let text = "\(status == .done ? "Done" : "Dismissed"): \(r.title)"
        closed = (text, store.undoManager.undoActionName)
        Task {
            try? await Task.sleep(for: .seconds(10))
            if closed?.text == text { closed = nil }
        }
    }

    @ViewBuilder private func footer(more: Int) -> some View {
        Group {
            if let closed {
                let undo = {
                    if store.undoManager.canUndo, store.undoManager.undoActionName == closed.undo { store.undoManager.undo() }
                    self.closed = nil
                }
                PDUndo(closed.text, tip: "It stays in the window, under Done or Dismissed", undo: undo)
                    .background { Button("Undo", action: undo).keyboardShortcut("z").opacity(0).accessibilityHidden(true) }
            } else if store.copiedForAgent != nil, store.copyFeedback == .menu {
                PDDone(Store.copyForAgentConfirmation)
            } else {
                HStack(spacing: PDSpace.gap) {
                    Button("Open Agent Reminders") { MainWindow.shared.show() }.pdButton(tip: "Open the window with every reminder")
                    Spacer()
                    if more > 0 { Text("\(more) more upcoming").font(PDType.meta).foregroundStyle(Look.theme.secondaryInk) }
                }
            }
        }
        .padding(.horizontal, PDSpace.edge).padding(.vertical, 9)
        .overlay(alignment: .top) { Rectangle().fill(Look.theme.stroke).frame(height: 1) }
    }
}

/// `Store.fileProblem`, while it lasts: why nothing can be changed. The main window and the popover show it.
struct FileProblemBanner: View {
    let store: Store

    var body: some View {
        if let problem = store.fileProblem {
            PDBanner("Changes are off: \(problem). Fix the reminders file, then quit and reopen Agent Reminders.", lines: nil) { EmptyView() }
                .accessibilityElement(children: .combine)
        }
    }
}

/// A due reminder: title, how long ago, what a click runs (or the launch error); its action and Done, and opened every other action. The first
/// one says what to do and has the panel's filled button.
private struct DueRow: View {
    let store: Store
    let reminder: Reminder
    let first: Bool, stepFilled: Bool, open: Bool
    let close: (ReminderStatus) -> Void
    let click: () -> Void

    var body: some View {
        let done = PDDismiss("Done", tip: "Mark as Done: it happened") { close(.done) }
        PDRow(content, step: first ? step : nil, stepFilled: stepFilled, action: action, open: PDOpen("Show Details", symbol: "macwindow", tip: "Show it in the window") { MainWindow.shared.show(select: reminder.id) },
              dismiss: reminder.effective.action == .remind ? nil : done, details: open ? details : nil, click: click)
            .pdCard()
    }

    private var failure: LaunchFailure? { store.failures[reminder.id] }

    private var content: PDRowContent {
        let r = reminder, run = r.effective
        var row = PDRowContent(r.title, role: failure == nil ? .turn : .fix, kind: PDKind(run.actionLabel, icon: PDIcon(run.actionSymbol)))
        row.strong = true
        // Words that end in "…" rather than lose their middle: the error, the notes.
        if let failure { row.owner = failure.message }
        else if run.action == .remind, !r.notes.isEmpty { row.owner = [r.extras, run.context].compactMap { $0 }.joined(separator: " · ") }
        else { (row.place, row.owner) = (run.summary, r.extras) }
        let when = r.dueLine(now: store.now), ago = when == "now" ? when : String(when.dropFirst(8))
        if failure != nil {
            (row.pills, row.age) = ([Look.failed(run)], ago)
        } else if let late = store.lateNote(r) {
            (row.pills, row.age) = ([PDPill(late, symbol: "clock.badge.exclamationmark", role: .turn, shorter: r.appliedRule == nil ? ["Not run automatically", "Not run"] : [late.components(separatedBy: " · ")[0], "Late"])], ago)
        } else {
            row.pills = [when == "now" ? PDPill("Due now", symbol: "bell.badge", role: .turn) : PDPill("Was" + String(when.dropFirst(3)), symbol: "bell.badge", role: .turn, shorter: [ago])]
        }
        return row
    }

    private var step: String {
        let run = reminder.effective
        if failure != nil { return run.action == .command ? "See what went wrong, then run it again" : "Try again, or look at it in the window" }
        return switch run.action {
        case .resume: "Let \(run.agent.title) pick it up again"
        case .new: "Let \(run.agent.title) start on it"
        case .command: "Run the command"
        case .remind: "Do it, then mark it done"
        }
    }

    private var action: PDAction {
        let r = reminder, run = r.effective, menu = PDAction.Menu("More actions for \(r.title)", tip: "Snooze, Mark as Done, Dismiss, Copy for Agent, Show Details") { StatusItem.reminderMenu(store, r, primary: false) }
        if run.action == .remind { return PDAction("Done", symbol: "checkmark", tip: "Mark as Done: it happened", menu: menu) { close(.done) } }
        let busy = store.launching.contains(r.id), command = run.action == .command, again = command ? "Run Again" : "Try Again"
        var action = PDAction(failure == nil ? run.primaryTitle : again, short: failure == nil ? run.shortTitle : again, symbol: failure == nil ? run.primarySymbol : "arrow.clockwise",
                        tip: "\(run.primaryTitle): \(run.context)", state: busy ? .init(command ? "Running…" : "Starting…", symbol: "hourglass") : nil, menu: menu) { store.run(r.id) }
        if busy { action.run = nil }
        return action
    }

    private var details: some View {
        let r = reminder, snooze = store.defaultSnooze
        let facts = [failure.map { PDFact("Failed", [$0.message]) }, store.lateNote(r).map { PDFact("Late", [$0]) }, PDFact("Due", [r.dueLine(now: store.now) == "now" ? "Now" : Remind.label(r.fireAt, now: store.now)]),
                     PDFact(r.effective.action == .remind ? "Notes" : "Runs", [r.effective.action == .remind && !r.notes.isEmpty ? r.notes : r.effective.context])].compactMap { $0 }
        return PDDetails(action: action, open: PDOpen("Show Details", symbol: "macwindow", tip: "Show it in the window") { MainWindow.shared.show(select: r.id) }, facts: facts) {
            Button("Snooze", systemImage: "moon.zzz") { store.snooze([r.id], snooze) }.pdButton(tip: "Snooze for \(snooze.title.lowercased())")
            Button("Dismiss") { close(.dismissed) }.pdButton(tip: "Dismiss: it will not happen")
        }
    }
}
