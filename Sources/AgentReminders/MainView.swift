import AppKit
import AgentRemindersCore
import SwiftUI

/// The main window's sidebar: one row per state, with counts (§7.3).
enum MainFilter: String, CaseIterable, Identifiable {
    case due, upcoming, snoozed, done, dismissed, expired, all

    var id: Self { self }

    var title: String {
        switch self {
        case .due: "Due"
        case .upcoming: "Upcoming"
        case .snoozed: "Snoozed"
        case .done: "Done"
        case .dismissed: "Dismissed"
        case .expired: "Expired"
        case .all: "All"
        }
    }

    var symbol: String {
        switch self {
        case .due: "bell.badge"
        case .upcoming: "clock"
        case .snoozed: "moon.zzz"
        case .done: "checkmark.circle"
        case .dismissed: "xmark.circle"
        case .expired: "hourglass.bottomhalf.filled"
        case .all: "tray.full"
        }
    }

    func includes(_ r: Reminder, now: Date) -> Bool { self == .all || r.state(now: now).rawValue == rawValue }
}

/// The toolbar's Group By.
enum MainGroup: String, CaseIterable, Identifiable {
    case none, session, agent, folder

    var id: Self { self }
    var title: String { self == .none ? "None" : rawValue.capitalized }
}

/// The list's search: free words match the title, notes, prompt, session id, folder, agent and the setting session's name,
/// subject, id and folder; `session:<id>` and
/// `folder:<path>` (quoted when it has spaces) narrow to one session or folder, as the section headers' menu fills them in.
enum ReminderSearch {
    private static let token = try! NSRegularExpression(pattern: #"\b(session|folder):("[^"]*"|\S+)"#)

    static func matches(_ r: Reminder, query: String) -> Bool {
        var words = query
        let range = NSRange(query.startIndex..., in: query)
        for match in token.matches(in: query, range: range).reversed() {
            let key = String(query[Range(match.range(at: 1), in: query)!])
            let value = String(query[Range(match.range(at: 2), in: query)!]).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            let found = key == "session"
                ? [r.sessionID, r.launchedSessionID, r.createdBy, r.originSessionID].contains { $0.map { !value.isEmpty && $0.hasPrefix(value) } ?? false }
                : !value.isEmpty && [r.cwd ?? "", r.folder, r.originCwd ?? "", r.originFolder].contains(value)
            guard found else { return false }
            words.removeSubrange(Range(match.range, in: words)!)
        }
        let haystack = [r.title, r.notes, r.prompt, r.sessionID ?? "", r.cwd ?? "", r.folder, r.action == .remind ? "" : r.agent.title,
                        r.sessionName ?? "", r.subject ?? "", r.originSessionID ?? "", r.originCwd ?? "", r.originFolder]
            .joined(separator: "\n")
        return words.split(separator: " ").allSatisfy { haystack.localizedCaseInsensitiveContains($0) }
    }

    /// The token that shows only this reminder's session (resume) or folder; nil for a remind-only one without a folder.
    static func token(for r: Reminder, group: MainGroup) -> (title: String, query: String)? {
        if group != .folder, let id = r.originSessionID ?? (r.action == .resume ? r.sessionID : nil) { return ("Show Only This Session", "session:\(id)") }
        guard !r.folder.isEmpty else { return nil }
        return ("Show Only This Folder", r.folder.contains(" ") ? "folder:\"\(r.folder)\"" : "folder:\(r.folder)")
    }
}

/// The main window's content (§7.3): sidebar of states, the list, the toolbar; the editor is a sheet on it.
struct MainView: View {
    @Bindable var store: Store
    @State private var filter: MainFilter?
    @State private var group: MainGroup
    @State private var search: String
    /// Renders only: cacheDisplay draws a selected sidebar row as a black block, so they show the sidebar unselected.
    private let sidebarHighlight: Bool

    /// `filter`/`group`/`search`: renders start from fixed values; the app from the last ones (`UserDefaults`).
    init(store: Store, filter: MainFilter? = nil, group: MainGroup? = nil, search: String = "", sidebarHighlight: Bool = true) {
        self.store = store
        self.sidebarHighlight = sidebarHighlight
        let d = UserDefaults.standard
        let saved = store.mode == .app ? d.string(forKey: DefaultsKey.mainFilter).flatMap(MainFilter.init(rawValue:)) : nil
        _filter = State(initialValue: filter ?? saved ?? (store.due.isEmpty ? .upcoming : .due))
        let savedGroup = store.mode == .app ? d.string(forKey: DefaultsKey.mainGroup).flatMap(MainGroup.init(rawValue:)) : nil
        _group = State(initialValue: group ?? savedGroup ?? MainGroup.none)
        _search = State(initialValue: search)
    }

    private var current: MainFilter { filter ?? .due }

    private var rows: [Reminder] {
        Reminder.sorted(store.reminders, now: store.now).filter {
            current.includes($0, now: store.now) && (search.isEmpty || ReminderSearch.matches($0, query: search))
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: sidebarHighlight ? $filter : .constant(nil)) {
                Section { ForEach([MainFilter.due, .upcoming, .snoozed]) { sidebarRow($0) } }
                Section { ForEach([MainFilter.done, .dismissed, .expired]) { sidebarRow($0) } }
                Section { sidebarRow(.all) }
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 180, max: 260)
        } detail: {
            content
                .disabled(store.fileProblem != nil)
                .safeAreaInset(edge: .top, spacing: 0) { FileProblemBanner(store: store) }
        }
        .navigationTitle(current.title)
        .searchable(text: $search, placement: .toolbar, prompt: "Search")
        .toolbar {
            ToolbarItemGroup {
                Button("New Reminder", systemImage: "plus") { ReminderEditor.show(store: store, id: nil) }
                    .help("New Reminder")
                    .disabled(store.fileProblem != nil)
                Menu {
                    Picker("Group By", selection: $group) {
                        ForEach(MainGroup.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("Group By", systemImage: "rectangle.3.group")
                }
                .help("Group By: none, session, agent or folder")
            }
        }
        .sheet(item: $store.editing) { ReminderEditorView(store: store, request: $0) }
        .onChange(of: filter) {
            prune()
            if store.mode == .app { UserDefaults.standard.set(current.rawValue, forKey: DefaultsKey.mainFilter) }
        }
        .onChange(of: group) { if store.mode == .app { UserDefaults.standard.set(group.rawValue, forKey: DefaultsKey.mainGroup) } }
        .onChange(of: search) { prune() }
        .onChange(of: store.reveals, initial: true) { showRevealed() }
        .frame(minWidth: 640, minHeight: 400)
    }

    private func sidebarRow(_ f: MainFilter) -> some View {
        Label(f.title, systemImage: f.symbol)
            .badge(store.reminders.filter { f.includes($0, now: store.now) }.count)
            .tag(f)
    }

    @ViewBuilder private var content: some View {
        let rows = rows
        if rows.isEmpty {
            empty
        } else {
            ScrollViewReader { proxy in
                List(selection: $store.selection) {
                    ForEach(sections(rows), id: \.title) { section in
                        if group == .none {
                            ForEach(section.items) { row($0) }
                        } else {
                            Section {
                                ForEach(section.items) { row($0) }
                            } header: {
                                Text(verbatim: section.title).contextMenu {
                                    if let token = section.items.first.flatMap({ ReminderSearch.token(for: $0, group: group) }) {
                                        Button(token.title) { search = token.query }
                                    }
                                }
                            }
                        }
                    }
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    ReminderMenuItems(store: store, ids: ids)
                } primaryAction: { ids in
                    if ids.count == 1, let id = ids.first { ReminderEditor.show(store: store, id: id) }
                }
                .onDeleteCommand { store.delete(store.selection) }  // ⌫, with Undo (UND-1)
                .onChange(of: store.reveals) { if let id = store.revealed { proxy.scrollTo(id) } }
                .onAppear { if let id = store.selection.first { proxy.scrollTo(id) } }
            }
        }
    }

    private func row(_ r: Reminder) -> some View {
        ReminderRow(reminder: r, now: store.now, showState: current == .all).tag(r.id).id(r.id)
    }

    /// Sections in list order; one untitled section when not grouped.
    private func sections(_ rows: [Reminder]) -> [(title: String, items: [Reminder])] {
        var order: [String] = [], items: [String: [Reminder]] = [:]
        for r in rows {
            let key = sectionTitle(r)
            if items[key] == nil { order.append(key) }
            items[key, default: []].append(r)
        }
        return order.map { ($0, items[$0] ?? []) }
    }

    private func sectionTitle(_ r: Reminder) -> String {
        // By session: the setting session's name, else its id; reminders from before names group by what they run.
        if group == .session, let name = r.sessionName { return name }
        if group == .session, let id = r.originSessionID { return "\((r.originAgent ?? r.agent).title) \(id.prefix(8))…" }
        return switch group {
        case .none: ""
        case .session:
            switch r.action {
            case .resume: "\(r.agent.title) \((r.sessionID ?? "").prefix(8))…" + (r.folder.isEmpty ? "" : " — \(r.folder)")
            case .new: "New \(r.agent.title) session" + (r.folder.isEmpty ? "" : " — \(r.folder)")
            case .remind: "No session"
            case .command: "Commands" + (r.folder.isEmpty ? "" : " — \(r.folder)")
            }
        case .agent: r.action == .remind || r.action == .command ? "No agent" : r.agent.title
        case .folder: r.folder.isEmpty ? "No folder" : r.folder
        }
    }

    @ViewBuilder private var empty: some View {
        if !search.isEmpty {
            ContentUnavailableView.search(text: search)
        } else {
            switch current {
            case .due:
                ContentUnavailableView("Nothing is due", systemImage: "bell",
                                       description: Text("A reminder shows here when its time comes."))
            case .snoozed:
                ContentUnavailableView("Nothing is snoozed", systemImage: "moon.zzz",
                                       description: Text("Snoozed reminders wait here until their new time."))
            case .expired:
                ContentUnavailableView("Nothing has expired", systemImage: current.symbol,
                                       description: Text("A reminder that was too late for its own rules expires here, without a pop-up."))
            case .done, .dismissed:
                ContentUnavailableView("No \(current.title.lowercased()) reminders", systemImage: current.symbol,
                                       description: Text("\(current.title) reminders are kept here for 30 days."))
            case .upcoming, .all:
                ContentUnavailableView {
                    Label("No reminders yet", systemImage: "clock.arrow.circlepath")
                } description: {
                    Text("Your agents add them with `agent-reminders add`, or add one yourself.")
                } actions: {
                    Button("New Reminder") { ReminderEditor.show(store: store, id: nil) }
                    Button("Set Up Agents…") { SettingsWindow.shared.show(tab: "Agents") }
                }
            }
        }
    }

    /// The selection stays on rows you can see, so the Reminder menu never acts on hidden ones.
    private func prune() {
        let visible = Set(rows.map(\.id))
        if !store.selection.isSubset(of: visible) { store.selection.formIntersection(visible) }
    }

    /// `store.reveal`: the sidebar switches to a row that lists the reminder and the search clears when it hides it.
    private func showRevealed() {
        guard let id = store.revealed, let r = store.reminder(id) else { return }
        if !current.includes(r, now: store.now) { filter = MainFilter(rawValue: r.state(now: store.now).rawValue) ?? .all }
        if !search.isEmpty, !ReminderSearch.matches(r, query: search) { search = "" }
        store.selection = [id]
    }
}

/// One list row (§7.3): title, the state when the sidebar is All, the date; then what it runs, the setting session's name
/// (or who set it) and its folder's name (the full folder in the tooltip and to VoiceOver).
struct ReminderRow: View {
    let reminder: Reminder
    let now: Date
    let showState: Bool

    var body: some View {
        let r = reminder, state = r.state(now: now)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(verbatim: r.title).font(.body.weight(state == .due ? .semibold : .regular)).lineLimit(1)
                if showState {
                    Chip(text: MainFilter(rawValue: state.rawValue)?.title ?? "", symbol: MainFilter(rawValue: state.rawValue)?.symbol ?? "",
                         tint: state == .due ? Theme.accent : Theme.neutral)
                }
                if let phase = r.agentPhase, phase != .started {
                    // "Automation ran" until the agent marks it; then what it marked.
                    Chip(text: phase == .ran ? "Automation ran" : phase == .seen ? "Agent on it" : "Agent done",
                         symbol: phase == .ran ? "bolt.circle" : phase == .seen ? "eye" : "checkmark.circle", tint: phase == .ran ? Theme.accent : Theme.neutral)
                        .help(r.agentLine ?? "")
                }
                Spacer(minLength: 8)
                Text(Remind.label(r.status == .scheduled ? r.fireAt : r.closedAt ?? r.fireAt, now: now))
                    .foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize()
            }
            HStack(spacing: 4) {
                Image(systemName: r.actionSymbol).accessibilityHidden(true)
                Text(verbatim: actionText)
                Text(verbatim: "· " + (r.sessionName ?? (r.createdBy == "user" ? "by you" : "by agent")))
                if !r.originFolder.isEmpty {
                    Text(verbatim: "· \((r.originFolder as NSString).lastPathComponent)")
                        .help(r.originFolder)
                        .accessibilityLabel("· in \(r.originFolder)")
                }
                if r.closeWhenDone {
                    Text("·")
                    Label("closes when done", systemImage: "checkmark.circle")
                }
                if r.auto {
                    Text("·")
                    Label("Automatic", systemImage: "bolt.fill")
                }
                if let series = r.repeating {
                    Text("·")
                    Label(series.title.prefix(1).uppercased() + series.title.dropFirst(), systemImage: "repeat")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(.vertical, 2)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }  // a trailing Label would pull the separator under itself
        .accessibilityElement(children: .combine)
    }

    private var actionText: String {
        switch reminder.action {
        case .resume: "Resume \(reminder.agent.title) \((reminder.sessionID ?? "").prefix(4))…"
        case .new: "New \(reminder.agent.title) session"
        case .remind: "Reminder only"
        case .command: "Run a command"
        }
    }
}
