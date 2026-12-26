import AppKit
import AgentRemindersCore
import PadinaDesignSystem
import SwiftUI

/// The editor sheet (§7.4) on the main window: `id` nil = New Reminder; else Edit (Snooze › Custom… too), read-only for a
/// closed one. From the panel or the status menu the main window opens first.
enum ReminderEditor {
    @MainActor static func show(store: Store, id: String?) {
        MainWindow.shared.show(select: id)
        store.editing = EditorRequest(reminderID: id)
    }
}

extension Remind.Option {
    /// The editor's quick buttons say when, not how long ("In 1 Hour").
    var quickTitle: String { self == .hour1 ? "In 1 Hour" : self == .tomorrow ? "Tomorrow 9:00" : title }
}

/// Add, edit and read (§7.4). Validation is the CLI's (`Reminder.problems`), shown under each section.
struct ReminderEditorView: View {
    let store: Store
    let request: EditorRequest
    /// Folder checks expand `~` with it; renders pass a scratch home with the fixtures' folders.
    var home = NSHomeDirectory()
    /// The Recent… menu's sessions; renders pass none (never this Mac's transcripts).
    var recent: () -> [ClaudeSessions.Recent] = { ClaudeSessions.recent(env: ProcessInfo.processInfo.environment) }

    @Environment(\.dismiss) private var dismiss
    @State private var draft: Reminder
    /// The draft as it opened: Run Now is off while the draft differs (it launches the saved reminder).
    @State private var opened: Reminder
    @State private var refusal: String?
    @State private var recents: [ClaudeSessions.Recent] = []

    init(store: Store, request: EditorRequest, home: String = NSHomeDirectory(),
         recent: @escaping () -> [ClaudeSessions.Recent] = { ClaudeSessions.recent(env: ProcessInfo.processInfo.environment) }) {
        self.store = store
        self.request = request
        self.home = home
        self.recent = recent
        let now = Date()
        var draft = request.reminderID.flatMap(store.reminder) ?? request.template
            ?? Reminder(id: "", title: "", dueAt: Remind.Option.tomorrow.date(from: now), createdAt: now, createdBy: "user")
        if request.template != nil, draft.dueAt <= now { draft.dueAt = Remind.Option.tomorrow.date(from: now) }  // Duplicate
        if draft.cwd != nil { draft.cwd = (draft.cwd! as NSString).abbreviatingWithTildeInPath }
        _draft = State(initialValue: draft)
        _opened = State(initialValue: draft)
    }

    /// The saved reminder this edits; nil for New Reminder and Duplicate.
    private var original: Reminder? { request.reminderID.flatMap(store.reminder) }
    private var readOnly: Bool { original.map { $0.status != .scheduled } ?? false }

    /// The CLI's checks; a kept past due time is fine (an overdue one stays editable), a changed one must be ahead.
    private var problems: [(field: Reminder.Field, message: String)] {
        var r = draft
        if r.action == .remind, !hasCommandRule { r.cwd = nil }
        let timeChanged = original.map { $0.dueAt != draft.dueAt } ?? true
        return r.problems(now: timeChanged ? Date() : nil, home: home)
    }

    var body: some View {
        PDSheet(heading, icon: PDIcon(original.map { Look.symbol($0, $0.state(now: store.now)) } ?? "plus"), role: original.map { Look.role($0.state(now: store.now)) } ?? .news) {
            Form {
                Group { editable }.disabled(readOnly)
                if let original, [original.sessionName, original.subject, original.originSessionID, original.originCwd].contains(where: { $0 != nil }) {
                    fromSession(original)
                }
                if let original { info(original) }
            }
            .formStyle(.grouped).scrollContentBackground(.hidden)
            .contentMargins(.top, 0, for: .scrollContent)
            .overlay(alignment: .bottom) { Rectangle().fill(Look.theme.stroke).frame(height: 1) }
            .padding(.horizontal, -20)  // the form has the sheet's margin already
        } buttons: {
            buttons.layoutPriority(1)
        }
        .frame(width: 480)
        .frame(minHeight: 420, idealHeight: 680)
        .windowLook()
        .onAppear { if !readOnly { recents = recent() } }
    }

    private var heading: String { original == nil ? "New Reminder" : readOnly ? "Reminder" : "Edit Reminder" }

    @ViewBuilder private var editable: some View {
        Section {
            TextField("Title", text: $draft.title, prompt: Text("Check the deploy on staging"))
            TextField("Notes", text: $draft.notes, axis: .vertical).lineLimit(3...3)
        } header: { Text("Reminder") } footer: { problemFooter([.title, .notes]) }
        Section {
            DatePicker("Due", selection: $draft.dueAt, displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.stepperField)
            HStack {
                ForEach(Remind.Option.quick, id: \.self) { option in
                    Button(option.quickTitle) { draft.dueAt = option.date(from: Date()) }.controlSize(.small)
                }
            }
        } header: { Text("When") } footer: { problemFooter([.when]) }
        Section("Action") {
            Picker("Action", selection: $draft.action) {
                Text("Just remind me").tag(ReminderAction.remind)
                Text("Resume a session").tag(ReminderAction.resume)
                Text("Start a new session").tag(ReminderAction.new)
                Text("Run a command").tag(ReminderAction.command)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
        }
        if draft.action == .resume || draft.action == .new {
            sessionSection
            promptSection
        }
        if draft.action == .command { commandSection }
        if draft.action != .remind { autoSection }
        phoneSection
        lateSection
    }

    private var hasCommandRule: Bool { draft.lateRules.contains { $0.then == .command } }

    private var folderRow: some View {
        HStack {
            TextField("Folder", text: Binding(get: { draft.cwd ?? "" }, set: { draft.cwd = $0.isEmpty ? nil : $0 }), prompt: Text("~/Code/app"))
            Button("Choose…", action: chooseFolder)
        }
    }

    private var commandSection: some View {
        Section {
            TextEditor(text: $draft.command).scrollContentBackground(.hidden)
                .font(.body.monospaced()).fontDesign(.monospaced)
                .frame(height: 5 * 16).padding(4).background(Look.theme.window, in: RoundedRectangle(cornerRadius: PDRadius.quote))
                .accessibilityLabel("Command")
            folderRow
        } header: {
            Text("Command")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                problemFooter([.command, .folder])
                Text("Runs in zsh as a login shell in this folder, without the agent's variables. Stopped after 10 minutes; its output is kept for 7 days.")
                    .formFooter()
            }
        }
    }

    private var autoSection: some View {
        Section {
            Toggle(isOn: $draft.auto) { Label("Run automatically", systemImage: "bolt.fill") }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                problemFooter([.auto])
                Text(store.allowsAutomaticRuns
                     ? "When it is due, Agent Reminders runs it without asking and shows that it ran."
                     : "When it is due, Agent Reminders runs it without asking, once you turn on Settings › Agents › Allow automatic runs. Until then it shows a pop-up.")
                    .formFooter()
            }
        }
    }

    /// Off until set (`push` nil = off): only reminders set to send go to the phone.
    private var phoneSection: some View {
        let phone = store.phoneSettings
        return Section {
            Toggle(isOn: Binding(get: { draft.push ?? false }, set: { draft.push = $0 })) { Label("Send to phone", systemImage: "iphone") }
        } footer: {
            Text(!phone.phoneReady ? "Nothing goes to the phone until you add a topic in Settings › Phone."
                 : "The phone gets the title, the kind of action, the folder's name and how late — never the prompt or the command.")
                .formFooter()
        }
    }

    private var lateSection: some View {
        Section {
            ForEach(Array(draft.lateRules.indices), id: \.self) { lateRow($0) }
            Button("Add Rule", systemImage: "plus") {
                let after = min((draft.lateRules.map(\.after).max() ?? 0) + (draft.lateRules.isEmpty ? 3600 : 86_400), When.maxDuration)
                draft.lateRules.append(LateRule(after: after, then: .remind))
            }
            .disabled(draft.lateRules.count >= Reminder.maxLateRules)
            if draft.action == .remind, hasCommandRule { folderRow }
        } header: {
            Text("If it runs late")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                problemFooter([.late] + (draft.action == .remind ? [.folder] : []))
                Text("Missed while the Mac slept or Agent Reminders was closed, it comes as soon as Agent Reminders can. A rule changes what happens when it is at least that late; the longest one that fits wins.")
                    .formFooter()
            }
        }
    }

    private func lateRow(_ i: Int) -> some View {
        let rule = Binding(get: { draft.lateRules.indices.contains(i) ? draft.lateRules[i] : LateRule(after: 3600, then: .remind) },
                           set: { if draft.lateRules.indices.contains(i) { draft.lateRules[i] = $0 } })
        let unit = LateUnit.of(rule.wrappedValue.after)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("After")
                TextField("Amount", value: Binding(get: { Int(rule.wrappedValue.after / unit.seconds) },
                                                   set: { rule.wrappedValue.after = TimeInterval(max(1, $0)) * unit.seconds }), format: .number)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)  // a grouped form draws it bare: "1" then a wide empty gap
                    .multilineTextAlignment(.trailing)
                    .frame(width: 44)
                Picker("Unit", selection: Binding(get: { unit }, set: { rule.wrappedValue.after = (rule.wrappedValue.after / unit.seconds).rounded() * $0.seconds })) {
                    ForEach(LateUnit.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Picker("Then", selection: rule.then) {
                    Text("Run as planned").tag(LateRule.Then.run)
                    Text("Remind only").tag(LateRule.Then.remind)
                    Text("Use another prompt").tag(LateRule.Then.prompt)
                    Text("Run another command").tag(LateRule.Then.command)
                    Text("Expire it").tag(LateRule.Then.expire)
                }
                .labelsHidden()
                Button { if draft.lateRules.indices.contains(i) { draft.lateRules.remove(at: i) } } label: {
                    Label("Remove Rule", systemImage: "minus.circle")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Remove this rule")
            }
            if rule.wrappedValue.then == .prompt || rule.wrappedValue.then == .command {
                TextField(rule.wrappedValue.then == .prompt ? "Prompt instead" : "Command instead", text: rule.text, axis: .vertical)
                    .lineLimit(1...4)
                    .font(.body.monospaced()).fontDesign(.monospaced)
            }
        }
    }

    private var sessionSection: some View {
        Section {
            Picker("Agent", selection: $draft.agent) {
                Text("Claude Code").tag(AgentKind.claude)
                Text("Codex").tag(AgentKind.codex)
            }
            if draft.action == .resume {
                TextField(text: Binding(get: { draft.sessionID ?? "" }, set: { draft.sessionID = $0.isEmpty ? nil : $0 }),
                          prompt: Text("0f3c2a1e-…")) { Text("Session ID").font(.body).fontDesign(.rounded) }
                    .font(.callout.monospaced()).fontDesign(.monospaced)
                if draft.agent == .claude {
                    LabeledContent("Recent sessions") {
                        Menu("Recent…") {
                            ForEach(recents, id: \.sessionID) { session in
                                Button(recentTitle(session)) {
                                    draft.sessionID = session.sessionID
                                    if let cwd = session.cwd { draft.cwd = (cwd as NSString).abbreviatingWithTildeInPath }
                                }
                            }
                        }
                        .disabled(recents.isEmpty)
                        .fixedSize()
                    }
                }
            }
            folderRow
        } header: { Text("Session") } footer: { problemFooter([.session, .folder]) }
    }

    private var promptSection: some View {
        Section {
            TextEditor(text: $draft.prompt).scrollContentBackground(.hidden)
                .font(.body.monospaced()).fontDesign(.monospaced)
                .frame(height: 8 * 16).padding(4).background(Look.theme.window, in: RoundedRectangle(cornerRadius: PDRadius.quote))
                .accessibilityLabel("Prompt")
            Toggle("Close the session when done", isOn: $draft.closeWhenDone)
        } header: {
            Text("Prompt")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                problemFooter([.prompt])
                Text("Write it for a session that remembers nothing about today. Close when done ends the session in Ghostex; elsewhere the agent stops and you close the window.")
                    .formFooter()
            }
        }
    }

    /// The session that set it (`agent-reminders add`): read-only; the CLI's `edit` changes the name and the subject.
    private func fromSession(_ r: Reminder) -> some View {
        Section("From session") {
            if let name = r.sessionName { LabeledContent("Name") { Text(verbatim: name).textSelection(.enabled) } }
            if let subject = r.subject { LabeledContent("Subject") { Text(verbatim: subject).textSelection(.enabled) } }
            if let id = r.originSessionID {
                LabeledContent("Session ID") {
                    HStack {
                        Text(verbatim: id).font(.body.monospaced()).fontDesign(.monospaced).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                        Button("Copy Session ID", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(id, forType: .string)
                        }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help("Copy Session ID")
                    }
                }
            }
            if let folder = r.originCwd {
                LabeledContent("Folder") {
                    HStack {
                        Text(verbatim: (folder as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).help(folder)
                        // Reveals, never opens: the path comes from the file.
                        Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)]) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Show in Finder")
                    }
                }
            }
            if let agent = r.originAgent { LabeledContent("Agent") { Text(verbatim: agent.title) } }
        }
    }

    private func info(_ r: Reminder) -> some View {
        Section("Info") {
            LabeledContent("ID") { Text(verbatim: r.id).font(.body.monospaced()).fontDesign(.monospaced).textSelection(.enabled) }
            LabeledContent("Created") { Text(verbatim: "\(who(r.createdBy)), \(Remind.label(r.createdAt, now: store.now))") }
            LabeledContent("State") { Text(MainFilter(rawValue: r.state(now: store.now).rawValue)?.title ?? "") }
            if let snoozed = r.snoozedUntil { LabeledContent("Snoozed until") { Text(Remind.label(snoozed, now: store.now)) } }
            if let closed = r.closedAt { LabeledContent("Closed") { Text(verbatim: "\(who(r.closedBy)), \(Remind.label(closed, now: store.now))") } }
            if let line = r.agentLine { LabeledContent("After launch") { Text(verbatim: line).textSelection(.enabled) } }
            if let launched = r.launchedSessionID { LabeledContent("Launched session") { Text(verbatim: launched).font(.body.monospaced()).fontDesign(.monospaced).textSelection(.enabled) } }
            if let ran = r.lastRunAt {
                LabeledContent("Last run") {
                    HStack {
                        Text(verbatim: "exit status \(r.exitStatus.map(String.init) ?? "unknown"), \(Remind.label(ran, now: store.now))")
                        if let log = store.outputLog(r) { Button("Show Output") { NSWorkspace.shared.open(log) } }
                    }
                }
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        HStack {
            if let original, original.status == .scheduled, original.action != .remind {
                // Open until the launch returns: a failure shows here, where the user is (a not-due reminder has no panel).
                Button(original.state(now: store.now) == .due ? original.primaryTitle : "Run Now") {
                    refusal = nil
                    let id = original.id
                    Task {
                        let error = if let launch = store.run(id) { await launch.value } else { store.failures[id]?.message }
                        if let error { refusal = error } else { dismiss() }
                    }
                }
                .disabled(draft != opened || store.launching.contains(original.id) || store.fileProblem != nil)
                .pdButton(tip: draft != opened ? "Save or undo your changes first" : original.context)
            }
            if let refusal = refusal ?? store.fileProblem { Text(verbatim: refusal).font(PDType.meta).foregroundStyle(Look.theme.tone(.fix).ink).lineLimit(5) }
            Spacer()
            if readOnly, let original {
                Button("Duplicate…") { store.editing = EditorRequest(template: original) }.pdButton(tip: "Make a new reminder like this one").disabled(store.fileProblem != nil)
                Button("Reopen") { store.reopen([original.id]) }.pdButton(tip: "Bring it back to the list").disabled(store.fileProblem != nil)
                Button("Close") { dismiss() }.keyboardShortcut(.defaultAction).pdButton(.filled, tip: "Close this (↩)")
            } else {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).pdButton(tip: "Close without saving (Esc)")
                Button("Save", action: save).keyboardShortcut(.defaultAction).pdButton(.filled, tip: "Save (↩)").disabled(!problems.isEmpty || store.fileProblem != nil)
            }
        }
    }

    @ViewBuilder private func problemFooter(_ fields: [Reminder.Field]) -> some View {
        let messages = problems.filter { fields.contains($0.field) }.map(\.message)
        if !messages.isEmpty, !readOnly {
            Label(messages.joined(separator: ". "), systemImage: "exclamationmark.circle").foregroundStyle(Look.theme.tone(.fix).ink).formFooter()
        }
    }

    private func who(_ by: String) -> String {
        switch by {
        case "user": "you"
        case "launch": "the launch"
        case "rule": "a late rule"
        case "cli": "the agent-reminders command"
        default: "agent \(by.prefix(8))…"
        }
    }

    private func recentTitle(_ s: ClaudeSessions.Recent) -> String {
        let folder = s.cwd.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "?"
        let ago = When.firesIn(s.modifiedAt, now: Date())
        return "\(s.title ?? String(s.sessionID.prefix(8))) — \(folder) — \(ago) ago"
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { draft.cwd = (url.path as NSString).abbreviatingWithTildeInPath }
    }

    /// Cleaned like the CLI's input; the folder saved absolute. Only the editable fields reach an existing reminder.
    private func save() {
        var r = draft
        r.title = Reminder.cleanTitle(r.title)
        r.notes = Reminder.cleanNotes(r.notes)
        switch r.action {
        case .remind: (r.sessionID, r.cwd, r.prompt, r.closeWhenDone, r.auto, r.command) = (nil, hasCommandRule ? r.cwd : nil, "", false, false, "")
        case .new: (r.sessionID, r.command) = (nil, "")
        case .resume: r.command = ""
        case .command: (r.sessionID, r.prompt, r.closeWhenDone) = (nil, "", false)
        }
        r.lateRules = r.lateRules.map { LateRule(after: $0.after, then: $0.then, text: $0.text) }.sorted { $0.after < $1.after }
        if let cwd = r.cwd { r.cwd = (try? LaunchPlanner.directory(cwd, home: home)) ?? cwd }
        // The recorded config folder belongs to the session it was recorded for (Edit and Duplicate alike).
        if (r.action, r.agent, r.sessionID) != (opened.action, opened.agent, opened.sessionID) { r.configDir = nil }
        if let original {
            var edited = original
            (edited.title, edited.notes, edited.dueAt, edited.action, edited.agent) = (r.title, r.notes, r.dueAt, r.action, r.agent)
            (edited.sessionID, edited.cwd, edited.prompt, edited.closeWhenDone) = (r.sessionID, r.cwd, r.prompt, r.closeWhenDone)
            edited.configDir = r.configDir
            (edited.command, edited.auto, edited.lateRules, edited.push) = (r.command, r.auto, r.lateRules, r.push)
            refusal = store.save(edited)
        } else {
            refusal = store.add(r) == nil ? "There are \(Reminder.maxScheduled) scheduled reminders already; close some first." : nil
        }
        if refusal == nil { dismiss() }
    }
}

/// The editor's late-rule units.
enum LateUnit: CaseIterable {
    case minutes, hours, days

    var seconds: TimeInterval { self == .minutes ? 60 : self == .hours ? 3600 : 86_400 }
    var title: String { self == .minutes ? "minutes" : self == .hours ? "hours" : "days" }

    /// The largest unit the time is a whole number of.
    static func of(_ seconds: TimeInterval) -> LateUnit {
        seconds.truncatingRemainder(dividingBy: 86_400) == 0 ? .days : seconds.truncatingRemainder(dividingBy: 3600) == 0 ? .hours : .minutes
    }
}
