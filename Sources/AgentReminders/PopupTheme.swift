import AppKit
import SwiftUI

/// How a pop-up reads: picks its signal hue. Every use also shows a symbol and a word, so a level never rests on colour.
enum PopupLevel: String, CaseIterable {
    case info, good, warn, critical, accent
}

/// Pop-up look tokens (no layout, no behaviour, no app code). The shapes in PopupStyles.swift read only these, through
/// `@Environment(\.popupTheme)`. Colours are light/dark pairs that flip with the appearance like the system's semantic colours.
struct PopupTheme {
    struct Palette {
        /// Tint over `.regularMaterial`; at full opacity it is the surface under Increase Contrast or Reduce Transparency,
        /// and the base every contrast ratio is measured on.
        var surface: NSColor
        var surfaceAlpha: CGFloat
        var ink: NSColor
        var secondaryInk: NSColor
        /// The neutral 1 pt hairline edge (never a signal hue).
        var stroke: NSColor
        var signal: [PopupLevel: NSColor]
        /// Text and symbols on a signal fill.
        var onSignal: NSColor
    }

    var name: String
    var light: Palette
    var dark: Palette
    var cardRadius: CGFloat
    var pillRadius: CGFloat
    var controlRadius: CGFloat
    var numeralDesign: Font.Design

    var surface: Color { dyn { $0.surface.withAlphaComponent($0.surfaceAlpha) } }
    var opaqueSurface: Color { dyn(\.surface) }
    var ink: Color { dyn(\.ink) }
    var secondaryInk: Color { dyn(\.secondaryInk) }
    var stroke: Color { dyn(\.stroke) }
    var onSignal: Color { dyn(\.onSignal) }
    func signal(_ level: PopupLevel) -> Color { dyn { $0.signal[level] ?? $0.ink } }

    private func dyn(_ pick: @escaping (Palette) -> NSColor) -> Color {
        let (light, dark) = (light, dark)
        return Color(nsColor: NSColor(name: nil) {
            switch $0.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
            case .darkAqua, .accessibilityHighContrastDarkAqua: pick(dark)
            default: pick(light)
            }
        })
    }

    /// The one theme: the popup-themes playground's Native Glass values.
    static let nativeGlass = PopupTheme(
        name: "Native Glass",
        light: Palette(surface: hex(0xECECEC), surfaceAlpha: 0.55, ink: hex(0x1D1D1F), secondaryInk: hex(0x5A5A5F),
                       stroke: hex(0x5A5A5F, alpha: 0.35),
                       signal: [.info: hex(0x006A85), .good: hex(0x116329), .warn: hex(0x9A5B00), .critical: hex(0xC41E17), .accent: hex(0x6639BA)],
                       onSignal: hex(0xFFFFFF)),
        dark: Palette(surface: hex(0x0D1221), surfaceAlpha: 0.55, ink: hex(0xF2F4F8), secondaryInk: hex(0xA3ABBD),
                      stroke: hex(0xA3ABBD, alpha: 0.35),
                      signal: [.info: hex(0x3DE1FF), .good: hex(0x46C35A), .warn: hex(0xFFB224), .critical: hex(0xFF5A4E), .accent: hex(0xB48CFA)],
                      onSignal: hex(0x0D1221)),
        cardRadius: 10, pillRadius: 28, controlRadius: 6, numeralDesign: .rounded)

    static let all = [nativeGlass]

    static func hex(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: alpha)
    }
}

private struct PopupThemeKey: EnvironmentKey {
    static let defaultValue = PopupTheme.nativeGlass
}

extension EnvironmentValues {
    var popupTheme: PopupTheme {
        get { self[PopupThemeKey.self] }
        set { self[PopupThemeKey.self] = newValue }
    }
}
