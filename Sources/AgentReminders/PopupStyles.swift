import AppKit
import SwiftUI

/// The pop-up shapes, one view each behind `PopupView`. Same theme tokens and actions in each; only the shape and type change.
/// App-neutral: shapes take a `PopupContent`, never an app model type.
enum PopupStyle: String, CaseIterable {
    /// A flat card, always open.
    case hairline
    /// A one-line pill that opens on hover, on a click on its title or chevron, and on its own when `PopupState.forced`.
    case capsule

    var title: String { self == .hairline ? "Hairline" : "Capsule" }

    /// The visible shape; a Capsule is wider so its one line holds the title and the filled button.
    var width: CGFloat { self == .capsule ? 740 : 440 }
    /// Capsule: the pill, and the most the open card takes (a 2-line meta and the actions row).
    static let capsuleClosed: CGFloat = 56
    static let capsuleOpen: CGFloat = 150
    /// A compact style keeps a fixed panel frame with a transparent inset (sides and bottom) for its own shadow; the shape
    /// opens inside it. The window server passes clicks through fully transparent pixels, so the empty area never blocks
    /// what is below. Never set `ignoresMouseEvents` on the panel: setting it, even to false, turns that pass-through off.
    var inset: CGFloat { self == .capsule ? 28 : 0 }
}

/// One button on a pop-up. `menu`: choices beside it (a split button), an AppKit menu because a SwiftUI `Menu` does not
/// open reliably in a panel that is never key.
struct PopupAction {
    var title: String
    var symbol: String
    var help: String
    /// The one filled button (at most one per pop-up).
    var prominent = false
    var disabled = false
    var run: () -> Void
    var menu: (() -> NSMenu)?
}

/// What a pop-up shows, in the app's words.
struct PopupContent {
    var title: String
    var meta: String
    /// Meta in a signal hue (an error); nil = secondary ink.
    var metaLevel: PopupLevel?
    var metaLines = 1
    var metaTruncation = Text.TruncationMode.tail
    /// VoiceOver text for the meta line, when it should say more than it shows.
    var metaLabel: String?
    /// State word and symbol: the level is never carried by colour alone.
    var stateWord: String
    var stateSymbol: String
    var level: PopupLevel
    /// Short trailing text: a time, a count.
    var badge: String?
    var actions: [PopupAction] = []
    /// The trailing ✕.
    var close: PopupAction?
}

/// One panel's presentational state. `target` is the style its case asks for; `style` is the one on screen. A restyle waits
/// while the pointer is over the panel (it would move the buttons under the cursor) and applies when it leaves. The pointer
/// never opens, closes, resizes or moves anything.
@MainActor @Observable final class PopupState {
    var target: PopupStyle { didSet { update() } }
    /// Urgent, or something the user must read (an error): a compact style opens fully.
    var forced = false { didSet { if forced != oldValue { onOpenChange() } } }
    /// A click on a compact pop-up's title keeps it open.
    var pinned = false { didSet { if pinned != oldValue { onOpenChange() } } }
    /// Pointer over the shape (cleared 0.3 s after it leaves, so a pass across the edge does not flicker it). Holds a
    /// restyle, and opens a single Capsule; the group block's state is a Hairline, so it never opens on hover.
    var pointerInside = false {
        didSet {
            guard pointerInside != oldValue else { return }
            if !pointerInside { hoverClosed = false }
            update()
            if style == .capsule { onOpenChange() }
            if !pointerInside { onPointerLeft() }
        }
    }
    private(set) var style: PopupStyle
    @ObservationIgnored var onStyleChange: () -> Void = {}
    /// Opened or closed by a click, or forced: the panel's height may have changed.
    @ObservationIgnored var onOpenChange: () -> Void = {}
    /// A change held while the pointer was over the panel can apply now.
    @ObservationIgnored var onPointerLeft: () -> Void = {}

    init(_ style: PopupStyle) {
        target = style
        self.style = style
    }

    /// A click closed the Capsule under the pointer: hover opens it again only after the pointer has left.
    private var hoverClosed = false

    /// Open: forced, clicked open, or a Capsule under the pointer.
    var isOpen: Bool { forced || pinned || (style == .capsule && pointerInside && !hoverClosed) }

    /// A click on the Capsule's title or chevron: closed, it opens and stays open; open (by hover or a click), it closes.
    func toggle() {
        let wasOpen = isOpen
        hoverClosed = wasOpen && pointerInside
        pinned = !wasOpen
        onOpenChange()
    }

    private func update() {
        guard target != style, !pointerInside else { return }
        style = target
        pinned = false
        onStyleChange()
    }
}

/// The dispatch: one view per style.
struct PopupView: View {
    let content: PopupContent
    let state: PopupState
    /// A row inside a group block (`PopupBlockView`): no shape of its own; open and the toggle come from the block (no
    /// toggle: always open).
    var row: (open: Bool, toggle: (() -> Void)?)?

    @Environment(\.popupTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if let row {
            line(open: row.open, toggle: row.toggle, dismiss: true).padding(.leading, 16).padding(.trailing, 10)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: row.open)
        } else {
            switch state.style {
            case .hairline: hairline
            case .capsule: capsule
            }
        }
    }

    // MARK: Hairline

    private var hairline: some View {
        let shape = RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                PopupSourceTag()
                PopupSourceTag.dot(12)
                stateLabel.fixedSize()
                Spacer(minLength: 4)
                badgeText
                closeButton
            }
            Text(verbatim: content.title).font(.system(size: 15, weight: .medium)).foregroundStyle(theme.ink).lineLimit(2)
                .padding(.top, 6).padding(.bottom, 3)
            metaText
            if !content.actions.isEmpty {
                actionRow(flat: true, skipPrimary: false).padding(.top, 10).padding(.leading, -8)
            }
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, content.actions.isEmpty ? 14 : 10)
        .frame(width: PopupStyle.hairline.width, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)  // sized to its content: a launch error adds a line
        .background(Self.surface(shape, theme: theme, opaque: contrast == .increased || reduceTransparency))
        .clipShape(shape)
        .modifier(HoverHold(state: state, shape: shape))
    }

    // MARK: Capsule

    private var capsule: some View {
        let open = state.isOpen
        let shape = RoundedRectangle(cornerRadius: theme.pillRadius, style: .continuous)
        return line(open: open, toggle: state.forced ? nil : { state.toggle() }, source: true)
        .padding(.leading, 16).padding(.trailing, 10)
        // Open, the shape hugs its content (at most `capsuleOpen`, which the panel frame holds).
        .frame(width: PopupStyle.capsule.width, height: open ? nil : PopupStyle.capsuleClosed, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Self.surface(shape, theme: theme, opaque: contrast == .increased || reduceTransparency))
        .clipShape(shape)
        .shadow(color: .black.opacity(0.3), radius: 14, y: 8)
        .modifier(HoverHold(state: state, shape: shape))
        .animation(reduceMotion ? nil : .spring(duration: 0.3), value: open)
        .padding([.horizontal, .bottom], PopupStyle.capsule.inset)
        .frame(width: PopupStyle.capsule.width + 2 * PopupStyle.capsule.inset, height: PopupStyle.capsuleOpen + PopupStyle.capsule.inset,
               alignment: .top)
    }

    /// The Capsule's and a block row's one line, and under it when open: the badge, the meta, ✕ and the other actions.
    /// `toggle` nil: it can't close (urgent, or Always expanded), so no chevron.
    /// `dismiss` (a block row): the ✕ sits in the top line, open or closed, with the title in its VoiceOver label.
    private func line(open: Bool, toggle: (() -> Void)?, source: Bool = false, dismiss: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {  // the name goes first when a long title would be squeezed
                topRow(open: open, toggle: toggle, source: source, iconOnly: false, dismiss: dismiss)
                if source { topRow(open: open, toggle: toggle, source: true, iconOnly: true, dismiss: dismiss) }
            }
            .frame(height: PopupStyle.capsuleClosed)
            if open {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        badgeText
                        metaText
                        Spacer(minLength: 0)
                        if !dismiss { closeButton }
                    }
                    actionRow(flat: false, skipPrimary: true)
                }
                .padding(.bottom, 12)
                .transition(.opacity)
            }
        }
    }

    private func topRow(open: Bool, toggle: (() -> Void)?, source: Bool, iconOnly: Bool, dismiss: Bool) -> some View {
        HStack(spacing: 10) {
                if source {
                    PopupSourceTag(iconOnly: iconOnly)
                    PopupSourceTag.divider(22)
                }
                stateLabel.fixedSize()
                Text(verbatim: content.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.ink).lineLimit(1)
                    .frame(idealWidth: 160, maxWidth: .infinity, alignment: .leading)  // the name stays while the title keeps 160 pt
                    .contentShape(Rectangle())
                    .onTapGesture { toggle?() }
                if let toggle {
                    Button(action: toggle) { Label(open ? "Hide Details" : "Show Details", systemImage: open ? "chevron.up" : "chevron.down") }
                        .labelStyle(.iconOnly)
                        .buttonStyle(PopupButtonStyle(level: content.level, flat: true, padding: 6))
                        .help(open ? "Hide the details and actions" : "Show the details and actions")
                }
                if let primary = content.actions.first(where: \.prominent) {
                    button(primary, flat: false, iconOnly: false).fixedSize()
                }
                // "…" holds every other action while closed and keeps its slot (hidden) when open, so the primary never moves.
                moreButton.opacity(open ? 0 : 1).disabled(open).accessibilityHidden(open)
                if dismiss, let close = content.close {
                    Button(action: close.run) { Label("\(close.title): \(content.title)" as String, systemImage: close.symbol) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(PopupButtonStyle(level: content.level, flat: true, padding: 6))
                        .disabled(close.disabled)
                        .help(close.help)
                }
            }
    }

    private var moreButton: some View {
        Button { moreMenu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) } label: {
            Label("More Actions", systemImage: "ellipsis")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(PopupButtonStyle(level: content.level, padding: 9))
        .help("More actions")
    }

    private func moreMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ a: PopupAction) {
            let item = ClosureMenuItem(title: a.title, run: a.run)
            item.submenu = a.menu?()  // a split button's choices; its plain click is one of them
            item.isEnabled = !a.disabled
            menu.addItem(item)
        }
        content.actions.filter { !$0.prominent }.forEach(add)
        if let close = content.close {
            menu.addItem(.separator())
            add(close)
        }
        return menu
    }

    // MARK: Shared

    private var stateLabel: some View {
        Label { Text(content.stateWord) } icon: { Image(systemName: content.stateSymbol) }
            .font(.system(size: 12, weight: .semibold, design: theme.numeralDesign))
            .foregroundStyle(theme.signal(content.level))
            .lineLimit(1)
    }

    @ViewBuilder private var badgeText: some View {
        if let badge = content.badge {
            Text(badge).font(.system(size: 12)).foregroundStyle(theme.secondaryInk).lineLimit(1).fixedSize()
        }
    }

    private var metaText: some View {
        Text(verbatim: content.meta).font(.system(size: 13))
            .foregroundStyle(content.metaLevel.map(theme.signal) ?? theme.secondaryInk)
            .lineLimit(content.metaLines)
            .truncationMode(content.metaTruncation)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(content.metaLabel ?? content.meta)
    }

    @ViewBuilder private var closeButton: some View {
        if let close = content.close {
            Button(action: close.run) { Label(close.title, systemImage: close.symbol) }
                .labelStyle(.iconOnly)
                .buttonStyle(PopupButtonStyle(level: content.level, flat: true, padding: 6))
                .disabled(close.disabled)
                .help(close.help)
        }
    }

    /// Words while they fit; then the last plain action goes icon-only, then the last two, then the split ones, then all
    /// (help and VoiceOver keep the words).
    private func actionRow(flat: Bool, skipPrimary: Bool) -> some View {
        let shown = content.actions.filter { !(skipPrimary && $0.prominent) }
        return ViewThatFits(in: .horizontal) {
            actionButtons(shown, flat: flat, compact: 0)
            actionButtons(shown, flat: flat, compact: 1)
            actionButtons(shown, flat: flat, compact: 2)
            actionButtons(shown, flat: flat, compact: 3)
            actionButtons(shown, flat: flat, compact: 4)
        }
    }

    private func actionButtons(_ shown: [PopupAction], flat: Bool, compact: Int) -> some View {
        let plain = shown.indices.filter { !shown[$0].prominent && shown[$0].menu == nil }
        return HStack(spacing: 6) {
            ForEach(shown.indices, id: \.self) { i in
                let a = shown[i]
                let fromEnd = plain.count - 1 - (plain.firstIndex(of: i) ?? -plain.count)
                let iconOnly = !a.prominent && (compact == 4 || (a.menu == nil ? fromEnd < min(compact, 2) : compact >= 3))
                if let menu = a.menu {
                    splitButton(a, menu: menu, flat: flat, iconOnly: iconOnly)
                } else {
                    button(a, flat: flat, iconOnly: iconOnly)
                }
            }
        }
        .fixedSize()
    }

    private func button(_ a: PopupAction, flat: Bool, iconOnly: Bool) -> some View {
        Button(action: a.run) { Label(a.title, systemImage: a.symbol) }
            .labelStyle(PopupLabelStyle(icon: a.prominent || iconOnly, title: !iconOnly))
            .buttonStyle(PopupButtonStyle(level: content.level, prominent: a.prominent, flat: flat, padding: iconOnly ? 7 : a.prominent ? 12 : 10))
            .disabled(a.disabled)
            .help(a.help)
    }

    /// One control, two hit zones: the plain click runs the action, the chevron opens its menu.
    private func splitButton(_ a: PopupAction, menu: @escaping () -> NSMenu, flat: Bool, iconOnly: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: flat ? theme.controlRadius : 14, style: .continuous)
        return HStack(spacing: 0) {
            Button(action: a.run) { Label(a.title, systemImage: a.symbol) }
                .labelStyle(PopupLabelStyle(icon: iconOnly, title: !iconOnly))
                .buttonStyle(PopupButtonStyle(level: content.level, bare: true, padding: iconOnly ? 7 : 10))
                .help(a.help)
            Rectangle().fill(theme.ink.opacity(0.2)).frame(width: 1).padding(.vertical, 6).accessibilityHidden(true)
            Button { menu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) } label: {
                Label("\(a.title) Options", systemImage: "chevron.down")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(PopupButtonStyle(level: content.level, bare: true, padding: 6))
            .help("\(a.title) options")
        }
        .frame(height: 28)
        .background(shape.fill(flat ? Color.clear : theme.ink.opacity(0.08)))
        .clipShape(shape)
        .overlay { if contrast == .increased { shape.strokeBorder(theme.ink, lineWidth: 1.5) } }
        .disabled(a.disabled)
    }

    /// Glass: the theme's tint over the material, a neutral hairline edge; opaque with a 2 pt ink edge under Increase
    /// Contrast or Reduce Transparency.
    static func surface<S: InsettableShape>(_ shape: S, theme: PopupTheme, opaque: Bool) -> some View {
        ZStack {
            if opaque {
                shape.fill(theme.opaqueSurface)
            } else {
                shape.fill(.regularMaterial)
                shape.fill(theme.surface)
            }
        }
        .overlay(shape.strokeBorder(opaque ? theme.ink : theme.stroke, lineWidth: opaque ? 2 : 1))
    }
}

/// One row of a group block.
struct PopupRow: Identifiable {
    let id: String
    var content: PopupContent
    /// Urgent (came back, failed, needs reading): always open, never folded behind a click.
    var urgent = false
}

/// A group block's rows: one opened by a click at a time (an accordion), or all open (`always`).
@MainActor @Observable final class PopupBlockState {
    var expanded: String? { didSet { if expanded != oldValue { onChange() } } }
    var always = false { didSet { if always != oldValue { onChange() } } }
    /// The height the screen leaves for the block; rows that may not fit fold into "+N more".
    var room: CGFloat = .greatestFiniteMagnitude
    /// The block's height may have changed.
    @ObservationIgnored var onChange: () -> Void = {}

    func isOpen(_ row: PopupRow) -> Bool { always || row.urgent || expanded == row.id }

    /// A click on a row's title or chevron: it opens and the open one closes; a click on the open one closes it.
    func toggle(_ id: String) { expanded = expanded == id ? nil : id }
}

/// The group block's geometry, pure: one card top-right under the menu bar, its top edge fixed; only its height changes.
enum PopupBlockLayout {
    static let margin: CGFloat = 12
    static let maxRows = 5
    static let width: CGFloat = 540  // as the Capsule was: the block's rows carry no source tag
    static let header: CGFloat = 40
    static let row = PopupStyle.capsuleClosed
    /// What the fold reserves for an open row (a 2-line meta and the actions row; a test measures it).
    // shortcut: a file note's 3-line meta is a few pt taller; on a screen that tight the frame cap clips the bottom. Measure rows if it shows.
    static let openRowMax: CGFloat = 150
    static let more: CGFloat = 48
    static let divider: CGFloat = 1

    /// Rows shown (the rest go under "+N more"): at most `maxRows`, and only as many as fit `room` at their tallest.
    static func shown(_ open: [Bool], room: CGFloat) -> Int {
        var count = min(open.count, maxRows)
        while count > 1, height(open, shown: count) > room { count -= 1 }
        return count
    }

    /// The block's height at most (open rows at `openRowMax`) with `shown` rows and "+N more" when some are left out.
    static func height(_ open: [Bool], shown: Int) -> CGFloat {
        header + open.prefix(shown).reduce(0) { $0 + divider + ($1 ? openRowMax : row) } + (shown < open.count ? divider + more : 0)
    }

    /// Top-right, the top edge `margin` under the visible frame's top whatever the height, the height capped to the visible
    /// frame. `inset`: a compact style's transparent sides and bottom, outside its visible shape.
    static func frame(width: CGFloat, inset: CGFloat = 0, height: CGFloat, in visible: NSRect) -> NSRect {
        let h = min(height, visible.height - 2 * margin)
        return NSRect(x: visible.maxX - margin - width - inset, y: visible.maxY - margin - h, width: width + 2 * inset, height: h)
    }
}

/// Several pop-ups as one Hairline card: a header (a count, word and symbol), a row per pop-up divided by hairlines, then
/// "+N more" with one action. Rows open in place (`PopupBlockState`); the card grows and shrinks downward.
struct PopupBlockView: View {
    let header: PopupContent
    let rows: [PopupRow]
    /// "+N more": its action (the app's window with every item).
    let more: PopupAction
    let block: PopupBlockState
    /// The pointer, for the restyle hold only.
    let state: PopupState

    @Environment(\.popupTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
        let shown = PopupBlockLayout.shown(rows.map(block.isOpen), room: block.room)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                PopupSourceTag()
                PopupSourceTag.dot(13)
                Label { Text(header.stateWord) } icon: { Image(systemName: header.stateSymbol) }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.signal(header.level))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Button { Self.dismissAll(rows) } label: {
                    Label("Dismiss All", systemImage: "xmark")
                }
                .labelStyle(PopupLabelStyle(icon: false, title: true))
                .buttonStyle(PopupButtonStyle(level: header.level, flat: true, padding: 10))
                .help("Dismiss every reminder here: they will not happen. Reopen them from Dismissed.")
                .disabled(rows.contains { $0.content.close?.disabled == true })
            }
            .padding(.horizontal, 16)
            .frame(height: PopupBlockLayout.header)
            ForEach(rows.prefix(shown)) { row in
                hairline
                PopupView(content: row.content, state: state,
                          row: (block.isOpen(row), block.always || row.urgent ? nil : { block.toggle(row.id) }))
            }
            if shown < rows.count {
                hairline
                HStack {
                    Text("+\(rows.count - shown) more").font(.system(size: 13, weight: .medium)).foregroundStyle(theme.secondaryInk)
                    Spacer()
                    Button(action: more.run) { Label(more.title, systemImage: more.symbol) }
                        .buttonStyle(PopupButtonStyle(level: header.level))
                        .help(more.help)
                }
                .padding(.horizontal, 16)
                .frame(height: PopupBlockLayout.more)
            }
        }
        .frame(width: PopupBlockLayout.width, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background(PopupView.surface(shape, theme: theme, opaque: contrast == .increased || reduceTransparency))
        .clipShape(shape)
        .modifier(HoverHold(state: state, shape: shape))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: block.expanded)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: block.always)
    }

    /// "Dismiss All": every row's ✕, the rows that can't be dismissed right now (disabled) left alone.
    static func dismissAll(_ rows: [PopupRow]) {
        for row in rows { if let close = row.content.close, !close.disabled { close.run() } }
    }

    private var hairline: some View { Rectangle().fill(theme.stroke).frame(height: PopupBlockLayout.divider).accessibilityHidden(true) }
}

/// Holds a restyle while the pointer is over the shape; lets go 0.3 s after it leaves. Opens a single Capsule
/// (`PopupState.isOpen`); never the block.
private struct HoverHold<S: Shape>: ViewModifier {
    let state: PopupState
    let shape: S
    @State private var generation = 0

    func body(content: Content) -> some View {
        content
            .contentShape(shape)
            .onHover { inside in
                generation += 1
                if inside {
                    state.pointerInside = true
                } else {
                    let mine = generation
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(300))
                        if generation == mine { state.pointerInside = false }
                    }
                }
            }
    }
}

private struct PopupLabelStyle: LabelStyle {
    var icon: Bool
    var title: Bool

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if icon && title {
            Label(configuration)
        } else if icon {
            Label(configuration).labelStyle(.iconOnly)
        } else {
            Label(configuration).labelStyle(.titleOnly)
        }
    }
}

/// One button look for every shape. The app is never active and a pop-up never key, so system `.borderedProminent` would
/// draw grey and lose the hue: `prominent` fills with the level's signal under `onSignal` text. The rest have no outline: a
/// soft fill (Capsule) or none (`flat`, Hairline), a hover fill, and a 1.5 pt ink edge only under Increase Contrast. `bare`:
/// no shape of its own (the halves of a split button).
struct PopupButtonStyle: ButtonStyle {
    var level: PopupLevel
    var prominent = false
    var flat = false
    var bare = false
    var padding: CGFloat = 10

    func makeBody(configuration: Configuration) -> some View { ButtonBody(cfg: configuration, style: self) }

    private struct ButtonBody: View {
        let cfg: Configuration
        let style: PopupButtonStyle
        @State private var hover = false
        @Environment(\.popupTheme) private var theme
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: style.flat ? theme.controlRadius : 14, style: .continuous)
            cfg.label
                .font(.system(size: 13, weight: style.prominent ? .semibold : .medium))
                .padding(.horizontal, style.padding)
                .frame(height: 28)
                .foregroundStyle(style.prominent ? theme.onSignal : theme.ink)
                .background {
                    if style.bare {
                        Rectangle().fill(theme.ink.opacity(hover ? 0.08 : 0))
                    } else {
                        shape.fill(style.prominent ? theme.signal(style.level)
                                   : theme.ink.opacity(style.flat ? (hover ? 0.08 : 0) : (hover ? 0.14 : 0.08)))
                    }
                }
                .overlay {
                    if contrast == .increased, !style.prominent, !style.bare { shape.strokeBorder(theme.ink, lineWidth: 1.5) }
                }
                .contentShape(shape)
                // Never brighten the filled button: its text would lose contrast.
                .opacity(!enabled ? 0.5 : style.prominent && hover ? 0.92 : 1)
                .scaleEffect(cfg.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.12), value: hover)
                .onHover { hover = $0 }
        }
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
