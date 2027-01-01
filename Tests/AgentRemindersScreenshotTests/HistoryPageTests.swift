import AppKit
import AgentRemindersCore
import SwiftUI
import XCTest
@testable import AgentReminders

@MainActor
final class HistoryPageTests: XCTestCase {
    func testButtonsForEachState() throws {
        let store = Fixtures.historyStore()
        let entries = store.history.loadNow().entries
        func live(_ id: String) throws -> NoticeLive {
            let entry = try XCTUnwrap(entries.first { $0.refs["reminder"] == id })
            return HistoryActions.reminder(entry, store: store)
        }
        func buttons(_ id: String) throws -> [String] { try live(id).buttons.map(\.id) }

        XCTAssertEqual(try buttons("1a2b3c4d"), ["run", "reopen", "copy", "details"])
        XCTAssertEqual(try live("1a2b3c4d").buttons.first?.title, "Resume Session")
        XCTAssertEqual(try buttons("7a3c9eb2"), ["reopen", "copy", "details"])
        XCTAssertEqual(try buttons("6f2b8da1"), ["reopen", "copy", "details"])
        XCTAssertEqual(try buttons("5e1a7c90"), ["run", "done", "copy", "details"])
        XCTAssertEqual(try buttons("8b4daf03"), ["done", "snooze", "snoozeOptions", "details", "copy", "dismiss"])
        XCTAssertEqual(try buttons("4d5e6f70"), ["run", "snooze", "snoozeOptions", "done", "details", "copy", "dismiss"])
        XCTAssertEqual(try buttons("2b3c4d5e"), ["run", "startNew", "snooze", "snoozeOptions", "done", "details", "copy", "dismiss"])
        XCTAssertEqual(try live("2b3c4d5e").buttons.filter(\.prominent).map(\.title), ["Try Again"])
        XCTAssertTrue(try live("2b3c4d5e").currentFailure)
        XCTAssertEqual(try live("f1f0f1f0").why, "The reminder is no longer kept.")

        store.change(nil) { list in
            list[list.firstIndex { $0.id == "7a3c9eb2" }!].lastRunAt = store.now
            list[list.firstIndex { $0.id == "6f2b8da1" }!].action = .command
        }
        XCTAssertEqual(try buttons("7a3c9eb2"), ["reopen", "copy", "details", "output"])
        XCTAssertEqual(try buttons("6f2b8da1"), ["run", "reopen", "copy", "details"])
        XCTAssertEqual(try live("6f2b8da1").buttons.first?.title, "Run Command")

        let id = "2b3c4d5e"
        let r = try XCTUnwrap(store.reminder(id))
        let shared = AlertContent.reminderButtons(r, store: store, style: .hairline)
        let shown = try live(id).buttons
        XCTAssertEqual(shown.map(\.title), shared.map { $0.action.title })
        XCTAssertEqual(shown.map(\.symbol), shared.map { $0.action.symbol })
        XCTAssertEqual(shown.map(\.tip), shared.map { $0.action.tip })
        XCTAssertEqual(shown.map(\.disabled), shared.map { $0.action.disabled })
        XCTAssertEqual(shown.first { $0.id == "snoozeOptions" }?.menu?.map(\.title),
                       Remind.Option.snooze.map(\.title) + ["Custom…"])
    }

    func testPreviousOccurrenceCannotActAfterRollRescheduleOrDelete() throws {
        for rolled in [true, false] {
            let store = Fixtures.sampleStore()
            let id = "1a2b3c4d"
            let original = try XCTUnwrap(store.reminder(id))
            store.presentReminderNotice(original)
            let entry = try XCTUnwrap(store.history.loadNow().entries.first)
            let app = NoticeHistoryApp(live: { HistoryActions.reminder($0, store: store) })
            let staleDismiss = try XCTUnwrap(app.live(entry).buttons.first { $0.id == "dismiss" }?.run)
            store.change(nil, by: rolled ? .clock : .app) { list in list[0].dueAt.addTimeInterval(3_600) }
            let moved = try XCTUnwrap(store.history.loadNow().entries.first)
            XCTAssertEqual(app.live(moved).buttons.map(\.id), ["details"])
            XCTAssertEqual(app.live(moved).why, rolled ? "It has moved on to its next time." : "Its time was changed.")
            XCTAssertFalse(app.invoke("dismiss", for: moved))
            staleDismiss()
            XCTAssertEqual(store.reminder(id)?.status, .scheduled)

            store.undoManager.beginUndoGrouping()
            store.delete([id])
            store.undoManager.endUndoGrouping()
            XCTAssertFalse(app.invoke("copy", for: moved))
            XCTAssertEqual(app.live(moved).why, "The reminder was deleted.")
        }
    }

    func testDismissedRunSucceedsOnceWithoutUndoOrARepeat() async throws {
        for repeats in [false, true] {
            let store = Fixtures.historyStore()
            let id = "1a2b3c4d"
            store.change(nil) { list in
                let i = list.firstIndex { $0.id == id }!
                list[i].repeating = repeats ? Repeat(.every(1, .d)) : nil
                list[i].auto = true
                list[i].automaticRunAt = store.now.addingTimeInterval(-3_600)
            }
            store.fixtureAllowsAutomaticRuns = true
            let original = try XCTUnwrap(store.reminder(id))
            let due = String(ReminderNotices.seconds(original.dueAt))
            var calls: [Reminder] = []
            store.fixtureRun = { calls.append($0); return nil }
            XCTAssertNil(store.run(id))
            XCTAssertNil(store.run(id, automatic: true, historyDue: due))
            XCTAssertNil(store.run(id, historyDue: "0"))
            let running = try XCTUnwrap(store.run(id, historyDue: due))
            XCTAssertNil(store.run(id, historyDue: due))
            XCTAssertEqual(store.reminder(id)?.status, .dismissed)
            let error = await running.value
            XCTAssertNil(error)
            XCTAssertEqual(calls, [original])
            let done = try XCTUnwrap(store.reminder(id))
            XCTAssertEqual(done.status, .done)
            XCTAssertEqual(done.closedBy, "launch")
            XCTAssertNil(done.repeating)
            XCTAssertNil(done.automaticRunAt)
            XCTAssertEqual(store.reminders.count, 8)
            XCTAssertFalse(store.undoManager.canUndo)
            XCTAssertFalse(store.launching.contains(id))
            XCTAssertEqual(store.history.loadNow().entries.first?.outcomeStep?.what, .runStarted)
        }
    }

    func testDismissedFailureRemainsClosedAndCanBeRetried() async throws {
        let store = Fixtures.historyStore()
        let id = "1a2b3c4d"
        let r = try XCTUnwrap(store.reminder(id))
        store.fixtureRun = { _ in "made-up error" }
        let running = try XCTUnwrap(store.run(id, historyDue: String(ReminderNotices.seconds(r.dueAt))))
        let error = await running.value
        XCTAssertEqual(error, "made-up error")
        XCTAssertEqual(store.reminder(id), r)
        let entry = try XCTUnwrap(store.history.loadNow().entries.first)
        XCTAssertEqual(entry.outcomeStep?.what, .runFailed)
        XCTAssertFalse(entry.steps.contains { $0.code == "reopened" })
        XCTAssertFalse(store.undoManager.canUndo)
        let live = HistoryActions.reminder(entry, store: store)
        XCTAssertTrue(live.currentFailure)
        XCTAssertEqual(live.buttons.filter(\.prominent).map(\.title), ["Try Again"])
    }

    func testHistoryRunFinishingAfterAnEditLeavesTheNewTimeAlone() async throws {
        let store = Fixtures.historyStore()
        let id = "1a2b3c4d"
        let original = try XCTUnwrap(store.reminder(id))
        var moved = original
        moved.dueAt.addTimeInterval(86_400)
        store.fixtureRun = { _ in
            store.change(nil) { list in list[list.firstIndex { $0.id == id }!] = moved }
            return nil
        }
        let running = try XCTUnwrap(store.run(id, historyDue: String(ReminderNotices.seconds(original.dueAt))))
        _ = await running.value
        XCTAssertEqual(store.reminder(id), moved)
    }

    func testASnoozeDuringAHistoryRunStays() async throws {
        let store = Fixtures.historyStore()
        let id = "4d5e6f70"
        let r = try XCTUnwrap(store.reminder(id))
        store.fixtureRun = { _ in
            store.snooze([id], .hour1)
            return nil
        }
        let running = try XCTUnwrap(store.run(id, historyDue: String(ReminderNotices.seconds(r.dueAt))))
        _ = await running.value
        XCTAssertEqual(store.reminder(id)?.status, .scheduled)
        XCTAssertNotNil(store.reminder(id)?.snoozedUntil)
    }

    func testNoActionWhileAnAutomaticRunWaits() async throws {
        let store = Fixtures.historyStore()
        let id = "4d5e6f70"
        let entry = try XCTUnwrap(store.history.loadNow().entries.first { $0.refs["reminder"] == id })
        store.automaticRunner = { _ in }
        store.queueAutomatic([id])
        XCTAssertEqual(HistoryActions.reminder(entry, store: store).buttons.map(\.id), ["details"])
    }

    func testASnoozeStopsAWaitingAutomaticRun() async throws {
        let store = Fixtures.historyStore()
        let id = "4d5e6f70"
        store.snooze([id], .hour1)
        var ran = 0
        store.fixtureRun = { _ in ran += 1; return nil }
        XCTAssertNil(store.run(id, automatic: true))
        XCTAssertEqual(ran, 0)
        XCTAssertEqual(store.reminder(id)?.status, .scheduled)
    }

    func testADismissedReminderRunsWhatItsPopupOffered() async throws {
        let store = Fixtures.historyStore()
        let id = "1a2b3c4d"
        store.change(nil) { list in
            let i = list.firstIndex { $0.id == id }!
            list[i].lateRules = [try! LateRule.parse("1m", "command=echo late")]
            list[i].handledAt = list[i].fireAt.addingTimeInterval(120)
        }
        let r = try XCTUnwrap(store.reminder(id))
        let entry = try XCTUnwrap(store.history.loadNow().entries.first { $0.refs["reminder"] == id })
        XCTAssertEqual(HistoryActions.reminder(entry, store: store).buttons.first?.title, "Run Command")
        var ran: [String?] = []
        store.fixtureRun = { ran.append($0.command); return nil }
        let running = try XCTUnwrap(store.run(id, historyDue: String(ReminderNotices.seconds(r.dueAt))))
        _ = await running.value
        XCTAssertEqual(ran, ["echo late"])
    }

    /// The file keeps whole seconds, the app's memory the fraction: the button must still find its reminder.
    func testAButtonWorksOnATimeWithAFraction() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = Store(file: ReminderStore(url: folder.appendingPathComponent("reminders.json")), mode: .demo)
        let due = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) - 30 + 0.7)
        let r = Reminder(id: "abcd1234", title: "Check the build", dueAt: due, createdAt: due, createdBy: "user")
        store.undoManager.groupsByEvent = false
        store.change(nil) { $0 = [r] }
        store.presentReminderNotice(r)
        let entry = try XCTUnwrap(store.history.loadNow().entries.first)
        store.undoManager.beginUndoGrouping()
        XCTAssertTrue(NoticeHistoryApp(live: { HistoryActions.reminder($0, store: store) }).invoke("done", for: entry))
        store.undoManager.endUndoGrouping()
        XCTAssertEqual(store.reminder(r.id)?.status, .done)
    }

    func testClosedCommandOnlyClearsTheRepeatOnSuccess() throws {
        let now = Date()
        var r = Reminder(id: "abcd1234", title: "Build", dueAt: now, createdAt: now, createdBy: "user")
        r.status = .dismissed
        r.action = .command
        r.repeating = Repeat(.every(1, .d))
        let failure = r.ranCommand(status: 1, startedAt: now, now: now, fromClosed: true)
        XCTAssertEqual(failure.status, .dismissed)
        XCTAssertEqual(failure.repeating, r.repeating)
        XCTAssertEqual(failure.exitStatus, 1)
        var list = [r.ranCommand(status: 0, startedAt: now, now: now, fromClosed: true)]
        Reminder.followSeries(&list, now: now)
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].closedBy, "launch")
        XCTAssertEqual(list[0].status, .done)
        XCTAssertNil(list[0].repeating)
        XCTAssertNotNil(list[0].lastLogName)
    }

    func testHistoryPageFollowsCommandLineWrites() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("reminders.json")
        let store = Store(file: ReminderStore(url: url), mode: .demo)
        let now = Date()
        let r = Reminder(id: "abcd1234", title: "Check the build", dueAt: now.addingTimeInterval(-30), createdAt: now, createdBy: "user")
        store.change(nil) { $0 = [r] }
        store.presentReminderNotice(r)
        store.history.flush()
        let window = harness(HistoryPage(store: store, search: .constant("")))
        defer { window.close() }
        settle(window)
        let clock = ContinuousClock()
        let initial = clock.now.advanced(by: .seconds(2))
        while store.historyFeed.loading, clock.now < initial { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(store.historyFeed.loaded.entries.first?.outcomeStep?.code, "due")
        XCTAssertFalse(store.history.changedOnDisk())

        let cli = ReminderStore(url: url, repair: false)
        let env = ["HOME": folder.path]
        XCTAssertEqual(CLI.run(["edit", r.id, "--in", "1h"], store: cli, env: env, now: now).status, 0)
        XCTAssertTrue(store.history.changedOnDisk())
        let deadline = clock.now.advanced(by: .seconds(2))
        while store.historyFeed.loaded.entries.first?.outcomeStep?.code != "rescheduled", clock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let entry = try XCTUnwrap(store.historyFeed.loaded.entries.first)
        XCTAssertEqual(entry.outcomeStep?.code, "rescheduled")
        XCTAssertFalse(store.history.changedOnDisk())
        XCTAssertEqual(HistoryActions.reminder(entry, store: store).buttons.map(\.id), ["details"])
    }

    func testHistoryDaysAndLowering() {
        let store = Fixtures.emptyStore()
        let now = Date()
        for day in [0, 2, 8, 364, 366] {
            let at = now.addingTimeInterval(-Double(day) * 86_400)
            store.history.presentNow(NoticeEntry(kind: "remind", title: "Day \(day)"), at: at)
        }
        XCTAssertEqual(store.historyDays, 7)
        XCTAssertNil(store.setHistoryDays(365, at: now))
        XCTAssertEqual(store.historyDays, 365)
        XCTAssertEqual(store.countOlderHistory(days: 365, at: now), 1)
        XCTAssertEqual(store.countOlderHistory(days: 7, at: now), 3)
        XCTAssertEqual(store.history.loadNow().entries.count, 5, "counting leaves entries intact")
        XCTAssertEqual(NoticeDaysQuestion.Change(days: 7, count: 3).question, "Keeping history for 7 days will delete 3 entries.")
        XCTAssertNil(store.setHistoryDays(7, at: now))
        XCTAssertEqual(store.history.loadNow().entries.count, 2)
        XCTAssertEqual(store.countOlderHistory(days: 1, at: now), 1)
        XCTAssertEqual(NoticeDaysQuestion.Change(days: 1, count: 1).confirm, "Delete 1 Entry")
        XCTAssertNil(store.setHistoryDays(1, at: now))
        XCTAssertEqual(store.historyDays, 1)
        XCTAssertEqual(store.history.loadNow().entries.map(\.title), ["Day 0"])
        XCTAssertEqual(MainFilter.usageValue("history"), "default")
        XCTAssertEqual(MainFilter.usageValue("all"), "all")
    }

    func testPageSearchMissedAndVoiceOverSentence() throws {
        let store = Fixtures.historyStore()
        let feed = store.historyFeed
        func drawnTitles(search: String) -> Set<String> {
            var drawn: Set<String> = []
            let page = NoticeHistoryPage(feed: feed, app: NoticeHistoryApp(live: { entry in
                drawn.insert(entry.title)
                return HistoryActions.reminder(entry, store: store)
            }), search: .constant(search))
            let window = harness(page)
            defer { window.close() }
            settle(window)
            return drawn
        }

        let visible = drawnTitles(search: "")
        let first = try XCTUnwrap(feed.loaded.entries.first)
        XCTAssertEqual(first.spokenSummary(showing: false, words: HistoryActions.words),
                       "Check the deploy soak on staging, Resume Claude · deploy-soak, You dismissed it")
        XCTAssertTrue(visible.contains(first.title))
        let missed = feed.loaded.entries.filter { $0.outcome(showing: false) == .missed }
        XCTAssertEqual(missed.map(\.title), ["Clean up old feature flags"])
        XCTAssertEqual(missed.first?.spokenSummary(showing: false, words: HistoryActions.words),
                       "Clean up old feature flags, Reminder only, Missed: alerts were paused")
        XCTAssertEqual(drawnTitles(search: "  FLAKY integration suite  "), ["Re-run the flaky integration suite"])
        XCTAssertTrue(drawnTitles(search: "no matched notification").isEmpty)
    }

    func testCommandFOpensTheWindowToolbarSearch() throws {
        _ = NSApplication.shared
        let window = RemindersWindow(contentRect: NSRect(x: -16_000, y: -16_000, width: 650, height: 640),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let toolbar = TestToolbar("history-test")
        window.toolbar = toolbar.toolbar
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
        XCTAssertTrue(window.performKeyEquivalent(with: event))
        XCTAssertTrue(toolbar.search.started)
    }

    private final class TestWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }

    @MainActor private final class TestToolbar: NSObject, NSToolbarDelegate {
        final class Search: NSSearchToolbarItem {
            var started = false
            override func beginSearchInteraction() { started = true }
        }

        let search = Search(itemIdentifier: .init("history-search"))
        let toolbar: NSToolbar

        init(_ identifier: String) {
            toolbar = NSToolbar(identifier: identifier)
            super.init()
            toolbar.delegate = self
        }

        func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [search.itemIdentifier] }
        func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [search.itemIdentifier] }
        func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                     willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? { search }
    }

    private func harness(_ view: some View) -> NSWindow {
        _ = NSApplication.shared
        let frame = NSRect(x: -16_000, y: -16_000, width: 650, height: 640)
        let window = TestWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        return window
    }

    private func settle(_ window: NSWindow) {
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        if let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
        }
    }

    func testUpdatesShareOneEntryPerVersionAndOnlyTheOfferedVersionActs() throws {
        let store = Fixtures.emptyStore()
        let now = Date()
        store.recordUpdateNotice("3.1", event: .shown, at: now)
        store.recordUpdateNotice("3.1", event: .later(until: now.addingTimeInterval(3_600)), at: now)
        store.recordUpdateNotice("3.1", event: .shown, at: now)
        store.recordUpdateNotice("3.1", event: .closed, at: now)
        store.recordUpdateNotice("3.1", event: .openedWhatsNew, at: now)
        store.recordUpdateNotice("3.2", event: .shown, at: now.addingTimeInterval(86_400))
        let entries = store.history.loadNow().entries
        XCTAssertEqual(entries.map(\.title), ["Version 3.2 is ready", "Version 3.1 is ready"])
        let first = try XCTUnwrap(entries.last)
        XCTAssertEqual(first.steps.map(\.what), [.shown, .snoozed, .shownAgain, .closed, .acted])
        XCTAssertEqual(first.steps[1].until?.timeIntervalSince(now) ?? 0, 3_600, accuracy: 0.01)
        var offered: String? = "3.1"
        var opened = 0
        let app = NoticeHistoryApp(live: { HistoryActions.update($0, offered: offered, canOpen: true, open: { opened += 1 }) })
        XCTAssertTrue(app.invoke("whatsNew", for: first))
        offered = "3.2"
        XCTAssertFalse(app.invoke("whatsNew", for: first))
        XCTAssertEqual(opened, 1)
    }
}
