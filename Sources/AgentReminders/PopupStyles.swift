import AppKit
import PadinaDesignSystem
import SwiftUI

/// The two shapes a reminder's pop-up can have (Settings › Pop-ups); the design system draws them.
enum PopupStyle: String, CaseIterable {
    /// A full card, always open.
    case hairline
    /// One row that opens under the pointer, by its pin, and on its own when `PopupState.forced`.
    case capsule

    var title: String { self == .hairline ? "Hairline" : "Capsule" }
    var notice: PDNoticeStyle { self == .hairline ? .hairline : .capsule }
}

/// One pop-up's presentational state. `target` is the style its case asks for; `style` is the one on screen. A restyle waits
/// while the pointer is over the pop-up (it would move the buttons under the cursor) and applies when it leaves.
@MainActor @Observable final class PopupState {
    var target: PopupStyle { didSet { update() } }
    /// Urgent, or something the user must read (an error): a Capsule opens fully.
    var forced = false
    /// A Capsule's pin.
    var pinned = false
    /// The pointer is on the card (until 0.3 s after it leaves) or on its open menu.
    @ObservationIgnored var onCard = false { didSet { pointerInside = onCard || onMenu || dragging } }
    @ObservationIgnored var onMenu = false { didSet { pointerInside = onCard || onMenu || dragging } }
    @ObservationIgnored var dragging = false { didSet { pointerInside = onCard || onMenu || dragging } }
    /// Holds a restyle, and a change to or from the group block.
    private(set) var pointerInside = false {
        didSet {
            guard pointerInside != oldValue else { return }
            update()
            if !pointerInside { onPointerLeft() }
        }
    }
    @ObservationIgnored private var displayedUrgency: [AlertItem: Bool] = [:]

    /// Keep existing rows at their current height until the pointer leaves. User toggles still go through the block.
    func rowUrgency(_ wanted: [AlertItem: Bool]) -> [AlertItem: Bool] {
        displayedUrgency = pointerInside ? Dictionary(uniqueKeysWithValues: wanted.map { ($0.key, displayedUrgency[$0.key] ?? $0.value) }) : wanted
        return displayedUrgency
    }

    private(set) var style: PopupStyle
    @ObservationIgnored var onStyleChange: () -> Void = {}
    /// A change held while the pointer was over the pop-up can apply now.
    @ObservationIgnored var onPointerLeft: () -> Void = {}

    init(_ style: PopupStyle) {
        target = style
        self.style = style
    }

    private func update() {
        guard target != style, !pointerInside else { return }
        style = target
        pinned = false
        onStyleChange()
    }
}

/// The closed window's footprint protects the next card from the rest of a click.
struct PopupReplacementHold: Equatable {
    let frame: NSRect
    let until: ContinuousClock.Instant

    init(frame: NSRect, closedAt: ContinuousClock.Instant) {
        self.frame = frame
        until = closedAt.advanced(by: .seconds(1))
    }

    func isHolding(pointer: NSPoint, now: ContinuousClock.Instant) -> Bool {
        now < until && frame.contains(pointer)
    }
}

/// Where a pop-up's window goes. Its size is fixed for its style: the card opens inside it, and the transparent rest lets clicks through (never set
/// `ignoresMouseEvents`: even `false` would make the empty area block them).
enum PopupLayout {
    static let margin: CGFloat = 12

    /// The card top-right, `margin` from the visible frame's edges; the window is no higher than the screen leaves.
    static func frame(_ style: PDNoticeStyle, in visible: NSRect) -> NSRect {
        let size = NSSize(width: style.windowSize.width, height: min(style.windowSize.height, visible.height - 2 * margin))
        return NSRect(x: visible.maxX - margin + style.inset - size.width, y: visible.maxY - margin - size.height, width: size.width, height: size.height)
    }
}

/// NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void

    init(title: String, key: String = "", run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
    }

    required init(coder: NSCoder) { fatalError("unused") }

    @objc private func fire() { run() }
}
