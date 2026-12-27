import Foundation

/// Wall-clock arithmetic in an explicit time zone.
///
/// A `Date` is an instant. "8:00 PM in New York" is not. Every place that
/// turns a boarding-pass time, a meal time, or a bedtime into an instant
/// has to name the zone — otherwise the phone's current zone silently wins,
/// and a flight entered after landing in London stores London 8pm as the
/// departure.
enum WallClock {

    static func calendar(_ zone: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.locale = Locale(identifier: "en_US_POSIX")
        c.timeZone = zone
        return c
    }

    static func hourMinute(of date: Date, in zone: TimeZone) -> (hour: Int, minute: Int) {
        let c = calendar(zone).dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0, c.minute ?? 0)
    }

    /// Fractional hour-of-day, e.g. 14.5 for 2:30pm, in `zone`.
    static func fractionalHour(of date: Date, in zone: TimeZone) -> Double {
        let hm = hourMinute(of: date, in: zone)
        return Double(hm.hour) + Double(hm.minute) / 60
    }

    /// Same numbers on the clock, different zone — "8pm" stays "8pm".
    ///
    /// Changing the zone on a flight leg must not move the time the user
    /// typed. The instant jumps; the boarding-pass clock does not.
    static func reinterpret(_ date: Date, from old: TimeZone, to new: TimeZone) -> Date {
        guard old.identifier != new.identifier else { return date }
        let parts = calendar(old).dateComponents(
            [.year, .month, .day, .hour, .minute],
            from: date
        )
        return calendar(new).date(from: parts) ?? date
    }

    /// The named calendar date, at `hour`:`minute`, in `zone`.
    static func instant(dayKey: String, hour: Int, minute: Int, zone: TimeZone) -> Date? {
        DayKey.date(from: dayKey, hour: hour, minute: minute, zone: zone)
    }

    /// Pin a clock time onto a logical day, in `zone`.
    ///
    /// Hours before `dayStartHour` belong to the late night of that logical
    /// day (2am is tonight, not tomorrow morning).
    static func pin(
        _ time: Date,
        toDayKey dayKey: String,
        dayStartHour: Int,
        zone: TimeZone
    ) -> Date? {
        let hm = hourMinute(of: time, in: zone)
        let hour = hm.hour < dayStartHour ? hm.hour + 24 : hm.hour
        let minutes = Double(hour) * 60 + Double(hm.minute)
        guard let midnight = DayKey.date(from: dayKey, zone: zone) else { return nil }
        return midnight.addingTimeInterval(minutes * 60)
    }
}
