import AgentRemindersCore
import PadinaDesignSystem
import SwiftUI

/// What the design system (PadinaDesignSystem) is told about this app: its accent, whose turn a reminder is and how it looks in a list. Colours, type,
/// cards, buttons and notifications come from the package.
enum Look {
    /// The icon's fuchsia: deep in light, bright in dark.
    static let accent = PDAccent(light: 0x9E1A7C, dark: 0xFF8AD4)
    static let theme = PDTheme(accent: accent)

    /// Whose turn a reminder is: the user's once it is due, to fix when its launch failed.
    static func role(_ state: ReminderState, failed: Bool = false) -> PDRole {
        switch state {
        case .due: failed ? .fix : .turn
        case .upcoming, .snoozed: .waiting
        case .done: .done
        case .dismissed, .expired: .quiet
        }
    }

    static func symbol(_ r: Reminder, _ state: ReminderState) -> String { state == .snoozed ? "moon.zzz" : r.actionSymbol }

    static func failed(_ r: Reminder) -> PDPill { PDPill(r.action == .command ? "Run failed" : "Launch failed", symbol: "exclamationmark.triangle", role: .fix, shorter: ["Failed"]) }

    static func pill(_ state: ReminderState) -> PDPill {
        let filter = MainFilter(rawValue: state.rawValue) ?? .all
        return PDPill(filter.title, symbol: filter.symbol, role: role(state))
    }

    /// What the launched agent marked; "Automation ran" until it does.
    static func pill(_ phase: Reminder.AgentPhase) -> PDPill? {
        switch phase {
        case .started: nil
        case .ran: PDPill("Automation ran", symbol: "bolt.circle", role: .waiting)
        case .seen: PDPill("Agent on it", symbol: "eye", role: .waiting)
        case .done: PDPill("Agent done", symbol: "checkmark.circle", role: .done)
        }
    }
}

/// How everything open stands, for the panel's header.
struct Standing: Equatable {
    var failed = 0, due = 0, upcoming = 0

    @MainActor init(_ store: Store) {
        failed = store.due.filter { store.failures[$0.id] != nil }.count
        due = store.due.count - failed
        upcoming = store.upcoming.count
    }

    var sentence: String { PDSentence.needsYou(failed + due, of: failed + due + upcoming) }
    var counts: [PDCount] { [PDCount(.fix, failed, words: "failed"), PDCount(.turn, due, words: "due"), PDCount(.waiting, upcoming, words: "upcoming")] }
    var tip: String { counts.filter { $0.count > 0 }.map { "\($0.count) \($0.words)" }.joined(separator: " · ") }
}

extension Reminder {
    /// "Automatic", "Every day", "closes when done": the last words of a row's second line.
    var extras: String? {
        let series = repeating.map { $0.title.prefix(1).uppercased() + $0.title.dropFirst() }
        let words = [closeWhenDone ? "closes when done" : nil, auto ? "Automatic" : nil, series].compactMap { $0 }
        return words.isEmpty ? nil : words.joined(separator: " · ")
    }
}

extension View {
    /// The root of a window, a sheet or the panel: the accent, rounded type (it wins over a font's own design, so ids and commands say
    /// `.fontDesign(.monospaced)`) and the system's tooltips. `ink` off: a settings form keeps the system's text colours.
    func windowLook(ink: Bool = true) -> some View {
        fontDesign(.rounded).tint(Look.theme.accent)
            .foregroundStyle(ink ? AnyShapeStyle(Look.theme.ink) : AnyShapeStyle(.foreground))
            .environment(\.pdFloats, .system).environment(\.pdTheme, Look.theme)
    }

    /// The small explaining text under a setting.
    func formFooter() -> some View {
        font(PDType.meta).foregroundStyle(Look.theme.secondaryInk)
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}
