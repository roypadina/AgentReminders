import XCTest
@testable import AgentRemindersCore

final class WhenTests: XCTestCase {
    /// New York: DST starts 2026-03-08 02:00 and ends 2026-11-01 02:00.
    var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }()

    func local(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }

    func testDurations() throws {
        XCTAssertEqual(try When.duration("90m"), 5400)
        XCTAssertEqual(try When.duration("3h"), 10_800)
        XCTAssertEqual(try When.duration("3d"), 259_200)
        XCTAssertEqual(try When.duration("1w"), 604_800)
        XCTAssertEqual(try When.duration("1d12h"), 129_600)
        XCTAssertEqual(try When.duration("1m"), 60, "the minimum")
        XCTAssertEqual(try When.duration("366d"), 366 * 86_400, "the maximum")
        for bad in ["", "0m", "367d", "53w", "3", "d3", "3x", "3d 2h", "-3d", "3.5h", "1d12"] {
            XCTAssertThrowsError(try When.duration(bad), bad)
        }
    }

    func testAtForms() throws {
        let now = local(2026, 12, 9, 14, 5)
        XCTAssertEqual(try When.date("2026-12-12 09:30", now: now, calendar: calendar), local(2026, 12, 12, 9, 30))
        XCTAssertEqual(try When.date("2026-12-12", now: now, calendar: calendar), local(2026, 12, 12, 9, 0), "a date alone is 9:00")
        XCTAssertEqual(try When.date("15:00", now: now, calendar: calendar), local(2026, 12, 9, 15, 0), "later today")
        XCTAssertEqual(try When.date("09:00", now: now, calendar: calendar), local(2026, 12, 10, 9, 0), "passed today: tomorrow")
        XCTAssertEqual(try When.date("2026-12-12T07:00:00Z", now: now, calendar: calendar), Date(timeIntervalSince1970: 1_797_058_800))
        XCTAssertEqual(try When.date("2026-12-12T09:00:00+02:00", now: now, calendar: calendar), Date(timeIntervalSince1970: 1_797_058_800))
    }

    func testAtRefusesPastAndNonsense() {
        let now = local(2026, 12, 9, 14, 5)
        for bad in ["2026-12-09 14:05", "2026-12-08", "2025-01-01T00:00:00Z", "2026-02-30", "2026-12-12 24:00", "25:00", "tomorrow", "in 3 days",
                    "2026-12-12T07:00:00", "12/12/2026"] {
            XCTAssertThrowsError(try When.date(bad, now: now, calendar: calendar), bad)
        }
    }

    func testFiresIn() {
        XCTAssertEqual(When.firesIn(t0.addingTimeInterval(2 * 86_400 + 23 * 3600), now: t0), "2d 23h")
        XCTAssertEqual(When.firesIn(t0.addingTimeInterval(3 * 86_400), now: t0), "3d")
        XCTAssertEqual(When.firesIn(t0.addingTimeInterval(5 * 3600 + 600), now: t0), "5h 10m")
        XCTAssertEqual(When.firesIn(t0.addingTimeInterval(3600), now: t0), "1h")
        XCTAssertEqual(When.firesIn(t0.addingTimeInterval(45 * 60 + 10), now: t0), "45m")
        XCTAssertEqual(When.firesIn(t0.addingTimeInterval(20), now: t0), "now")
        XCTAssertEqual(When.firesIn(t0.addingTimeInterval(-600), now: t0), "now")
    }

    func testSnoozeOptionsAtDayEdges() {
        let late = local(2026, 12, 31, 23, 55)
        XCTAssertEqual(Remind.Option.minutes10.date(from: late, calendar: calendar), local(2027, 1, 1, 0, 5), "over midnight and the year")
        XCTAssertEqual(Remind.Option.tomorrow.date(from: late, calendar: calendar), local(2027, 1, 1, 9, 0))
        let early = local(2026, 12, 10, 0, 30)
        XCTAssertEqual(Remind.Option.tomorrow.date(from: early, calendar: calendar), local(2026, 12, 11, 9, 0), "tomorrow means the next day, even after midnight")
        XCTAssertEqual(Remind.Option.days3.date(from: early, calendar: calendar), local(2026, 12, 13, 9, 0))
        XCTAssertEqual(Remind.Option.week.date(from: early, calendar: calendar), local(2026, 12, 17, 9, 0))
    }

    func testSnoozeOptionsAcrossDST() {
        let beforeSpring = local(2026, 3, 7, 20, 0)
        XCTAssertEqual(Remind.Option.tomorrow.date(from: beforeSpring, calendar: calendar), local(2026, 3, 8, 9, 0), "9:00 wall clock after the jump")
        XCTAssertEqual(Remind.Option.tomorrow.date(from: beforeSpring, calendar: calendar).timeIntervalSince(beforeSpring), 12 * 3600, "a 23-hour day")
        XCTAssertEqual(Remind.Option.hours3.date(from: beforeSpring, calendar: calendar), beforeSpring.addingTimeInterval(3 * 3600), "hours stay hours")
        let beforeFall = local(2026, 10, 31, 20, 0)
        XCTAssertEqual(Remind.Option.tomorrow.date(from: beforeFall, calendar: calendar), local(2026, 11, 1, 9, 0))
        XCTAssertEqual(Remind.Option.week.date(from: beforeFall, calendar: calendar), local(2026, 11, 7, 9, 0))
    }

    func testOptionLists() {
        XCTAssertEqual(Remind.Option.snooze.map(\.title), ["10 Minutes", "1 Hour", "3 Hours", "Tomorrow at 9:00"])
        XCTAssertEqual(Remind.Option.quick, [.hour1, .tomorrow, .days3, .week])
    }

    func testLabel() {
        let now = local(2026, 12, 9, 14, 5)
        let en = Locale(identifier: "en_US")
        func label(_ date: Date) -> String {  // ICU puts a narrow no-break space before AM/PM
            Remind.label(date, now: now, calendar: calendar, locale: en).replacingOccurrences(of: "\u{202F}", with: " ")
        }
        XCTAssertEqual(label(local(2026, 12, 9, 15, 0)), "Today, 3:00 PM")
        XCTAssertEqual(label(local(2026, 12, 10, 9, 0)), "Tomorrow, 9:00 AM")
        XCTAssertEqual(label(local(2026, 12, 14, 9, 0)), "Mon, 9:00 AM")
        XCTAssertEqual(label(local(2026, 12, 24, 9, 0)), "Dec 24, 9:00 AM")
    }
}
