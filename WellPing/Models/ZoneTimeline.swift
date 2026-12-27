import Foundation

/// The structured payload on a `.travel` event.
///
/// Stored in `LogEvent.detailsJSON` rather than as columns: two zone
/// identifiers and two airport labels are travel's business and nothing else's.
struct TravelDetails: Codable, Hashable, Sendable {
    var fromZoneID: String
    var toZoneID: String
    var fromLabel: String
    var toLabel: String

    var fromZone: TimeZone { TimeZone(identifier: fromZoneID) ?? .current }
    var toZone: TimeZone { TimeZone(identifier: toZoneID) ?? .current }
}

/// One flight, as analysis and the zone resolver see it.
struct TravelLeg: Hashable, Sendable, Identifiable {
    var id: UUID
    var departAt: Date
    var arriveAt: Date
    var fromZone: TimeZone
    var toZone: TimeZone
    var fromLabel: String
    var toLabel: String

    var durationHours: Double { max(0, arriveAt.timeIntervalSince(departAt) / 3600) }

    /// How far the wall clock jumps on landing. Positive is eastward.
    var zoneShiftHours: Double {
        let from = Double(fromZone.secondsFromGMT(for: departAt))
        let to = Double(toZone.secondsFromGMT(for: arriveAt))
        return (to - from) / 3600
    }

    var routeLabel: String { "\(fromLabel) → \(toLabel)" }

    func overlaps(start: Date, end: Date) -> Bool {
        departAt < end && arriveAt > start
    }

    /// True when the flight is in the air during origin night (10pm–8am).
    ///
    /// That is the red-eye case: bedtime belongs on origin time, wake on
    /// destination time. A daytime hop that happens to land at 6am destination
    /// (westbound lunch flight) does not qualify — you were awake in origin
    /// morning the whole way.
    var isRedEye: Bool {
        var t = departAt
        let step: TimeInterval = 30 * 60
        while t < arriveAt {
            let hour = WallClock.hourMinute(of: t, in: fromZone).hour
            if hour >= 22 || hour < 8 { return true }
            t = t.addingTimeInterval(step)
        }
        return false
    }
}

/// Which time zone you were in, and how far behind it your body was.
///
/// A pure value type built from a home zone plus the `.travel` events, so both
/// the day-key machinery and the analysis layer can share one answer to
/// "where was I at time *t*" instead of each guessing.
///
/// **The zone switches at arrival.** During a flight you are still on origin
/// time. That is what makes an eastward travel day genuinely short and a
/// westward one long — which is the truth, and which keeps the flight itself
/// inside the departure day rather than falling into a gap between two days.
struct ZoneTimeline: Sendable {

    let homeZone: TimeZone
    /// Sorted by arrival.
    let legs: [TravelLeg]

    init(homeZone: TimeZone = .current, legs: [TravelLeg] = []) {
        self.homeZone = homeZone
        self.legs = legs.sorted { $0.arriveAt < $1.arriveAt }
    }

    /// The zone in effect at `date`.
    func zone(at date: Date) -> TimeZone {
        legs.last { $0.arriveAt <= date }?.toZone ?? homeZone
    }

    /// The flight in progress at `date`, if any.
    func legInFlight(at date: Date) -> TravelLeg? {
        legs.first { $0.departAt <= date && date < $0.arriveAt }
    }

    /// Flights that touch the interval `[start, end)`.
    func legs(overlapping start: Date, _ end: Date) -> [TravelLeg] {
        legs.filter { $0.overlaps(start: start, end: end) }
    }

    /// A red-eye that lands on `dayKey` (in the destination zone).
    ///
    /// Morning check-in after an overnight flight: sleep on this wake day
    /// started in origin time and ended in destination time.
    func redEyeArriving(on dayKey: String, dayStartHour: Int) -> TravelLeg? {
        legs.first { leg in
            guard leg.isRedEye else { return false }
            return DayKey.of(leg.arriveAt, dayStartHour: dayStartHour, zone: leg.toZone) == dayKey
        }
    }

    func overlappingRedEye(from start: Date, to end: Date) -> TravelLeg? {
        legs.first { $0.isRedEye && $0.overlaps(start: start, end: end) }
    }

    // MARK: - Jet lag

    /// How many hours your circadian clock is offset from local time.
    ///
    /// **Negative means the body is behind the clock** — the eastward case,
    /// where 7am local feels like 2am. Positive means ahead, the westward case.
    ///
    /// The model is deliberately crude: land, take the full zone shift as debt,
    /// then pay it down linearly. Re-entrainment is genuinely asymmetric —
    /// advancing the clock (eastward) is the hard direction — so the two
    /// directions get different rates. Anything more elaborate would be
    /// pretending to a precision that a handful of trips cannot support.
    func bodyClockOffsetHours(at date: Date) -> Double {
        var offset: Double = 0
        var lastArrival: Date?

        for leg in legs where leg.arriveAt <= date {
            if let previous = lastArrival {
                offset = Self.decay(offset, from: previous, to: leg.arriveAt)
            }
            // The clock jumped forward by `zoneShiftHours`; the body did not,
            // so it is now that many hours behind.
            offset -= leg.zoneShiftHours
            lastArrival = leg.arriveAt
        }

        if let lastArrival {
            offset = Self.decay(offset, from: lastArrival, to: date)
        }
        return offset
    }

    /// Adjustment rate, hours of debt cleared per day.
    static let eastwardRate: Double = 1.0    // advancing the clock — the hard way
    static let westwardRate: Double = 1.5    // delaying it — easier

    private static func decay(_ offset: Double, from start: Date, to end: Date) -> Double {
        guard end > start, offset != 0 else { return offset }
        let days = end.timeIntervalSince(start) / 86_400
        if offset < 0 {
            return min(0, offset + days * eastwardRate)
        } else {
            return max(0, offset - days * westwardRate)
        }
    }
}

/// Flights that touch one logical day, plus the zones sleep and meals should use.
///
/// Built from the stored timeline plus any not-yet-committed draft flights, so
/// logging a red-eye and last night's sleep in the same morning check-in still
/// puts bedtime on origin time.
struct TravelDayContext {
    let dayKey: String
    let dayZone: TimeZone
    let legs: [TravelLeg]
    let redEye: TravelLeg?

    init(dayKey: String, extraLegs: [TravelLeg] = [], settings: AppSettings = .shared) {
        self.dayKey = dayKey
        self.dayZone = settings.zoneForDay(dayKey)
        self.legs = settings.legsTouching(dayKey: dayKey, extra: extraLegs)
        let merged = ZoneTimeline(homeZone: settings.homeZone, legs: extraLegs + settings.zoneTimeline.legs)
        self.redEye = merged.redEyeArriving(on: dayKey, dayStartHour: settings.dayStartHour)
    }

    var isTravelDay: Bool { !legs.isEmpty }

    /// Bedtime zone after a red-eye: origin. Otherwise the day's zone.
    var bedZone: TimeZone { redEye?.fromZone ?? dayZone }
    /// Wake zone after a red-eye: destination. Otherwise the day's zone.
    var wakeZone: TimeZone { redEye?.toZone ?? dayZone }

    var uniqueZones: [TimeZone] {
        var seen = Set([dayZone.identifier])
        var result = [dayZone]
        for leg in legs {
            for zone in [leg.fromZone, leg.toZone] where seen.insert(zone.identifier).inserted {
                result.append(zone)
            }
        }
        return result
    }
}
