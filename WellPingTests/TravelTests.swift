import XCTest
@testable import WellPing

/// Time zones are the change most able to corrupt data silently.
///
/// A wrong day key is not visible in the UI — the day looks logged, just under
/// the wrong date — and it is unfixable after the fact because keys are frozen at
/// write time. So the invariants get tested directly rather than through a view.
final class ZoneTimelineTests: XCTestCase {

    private let london = TimeZone(identifier: "Europe/London")!
    private let tokyo = TimeZone(identifier: "Asia/Tokyo")!
    private let newYork = TimeZone(identifier: "America/New_York")!

    private func date(_ iso: String, in zone: TimeZone) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        f.timeZone = zone
        return f.date(from: iso)!
    }

    private func leg(
        _ depart: String, _ arrive: String, from: TimeZone, to: TimeZone
    ) -> TravelLeg {
        TravelLeg(
            id: UUID(),
            departAt: date(depart, in: from),
            arriveAt: date(arrive, in: to),
            fromZone: from,
            toZone: to,
            fromLabel: "A",
            toLabel: "B"
        )
    }

    // MARK: Which zone am I in

    func testZoneIsHomeBeforeAnyFlight() {
        let timeline = ZoneTimeline(homeZone: london, legs: [])
        XCTAssertEqual(timeline.zone(at: .now).identifier, "Europe/London")
    }

    /// **The zone switches on arrival, not departure.** During the flight you are
    /// still on origin time, which is what keeps the flight inside the departure
    /// day instead of falling into a gap between two days.
    func testZoneSwitchesAtArrivalNotDeparture() {
        let flight = leg("2026-07-10 11:00", "2026-07-11 07:00", from: london, to: tokyo)
        let timeline = ZoneTimeline(homeZone: london, legs: [flight])

        let midFlight = flight.departAt.addingTimeInterval(3 * 3600)
        XCTAssertEqual(timeline.zone(at: midFlight).identifier, "Europe/London")
        XCTAssertEqual(timeline.zone(at: flight.arriveAt).identifier, "Asia/Tokyo")
        XCTAssertNotNil(timeline.legInFlight(at: midFlight))
        XCTAssertNil(timeline.legInFlight(at: flight.arriveAt))
    }

    func testReturningHomeRestoresTheHomeZone() {
        let out = leg("2026-07-10 11:00", "2026-07-11 07:00", from: london, to: tokyo)
        let back = leg("2026-07-20 10:00", "2026-07-20 15:00", from: tokyo, to: london)
        let timeline = ZoneTimeline(homeZone: london, legs: [out, back])

        XCTAssertEqual(timeline.zone(at: date("2026-07-15 12:00", in: tokyo)).identifier, "Asia/Tokyo")
        XCTAssertEqual(timeline.zone(at: date("2026-07-25 12:00", in: london)).identifier, "Europe/London")
    }

    // MARK: The zone shift

    func testEastwardShiftIsPositiveAndWestwardNegative() {
        let east = leg("2026-07-10 11:00", "2026-07-11 07:00", from: london, to: tokyo)
        // London is BST (+1) in July, Tokyo +9, so +8.
        XCTAssertEqual(east.zoneShiftHours, 8, accuracy: 0.01)

        let west = leg("2026-07-10 11:00", "2026-07-10 14:00", from: london, to: newYork)
        // BST +1 to EDT −4.
        XCTAssertEqual(west.zoneShiftHours, -5, accuracy: 0.01)
    }

    func testDurationIsWallClockIndependent() {
        // Leaves London 11:00 BST (10:00 UTC), lands Tokyo 07:00 JST next day
        // (22:00 UTC) — twelve hours in the air despite the date changing.
        let flight = leg("2026-07-10 11:00", "2026-07-11 07:00", from: london, to: tokyo)
        XCTAssertEqual(flight.durationHours, 12, accuracy: 0.01)
    }

    // MARK: Jet lag

    /// Flying east leaves the body *behind* the clock, which is the negative
    /// direction. Getting this sign backwards would invert the whole hypothesis.
    func testFlyingEastLeavesTheBodyBehind() {
        let flight = leg("2026-07-10 11:00", "2026-07-11 07:00", from: london, to: tokyo)
        let timeline = ZoneTimeline(homeZone: london, legs: [flight])

        let onLanding = timeline.bodyClockOffsetHours(at: flight.arriveAt)
        XCTAssertEqual(onLanding, -8, accuracy: 0.01)
    }

    func testFlyingWestLeavesTheBodyAhead() {
        let flight = leg("2026-07-10 11:00", "2026-07-10 14:00", from: london, to: newYork)
        let timeline = ZoneTimeline(homeZone: london, legs: [flight])
        XCTAssertEqual(timeline.bodyClockOffsetHours(at: flight.arriveAt), 5, accuracy: 0.01)
    }

    func testJetLagIsZeroBeforeTheFlight() {
        let flight = leg("2026-07-10 11:00", "2026-07-11 07:00", from: london, to: tokyo)
        let timeline = ZoneTimeline(homeZone: london, legs: [flight])
        XCTAssertEqual(timeline.bodyClockOffsetHours(at: date("2026-07-01 12:00", in: london)), 0)
    }

    /// Debt is paid down over days and reaches exactly zero, never overshooting
    /// into "adjusted the wrong way".
    func testJetLagDecaysToZeroAndStops() {
        let flight = leg("2026-07-10 11:00", "2026-07-11 07:00", from: london, to: tokyo)
        let timeline = ZoneTimeline(homeZone: london, legs: [flight])

        let threeDaysLater = flight.arriveAt.addingTimeInterval(3 * 86_400)
        let partial = timeline.bodyClockOffsetHours(at: threeDaysLater)
        XCTAssertEqual(partial, -5, accuracy: 0.01)   // 8h at 1h/day eastward
        XCTAssertGreaterThan(partial, -8)

        let muchLater = flight.arriveAt.addingTimeInterval(40 * 86_400)
        XCTAssertEqual(timeline.bodyClockOffsetHours(at: muchLater), 0, accuracy: 1e-9)
    }

    /// Eastward is the hard direction, and the model has to say so or the
    /// asymmetry that every traveller notices is missing from the data.
    func testWestwardAdjustmentIsFasterThanEastward() {
        let east = leg("2026-07-10 11:00", "2026-07-11 07:00", from: london, to: tokyo)
        let west = leg("2026-07-10 11:00", "2026-07-10 14:00", from: london, to: newYork)

        let eastTimeline = ZoneTimeline(homeZone: london, legs: [east])
        let westTimeline = ZoneTimeline(homeZone: london, legs: [west])

        // Per day of recovery, west clears more of its debt than east does.
        let eastAfterADay = abs(eastTimeline.bodyClockOffsetHours(
            at: east.arriveAt.addingTimeInterval(86_400)
        )) / 8
        let westAfterADay = abs(westTimeline.bodyClockOffsetHours(
            at: west.arriveAt.addingTimeInterval(86_400)
        )) / 5
        XCTAssertLessThan(westAfterADay, eastAfterADay)
    }

    /// A second flight before the first is paid off must stack onto the
    /// *remaining* debt, not reset it.
    func testConsecutiveFlightsAccumulateRemainingDebt() {
        let out = leg("2026-07-10 11:00", "2026-07-11 07:00", from: london, to: tokyo)
        let onward = leg("2026-07-13 10:00", "2026-07-13 09:00", from: tokyo, to: london)
        let timeline = ZoneTimeline(homeZone: london, legs: [out, onward])

        // Two days into an 8h eastward debt, 6h remains; flying back west adds
        // +8, so the body ends up ahead rather than back at zero.
        let after = timeline.bodyClockOffsetHours(at: onward.arriveAt)
        XCTAssertGreaterThan(after, 0)
        XCTAssertLessThan(after, 8)
    }
}

/// Boarding-pass times are wall clocks, not instants. Getting this wrong is how
/// "8pm New York → 8am London" silently becomes a twelve-hour flight.
final class WallClockTests: XCTestCase {

    private let nyc = TimeZone(identifier: "America/New_York")!
    private let london = TimeZone(identifier: "Europe/London")!

    func testReinterpretKeepsTheNumbersOnTheClock() {
        let eightNYC = WallClock.instant(dayKey: "2026-08-16", hour: 20, minute: 0, zone: nyc)!
        let eightLondon = WallClock.reinterpret(eightNYC, from: nyc, to: london)
        XCTAssertEqual(WallClock.hourMinute(of: eightLondon, in: london).hour, 20)
        XCTAssertEqual(WallClock.hourMinute(of: eightLondon, in: london).minute, 0)
        XCTAssertNotEqual(eightNYC, eightLondon)
    }

    /// August 2026: EDT (UTC−4) and BST (UTC+1), a 5-hour gap. 8pm → 8am next
    /// morning is 12 hours on the clock minus 5 hours of shift = 7 hours in the air.
    func testOvernightNYCToLondonIsSevenHours() {
        let depart = WallClock.instant(dayKey: "2026-08-16", hour: 20, minute: 0, zone: nyc)!
        let arrive = WallClock.instant(dayKey: "2026-08-17", hour: 8, minute: 0, zone: london)!
        let flight = TravelLeg(
            id: UUID(), departAt: depart, arriveAt: arrive,
            fromZone: nyc, toZone: london, fromLabel: "NYC", toLabel: "LON"
        )
        XCTAssertEqual(flight.durationHours, 7, accuracy: 0.01)
        XCTAssertEqual(flight.zoneShiftHours, 5, accuracy: 0.01)
        XCTAssertTrue(flight.isRedEye)
    }

    /// Same-day westbound: leave London 11am, land NYC 2pm. Clock went backward;
    /// elapsed time is still eight hours.
    func testDaytimeWestboundIsNotARedEye() {
        let depart = WallClock.instant(dayKey: "2026-08-16", hour: 11, minute: 0, zone: london)!
        let arrive = WallClock.instant(dayKey: "2026-08-16", hour: 14, minute: 0, zone: nyc)!
        let flight = TravelLeg(
            id: UUID(), departAt: depart, arriveAt: arrive,
            fromZone: london, toZone: nyc, fromLabel: "LON", toLabel: "NYC"
        )
        XCTAssertEqual(flight.durationHours, 8, accuracy: 0.01)
        XCTAssertFalse(flight.isRedEye)
        XCTAssertEqual(flight.zoneShiftHours, -5, accuracy: 0.01)
    }

    func testZoneStaysOriginUntilArrival() {
        let depart = WallClock.instant(dayKey: "2026-08-16", hour: 20, minute: 0, zone: nyc)!
        let arrive = WallClock.instant(dayKey: "2026-08-17", hour: 8, minute: 0, zone: london)!
        let flight = TravelLeg(
            id: UUID(), departAt: depart, arriveAt: arrive,
            fromZone: nyc, toZone: london, fromLabel: "NYC", toLabel: "LON"
        )
        let timeline = ZoneTimeline(homeZone: nyc, legs: [flight])
        let dinner = WallClock.instant(dayKey: "2026-08-16", hour: 21, minute: 0, zone: nyc)!
        XCTAssertEqual(timeline.zone(at: dinner).identifier, "America/New_York")
        XCTAssertNotNil(timeline.legInFlight(at: dinner))
        XCTAssertEqual(timeline.zone(at: arrive).identifier, "Europe/London")
    }

    func testRedEyeArrivesOnTheWakeDay() {
        let depart = WallClock.instant(dayKey: "2026-08-16", hour: 20, minute: 0, zone: nyc)!
        let arrive = WallClock.instant(dayKey: "2026-08-17", hour: 8, minute: 0, zone: london)!
        let flight = TravelLeg(
            id: UUID(), departAt: depart, arriveAt: arrive,
            fromZone: nyc, toZone: london, fromLabel: "NYC", toLabel: "LON"
        )
        let timeline = ZoneTimeline(homeZone: nyc, legs: [flight])
        let found = timeline.redEyeArriving(on: "2026-08-17", dayStartHour: 6)
        XCTAssertEqual(found?.id, flight.id)
        XCTAssertNil(timeline.redEyeArriving(on: "2026-08-16", dayStartHour: 6))
    }

    func testSleepClocksFormatInBothZones() {
        let depart = WallClock.instant(dayKey: "2026-08-16", hour: 20, minute: 0, zone: nyc)!
        let arrive = WallClock.instant(dayKey: "2026-08-17", hour: 8, minute: 0, zone: london)!
        let flight = TravelLeg(
            id: UUID(), departAt: depart, arriveAt: arrive,
            fromZone: nyc, toZone: london, fromLabel: "NYC", toLabel: "LON"
        )
        let bed = WallClock.instant(dayKey: "2026-08-16", hour: 22, minute: 0, zone: nyc)!
        let wake = WallClock.instant(dayKey: "2026-08-17", hour: 7, minute: 0, zone: london)!
        let text = EventFormat.sleepInterval(
            start: bed, end: wake,
            timeline: ZoneTimeline(homeZone: nyc, legs: [flight]),
            dayZone: london
        )
        XCTAssertTrue(text.contains("New York"), text)
        XCTAssertTrue(text.contains("London"), text)
    }
}

/// Day keys must be produced in the zone the day was lived in.
final class ZonedDayKeyTests: XCTestCase {

    private let tokyo = TimeZone(identifier: "Asia/Tokyo")!
    private let london = TimeZone(identifier: "Europe/London")!

    /// The same instant is a different logical day depending on where you are —
    /// which is the entire reason `DayKey` takes a zone.
    func testSameInstantIsADifferentDayInADifferentZone() {
        // 2026-07-10 22:00 UTC.
        let instant = Date(timeIntervalSince1970: 1_783_720_800)
        XCTAssertEqual(DayKey.of(instant, dayStartHour: 6, zone: london), "2026-07-10")
        // Already the 11th in Tokyo, at 07:00 — past the 6am day start.
        XCTAssertEqual(DayKey.of(instant, dayStartHour: 6, zone: tokyo), "2026-07-11")
    }

    /// Key arithmetic runs in UTC on purpose: "the day before" must not depend on
    /// a DST transition or a flight that night.
    func testOffsetIsUnaffectedByDSTBoundaries() {
        XCTAssertEqual(DayKey.offset("2026-03-30", by: -1), "2026-03-29")
        XCTAssertEqual(DayKey.offset("2026-10-26", by: -1), "2026-10-25")
        XCTAssertEqual(DayKey.offset("2026-01-01", by: -1), "2025-12-31")
    }

    func testDaysBetweenCountsWholeDaysAcrossMonths() {
        XCTAssertEqual(DayKey.daysBetween("2026-07-30", "2026-08-02"), 3)
        XCTAssertEqual(DayKey.daysBetween("2026-08-02", "2026-07-30"), -3)
        XCTAssertEqual(DayKey.daysBetween("2026-08-02", "2026-08-02"), 0)
    }

    func testParsingIsTheInverseOfFormatting() {
        for key in ["2026-01-01", "2026-02-28", "2026-12-31"] {
            let utc = TimeZone(secondsFromGMT: 0)!
            let parsed = DayKey.date(from: key, zone: utc)!
            XCTAssertEqual(
                DayKey.of(parsed.addingTimeInterval(12 * 3600), dayStartHour: 6, zone: utc),
                key
            )
        }
    }
}

/// Weather buckets and the derived sunshine fraction.
final class WeatherTests: XCTestCase {

    func testWMOCodesMapToCoarseBuckets() {
        XCTAssertEqual(WeatherCondition.from(wmoCode: 0), .clear)
        XCTAssertEqual(WeatherCondition.from(wmoCode: 3), .cloudy)
        XCTAssertEqual(WeatherCondition.from(wmoCode: 48), .fog)
        XCTAssertEqual(WeatherCondition.from(wmoCode: 63), .rain)
        XCTAssertEqual(WeatherCondition.from(wmoCode: 75), .snow)
        XCTAssertEqual(WeatherCondition.from(wmoCode: 95), .rain)
        // An unknown code degrades to "cloudy" rather than vanishing.
        XCTAssertEqual(WeatherCondition.from(wmoCode: 12_345), .cloudy)
    }

    /// Six sunny hours in December and six in June are not the same day, which is
    /// why the fraction rather than the raw hours is the headline predictor.
    func testSunshineFractionNormalisesForSeason() {
        let december = WeatherDetails(sunshineHours: 6, daylightHours: 8)
        let june = WeatherDetails(sunshineHours: 6, daylightHours: 16)
        XCTAssertEqual(december.sunshineFraction!, 0.75, accuracy: 1e-9)
        XCTAssertEqual(june.sunshineFraction!, 0.375, accuracy: 1e-9)
    }

    func testSunshineFractionIsNilWithoutDaylight() {
        XCTAssertNil(WeatherDetails(sunshineHours: 6, daylightHours: nil).sunshineFraction)
        XCTAssertNil(WeatherDetails(sunshineHours: 6, daylightHours: 0).sunshineFraction)
    }

    /// Reported sunshine can slightly exceed reported daylight at the margins;
    /// a fraction above 1 would break every axis that assumes 0–1.
    func testSunshineFractionIsClamped() {
        let details = WeatherDetails(sunshineHours: 9, daylightHours: 8)
        XCTAssertEqual(details.sunshineFraction!, 1.0, accuracy: 1e-9)
    }
}
