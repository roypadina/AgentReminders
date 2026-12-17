import AppKit
import AgentRemindersCore
import SwiftUI

/// Status item popover (§7.2): what is due, with its one-click action, and what comes next. Height follows the content up
/// to 480 pt; the rows scroll beyond that.
struct StatusPanelView: View {
    let store: Store
    @State private var rowsHeight: CGFloat = 0
    private static let maxRows: CGFloat = 380  // 480 minus header and footer

    var body: some View {
        let due = store.due, upcoming = store.upcoming
        VStack(spacing: 0) {
            header
            Divider()
            FileProblemBanner(store: store)
            Group {
                if due.isEmpty && upcoming.isEmpty {
                    empty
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
            Divider()
            HStack {
                Button("Open Agent Reminders") { MainWindow.shared.show() }
                Spacer()
                if upcoming.count > 5 { Text("\(upcoming.count - 5) more upcoming").font(.caption).foregroundStyle(.secondary) }
            }
            .padding(10)
        }
        .frame(width: 360)
        .onExitCommand { StatusItem.shared.closePopover() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Agent Reminders").font(.headline)
            if store.isPaused { Chip(text: "Paused", symbol: "pause.circle") }
            Spacer()
            Button("New Reminder", systemImage: "plus") { ReminderEditor.show(store: store, id: nil) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("New Reminder")
                .disabled(store.fileProblem != nil)
            PopUpMenuButton(chevron: false) {
                StatusItem.shared.makeMenu() ?? NSMenu()
            } label: {
                Label("More", systemImage: "ellipsis.circle").labelStyle(.iconOnly)  // a menu, not Settings: no gear (SYM-2)
            }
            .help("More: Pause Alerts, Settings, Quit")
        }
        .padding(12)
    }

    private func rows(due: [Reminder], upcoming: [Reminder]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !due.isEmpty {
                sectionTitle("Due")
                ForEach(due) { DueRow(store: store, reminder: $0) }
            }
            if !upcoming.isEmpty {
                sectionTitle("Upcoming")
                ForEach(upcoming.prefix(5)) { UpcomingRow(store: store, reminder: $0) }
            }
        }
        .padding(.vertical, 6)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("No reminders", systemImage: "clock.arrow.circlepath")
        } description: {
            Text("Your agents add them with `agent-reminders add`, or add one yourself.")
        } actions: {
            Button("New Reminder") { ReminderEditor.show(store: store, id: nil) }
        }
        .frame(height: 220)
    }
}

/// `Store.fileProblem`, while it lasts: why nothing can be changed. The main window and the popover show it.
struct FileProblemBanner: View {
    let store: Store

    var body: some View {
        if let problem = store.fileProblem {
            Label {
                Text(verbatim: "Changes are off: \(problem). Fix the reminders file, then quit and reopen Agent Reminders.")
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.bad)
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Theme.bad.opacity(0.12))
            .accessibilityElement(children: .combine)
        }
    }
}

/// A due reminder: title, how long ago, what a click runs (or the launch error); its action and a ⋯ menu.
private struct DueRow: View {
    let store: Store
    let reminder: Reminder

    var body: some View {
        let r = reminder, failure = store.failures[r.id], busy = store.launching.contains(r.id)
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: r.title).font(.body.weight(.semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(r.dueLine(now: store.now))
                    if r.auto { Label("Automatic", systemImage: "bolt.fill") }
                    if let series = r.repeating { Label(series.title.prefix(1).uppercased() + series.title.dropFirst(), systemImage: "repeat") }
                }
                .font(.caption).foregroundStyle(.secondary)
                if let note = store.lateNote(r) { Text(verbatim: note).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                if let failure {
                    Text(verbatim: failure.message).font(.caption).foregroundStyle(Theme.bad).lineLimit(2)
                } else {
                    Text(verbatim: r.effective.context).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(r.action == .remind ? .tail : .middle)
                }
            }
            Spacer(minLength: 4)
            Button {
                if r.effective.action == .remind { store.close([r.id], .done) } else { store.run(r.id) }
            } label: {
                Text(busy ? (r.effective.action == .command ? "Running…" : "Starting…") : failure != nil && r.effective.action != .remind
                     ? (r.effective.action == .command ? "Run Again" : "Try Again") : r.effective.shortTitle)
            }
            .buttonStyle(SignalButtonStyle(padding: 8))
            .disabled(busy)
            .help("\(r.effective.primaryTitle): \(r.effective.context)")
            PopUpMenuButton(chevron: false) {
                StatusItem.reminderMenu(store, r, primary: false)
            } label: {
                Label("Actions for \(r.title)", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
            }
            .help("Snooze, Mark as Done, Dismiss, Show Details")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }
}

/// An upcoming or snoozed reminder: title, when, the action glyph; a click shows its details.
private struct UpcomingRow: View {
    let store: Store
    let reminder: Reminder
    @State private var hover = false

    var body: some View {
        let r = reminder, snoozed = r.snoozedUntil != nil
        Button { MainWindow.shared.show(select: r.id) } label: {
            HStack(spacing: 8) {
                Image(systemName: snoozed ? "moon.zzz" : r.actionSymbol).foregroundStyle(.secondary).frame(width: 16)
                    .accessibilityLabel(snoozed ? "Snoozed" : r.actionLabel)
                Text(verbatim: r.title).lineLimit(1)
                Spacer(minLength: 4)
                if r.auto { Label("Automatic", systemImage: "bolt.fill").font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize() }
                if let series = r.repeating { Image(systemName: "repeat").font(.caption).foregroundStyle(.secondary).accessibilityLabel(series.title) }
                Text(Remind.label(r.fireAt, now: store.now)).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(hover ? Color.primary.opacity(0.06) : .clear)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Show Details")
    }
}

/// A borderless button that opens an AppKit menu below itself on click (SwiftUI's `Menu` closed on the panel's first click).
struct PopUpMenuButton<Label: View>: View {
    let chevron: Bool
    let menu: () -> NSMenu
    @ViewBuilder let label: () -> Label
    @State private var anchor = Anchor()

    var body: some View {
        Button {
            guard let view = anchor.view else { return }
            let menu = menu(), at = NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 4 : -4)
            let front = { NSWorkspace.shared.frontmostApplication == .current }
            let wasFront = front(), opened = Date()
            if menu.popUp(positioning: nil, at: at, in: view) { return }
            // shortcut: if Agent Reminders still wasn't active, opening the menu activates it and that closes the menu at once (traced):
            // reopen it once. Drop when the panel's activation is reliable on every macOS Agent Reminders supports.
            if !wasFront, front(), Date().timeIntervalSince(opened) < 0.5 {
                DispatchQueue.main.async { menu.popUp(positioning: nil, at: at, in: view) }
            }
        } label: {
            HStack(spacing: 3) {
                label()
                if chevron { Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).accessibilityHidden(true) }
            }
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .background(AnchorView(anchor: anchor))
    }

    final class Anchor { weak var view: NSView? }

    struct AnchorView: NSViewRepresentable {
        let anchor: Anchor
        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            anchor.view = view
            return view
        }
        func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
    }
}
