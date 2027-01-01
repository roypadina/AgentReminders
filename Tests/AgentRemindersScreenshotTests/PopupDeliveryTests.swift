import AppKit
import AgentRemindersCore
import PadinaDesignSystem
import XCTest
@testable import AgentReminders

@MainActor
final class PopupDeliveryTests: XCTestCase {
    func testAReplacementWaitsAfterClosingTheSingleCardUnderThePointer() {
        let first = AlertItem.reminder("aaaa0001")
        let next = AlertItem.reminder("aaaa0002")
        XCTAssertEqual(AlertPanels.target([first, next], current: first, held: true), first)
        XCTAssertNil(AlertPanels.target([next], current: first, held: true))
        XCTAssertNil(AlertPanels.target([next, .note], current: first, held: true))
        XCTAssertEqual(AlertPanels.target([next], current: nil, held: false), next)
    }

    func testReplacementHoldEndsOnExitOrAfterOneSecond() {
        let closed = ContinuousClock.now
        let frame = NSRect(x: 100, y: 100, width: 400, height: 200)
        let pointer = NSPoint(x: 120, y: 120)
        let hold = PopupReplacementHold(frame: frame, closedAt: closed)
        XCTAssertTrue(hold.isHolding(pointer: pointer, now: closed.advanced(by: .milliseconds(999))))
        XCTAssertFalse(hold.isHolding(pointer: pointer, now: closed.advanced(by: .seconds(1))))
        XCTAssertFalse(hold.isHolding(pointer: .zero, now: closed))
    }

    func testARealNoteReplacesAPreview() {
        let store = Fixtures.groupStore(count: 1)
        let panels = AlertPanels(screen: { nil }, playChime: {})
        panels.sync(store.due, store: store)
        panels.showPreview(.due, store: store)
        XCTAssertEqual(panels.presentationItems, [.preview(.due)])
        panels.showNote(title: "Made-up file problem", text: "Test.", store: store)
        XCTAssertEqual(panels.presentationItems, store.due.map { .reminder($0.id) } + [.note])
        panels.showPreview(.returned, store: store)
        XCTAssertEqual(panels.presentationItems, [.preview(.returned)])
    }

    func testAGroupRowDoesNotAutoOpenUnderThePointer() {
        let now = Date()
        let store = Fixtures.groupStore(now: now, count: 2)
        let state = PopupState(.hairline)
        let block = PDNoticeBlock(compact: true)
        let items = store.due.map { AlertItem.reminder($0.id) }
        let group = AlertBlock(store: store, items: items, note: nil, block: block, state: state) { _ in }
        guard let first = group.notice.rows.first else { return XCTFail("Missing the first row") }
        XCTAssertFalse(block.isOpen(first))
        state.onCard = true
        store.change(nil) { $0[0].dueAt = now.addingTimeInterval(-660) }
        let held = group.notice.rows[0]
        XCTAssertFalse(block.isOpen(held))
        block.toggle(held)
        XCTAssertTrue(block.isOpen(group.notice.rows[0]))
        block.expanded = nil
        state.onCard = false
        XCTAssertTrue(block.isOpen(group.notice.rows[0]))
    }

    func testAMarkOutsideTheDrawnRowsKeepsItsFullDisplayTime() throws {
        let now = Date()
        let store = Fixtures.groupStore(now: now, count: 6)
        let panels = AlertPanels(screen: { nil }, playChime: {})
        let reminder = try XCTUnwrap(store.due.last)
        store.change(reminder.id) { list in
            if let index = list.firstIndex(where: { $0.id == reminder.id }) { list[index].seenAt = now }
        }
        panels.showMark(reminder.id, .seen, store: store)
        let mark = AlertItem.mark(reminder.id)
        XCTAssertEqual(panels.presentationItems.last, mark)
        let waiting = AlertBlock(store: store, items: panels.presentationItems,
                                 note: nil, marks: panels.marks, block: PDNoticeBlock(compact: true), state: PopupState(.hairline)) { _ in }
        XCTAssertFalse(waiting.visibleItems.contains(mark))
        panels.recordPresentations(store, onScreen: waiting.visibleItems, now: now)
        XCTAssertFalse(store.history.loadNow().entries.contains { $0.id == ReminderNotices.id(reminder) })
        let delivered = now.addingTimeInterval(6)
        panels.removeExpiredMarks(now: delivered, held: false)
        XCTAssertEqual(panels.marks.map(\.id), [reminder.id])
        panels.recordPresentations(store, onScreen: [mark], now: delivered)
        panels.removeExpiredMarks(now: delivered.addingTimeInterval(4), held: false)
        XCTAssertEqual(panels.marks.map(\.id), [reminder.id])
        panels.removeExpiredMarks(now: delivered.addingTimeInterval(5), held: true)
        XCTAssertEqual(panels.marks.map(\.id), [reminder.id])
        panels.removeExpiredMarks(now: delivered.addingTimeInterval(5), held: false)
        XCTAssertTrue(panels.marks.isEmpty)

        panels.showMark(reminder.id, .seen, store: store)
        panels.removeExpiredMarks(now: now.addingTimeInterval(121), held: true)
        XCTAssertTrue(panels.marks.isEmpty, "an undrawn mark ages out even with the pointer held")
    }

    func testAWaitingSoundBelongsToItsOwnFire() throws {
        let now = Date()
        let store = Fixtures.groupStore(now: now, count: 2)
        var chimes = 0
        let panels = AlertPanels(screen: { nil }, playChime: { chimes += 1 })
        let first = try XCTUnwrap(store.due.first)
        let next = try XCTUnwrap(store.due.last)
        let firstCard = AlertItem.reminder(first.id)
        let nextCard = AlertItem.reminder(next.id)
        panels.sync([first], store: store)
        XCTAssertNil(panels.sounded[first.id])
        panels.recordPresentations(store, onScreen: [firstCard], now: now)
        XCTAssertEqual(chimes, 1)
        XCTAssertEqual(panels.sounded[first.id], first.fireAt)
        panels.sync([first, next], store: store)
        panels.recordPresentations(store, onScreen: [firstCard])
        XCTAssertNil(panels.sounded[next.id])
        XCTAssertFalse(store.history.loadNow().entries.contains { $0.id == ReminderNotices.id(next) })
        panels.sync([first], store: store)
        panels.recordPresentations(store, onScreen: [firstCard])
        XCTAssertNil(panels.sounded[next.id], "removed before delivery")
        panels.sync([first, next], store: store)
        panels.recordPresentations(store, onScreen: [firstCard, nextCard], now: now.addingTimeInterval(6))
        XCTAssertEqual(chimes, 2)
        XCTAssertEqual(panels.sounded[next.id], next.fireAt)
        XCTAssertTrue(store.history.loadNow().entries.contains { $0.id == ReminderNotices.id(next) })

        panels.sync([first], store: store)
        panels.sync([first, next], store: store)
        panels.recordPresentations(store, onScreen: [firstCard, nextCard], now: now.addingTimeInterval(12))
        XCTAssertEqual(chimes, 2, "showing the same fire again does not replay its sound")
    }
}
