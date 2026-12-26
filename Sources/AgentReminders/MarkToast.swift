import PadinaDesignSystem
import SwiftUI

/// The small pop-up for an agent's mark (`AlertItem.mark`): one card, narrower than the others: the app's icon, the state word, the title
/// and the agent's note, ✕. No actions: it goes by itself after a few seconds (`PopupPrefs.markSeconds`).
struct MarkToast: View {
    static let width: CGFloat = 320
    /// Its `state`, `title`, `quote` (the note) and `close`.
    let notice: PDNotice
    let state: PopupState
    @Environment(\.pdTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PDRadius.notice, style: .continuous)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(nsImage: PDApp.icon ?? NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: 15, height: 15)
                    .accessibilityLabel(PDApp.name)
                PDPill(notice.state, symbol: notice.symbol, role: notice.role, filled: true)
                Spacer(minLength: 4)
                if let close = notice.close {
                    Button { close.run?() } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(theme.secondaryInk).frame(width: 22, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).pdTip(close.tip).accessibilityLabel(close.title)
                }
            }
            Text(verbatim: notice.title ?? "").font(PDType.rowTitle).foregroundStyle(theme.ink).lineLimit(1)
            if let note = notice.quote { Text(verbatim: note).font(PDType.meta).foregroundStyle(theme.secondaryInk).lineLimit(2) }
        }
        .padding(.leading, 12).padding(.trailing, 8).padding(.top, 7).padding(.bottom, 10)
        .frame(width: Self.width, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background(shape.fill(theme.surface))
        .overlay(shape.strokeBorder(contrast == .increased ? theme.ink : theme.stroke, lineWidth: contrast == .increased ? 2 : 1))
        .shadow(color: theme.shadow, radius: 12, y: 6)
        .contentShape(shape)
        .onHover { state.onCard = $0 }
        .accessibilityElement(children: .combine)
    }
}
