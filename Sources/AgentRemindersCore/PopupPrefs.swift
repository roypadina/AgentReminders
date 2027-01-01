import Foundation

/// Settings › Pop-ups › Show: which pop-ups appear, for every agent, with an override per agent (Claude, Codex).
/// Stored as one sparse map: "due", "ran", "marks" for every agent; "claude.ran" for one agent's override. Missing = on
/// (every agent) or no override.
public struct PopupPrefs: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        /// The full pop-up when a reminder comes due (needs a click).
        case due
        /// The full pop-up after an automatic run.
        case ran
        /// The small pop-up when the launched agent marks a reminder seen or done (or dismisses it).
        case marks

        public var title: String {
            switch self {
            case .due: "When a reminder comes due"
            case .ran: "After an automatic run"
            case .marks: "When an agent marks it seen or done"
            }
        }
    }

    /// How long a small pop-up stays (held longer while the pointer is over it).
    public static let markSeconds: TimeInterval = 5

    /// A mark waiting for a visible row stops being fresh after two minutes (also the file reader's freshness window).
    public static let undrawnMarkSeconds: TimeInterval = 120

    public var values: [String: Bool]

    public init(_ values: [String: Bool] = [:]) { self.values = values }

    /// Lenient: anything that is not a `[String: Bool]` entry is dropped.
    public init(raw: Any?) {
        values = ((raw as? [String: Any]) ?? [:]).compactMapValues { $0 as? Bool }
    }

    static func key(_ kind: Kind, _ agent: AgentKind?) -> String { agent.map { "\($0.rawValue).\(kind.rawValue)" } ?? kind.rawValue }

    /// Every agent's switch; on until turned off.
    public func all(_ kind: Kind) -> Bool { values[Self.key(kind, nil)] ?? true }

    /// One agent's override; nil = same as every agent.
    public func override(_ kind: Kind, _ agent: AgentKind) -> Bool? { values[Self.key(kind, agent)] }

    public mutating func set(_ kind: Kind, _ agent: AgentKind?, _ on: Bool?) {
        // Every agent's "on" is the default: not stored.
        values[Self.key(kind, agent)] = agent == nil && on == true ? nil : on
    }

    /// The agent a reminder belongs to: the one that set it, else the one a session action opens; nil = the user's own
    /// remind-only or command reminder (every agent's switch only).
    public static func agent(of r: Reminder) -> AgentKind? {
        r.originAgent ?? (r.action == .resume || r.action == .new ? r.agent : nil)
    }

    public func shows(_ kind: Kind, for r: Reminder) -> Bool {
        Self.agent(of: r).flatMap { override(kind, $0) } ?? all(kind)
    }

    /// A small pop-up shown at `shownAt` goes after `markSeconds`, never while the pointer is over it.
    public static func markExpired(shownAt: Date, now: Date, held: Bool) -> Bool {
        !held && now.timeIntervalSince(shownAt) >= markSeconds
    }
}
