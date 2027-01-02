import XCTest
@testable import AgentRemindersCore

final class RunRecordTests: XCTestCase {
    private let noon = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ seconds: TimeInterval) -> Date { noon.addingTimeInterval(seconds) }

    private func row(_ id: String = "aaaa0001", due: TimeInterval = 0, fire: TimeInterval? = nil) -> Reminder {
        var r = Reminder(id: id, title: "Sample", dueAt: at(due), createdAt: noon, createdBy: "user")
        r.snoozedUntil = fire.map(at)
        return r
    }

    func testAPlannedTimeSharesAllItsFiresButASnoozeNeedsItsOwn() {
        var record = RunRecord()
        let run = record.begin(row(due: 0.2, fire: 60.1), by: .user, result: .ran, at: at(30.4))
        XCTAssertTrue(record.blocks(row(due: 0.8)))
        XCTAssertTrue(record.blocks(row(due: 0.8, fire: 60.9)))
        XCTAssertFalse(record.blocks(row(due: 1, fire: 60.9)))
        XCTAssertFalse(record.blocks(row(due: 0.8, fire: 61)))
        XCTAssertFalse(record.blocks(row(due: 0.8), except: run))
        XCTAssertFalse(record.blocks(row("bbbb0002")))
        XCTAssertEqual(record.runs.first?.at, at(30))
    }

    func testACutOffRunBlocksSnoozesUntilALaterRunEnds() {
        var record = RunRecord()
        let planned = row(), snoozed = row(fire: 60), later = row(fire: 120)
        let cut = record.begin(planned, by: .app, result: .missed, at: noon)
        let click = record.begin(snoozed, by: .user, result: .started, at: at(60))
        XCTAssertEqual(record.interruption(of: later), .missed)
        XCTAssertTrue(record.blocks(later, except: click))
        XCTAssertFalse(record.blocks(later, except: cut))
        record.end(click, .failed)
        XCTAssertNil(record.interruption(of: later))
        XCTAssertFalse(record.blocks(later))
        XCTAssertTrue(record.blocks(planned))
        XCTAssertTrue(record.blocks(snoozed))
        record.end(click, nil)
        XCTAssertEqual(record.interruption(of: later), .missed)
        XCTAssertTrue(record.blocks(later))
        record.end(UUID(), .ran)
        XCTAssertEqual(record.runs.map(\.id), [cut])

        let unknown = record.begin(snoozed, by: .app, result: .unknown, at: at(59))
        XCTAssertEqual(record.interruption(of: later), .unknown)
        XCTAssertTrue(record.blocks(later))
        record.end(unknown, .ran)
        XCTAssertNil(record.interruption(of: later))
    }

    func testSpentSlotsCountOnceEachOnTheScheduleAcrossASnooze() throws {
        var record = RunRecord()
        let r = row(due: 0.8, fire: 181)
        var repeating = r
        repeating.repeating = Repeat(.cron(try Cron("* * * * *")))
        for (due, result): (TimeInterval, RunRecord.Result) in [
            (0, .started), (60, .ran), (60.3, .started), (61, .ran), (120.8, .failed),
            (180, .unknown), (240, .missed), (300, .waiting), (360, .doubt), (420, .ran), (480, .failed),
        ] {
            record.begin(row(due: due, fire: due + 600), by: .app, result: result, at: noon)
        }
        record.begin(row("bbbb0002", due: 240), by: .user, result: .ran, at: noon)
        XCTAssertTrue(record.isSpent(r))
        XCTAssertFalse(record.isSpent(row(due: 240)))
        XCTAssertFalse(record.isSpent(row(due: 300)))
        XCTAssertFalse(record.isSpent(row(due: 360)))
        XCTAssertEqual(record.spentSlots(of: repeating, before: at(420.9)), [at(60), at(120), at(180)])
        XCTAssertEqual(record.spentSlots(of: r, before: at(420)), [])
    }

    func testCutOffLeavesThisProcessRunsAloneAndCanSettleByID() {
        var record = RunRecord()
        let waiting = record.begin(row(), by: .app, result: .waiting, at: noon)
        let started = record.begin(row(), by: .user, result: .started, at: noon)
        let own = record.begin(row(), by: .app, result: .started, at: noon)
        record.begin(row(), by: .app, result: .failed, at: noon)
        let cut = record.cutOff(except: [own])
        XCTAssertEqual(cut.map(\.id), [waiting, started])
        XCTAssertEqual(cut.map(\.result), [.missed, .unknown])
        XCTAssertEqual(record.cutOff(except: [own]), [])
        record.end(started, .ran)
        XCTAssertEqual(record.runs.map(\.result), [.missed, .ran, .started, .failed])
    }

    func testFollowKeepsTheRootAndSharesTimesWithReopenedOccurrences() {
        var record = RunRecord()
        let parent = row(), child = row("bbbb0002", due: 60), grandchild = row("cccc0003", due: 120)
        record.follow(child: child.id, parent: parent.id)
        record.follow(child: grandchild.id, parent: child.id)
        XCTAssertEqual(record.series, [child.id: parent.id, grandchild.id: parent.id])
        let run = record.begin(grandchild, by: .user, result: .ran, at: noon)
        XCTAssertEqual(record.runs.first?.reminder, grandchild.id)
        XCTAssertFalse(record.blocks(parent))
        XCTAssertTrue(record.blocks(row(due: 120.6)))
        XCTAssertTrue(record.isSpent(row(child.id, due: 120)))
        record.end(run, nil)
        XCTAssertFalse(record.blocks(grandchild))
    }

    func testTheSeriesMapIsTheOnlySourceForAnEntry() throws {
        let parent = row(), child = row("bbbb0002", due: 60)
        let text = """
            {"version":1,"series":{"bbbb0002":"aaaa0001"},"runs":[
              {"id":"00000000-0000-0000-0000-000000000001","reminder":"bbbb0002","series":"cccc0003",
               "due":"2027-01-15T08:01:00Z","fire":"2027-01-15T08:01:00Z",
               "by":"app","at":"2027-01-15T08:00:00Z","result":"ran"}]}
            """
        var record = try ReminderStore.decoder.decode(RunRecord.self, from: Data(text.utf8))
        XCTAssertTrue(record.blocks(child))
        XCTAssertTrue(record.blocks(row(parent.id, due: 60)))
        XCTAssertFalse(record.blocks(row("cccc0003", due: 60)))

        record.prune([], now: noon)
        XCTAssertEqual(record.series, [child.id: parent.id])
        let saved = try ReminderStore.encoder.encode(record)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        let runs = try XCTUnwrap(json["runs"] as? [[String: Any]])
        XCTAssertNil(runs.first?["series"])
        XCTAssertEqual(try ReminderStore.decoder.decode(RunRecord.self, from: saved), record)
    }

    func testPruneKeepsASlotAheadOfASleepingRepeatAndOnlyDropsDeadLinks() {
        var record = RunRecord()
        let day = 86_400.0
        let old = at(-32 * day)
        let parent = row(), child = row("bbbb0002", due: -32 * day)
        var sleeping = row("cccc0003", due: -33 * day)
        sleeping.repeating = Repeat(.every(1, .d))
        let live = row("dddd0004", due: -33 * day)
        record.follow(child: child.id, parent: parent.id)
        record.follow(child: sleeping.id, parent: parent.id)
        record.follow(child: live.id, parent: parent.id)
        record.follow(child: "eeee0005", parent: parent.id)
        let ahead = record.begin(child, by: .app, result: .ran, at: old)
        let atDue = record.begin(live, by: .app, result: .ran, at: old)
        let atCutoff = record.begin(row(due: -33 * day), by: .user, result: .ran, at: at(-31 * day))
        let futureFire = record.begin(row(due: -33 * day, fire: 60), by: .user, result: .ran, at: old)
        record.begin(row(due: -34 * day), by: .app, result: .ran, at: old)
        record.prune([sleeping, live], now: noon)
        XCTAssertEqual(record.runs.map(\.id), [ahead, atDue, atCutoff, futureFire])
        XCTAssertEqual(record.series, [child.id: parent.id, sleeping.id: parent.id, live.id: parent.id])
        record.prune([live], now: noon)
        XCTAssertEqual(record.runs.map(\.id), [atDue, atCutoff, futureFire])
        XCTAssertEqual(record.series, [live.id: parent.id])
    }

    func testCodingVersionWholeSecondsUnknownWordsAndDamage() throws {
        var record = RunRecord()
        record.begin(row(due: 0.7), by: .app, result: .started, at: at(1.2))
        let data = try ReminderStore.encoder.encode(record)
        XCTAssertEqual(try ReminderStore.decoder.decode(RunRecord.self, from: data), record)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"version\" : 1"))
        XCTAssertTrue(text.contains("2027-01-15T08:00:00Z"))
        let unknown = text.replacingOccurrences(of: "\"started\"", with: "\"unfamiliar\"")
        let decoded = try ReminderStore.decoder.decode(RunRecord.self, from: Data(unknown.utf8))
        XCTAssertEqual(decoded.interruption(of: row()), .unknown)
        for damaged in [
            text.replacingOccurrences(of: "\"started\"", with: "4"),
            text.replacingOccurrences(of: "\"app\"", with: "\"daemon\""),
            text.replacingOccurrences(of: "\"due\"", with: "\"other\""),
            text.replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 2"),
        ] {
            XCTAssertThrowsError(try ReminderStore.decoder.decode(RunRecord.self, from: Data(damaged.utf8)))
        }
    }

    func testDoubtWithoutTimesBlocksTheSeriesUntilALaterClick() throws {
        let data = Data("""
            {"version":1,"series":{"bbbb0002":"aaaa0001"},"runs":[
              {"id":"00000000-0000-0000-0000-000000000001","reminder":"aaaa0001",
               "by":"app","at":"2027-01-15T08:00:00Z","result":"doubt"}]}
            """.utf8)
        var record = try ReminderStore.decoder.decode(RunRecord.self, from: data)
        let otherTime = row("bbbb0002", due: 60, fire: 120)
        XCTAssertTrue(record.blocks(otherTime))
        XCTAssertFalse(record.isSpent(otherTime))
        record.begin(row(), by: .app, result: .ran, at: at(1))
        XCTAssertTrue(record.blocks(otherTime))
        let click = record.begin(row(), by: .user, result: .started, at: at(-1))
        XCTAssertTrue(record.blocks(otherTime))
        XCTAssertTrue(record.blocks(otherTime, except: click))
        for result: RunRecord.Result in [.doubt, .unknown, .missed] {
            record.end(click, result)
            XCTAssertTrue(record.blocks(otherTime))
            var pruned = record
            pruned.prune([otherTime], now: at(32 * 86_400))
            XCTAssertTrue(pruned.blocks(otherTime))
        }
        record.end(click, .failed)
        XCTAssertFalse(record.blocks(otherTime))
        record.end(click, nil)
        XCTAssertTrue(record.blocks(otherTime))
        record.prune([], now: at(32 * 86_400))
        XCTAssertTrue(record.blocks(row(due: 60)))
        XCTAssertNil(record.runs.first?.fire)
    }

    func testPruneDoesNotBringBackAnAnsweredDoubt() {
        let r = row()
        var record = RunRecord()
        record.lost([r])
        record.begin(r, by: .user, result: .ran, at: noon)
        record.prune([], now: at(32 * 86_400))
        XCTAssertTrue(record.runs.isEmpty)
        XCTAssertFalse(record.blocks(row(due: 60)))
    }

    func testATimedDoubtBlocksThePlannedTimeAndItsOwnSnoozeOnly() {
        var record = RunRecord()
        record.begin(row(fire: 60), by: .app, result: .doubt, at: noon)
        XCTAssertTrue(record.blockedByDoubt(row(fire: 60)))
        XCTAssertTrue(record.blockedByDoubt(row()))
        XCTAssertFalse(record.blocks(row(fire: 120)))
        record.begin(row(fire: 60), by: .user, result: .ran, at: noon)
        XCTAssertFalse(record.blockedByDoubt(row(fire: 60)))
    }

    func testFoldersAndLinksAtTheRecordPathAreLeftAlone() throws {
        try withStore { store, folder, recordURL in
            let r = row()
            store.mutate { $0.reminders = [r] }
            let url = try XCTUnwrap(store.url)
            let before = try Data(contentsOf: url)
            let other = folder.appendingPathComponent("other.json")
            let data = try Data(contentsOf: recordURL)
            try data.write(to: other)
            try FileManager.default.removeItem(at: recordURL)
            try FileManager.default.createSymbolicLink(at: recordURL, withDestinationURL: other)
            XCTAssertNil(store.attempt { _ in XCTFail("must not follow the link") })
            XCTAssertTrue(store.failure?.contains(recordURL.path) == true)
            XCTAssertEqual(try Data(contentsOf: other), data)
            try FileManager.default.removeItem(at: recordURL)
            try FileManager.default.createDirectory(at: recordURL, withIntermediateDirectories: false)
            XCTAssertNil(store.attempt { _ in XCTFail("must not replace the folder") })
            XCTAssertTrue(store.failure?.contains(recordURL.path) == true)
            XCTAssertEqual(try Data(contentsOf: url), before)
        }
    }

    func testMovingOverProtectsOnlyTheSnoozeThatWasHandled() {
        for (handled, blocked) in [("08:01:00", true), ("08:00:59", false)] {
            let data = Data("""
                {"reminders":[{"id":"aaaa0001","dueAt":"2027-01-15T08:00:00Z","auto":true,
                "snoozedUntil":"2027-01-15T08:01:00Z","handledAt":"2027-01-15T\(handled)Z"}]}
                """.utf8)
            let record = RunRecord.movedOver(from: data)
            XCTAssertTrue(record.blockedByDoubt(row()))
            XCTAssertEqual(record.blockedByDoubt(row(fire: 60)), blocked)
            XCTAssertFalse(record.blocks(row(fire: 120)))
        }
    }

    private func withStore(_ body: (ReminderStore, URL, URL) throws -> Void) throws {
        let temp = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        let folder = temp.appendingPathComponent("run-record-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReminderStore(url: folder.appendingPathComponent("made-up.store"), patience: 0.01)
        let recordURL = try XCTUnwrap(store.runRecordURL)
        XCTAssertEqual(recordURL.lastPathComponent, "made-up-runs.json")
        try body(store, folder, recordURL)
    }

    func testRecordOnlyWritesPreserveTheBytesAndModeOfTheRemindersFile() throws {
        try withStore { store, _, recordURL in
            let url = try XCTUnwrap(store.url)
            let original = Data("{ \n  \"reminders\" : [], \"runRecord\" : 1 \n }\n".utf8)
            try ReminderStore.encoder.encode(RunRecord()).write(to: recordURL)
            try original.write(to: url)
            let r = row()
            XCTAssertNotNil(store.attempt { $0.runs.begin(r, by: .user, result: .started, at: noon) })
            XCTAssertEqual(try Data(contentsOf: url), original)
            XCTAssertTrue(ReminderStore(url: url).load().runs.blocks(r))
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: recordURL.path)[.posixPermissions] as? Int, 0o600)
            let encoded = try ReminderStore.encoder.encode(store.load())
            XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("\"runs\""))
        }
        let memory = ReminderStore(url: nil)
        memory.mutate { $0.runs.begin(row(), by: .user, result: .started, at: noon) }
        XCTAssertTrue(memory.load().runs.blocks(row()))
    }

    func testRecordIsSavedBeforeAnAttemptToReplaceTheRemindersFile() throws {
        try withStore { store, _, recordURL in
            let url = try XCTUnwrap(store.url)
            let r = row()
            store.mutate { $0.reminders = [r] }
            let before = try Data(contentsOf: url)
            let beforeRuns = try Data(contentsOf: recordURL)
            var seen: RunRecord?
            store.beforeReplacingReminders = {
                seen = try? ReminderStore.decoder.decode(RunRecord.self, from: Data(contentsOf: recordURL))
                XCTAssertEqual(try? Data(contentsOf: url), before)
            }
            XCTAssertEqual(chflags(url.path, UInt32(UF_IMMUTABLE)), 0)
            defer { XCTAssertEqual(chflags(url.path, 0), 0) }
            store.mutate {
                $0.reminders[0].title = "Changed"
                $0.runs.begin(r, by: .user, result: .started, at: noon)
            }
            XCTAssertNotNil(store.failure)
            XCTAssertEqual(try Data(contentsOf: url), before)
            XCTAssertTrue(seen?.blocks(r) == true, "the entry was on disk before trying to replace the reminders")
            XCTAssertEqual(try Data(contentsOf: recordURL), beforeRuns, "restored after the reminders write failed")
        }
    }

    func testAForeignRecordFileRefusesChanges() throws {
        try withStore { store, _, recordURL in
            let foreign = Data(#"{"version":0,"runs":[],"series":{},"reminders":[]}"#.utf8)
            try foreign.write(to: recordURL)
            let r = row()
            store.mutate {
                XCTFail("must refuse the change")
                $0.reminders = [r]
            }
            XCTAssertTrue(store.failure?.contains(recordURL.path) == true)
            XCTAssertTrue(store.load().reminders.isEmpty)
            XCTAssertEqual(store.load().runs, RunRecord())
            XCTAssertEqual(try Data(contentsOf: recordURL), foreign)
        }
    }

    func testTheCLILinksEachSuccessorToTheRootInTheSameRecord() throws {
        try withStore { store, folder, _ in
            var parent = row()
            parent.repeating = Repeat(.every(1, .h))
            store.mutate {
                $0.reminders = [parent]
                $0.runs.begin(row(due: 7_200), by: .user, result: .ran, at: noon)
            }
            let env = ["HOME": folder.path]
            XCTAssertEqual(CLI.run(["done", parent.id], store: store, env: env, now: noon).status, 0)
            let child = try XCTUnwrap(store.load().reminders.first { $0.status == .scheduled })
            XCTAssertEqual(CLI.run(["done", child.id], store: store, env: env, now: at(3600)).status, 0)
            let saved = store.load()
            let grandchild = try XCTUnwrap(saved.reminders.first { $0.status == .scheduled })
            XCTAssertEqual(saved.runs.series, [child.id: parent.id, grandchild.id: parent.id])
            XCTAssertTrue(saved.runs.blocks(grandchild))
        }
    }

    func testAReadOnlyFolderRefusesARecordSave() throws {
        try withStore { store, folder, recordURL in
            let r = row()
            store.mutate { $0.reminders = [r] }
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
            XCTAssertNil(store.attempt { $0.runs.begin(r, by: .user, result: .started, at: noon) })
            XCTAssertTrue(store.failure?.contains(recordURL.path) == true)
            XCTAssertTrue(store.isDenied)
            XCTAssertTrue(FileManager.default.fileExists(atPath: recordURL.path))
            XCTAssertEqual(store.load().runs, RunRecord())
            XCTAssertEqual(store.load().reminders, [r])
        }
    }
}
