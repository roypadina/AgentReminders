import AppKit
import AgentRemindersCore
import PadinaDesignSystem
import SwiftUI
import XCTest
@testable import AgentReminders

/// What the pop-ups say and offer, the group block's rows, and the one-pop-up ⇄ block switch held under the pointer. Offscreen only: nothing here
/// calls `AlertPanels.shared` (it would show a panel).
@MainActor
final class PopupBlockTests: XCTestCase {
    private func notice(_ store: Store, _ item: AlertItem, row: Bool = false, close: @escaping () -> Void = {}) -> PDNotice {
        AlertContent(store: store, item: item, note: ("Reminders File Problem", "Made up."), state: PopupState(.hairline), onClose: close).notice(row: row)
    }

    private func block(_ store: Store, _ items: [AlertItem], close: @escaping (AlertItem) -> Void = { _ in }) -> PDNotice {
        AlertBlock(store: store, items: items, note: ("Reminders File Problem", "Made up."), block: PDNoticeBlock(compact: true), state: PopupState(.hairline), close: close).notice
    }

    private func titles(_ n: PDNotice) -> [String] { ([n.primary].compactMap { $0 } + n.actions).map(\.title) }

    /// Every button of every kind of reminder is there, the main one filled and on a closed row too.
    func test_everyActionIsThere() throws {
        let store = Fixtures.sampleStore()
        let resume = notice(store, .reminder("1a2b3c4d"))
        XCTAssertEqual(titles(resume), ["Resume Session", "Snooze", "Snooze Options", "Done", "Details", "Copy for Agent"])
        XCTAssertEqual(resume.primary?.short, "Resume")
        XCTAssertEqual(resume.primary?.prominent, true)
        XCTAssertEqual(resume.actions[1].menu?.count, Remind.Option.snooze.count + 2, "every time, a divider and Custom…")
        XCTAssertEqual(resume.headline, "Check the deploy soak on staging", "alone, the title is the biggest line")
        XCTAssertEqual([resume.place, resume.subtitle, resume.who], ["Resume Claude 0f3c… · deploy-soak · app", nil, "now"])
        let capsule = AlertContent(store: store, item: .reminder("1a2b3c4d"), note: nil, state: PopupState(.capsule), onClose: {}).notice()
        XCTAssertEqual([capsule.title, capsule.subtitle], ["Resume Claude session 0f3c… · ~/Code/app", "now · deploy-soak"], "an open Capsule says what a click runs, when and for which session")
        XCTAssertEqual(resume.close?.title, "Dismiss Reminder", "✕ says that it will not happen")
        let remind = notice(store, .reminder("3c4d5e6f"))
        XCTAssertEqual(titles(remind), ["Done", "Snooze", "Snooze Options", "Details", "Copy for Agent"])
        XCTAssertEqual(remind.quote, "It expires on Friday; the renewal steps are in the team wiki.")
        let failed = notice(store, .reminder("4d5e6f70"), row: true)
        XCTAssertEqual(titles(failed), ["Try Again", "Start New Session", "Snooze", "Snooze Options", "Done", "Details", "Copy for Agent"])
        XCTAssertEqual(failed.role, .fix)
        XCTAssertEqual(failed.quote, store.failures["4d5e6f70"]?.message)
        XCTAssertEqual(failed.title, store.reminder("4d5e6f70")?.title)
        let automation = Fixtures.automationStore()
        XCTAssertEqual(titles(notice(automation, .reminder("c0de0002"))), ["Run Again", "Show Output", "Snooze", "Snooze Options", "Done", "Details", "Copy for Agent"])
        XCTAssertEqual(titles(notice(automation, .ran("c0de0005"))), ["Show Output", "Details"])
    }

    /// Settings' previews close by every button and change nothing.
    func test_previewButtonsOnlyClose() {
        for c in PopupCase.allCases {
            var closes = 0
            let n = notice(Fixtures.sampleStore(), .preview(c)) { closes += 1 }
            let buttons = [n.primary, n.close].compactMap { $0 } + n.actions
            buttons.forEach { $0.run?() }
            XCTAssertEqual(closes, buttons.filter { $0.menu == nil }.count, "\(c)")
            XCTAssertTrue(buttons.allSatisfy { $0.run != nil || $0.menu != nil })
        }
    }

    /// A row that came back, failed or is a note starts open; the header counts the reminders.
    func test_blockRows() {
        let store = Fixtures.groupStore()
        let all = block(store, store.due.map { .reminder($0.id) })
        XCTAssertEqual(all.state, "7 reminders due")
        XCTAssertEqual(all.rows.filter(\.urgent).map(\.id), ["reminder-9a000005"], "back from a snooze")
        XCTAssertEqual(all.close?.title, "Dismiss All")
        XCTAssertEqual(all.close?.disabled, false)
        let mixed = block(Fixtures.automationStore(), [.reminder("c0de0002"), .ran("c0de0005"), .note])
        XCTAssertEqual(mixed.state, "1 reminder due")
        XCTAssertEqual(mixed.rows.map(\.urgent), [true, false, true])
        XCTAssertTrue(AlertPanels.resolve(.reminder("9a000005"), store: store, styles: [:]).forced, "back from a snooze: urgent")
        XCTAssertFalse(AlertPanels.resolve(.reminder("9a000001"), store: store, styles: [:]).forced)
    }

    /// A row's ✕ dismisses its reminder; a note's only closes it.
    func test_rowCloses() {
        let store = Fixtures.groupStore(count: 2)
        var closed: [AlertItem] = []
        let n = block(store, [.reminder("9a000001"), .ran("9a000002")]) { closed.append($0) }
        n.rows.forEach { $0.close?.run?() }
        XCTAssertEqual(store.reminder("9a000001")?.status, .dismissed)
        XCTAssertEqual(store.reminder("9a000002")?.status, .scheduled)
        XCTAssertEqual(closed, [.ran("9a000002")])
    }

    /// The card's right and top edges are `margin` from the visible frame's, whatever its style; a low screen cuts the window, not the card's place.
    func test_frameInsideTheScreen() {
        for visible in [NSRect(x: 0, y: 0, width: 1512, height: 944), NSRect(x: 100, y: 50, width: 900, height: 420)] {
            for style in [PDNoticeStyle.hairline, .capsule, .group] {
                let frame = PopupLayout.frame(style, in: visible)
                XCTAssertEqual(frame.maxX - style.inset, visible.maxX - PopupLayout.margin)
                XCTAssertEqual(frame.maxY, visible.maxY - PopupLayout.margin)
                XCTAssertGreaterThanOrEqual(frame.minY, visible.minY)
            }
        }
    }

    /// One item alone, two or more the block; under the pointer the switch waits (rows still come and go).
    func test_targetHoldsUnderThePointer() {
        let (a, b): (AlertItem, AlertItem) = (.reminder("a"), .reminder("b"))
        XCTAssertNil(AlertPanels.target([], current: a, held: true))
        XCTAssertEqual(AlertPanels.target([a], current: nil, held: false), a)
        XCTAssertEqual(AlertPanels.target([a, b], current: a, held: false), .block)
        XCTAssertEqual(AlertPanels.target([a, b], current: a, held: true), a, "a second one waits for the pointer to leave")
        XCTAssertEqual(AlertPanels.target([b], current: .block, held: true), .block, "Done on one of two keeps the card")
        XCTAssertEqual(AlertPanels.target([b], current: .block, held: false), b)
        XCTAssertEqual(AlertPanels.target([b, .note], current: a, held: true), .block, "the one under the pointer is gone")
        XCTAssertEqual(AlertPanels.target([b], current: a, held: true), b)
        XCTAssertEqual(AlertPanels.target([.preview(.due)], current: .block, held: true), .preview(.due))
        // A Preview over the block takes the window; closing it brings the block back.
        XCTAssertEqual(AlertPanels.target([.preview(.due)], current: .block, held: false), .preview(.due))
        XCTAssertEqual(AlertPanels.target([a, b], current: .preview(.due), held: true), .block)
    }
}
