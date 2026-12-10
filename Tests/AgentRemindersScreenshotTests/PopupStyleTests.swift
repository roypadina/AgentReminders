import AppKit
import AgentRemindersCore
import XCTest
@testable import AgentReminders

/// The pop-up styles: per-case defaults, the lenient `alertStyles` map, the restyle hold and the theme's contrast.
@MainActor
final class PopupStyleTests: XCTestCase {
    func test_caseOfAReminder() {
        let now = Date()
        var r = Reminder(id: "0a0b0c0d", title: "Made up", dueAt: now.addingTimeInterval(-60), createdAt: now, createdBy: "user")
        XCTAssertEqual(PopupCase.of(r, now: now), .due)
        r.dueAt = now.addingTimeInterval(-PopupCase.unhandledAfter)
        XCTAssertEqual(PopupCase.of(r, now: now), .returned, "still due after 10 minutes")
        r.dueAt = now.addingTimeInterval(-3600)
        r.snoozedUntil = now.addingTimeInterval(-5)
        XCTAssertEqual(PopupCase.of(r, now: now), .returned, "back from a snooze")
        XCTAssertEqual(PopupCase.allCases.map(\.defaultStyle), [.capsule, .hairline, .capsule])
    }

    func test_stylesDecodeLeniently() {
        XCTAssertEqual(PopupCase.styles(from: nil), [:])
        XCTAssertEqual(PopupCase.styles(from: "capsule"), [:], "a wrong type is ignored")
        XCTAssertEqual(PopupCase.styles(from: ["due": 3]), [:])
        // Unknown cases and styles (incl. "island", "classic") are dropped; that case keeps its default.
        let styles = PopupCase.styles(from: ["due": "hairline", "returned": "island", "bogus": "capsule", "upcoming": "classic"])
        XCTAssertEqual(styles, [.due: .hairline])
        XCTAssertEqual(PopupCase.allCases.map { $0.style(in: styles) }, [.hairline, .hairline, .capsule])
        XCTAssertEqual(PopupCase.styles(from: ["returned": "capsule"]), [.returned: .capsule])
    }

    /// A restyle never happens under the pointer; it applies once the pointer has left.
    func test_restyleWaitsForThePointer() {
        let state = PopupState(.capsule)
        var changes = 0
        state.onStyleChange = { changes += 1 }
        state.pinned = true
        state.pointerInside = true
        state.target = .hairline
        XCTAssertEqual(state.style, .capsule)
        XCTAssertEqual(changes, 0)
        state.pointerInside = false
        XCTAssertEqual(state.style, .hairline)
        XCTAssertEqual(changes, 1)
        XCTAssertFalse(state.pinned)
        state.target = .capsule
        XCTAssertEqual(state.style, .capsule, "applies at once with the pointer away")
    }

    /// The fixtures through the panels' resolver: a fresh one is a closed Capsule, an old or failed one opens fully.
    func test_resolve() {
        let store = Fixtures.sampleStore()
        XCTAssertTrue(AlertPanels.resolve(.reminder("1a2b3c4d"), store: store, styles: [:]) == (.capsule, false))
        XCTAssertTrue(AlertPanels.resolve(.reminder("2b3c4d5e"), store: store, styles: [:]) == (.hairline, true))
        XCTAssertTrue(AlertPanels.resolve(.reminder("1a2b3c4d"), store: store, styles: [.due: .hairline]) == (.hairline, false))
        XCTAssertTrue(AlertPanels.resolve(.reminder("2b3c4d5e"), store: store, styles: [.returned: .capsule]) == (.capsule, true))
        store.failures["1a2b3c4d"] = LaunchFailure(message: "Made up.")
        XCTAssertTrue(AlertPanels.resolve(.reminder("1a2b3c4d"), store: store, styles: [:]) == (.capsule, true), "a failure opens it")
        XCTAssertTrue(AlertPanels.resolve(.note, store: store, styles: [.due: .capsule]) == (.hairline, true), "a note is read open")
        XCTAssertTrue(AlertPanels.resolve(.preview(.returned), store: store, styles: [:]) == (.hairline, true))
    }

    /// Text on the opaque surface (Increase Contrast, Reduce Transparency, and the base the glass tints) and text on every
    /// signal fill: at least 4.5:1 in light and dark, for every theme.
    func test_themeContrast() {
        for theme in PopupTheme.all {
            for (mode, p) in [("light", theme.light), ("dark", theme.dark)] {
                let tag = "\(theme.name) \(mode)"
                XCTAssertGreaterThanOrEqual(Self.ratio(p.ink, p.surface), 4.5, "\(tag) ink")
                XCTAssertGreaterThanOrEqual(Self.ratio(p.secondaryInk, p.surface), 4.5, "\(tag) secondaryInk")
                for level in PopupLevel.allCases {
                    let signal = try! XCTUnwrap(p.signal[level], "\(tag) \(level)")
                    XCTAssertGreaterThanOrEqual(Self.ratio(signal, p.surface), 4.5, "\(tag) signal.\(level) on surface")
                    XCTAssertGreaterThanOrEqual(Self.ratio(p.onSignal, signal), 4.5, "\(tag) onSignal on signal.\(level)")
                }
            }
        }
        XCTAssertLessThan(Self.ratio(PopupTheme.hex(0x777777), PopupTheme.hex(0x888888)), 4.5, "and the check can fail")
    }

    /// WCAG 2 contrast ratio of two opaque sRGB colours.
    static func ratio(_ a: NSColor, _ b: NSColor) -> Double {
        func luminance(_ c: NSColor) -> Double {
            let c = c.usingColorSpace(.sRGB)!
            func lin(_ v: CGFloat) -> Double { v <= 0.03928 ? Double(v) / 12.92 : pow((Double(v) + 0.055) / 1.055, 2.4) }
            return 0.2126 * lin(c.redComponent) + 0.7152 * lin(c.greenComponent) + 0.0722 * lin(c.blueComponent)
        }
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}
