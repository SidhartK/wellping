import XCTest
@testable import WellPing

/// `DayKey` is the highest-consequence pure logic in the app: every event, every
/// calendar cell, and every future feature row is grouped by its output. A bug
/// here mis-dates data silently and is close to unrecoverable after the fact.
final class DayKeyTests: XCTestCase {

    private let dayStartHour = 6

    private func date(_ iso: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd HH:mm"
        f.timeZone = .current
        return f.date(from: iso)!
    }

    func testMiddayBelongsToItsOwnDay() {
        XCTAssertEqual(DayKey.of(date("2026-07-22 14:00"), dayStartHour: dayStartHour), "2026-07-22")
    }

    /// The case the whole `dayStartHour` mechanism exists for: a check-in
    /// finished after midnight belongs to the day you were still awake in.
    func testAfterMidnightBelongsToPreviousDay() {
        XCTAssertEqual(DayKey.of(date("2026-07-23 00:20"), dayStartHour: dayStartHour), "2026-07-22")
        XCTAssertEqual(DayKey.of(date("2026-07-23 05:59"), dayStartHour: dayStartHour), "2026-07-22")
    }

    func testDayStartHourIsTheBoundary() {
        XCTAssertEqual(DayKey.of(date("2026-07-23 06:00"), dayStartHour: dayStartHour), "2026-07-23")
    }

    func testBoundaryMovesWithSetting() {
        // An early riser: 5am is already the new day.
        XCTAssertEqual(DayKey.of(date("2026-07-23 05:00"), dayStartHour: 4), "2026-07-23")
        // A night owl: 5am is still yesterday.
        XCTAssertEqual(DayKey.of(date("2026-07-23 05:00"), dayStartHour: 9), "2026-07-22")
    }

    func testOffsetMovesWholeDays() {
        XCTAssertEqual(DayKey.offset("2026-07-22", by: -1), "2026-07-21")
        XCTAssertEqual(DayKey.offset("2026-07-22", by: 3), "2026-07-25")
    }

    /// Month and year boundaries are where naive string arithmetic breaks.
    func testOffsetCrossesMonthAndYearBoundaries() {
        XCTAssertEqual(DayKey.offset("2026-08-01", by: -1), "2026-07-31")
        XCTAssertEqual(DayKey.offset("2027-01-01", by: -1), "2026-12-31")
        XCTAssertEqual(DayKey.offset("2028-02-28", by: 1), "2028-02-29")   // leap year
    }

    func testKeysSortChronologicallyAsStrings() {
        // The calendar and backfill logic both rely on this, since they compare
        // and sort day keys as plain strings rather than parsing them.
        let keys = ["2026-07-09", "2026-07-10", "2026-06-30", "2026-12-01"]
        XCTAssertEqual(keys.sorted(), ["2026-06-30", "2026-07-09", "2026-07-10", "2026-12-01"])
    }

    func testRoundTripThroughDate() {
        let key = "2026-07-22"
        let parsed = DayKey.date(from: key)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(DayKey.of(parsed!.addingTimeInterval(12 * 3600), dayStartHour: dayStartHour), key)
    }
}

final class DayPartTests: XCTestCase {

    func testBucketsCoverTheDay() {
        XCTAssertEqual(DayPart.of(hour: 8, dayStartHour: 6), .morning)
        XCTAssertEqual(DayPart.of(hour: 13, dayStartHour: 6), .afternoon)
        XCTAssertEqual(DayPart.of(hour: 19, dayStartHour: 6), .evening)
        XCTAssertEqual(DayPart.of(hour: 23, dayStartHour: 6), .night)
    }

    /// Hours before the day start belong to the previous logical day's night —
    /// otherwise a 2am snack would be filed under "morning".
    func testPreDawnIsNight() {
        XCTAssertEqual(DayPart.of(hour: 2, dayStartHour: 6), .night)
        XCTAssertEqual(DayPart.of(hour: 5, dayStartHour: 6), .night)
    }

    func testBoundariesFollowDayStartHour() {
        // With a 9am start, 7am is still the previous night rather than morning.
        XCTAssertEqual(DayPart.of(hour: 7, dayStartHour: 9), .night)
        XCTAssertEqual(DayPart.of(hour: 10, dayStartHour: 9), .morning)
    }
}
