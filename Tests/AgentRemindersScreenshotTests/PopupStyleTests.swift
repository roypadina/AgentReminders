import AppKit
import AgentRemindersCore
import XCTest
@testable import AgentReminders

/// The pop-up styles: per-case defaults, the lenient `alertStyles` map, the restyle hold and the accent's contrast.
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
        state.onCard = true
        state.target = .hairline
        XCTAssertEqual(state.style, .capsule)
        XCTAssertEqual(changes, 0)
        (state.onMenu, state.onCard) = (true, false)
        XCTAssertEqual(state.style, .capsule, "nor while the pointer is on its menu")
        state.onMenu = false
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

    /// The app's accent is readable everywhere the design system uses it.
    func test_accentContrast() { XCTAssertEqual(Look.theme.contrastProblems(), []) }
}
