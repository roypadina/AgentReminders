import AgentRemindersCore
import XCTest
@testable import AgentReminders

/// How automatic runs and late rules show: the failed run's card, the ran note, the late and switch-off lines.
@MainActor
final class AutomationPanelTests: XCTestCase {
    func test_resolveAndNotes() {
        let store = Fixtures.automationStore()
        XCTAssertTrue(AlertPanels.resolve(.reminder("c0de0002"), store: store, styles: [:]) == (.hairline, true), "a failed automatic run is the card")
        XCTAssertTrue(AlertPanels.resolve(.ran("c0de0005"), store: store, styles: [:]) == (.capsule, false))
        XCTAssertTrue(AlertPanels.resolve(.ran("c0de0005"), store: store, styles: [.ranAutomatically: .hairline]) == (.hairline, false))
        XCTAssertEqual(store.lateNote(store.reminder("c0de0004")!), "Late by 2h 10m · rule: remind only")
        XCTAssertNil(store.lateNote(store.reminder("c0de0003")!), "the switch is on")
        XCTAssertEqual(store.reminder("c0de0004")?.effective.context, "New Claude session · ~/Code/app")
        let off = Fixtures.automationStore(allowed: false)
        XCTAssertEqual(off.lateNote(off.reminder("c0de0003")!), "Set to run automatically — automatic runs are off (Settings)")
        XCTAssertTrue(AlertPanels.resolve(.reminder("c0de0003"), store: off, styles: [:]) == (.capsule, true), "the line opens it")
        XCTAssertNotNil(store.outputLog(store.reminder("c0de0005")!))
        XCTAssertNil(store.outputLog(store.reminder("c0de0001")!), "never ran")
        store.skippedAutomatic = ["c0de0003"]
        XCTAssertEqual(store.lateNote(store.reminder("c0de0003")!), "Not run automatically: too many were missed at once")
    }

    /// Automatic runs go one at a time, in order, also when a second pass queues more while one runs.
    func test_automaticRunsRunOneAtATime() async {
        let store = Fixtures.automationStore()
        var order: [String] = [], inFlight = 0, most = 0
        store.automaticRunner = { id in
            inFlight += 1
            most = max(most, inFlight)
            try? await Task.sleep(nanoseconds: 20_000_000)
            order.append(id)
            inFlight -= 1
        }
        store.queueAutomatic(["a", "b", "c"])
        XCTAssertEqual(store.runningAutomatically, ["a", "b", "c"], "no panel while waiting")
        try? await Task.sleep(nanoseconds: 10_000_000)
        store.queueAutomatic(["d"])
        for _ in 0..<200 where order.count < 4 { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(order, ["a", "b", "c", "d"])
        XCTAssertEqual(most, 1)
    }
}
