import AppKit
import SwiftUI

/// One dynamic colour from a light/dark pair: flips with the appearance like the system's semantic colours.
/// Increase Contrast uses the `hc` variants when given, else the pair.
private func dyn(light: NSColor, dark: NSColor, hcLight: NSColor? = nil, hcDark: NSColor? = nil) -> Color {
    Color(nsColor: NSColor(name: nil) {
        switch $0.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
        case .darkAqua: dark
        case .accessibilityHighContrastAqua: hcLight ?? light
        case .accessibilityHighContrastDarkAqua: hcDark ?? dark
        default: light
        }
    })
}

private func rgb(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

/// Signal hues. Light variants are deep (≥ 5.5:1 on #ECECEC), dark variants bright (≥ 5:1 on dark material),
/// so they pass as text at caption size. State is never carried by colour alone: every use has a symbol and a word.
enum Theme {
    /// The app's accent as text and rims, the icon's fuchsia → berry: deep in light (6.5:1 on #ECECEC), bright in dark
    /// (7.6:1 on dark material).
    static let accent = dyn(light: rgb(0x9E1A7C), dark: rgb(0xFF8AD4))
    /// Fill of a prominent button: deep in both appearances, always under white text (7.7:1 light, 5.9:1 dark).
    static let accentFill = dyn(light: rgb(0x9E1A7C), dark: rgb(0xB3238E))
    static let bad = dyn(light: rgb(0xA40E26), dark: rgb(0xFF6B61))       // red: a launch failure
    static let neutral = Color.secondary
    /// Text on the Ko-fi fill: white on the deep light fill, ink on the bright dark fill.
    static let onSignal = dyn(light: .white, dark: rgb(0x0D1117))
    /// Ko-fi red, the support card's Tip button (MeetAlert's values).
    static let kofi = dyn(light: rgb(0xC8302D), dark: rgb(0xFF5E5B), hcLight: rgb(0xA32320), hcDark: rgb(0xFF8783))
    /// The support card's base tint over `.regularMaterial`: navy ink, not neutral black.
    static let cardInk = dyn(light: NSColor(white: 1, alpha: 0.45), dark: NSColor(srgbRed: 0.05, green: 0.07, blue: 0.13, alpha: 0.55))
}

/// Small capsule: symbol in the hue plus a word, so the state never rests on colour.
struct Chip: View {
    let text: String
    let symbol: String
    var tint: Color = Theme.neutral

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
            Text(text).lineLimit(1)
        }
        .font(.caption)
        .padding(.horizontal, 6)
        .padding(.vertical, 1)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }
}
