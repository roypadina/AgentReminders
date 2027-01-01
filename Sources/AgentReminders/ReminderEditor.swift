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
    /// The saved reminder it opened on. An agent can change it meanwhile: Save merges, Run Now refuses.
    @State private var record: Reminder?
    /// Run Now waits for its launch: nothing can be typed that its success would throw away.
    @State private var running = false
    @State private var refusal: String?
    /// A new reminder is not wrong before anything is typed: a field's problem shows once it was changed, or after Save.
    @State private var touched: Set<Reminder.Field> = []
    @State private var triedSave = false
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
        _record = State(initialValue: request.reminderID.flatMap(store.reminder))
    }

    /// The saved reminder this edits; nil for New Reminder and Duplicate.
    private var original: Reminder? { request.reminderID.flatMap(store.reminder) }
    private var readOnly: Bool { original.map { $0.status != .scheduled } ?? false }

    /// The CLI's checks; a kept past due time is fine (an overdue one stays editable), a changed one must be ahead.
    private var problems: [(field: Reminder.Field, message: String)] {
        var r = draft
        if r.action == .remind, !hasCommandRule { r.cwd = nil }
        let timeChanged = original == nil || draft.dueAt != opened.dueAt
        return r.problems(now: timeChanged ? Date() : nil, home: home)
    }

    private var visibleProblems: [(field: Reminder.Field, message: String)] {
        let isBlank = request.reminderID == nil && request.template == nil
        return Self.visible(problems, touched: isBlank && !triedSave ? touched : nil)
    }

    /// `touched` nil = all of them.
    static func visible(_ problems: [(field: Reminder.Field, message: String)], touched: Set<Reminder.Field>?) -> [(field: Reminder.Field, message: String)] {
        problems.filter { touched?.contains($0.field) ?? true }
    }

    static func changedFields(_ a: Reminder, _ b: Reminder) -> Set<Reminder.Field> {
        let same: [(Reminder.Field, Bool)] = [
            (.title, a.title == b.title), (.notes, a.notes == b.notes), (.when, a.dueAt == b.dueAt), (.session, a.sessionID == b.sessionID),
            (.folder, a.cwd == b.cwd), (.prompt, a.prompt == b.prompt), (.command, a.command == b.command), (.auto, a.auto == b.auto),
            (.late, a.lateRules == b.lateRules),
        ]
        return Set(same.filter { !$0.1 }.map(\.0))
    }

    var body: some View {
        PDSheet(heading, icon: PDIcon(original.map { Look.symbol($0, $0.state(now: store.now)) } ?? "plus"), role: original.map { Look.role($0.state(now: store.now)) } ?? .news) {
            PDPane {
                Group { editable }.disabled(readOnly || running)
                if let original, [original.sessionName, original.subject, original.originSessionID, original.originCwd].contains(where: { $0 != nil }) {
                    fromSession(original)
                }
                if let original { info(original) }
            }
            .overlay(alignment: .bottom) { Rectangle().fill(Look.theme.stroke).frame(height: 1) }
            .padding(.horizontal, -20)  // the pane has the sheet's margin already
        } buttons: {
            buttons.layoutPriority(1)
        }
        .frame(width: 480)
        .frame(minHeight: 420, idealHeight: 680)
        .windowLook()
        .onAppear { if !readOnly { recents = recent() } }
        .onChange(of: draft != opened) { store.hasUnsavedEditor = $1 }
        .onChange(of: draft) { touched.formUnion(Self.changedFields($0, $1)) }
        .onDisappear { store.hasUnsavedEditor = false }
    }

    private var heading: String { original == nil ? "New Reminder" : readOnly ? "Reminder" : "Edit Reminder" }

    @ViewBuilder private var editable: some View {
        PDGroup("Reminder") {
            textLine("Title", $draft.title, example: "Check the deploy on staging")
            PDLine("Notes") {
                TextField("Notes", text: $draft.notes, prompt: Text(verbatim: ""), axis: .vertical).labelsHidden().lineLimit(3, reservesSpace: true).pdField(width: Self.fieldWidth, height: 64)
            }
            problemLines([.title, .notes])
        }
        PDGroup("When") {
            PDLine("Due") {
                DatePicker("Due", selection: $draft.dueAt, displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.stepperField).labelsHidden()
            }
            PDBlock {
                HStack {
                    ForEach(Remind.Option.quick, id: \.self) { option in
                        Button(option.quickTitle) { draft.dueAt = option.date(from: Date()) }.pdButton(small: true, tip: "Set the due time")
                    }
                }
            }
            problemLines([.when])
        }
        PDGroup("Action") {
            PDBlock {
                Picker("Action", selection: $draft.action) {
                    Text("Just remind me").tag(ReminderAction.remind)
                    Text("Resume a session").tag(ReminderAction.resume)
                    Text("Start a new session").tag(ReminderAction.new)
                    Text("Run a command").tag(ReminderAction.command)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }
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

    private static let fieldWidth: CGFloat = 306

    private func textLine(_ title: String, _ text: Binding<String>, example: String, mono: Bool = false) -> some View {
        PDLine(title) {
            TextField(title, text: text, prompt: Look.theme.example(example))
                .labelsHidden().fontDesign(mono ? .monospaced : .rounded).pdField(width: Self.fieldWidth)
        }
    }

    /// A command or a prompt, on a few lines.
    private func textArea(_ title: String, _ text: Binding<String>, lines: Int) -> some View {
        PDBlock {
            TextEditor(text: text).fontDesign(.monospaced).pdField(height: CGFloat(lines) * 16 + 12)
                .accessibilityLabel(title)
        }
    }

    private var hasCommandRule: Bool { draft.lateRules.contains { $0.then == .command } }

    private var folderRow: some View {
        PDLine("Folder") {
            HStack(spacing: PDSpace.gap) {
                TextField("Folder", text: Binding(get: { draft.cwd ?? "" }, set: { draft.cwd = $0.isEmpty ? nil : $0 }), prompt: Look.theme.example("~/Code/app"))
                    .labelsHidden().pdField(width: Self.fieldWidth - 90)
                Button("Choose…", action: chooseFolder).pdButton(small: true, tip: "Pick the folder")
            }
        }
    }

    private var commandSection: some View {
        PDGroup("Command", caption: "Runs in zsh as a login shell in this folder, without the agent's variables. Stopped after 10 minutes; its output is kept for 7 days.") {
            textArea("Command", $draft.command, lines: 5)
            folderRow
            problemLines([.command, .folder])
        }
    }

    private var autoSection: some View {
        PDGroup(caption: store.allowsAutomaticRuns
                ? "When it is due, Agent Reminders runs it without asking and shows that it ran."
                : "When it is due, Agent Reminders runs it without asking, once you turn on Settings › Agents › Allow automatic runs. Until then it shows a pop-up.") {
            switchLine("Run automatically", symbol: "bolt.fill", isOn: $draft.auto)
            problemLines([.auto])
        }
    }

    /// Off until set (`push` nil = off): only reminders set to send go to the phone.
    private var phoneSection: some View {
        PDGroup(caption: !store.phoneSettings.phoneReady ? "Nothing goes to the phone until you add a topic in Settings › Phone."
                : "The phone gets the title, the kind of action, the folder's name and how late — never the prompt or the command.") {
            switchLine("Send to phone", symbol: "iphone", isOn: Binding(get: { draft.push ?? false }, set: { draft.push = $0 }))
        }
    }

    private func switchLine(_ title: String, symbol: String = "", isOn: Binding<Bool>) -> some View {
        PDLine(title, symbol: symbol.isEmpty ? nil : symbol) {
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.mini)
        }
    }

    private var lateSection: some View {
        PDGroup("If it runs late", caption: "Missed while the Mac slept or Agent Reminders was closed, it comes as soon as Agent Reminders can. A rule changes what happens when it is at least that late; the longest one that fits wins.") {
            ForEach(Array(draft.lateRules.indices), id: \.self) { lateRow($0) }
            PDBlock {
                Button("Add Rule", systemImage: "plus") {
                    let after = min((draft.lateRules.map(\.after).max() ?? 0) + (draft.lateRules.isEmpty ? 3600 : 86_400), When.maxDuration)
                    draft.lateRules.append(LateRule(after: after, then: .remind))
                }
                .pdButton(small: true, tip: "Add what happens when it is this late")
                .disabled(draft.lateRules.count >= Reminder.maxLateRules)
            }
            if draft.action == .remind, hasCommandRule { folderRow }
            problemLines([.late] + (draft.action == .remind ? [.folder] : []))
        }
    }

    private func lateRow(_ i: Int) -> some View {
        let rule = Binding(get: { draft.lateRules.indices.contains(i) ? draft.lateRules[i] : LateRule(after: 3600, then: .remind) },
                           set: { if draft.lateRules.indices.contains(i) { draft.lateRules[i] = $0 } })
        let unit = LateUnit.of(rule.wrappedValue.after)
        return PDBlock {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("After")
                    TextField("Amount", value: Binding(get: { Int(rule.wrappedValue.after / unit.seconds) },
                                                       set: { rule.wrappedValue.after = TimeInterval(max(1, $0)) * unit.seconds }), format: .number)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .pdField(width: 48)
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
                    let title = rule.wrappedValue.then == .prompt ? "Prompt instead" : "Command instead"
                    TextField(title, text: rule.text, prompt: Look.theme.example(title), axis: .vertical)
                        .labelsHidden().lineLimit(3, reservesSpace: true).fontDesign(.monospaced).pdField(height: 64)
                }
            }
        }
    }

    private var sessionSection: some View {
        PDGroup("Session") {
            PDPicker("Agent", selection: $draft.agent) {
                Text("Claude Code").tag(AgentKind.claude)
                Text("Codex").tag(AgentKind.codex)
            }
            if draft.action == .resume {
                textLine("Session ID", Binding(get: { draft.sessionID ?? "" }, set: { draft.sessionID = $0.isEmpty ? nil : $0 }), example: "0f3c2a1e-…", mono: true)
                if draft.agent == .claude {
                    PDLine("Recent sessions") {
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
            problemLines([.session, .folder])
        }
    }

    private var promptSection: some View {
        PDGroup("Prompt", caption: "Write it for a session that remembers nothing about today. Close when done ends the session in Ghostex; elsewhere the agent stops and you close the window.") {
            textArea("Prompt", $draft.prompt, lines: 8)
            switchLine("Close the session when done", isOn: $draft.closeWhenDone)
            problemLines([.prompt])
        }
    }

    /// The session that set it (`agent-reminders add`): read-only; the CLI's `edit` changes the name and the subject.
    private func fromSession(_ r: Reminder) -> some View {
        PDGroup("From session") {
            if let name = r.sessionName { PDLine("Name") { Text(verbatim: name).textSelection(.enabled) } }
            if let subject = r.subject { PDLine("Subject") { Text(verbatim: subject).textSelection(.enabled) } }
            if let id = r.originSessionID {
                PDLine("Session ID") {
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
                PDLine("Folder") {
                    HStack {
                        Text(verbatim: (folder as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).help(folder)
                        // Reveals, never opens: the path comes from the file.
                        Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)]) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Show in Finder")
                    }
                }
            }
            if let agent = r.originAgent { PDLine("Agent") { Text(verbatim: agent.title) } }
        }
    }

    private func info(_ r: Reminder) -> some View {
        PDGroup("Info") {
            PDLine("ID") { Text(verbatim: r.id).font(.body.monospaced()).fontDesign(.monospaced).textSelection(.enabled) }
            PDLine("Created") { Text(verbatim: "\(who(r.createdBy)), \(Remind.label(r.createdAt, now: store.now))") }
            PDLine("State") { Text(MainFilter(rawValue: r.state(now: store.now).rawValue)?.title ?? "") }
            if let snoozed = r.snoozedUntil { PDLine("Snoozed until") { Text(Remind.label(snoozed, now: store.now)) } }
            if let closed = r.closedAt { PDLine("Closed") { Text(verbatim: "\(who(r.closedBy)), \(Remind.label(closed, now: store.now))") } }
            if let line = r.agentLine { PDLine("After launch") { Text(verbatim: line).textSelection(.enabled) } }
            if let launched = r.launchedSessionID { PDLine("Launched session") { Text(verbatim: launched).font(.body.monospaced()).fontDesign(.monospaced).textSelection(.enabled) } }
            if let ran = r.lastRunAt {
                PDLine("Last run") {
                    HStack {
                        Text(verbatim: "exit status \(r.exitStatus.map(String.init) ?? "unknown"), \(Remind.label(ran, now: store.now))")
                        if let log = store.outputLog(r) { Button("Show Output") { NSWorkspace.shared.open(log) }.pdButton(small: true, tip: "Open the command's output") }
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
                    guard let record, store.isCurrent(record, runs: true) else { return refusal = Reminder.Draft.changedMeanwhile + "." }
                    running = true
                    let launch = store.run(id)  // at once: a later turn could run what came after the check
                    Task {
                        defer { running = false }
                        let error = if let launch { await launch.value } else {
                            store.failures[id]?.message ?? store.fileProblem ?? (store.file.isBusy ? Store.busyText : Reminder.Draft.changedMeanwhile + ".")
                        }
                        if let error { refusal = error } else { dismiss() }
                    }
                }
                .disabled(draft != opened || store.launching.contains(original.id) || store.isWaitingForItsTurn(original.id) || store.fileProblem != nil)
                .pdButton(tip: draft != opened ? "Save or undo your changes first" : original.context)
            }
            if let original {
                let copied = store.copiedForAgent == original.id && store.copyFeedback == .editor
                Button {
                    store.copyForAgent(original.id, feedback: .editor)
                } label: {
                    Label(Store.copyForAgentTitle, systemImage: "doc.on.doc")
                        .hidden()
                        .overlay { Label(copied ? "Copied" : Store.copyForAgentTitle, systemImage: copied ? "checkmark" : "doc.on.doc") }
                }
                .accessibilityLabel(copied ? "Copied" : Store.copyForAgentTitle)
                .pdButton(tip: Store.copyForAgentTip)
                .disabled(!store.canCopyForAgent(original.id))
            }
            if let refusal = refusal ?? store.fileProblem { Text(verbatim: refusal).font(PDType.meta).foregroundStyle(Look.theme.tone(.fix).ink).lineLimit(5) }
            Spacer()
            if readOnly, let original {
                Button("Duplicate…") { store.editing = EditorRequest(template: original) }.pdButton(tip: "Make a new reminder like this one").disabled(store.fileProblem != nil)
                Button("Reopen") {
                    store.reopen([original.id])
                    // What was typed before it was closed stays, with what it was typed on (Save merges).
                    guard draft == opened, let r = store.reminder(original.id), r.status == .scheduled else { return }
                    (record, draft) = (r, r)
                    draft.cwd = r.cwd.map { ($0 as NSString).abbreviatingWithTildeInPath }
                    opened = draft
                }.pdButton(tip: "Bring it back to the list").disabled(store.fileProblem != nil)
                Button("Close") { dismiss() }.keyboardShortcut(.defaultAction).pdButton(.filled, tip: "Close this (↩)")
            } else {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).pdButton(tip: "Close without saving (Esc)")
                Button("Save", action: save).keyboardShortcut(.defaultAction).pdButton(.filled, tip: "Save (↩)").disabled(!visibleProblems.isEmpty || running || store.fileProblem != nil)
            }
        }
    }

    @ViewBuilder private func problemLines(_ fields: [Reminder.Field]) -> some View {
        let messages = visibleProblems.filter { fields.contains($0.field) }.map(\.message)
        if !messages.isEmpty, !readOnly {
            PDBlock { PDProblem(messages.joined(separator: ". ")) }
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
        triedSave = true
        guard problems.isEmpty else { return }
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
        if let record {
            refusal = store.save(r, draft: Reminder.Draft(record: record, opened: opened, shown: draft))
        } else {
            refusal = store.add(r) != nil ? nil : store.file.isBusy ? Store.busyText : store.fileProblem ?? "There are \(Reminder.maxScheduled) scheduled reminders already; close some first."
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
