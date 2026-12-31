import AppKit
import PadinaDesignSystem
import XCTest
@testable import AgentReminders

final class PopupRelayoutTests: XCTestCase {
    @MainActor
    func testDraggingAPreviewLeavesTheRealReminderAtItsDefaultPosition() throws {
        _ = NSApplication.shared
        let panels = AlertPanels()
        let preview = AlertItem.preview(.due)
        let reminder = AlertItem.reminder("example")
        let visible = NSRect(x: -12_000, y: -12_000, width: 1_400, height: 1_000)
        let block = PDNoticeBlock(compact: true)
        let state = PopupState(.capsule)
        let move = panels.mover(for: preview)
        let initial = AlertPanels.placedFrame(for: preview, state, in: visible, move: move, block: block)
        let card = AlertPanels.card(for: preview, state, width: initial.width)
        let panel = PopupMovePanel(contentRect: initial, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = NSView(frame: NSRect(origin: .zero, size: initial.size))
        panel.popupMove = move
        move.attach(to: panel) { _ in card }
        defer { move.detach(); panel.close() }

        let press = NSPoint(x: initial.midX, y: initial.maxY - 35)
        let drop = NSPoint(x: press.x - 110, y: press.y - 125)
        for (type, point) in [(NSEvent.EventType.leftMouseDown, press), (.leftMouseDragged, drop), (.leftMouseUp, drop)] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: panel.convertPoint(fromScreen: point),
                                                        modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            panel.sendEvent(event)
        }

        XCTAssertTrue(move.hasPlacement)
        let realMove = panels.mover(for: reminder)
        XCTAssertFalse(realMove.hasPlacement)
        XCTAssertTrue(realMove === panels.mover(for: .block))
        let realFrame = AlertPanels.placedFrame(for: reminder, state, in: visible, move: realMove, block: block)
        XCTAssertEqual(realFrame, PopupLayout.frame(.capsule, in: visible))
    }

    @MainActor
    func testDragKeepsCardInPlaceWhenTheLayoutChanges() async throws {
        _ = NSApplication.shared
        let visible = NSRect(x: -12_000, y: -12_000, width: 1_400, height: 1_000)
        let move = PopupMove(displays: { [PopupMove.Display(id: 1, frame: visible, visibleFrame: visible)] })
        let state = PopupState(.capsule)
        let item = AlertItem.reminder("example")
        let block = PDNoticeBlock(compact: true)
        let initial = AlertPanels.placedFrame(for: item, state, in: visible, move: move, block: block)
        let card = AlertPanels.card(for: item, state, width: initial.width)
        let panel = PopupMovePanel(contentRect: initial, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = NSView(frame: NSRect(origin: .zero, size: initial.size))
        panel.popupMove = move
        move.attach(to: panel) { _ in card }
        defer { move.detach(); panel.close() }
        func send(_ type: NSEvent.EventType, at point: NSPoint) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: panel.convertPoint(fromScreen: point),
                                                        modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            panel.sendEvent(event)
        }
        let press = NSPoint(x: initial.midX, y: initial.maxY - 35)
        let dropped = NSPoint(x: press.x - 110, y: press.y - 125)
        try send(.leftMouseDown, at: press)
        try send(.leftMouseDragged, at: dropped)
        try send(.leftMouseUp, at: dropped)
        XCTAssertTrue(move.hasPlacement)
        let moved = panel.frame
        XCTAssertEqual(moved.minX, initial.minX - 110)
        XCTAssertEqual(moved.maxY, initial.maxY - 125)

        state.dragging = true
        state.target = .hairline
        XCTAssertEqual(state.style, .capsule)
        state.dragging = false
        let restyled = AlertPanels.placedFrame(for: item, state, in: visible, move: move, block: block)
        XCTAssertEqual(restyled.minX, moved.minX)
        XCTAssertEqual(restyled.maxY, moved.maxY)
        XCTAssertEqual(state.style, .hairline)

        move.detach()
        let grouped = AlertPanels.placedFrame(for: .block, state, in: visible, move: move, block: block)
        XCTAssertEqual(grouped.minX, moved.minX)
        XCTAssertEqual(grouped.maxY, moved.maxY)
        XCTAssertLessThanOrEqual(block.room, moved.maxY - visible.minY - PopupLayout.margin)
    }
}
