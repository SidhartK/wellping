import Foundation

/// How an event reads in plain English.
///
/// One place, because the same event now appears in the timeline, the facts
/// list, the day summary and the check-in cards. When `amount` formatting lived
/// inside the timeline row, steps rendered as "8432.0" everywhere else — a
/// number is meaningless without its unit, and the unit is a property of the
/// kind, so it belongs next to the kind rather than next to one view.
enum EventFormat {

    /// The amount, with its unit, phrased for the kind. Nil when the kind has no
    /// meaningful amount or none was recorded.
    static func amount(_ snapshot: EventSnapshot) -> String? {
        guard let amount = snapshot.amount else { return nil }
        switch snapshot.kind {
        case .steps:      return "\(Int(amount).formatted()) steps"
        case .caffeine:   return "~\(Int(amount))mg"
        case .exercise:   return duration(minutes: amount)
        case .nap:        return duration(minutes: amount)
        case .screenTime: return duration(minutes: amount)
        case .travel:     return "\(duration(minutes: amount)) in the air"
        case .weather:    return String(format: "%.1fh sun", amount)
        default:          return nil
        }
    }

    /// "7h 20m", or "45m" under an hour. Minutes in, because that is what every
    /// `amount` on a duration-bearing kind is stored as.
    static func duration(minutes: Double) -> String {
        let total = Int(minutes.rounded())
        let hours = total / 60
        let mins = total % 60
        if hours == 0 { return "\(mins)m" }
        if mins == 0 { return "\(hours)h" }
        return "\(hours)h \(mins)m"
    }

    static func duration(hours: Double) -> String {
        duration(minutes: hours * 60)
    }

    /// Clock time, in the zone the day was actually lived in.
    ///
    /// The zone argument is not optional-by-accident: a day logged in Tokyo
    /// rendered in the phone's current zone shows a bedtime nine hours off, which
    /// looks like a data bug and is really a display bug.
    static func time(_ date: Date, zone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = .current
        f.timeZone = zone
        f.dateFormat = "h:mm a"
        return f.string(from: date)
    }

    /// Clock time, with a city suffix when that clock is not the day's zone.
    static func time(_ date: Date, zone: TimeZone, cityIfDifferentFrom dayZone: TimeZone) -> String {
        let clock = time(date, zone: zone)
        guard zone.identifier != dayZone.identifier else { return clock }
        return "\(clock) \(TimeZoneCatalog.city(zone.identifier))"
    }

    /// The span, or the instant if there is no end.
    static func interval(_ snapshot: EventSnapshot, zone: TimeZone = .current) -> String {
        guard let end = snapshot.endAt else { return time(snapshot.startAt, zone: zone) }
        return "\(time(snapshot.startAt, zone: zone)) – \(time(end, zone: zone))"
    }

    /// Flight ends in their own local clocks, matching a boarding pass.
    static func flightInterval(_ leg: TravelLeg) -> String {
        let left = "\(time(leg.departAt, zone: leg.fromZone)) \(TimeZoneCatalog.city(leg.fromZone.identifier))"
        let right = "\(time(leg.arriveAt, zone: leg.toZone)) \(TimeZoneCatalog.city(leg.toZone.identifier))"
        return "\(left) → \(right)"
    }

    /// Sleep that crossed a red-eye: bedtime in origin, wake in destination.
    static func sleepInterval(
        start: Date,
        end: Date,
        timeline: ZoneTimeline,
        dayZone: TimeZone
    ) -> String {
        if let leg = timeline.overlappingRedEye(from: start, to: end) {
            let bed = "\(time(start, zone: leg.fromZone)) \(TimeZoneCatalog.city(leg.fromZone.identifier))"
            let woke = "\(time(end, zone: leg.toZone)) \(TimeZoneCatalog.city(leg.toZone.identifier))"
            return "\(bed) – \(woke)"
        }
        let startZone = timeline.zone(at: start)
        let endZone = timeline.zone(at: end)
        if startZone.identifier != endZone.identifier {
            return "\(time(start, zone: startZone, cityIfDifferentFrom: dayZone)) – \(time(end, zone: endZone, cityIfDifferentFrom: dayZone))"
        }
        return "\(time(start, zone: startZone)) – \(time(end, zone: startZone))"
    }

    /// What to show in the timeline's left gutter.
    static func timeLabel(_ snapshot: EventSnapshot, zone: TimeZone = .current) -> String {
        switch SignalRegistry.timePlacement(for: snapshot.kind) {
        case .daily:
            return "all day"
        case .dayPart:
            return snapshot.dayPart?.label.lowercased() ?? time(snapshot.startAt, zone: zone)
        case .instant, .span:
            return time(snapshot.startAt, zone: zone)
        }
    }

    /// The headline line for an event: its label, or the signal's name.
    static func title(_ snapshot: EventSnapshot) -> String {
        if snapshot.isNoneReported {
            return "\(SignalRegistry.title(for: snapshot.kind)): none"
        }
        if let label = snapshot.label, !label.isEmpty {
            return snapshot.kind == .weather ? label.capitalized : label
        }
        return SignalRegistry.title(for: snapshot.kind)
    }
}
