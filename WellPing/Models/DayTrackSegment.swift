import Foundation

/// One band on a check-in day track when a flight splits the day.
///
/// Hours are still **elapsed from day-zone midnight** (same numbers Span/Point
/// editors already store). Segments only change how that axis is *labeled*:
/// local clocks in the departure city, an unlabeled in-air band, then local
/// clocks in the arrival city.
struct DayTrackSegment: Identifiable, Equatable {
    enum Kind: Equatable {
        case local(city: String, zoneID: String)
        case flight(route: String)
    }

    let id: String
    let kind: Kind
    /// Inclusive start, as fractional hours from day midnight.
    let startHour: Double
    /// Exclusive end, as fractional hours from day midnight.
    let endHour: Double

    var label: String {
        switch kind {
        case .local(let city, _): return city
        case .flight(let route): return route
        }
    }

    var isFlight: Bool {
        if case .flight = kind { return true }
        return false
    }

    func contains(_ hour: Double) -> Bool {
        hour >= startHour && hour < endHour - 1e-9
    }
}

extension TravelDayContext {

    /// Three-ish bands for the visible track: departure zone → flight → arrival zone.
    ///
    /// Empty when this day has no flight touching it — editors keep a plain axis.
    func trackSegments(
        startHour: Double = 6,
        spanHours: Double = 18,
        settings: AppSettings = .shared
    ) -> [DayTrackSegment] {
        guard isTravelDay,
              let midnight = settings.dayStart(of: dayKey)
        else { return [] }

        let windowStart = startHour
        let windowEnd = startHour + spanHours
        let ordered = legs.sorted { $0.departAt < $1.departAt }

        // Cut points: window edges plus every takeoff/landing that falls inside.
        var cuts: [Double] = [windowStart, windowEnd]
        for leg in ordered {
            let depart = elapsedHour(leg.departAt, from: midnight)
            let arrive = elapsedHour(leg.arriveAt, from: midnight)
            if depart > windowStart && depart < windowEnd { cuts.append(depart) }
            if arrive > windowStart && arrive < windowEnd { cuts.append(arrive) }
        }
        let uniqueCuts = Array(Set(cuts.map { ($0 * 100).rounded() / 100 })).sorted()

        var segments: [DayTrackSegment] = []
        for index in 0..<(uniqueCuts.count - 1) {
            let lo = uniqueCuts[index]
            let hi = uniqueCuts[index + 1]
            guard hi - lo > 0.05 else { continue }
            let mid = (lo + hi) / 2
            let instant = midnight.addingTimeInterval(mid * 3600)
            let kind = segmentKind(at: instant, legs: ordered)
            segments.append(DayTrackSegment(
                id: "\(dayKey)-\(index)-\(lo)",
                kind: kind,
                startHour: lo,
                endHour: hi
            ))
        }
        return segments
    }

    /// Wall-clock label for an elapsed hour, or a flight marker with no zone.
    func displayClock(elapsedHour hour: Double, settings: AppSettings = .shared, short: Bool = false) -> String {
        guard let midnight = settings.dayStart(of: dayKey) else {
            return Self.formatClock(hour, short: short)
        }
        let segments = trackSegments(settings: settings)
        if segments.isEmpty {
            return Self.formatClock(hour, short: short)
        }
        let instant = midnight.addingTimeInterval(hour * 3600)
        if let leg = legs.first(where: { $0.departAt <= instant && instant < $0.arriveAt }) {
            let into = instant.timeIntervalSince(leg.departAt) / 3600
            if short { return "air" }
            let minutes = Int((into * 60).rounded())
            if minutes < 60 { return "in air +\(minutes)m" }
            return String(format: "in air +%.1fh", into)
        }
        let zone: TimeZone = {
            if let next = legs.sorted(by: { $0.departAt < $1.departAt })
                .first(where: { instant < $0.departAt }) {
                return next.fromZone
            }
            if let prev = legs.sorted(by: { $0.arriveAt < $1.arriveAt })
                .last(where: { $0.arriveAt <= instant }) {
                return prev.toZone
            }
            return dayZone
        }()
        let parts = WallClock.hourMinute(of: instant, in: zone)
        return Self.formatClock(Double(parts.hour) + Double(parts.minute) / 60, short: short)
    }

    /// Caption under editors on travel days.
    var clockCaption: String? {
        let segments = trackSegments()
        if segments.count >= 2 {
            let parts = segments.map(\.label)
            return parts.joined(separator: " · ")
        }
        let city = TimeZoneCatalog.city(dayZone.identifier)
        if let redEye {
            let from = TimeZoneCatalog.city(redEye.fromZone.identifier)
            let to = TimeZoneCatalog.city(redEye.toZone.identifier)
            return "overnight \(from) → \(to) · other times in \(city)"
        }
        if isTravelDay {
            return "times are \(city) time"
        }
        return nil
    }

    private func elapsedHour(_ date: Date, from midnight: Date) -> Double {
        date.timeIntervalSince(midnight) / 3600
    }

    private func segmentKind(at instant: Date, legs: [TravelLeg]) -> DayTrackSegment.Kind {
        if let leg = legs.first(where: { $0.departAt <= instant && instant < $0.arriveAt }) {
            return .flight(route: "\(TimeZoneCatalog.city(leg.fromZone.identifier))→\(TimeZoneCatalog.city(leg.toZone.identifier))")
        }
        if let next = legs.first(where: { instant < $0.departAt }) {
            return .local(
                city: TimeZoneCatalog.city(next.fromZone.identifier),
                zoneID: next.fromZone.identifier
            )
        }
        if let prev = legs.last(where: { $0.arriveAt <= instant }) {
            return .local(
                city: TimeZoneCatalog.city(prev.toZone.identifier),
                zoneID: prev.toZone.identifier
            )
        }
        return .local(
            city: TimeZoneCatalog.city(dayZone.identifier),
            zoneID: dayZone.identifier
        )
    }

    private static func formatClock(_ hour: Double, short: Bool) -> String {
        let normalized = ((hour.truncatingRemainder(dividingBy: 24)) + 24)
            .truncatingRemainder(dividingBy: 24)
        let hr = Int(normalized)
        let minutes = Int(((normalized - Double(hr)) * 60).rounded())
        let suffix = hr < 12 ? (short ? "a" : "AM") : (short ? "p" : "PM")
        var display = hr % 12
        if display == 0 { display = 12 }
        if short {
            return minutes == 0
                ? "\(display)\(suffix)"
                : String(format: "%d:%02d%@", display, minutes, suffix)
        }
        return String(format: "%d:%02d %@", display, minutes, suffix)
    }
}
