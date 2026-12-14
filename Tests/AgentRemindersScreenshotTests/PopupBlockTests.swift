import AppKit
import AgentRemindersCore
import SwiftUI
import XCTest
@testable import AgentReminders

/// The group block: one card, its top edge fixed, rows that open in place by a click (never on hover; a single Capsule does), and the one-pop-up
/// ⇄ block switch held under the pointer. Offscreen only: nothing here calls `AlertPanels.shared` (it would show a panel).
@MainActor
final class PopupBlockTests: XCTestCase {
    let visible = NSRect(x: 0, y: 0, width: 1512, height: 944)

    func ids(_ n: Int) -> [AlertItem] { (1...n).map { .reminder(String(format: "9a%06d", $0)) } }

    /// The measured block (the window's content) for the first `count` group fixtures.
    func height(_ count: Int, block: PopupBlockState? = nil) -> NSSize {
        let block = block ?? PopupBlockState()
        let view = AlertBlock(store: Fixtures.groupStore(count: count), items: ids(count), note: nil, block: block, state: PopupState(.hairline)) { _ in }
        let host = NSHostingView(rootView: view.frame(maxHeight: .infinity, alignment: .top))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    /// Rows stack under the header, a hairline between: each collapsed row adds exactly its height, so none overlaps another.
    func test_rowsStackWithoutOverlap() {
        let two = height(2), three = height(3), four = height(4)
        XCTAssertEqual(two.height, PopupBlockLayout.header + 2 * (PopupBlockLayout.divider + PopupBlockLayout.row), accuracy: 0.5)
        XCTAssertEqual(three.height - two.height, PopupBlockLayout.divider + PopupBlockLayout.row, accuracy: 0.5)
        XCTAssertEqual(four.height - three.height, PopupBlockLayout.divider + PopupBlockLayout.row, accuracy: 0.5)
        XCTAssertEqual(two.width, PopupBlockLayout.width)
    }

    /// Opening a row changes only the block's height: the same width, the same top edge and right edge on screen; an open
    /// row never takes more than the fold reserves for it.
    func test_expandingChangesOnlyHeight() {
        let block = PopupBlockState()
        let closed = height(4, block: block)
        block.toggle("reminder-9a000002")
        let open = height(4, block: block)
        XCTAssertGreaterThan(open.height, closed.height)
        XCTAssertLessThanOrEqual(open.height - closed.height, PopupBlockLayout.openRowMax - PopupBlockLayout.row)
        XCTAssertEqual(open.width, closed.width)
        let a = PopupBlockLayout.frame(width: closed.width, height: closed.height, in: visible)
        let b = PopupBlockLayout.frame(width: open.width, height: open.height, in: visible)
        XCTAssertEqual(a.maxY, b.maxY)
        XCTAssertEqual(a.minX, b.minX)
        XCTAssertEqual(a.width, b.width)
        block.always = true
        XCTAssertGreaterThan(height(4, block: block).height, open.height, "Always expanded opens every row")
        // A failed launch: an urgent row with a 2-line meta, still within what the fold reserves.
        let failed = AlertBlock(store: Fixtures.sampleStore(), items: [.reminder("1a2b3c4d"), .reminder("4d5e6f70")], note: nil,
                                block: PopupBlockState(), state: PopupState(.hairline)) { _ in }
        let tall = NSHostingView(rootView: failed).fittingSize.height
        XCTAssertLessThanOrEqual(tall - PopupBlockLayout.header - 2 * PopupBlockLayout.divider - PopupBlockLayout.row, PopupBlockLayout.openRowMax)
    }

    /// Click to expand is an accordion; an urgent row (back from a snooze) is always open; Always expanded opens all.
    func test_accordion() {
        let block = PopupBlockState()
        var changes = 0
        block.onChange = { changes += 1 }
        let a = PopupRow(id: "a", content: PopupContent(title: "", meta: "", stateWord: "", stateSymbol: "bell", level: .accent))
        let b = PopupRow(id: "b", content: a.content), urgent = PopupRow(id: "u", content: a.content, urgent: true)
        XCTAssertEqual([a, b, urgent].map(block.isOpen), [false, false, true])
        block.toggle("a")
        XCTAssertEqual([a, b, urgent].map(block.isOpen), [true, false, true])
        block.toggle("b")
        XCTAssertEqual([a, b, urgent].map(block.isOpen), [false, true, true], "the open one closes")
        block.toggle("b")
        XCTAssertEqual([a, b, urgent].map(block.isOpen), [false, false, true])
        XCTAssertEqual(changes, 3)
        block.always = true
        XCTAssertEqual([a, b, urgent].map(block.isOpen), [true, true, true])
        let store = Fixtures.groupStore()
        XCTAssertTrue(AlertPanels.resolve(.reminder("9a000005"), store: store, styles: [:]).forced, "back from a snooze: urgent")
        XCTAssertFalse(AlertPanels.resolve(.reminder("9a000001"), store: store, styles: [:]).forced)
    }

    /// At most 5 rows, then "+N more"; a short screen shows fewer, and the block at its tallest still fits.
    func test_foldAndFrameInsideVisible() {
        let room = visible.height - 2 * PopupBlockLayout.margin
        XCTAssertEqual(PopupBlockLayout.shown(Array(repeating: false, count: 7), room: room), 5)
        XCTAssertEqual(PopupBlockLayout.shown(Array(repeating: false, count: 3), room: room), 3)
        XCTAssertEqual(PopupBlockLayout.shown(Array(repeating: true, count: 7), room: 700), 4, "open rows take more room")
        for small in [CGFloat(300), 420, 600] {
            for open in [[Bool](repeating: true, count: 7), [true, false, true, false, false, true]] {
                let n = PopupBlockLayout.shown(open, room: small)
                XCTAssertGreaterThanOrEqual(n, 1)
                if n > 1 { XCTAssertLessThanOrEqual(PopupBlockLayout.height(open, shown: n), small, "\(small) \(open)") }
            }
        }
        for h in [CGFloat(96), 400, 5000] {
            let frame = PopupBlockLayout.frame(width: PopupBlockLayout.width, height: h, in: visible)
            XCTAssertTrue(visible.contains(frame), "\(h)")
            XCTAssertEqual(frame.maxY, visible.maxY - PopupBlockLayout.margin, "the top edge never moves")
            XCTAssertEqual(frame.maxX, visible.maxX - PopupBlockLayout.margin)
        }
        // A Capsule's visible shape lines up with the block's right edge.
        let capsule = PopupBlockLayout.frame(width: PopupStyle.capsule.width, inset: PopupStyle.capsule.inset, height: 178, in: visible)
        XCTAssertEqual(capsule.maxX - PopupStyle.capsule.inset, visible.maxX - PopupBlockLayout.margin)
    }

    /// In the block the pointer never opens, closes or resizes anything: no hover-open, no stack to push.
    func test_hoverChangesNothingInTheBlock() {
        let block = PopupBlockState()
        let blockState = PopupState(.hairline)
        var opens = 0
        blockState.onOpenChange = { opens += 1 }
        func size() -> NSSize {
            let view = AlertBlock(store: Fixtures.groupStore(count: 3), items: ids(3), note: nil, block: block, state: blockState) { _ in }
            let host = NSHostingView(rootView: view)
            host.layoutSubtreeIfNeeded()
            return host.fittingSize
        }
        let before = size()
        blockState.pointerInside = true
        XCTAssertEqual(size(), before)
        XCTAssertNil(block.expanded)
        XCTAssertFalse(blockState.isOpen)
        blockState.pointerInside = false
        XCTAssertEqual(opens, 0)
    }

    /// A single Capsule opens on hover as well as on a click; a click closes it even under the pointer.
    func test_singleCapsuleOpensOnHover() {
        let state = PopupState(.capsule)
        var opens = 0
        state.onOpenChange = { opens += 1 }
        state.pointerInside = true
        XCTAssertTrue(state.isOpen, "hover opens it")
        XCTAssertGreaterThan(opens, 0, "the panel refits")
        state.pointerInside = false
        XCTAssertFalse(state.isOpen, "it closes when the pointer leaves")
        state.toggle()
        XCTAssertTrue(state.isOpen, "a click opens it")
        state.pointerInside = true
        state.toggle()
        XCTAssertFalse(state.isOpen, "a click closes it under the pointer")
        state.pointerInside = false
        state.pointerInside = true
        XCTAssertTrue(state.isOpen, "hover opens it again once the pointer came back")
        state.pointerInside = false
        state.forced = true
        XCTAssertTrue(state.isOpen)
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
    }
}

/// A Hairline pop-up (Settings' Preview, a reminder alone) and the block are as tall as their content: never 0 high.
@MainActor
final class PopupHeightTests: XCTestCase {
    func test_previewAndBlockAreMeasured() {
        let store = Fixtures.groupStore(count: 3)
        for c in PopupCase.allCases {
            let preview = AlertContent(store: store, item: .preview(c), note: nil, state: PopupState(.hairline)) {}
            XCTAssertGreaterThan(AlertPanels.height(AnyView(preview)), 60, "\(c)")
        }
        let items: [AlertItem] = (1...3).map { .reminder(String(format: "9a%06d", $0)) }
        let block = AlertBlock(store: store, items: items, note: nil, block: PopupBlockState(), state: PopupState(.hairline)) { _ in }
        XCTAssertEqual(AlertPanels.height(AnyView(block.frame(maxHeight: .infinity, alignment: .top))),
                       PopupBlockLayout.header + 3 * (PopupBlockLayout.divider + PopupBlockLayout.row), accuracy: 1)
        // A Preview over the block takes the window; closing it brings the block back.
        XCTAssertEqual(AlertPanels.target([.preview(.due)], current: .block, held: false), .preview(.due))
        XCTAssertEqual(AlertPanels.target(items, current: .preview(.due), held: true), .block)
    }

    /// "Dismiss All" runs every row's ✕ except a disabled one; the last row's ✕ is the one that closes the pop-up.
    func test_dismissAllRunsEveryEnabledClose() {
        var closed: [String] = []
        func row(_ id: String, disabled: Bool = false) -> PopupRow {
            PopupRow(id: id, content: PopupContent(title: id, meta: "", stateWord: "w", stateSymbol: "bell", level: .accent,
                close: PopupAction(title: "Dismiss", symbol: "xmark", help: "", disabled: disabled) { closed.append(id) }))
        }
        PopupBlockView.dismissAll([row("a"), row("b", disabled: true), row("c")])
        XCTAssertEqual(closed, ["a", "c"])
    }
}
