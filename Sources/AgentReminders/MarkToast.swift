import SwiftUI

/// The small pop-up for an agent's mark (`AlertItem.mark`): one card, a third of a Capsule's width — the source tag, the
/// state word, the title and the agent's note, ✕. No actions: it goes by itself after a few seconds (`PopupPrefs.markSeconds`).
struct MarkToast: View {
    static let width: CGFloat = 320
    let content: PopupContent
    let state: PopupState

    @Environment(\.popupTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                PopupSourceTag(iconOnly: true)
                Label(content.stateWord, systemImage: content.stateSymbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.signal(content.level))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let close = content.close {
                    Button(action: close.run) { Label(close.title, systemImage: close.symbol) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(PopupButtonStyle(level: content.level, flat: true, padding: 4))
                        .help(close.help)
                }
            }
            Text(verbatim: content.title).font(.system(size: 12, weight: .medium)).foregroundStyle(theme.ink).lineLimit(1)
            if !content.meta.isEmpty {
                Text(verbatim: content.meta).font(.system(size: 11)).foregroundStyle(theme.secondaryInk).lineLimit(2)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(width: Self.width, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background(PopupView.surface(shape, theme: theme, opaque: contrast == .increased || reduceTransparency))
        .clipShape(shape)
        .contentShape(shape)
        .onHover { state.pointerInside = $0 }
        .accessibilityElement(children: .combine)
    }
}
