import Foundation

/// A logical calendar day, as `"yyyy-MM-dd"`.
///
/// `DayKey.of` is the **only** place a day key is ever produced. Four ways this
/// goes wrong silently if it is computed ad hoc:
///
/// 1. A check-in finished at 12:20am belongs to the *previous* logical day.
///    `dayStartHour` is subtracted before formatting so it lands correctly.
/// 2. A `DateFormatter` without a fixed locale/calendar emits non-ISO strings
///    under some device settings (e.g. Buddhist or Japanese calendars), which
///    would silently corrupt grouping for anyone who has changed theirs.
/// 3. Sleep spans midnight, so "which day" needs an explicit rule — see below.
/// 4. **A day only exists in a time zone.** Nothing here reads
///    `TimeZone.current` implicitly; the zone is always an argument.
///
/// **Rules:**
/// - A sleep event carries the day key of the **wake** day.
///   `DayFeatures(D).sleepHours` means *the night that ended on D*.
/// - A day key is **frozen at write time and never recomputed.** A day logged
///   in Tokyo stays on the key it was written under after you fly home. What
///   changed from v3 of the design is only *which* zone produces the key at
///   write time: it is now the zone you were actually in (see `ZoneTimeline`),
///   not whatever the phone happens to think when the query runs.
///
/// The `zone` parameter defaults to `.current` so a call site that has no
/// opinion behaves exactly as it did before travel support existed.
enum DayKey {

    // MARK: - Producing keys

    /// The logical day key for `date`, in `zone`.
    static func of(_ date: Date, dayStartHour: Int, zone: TimeZone = .current) -> String {
        let shifted = date.addingTimeInterval(-Double(dayStartHour) * 3600)
        let parts = calendar(zone).dateComponents([.year, .month, .day], from: shifted)
        return format(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    /// Midnight of the logical day containing `date`, in `zone`.
    ///
    /// Shifting back by `dayStartHour` maps 00:00–(dayStartHour-1):59 onto the
    /// previous calendar day, which is what "the day I'm still awake in" means.
    static func logicalDayStart(of date: Date, dayStartHour: Int, zone: TimeZone = .current) -> Date {
        let shifted = date.addingTimeInterval(-Double(dayStartHour) * 3600)
        return calendar(zone).startOfDay(for: shifted)
    }

    /// Parse a key back into the date it names (midnight, in `zone`).
    static func date(from key: String, zone: TimeZone = .current) -> Date? {
        date(from: key, hour: 0, minute: 0, zone: zone)
    }

    /// Midnight of this calendar date on the **device** calendar.
    ///
    /// Screen Time segments follow the phone's calendar day, not WellPing's
    /// lived-zone midnight. Feeding a Tokyo midnight into `Calendar.current`
    /// (say, London) lands on the previous local day and shows the wrong total.
    static func deviceCalendarStart(of key: String, calendar: Calendar = .current) -> Date? {
        guard let ymd = parse(key) else { return nil }
        return calendar.date(from: DateComponents(year: ymd.year, month: ymd.month, day: ymd.day))
    }

    /// The named calendar date at a wall-clock time, in `zone`.
    ///
    /// Built from components rather than midnight-plus-offset so a DST spring
    /// forward cannot land "2:30am" on the wrong side of the skipped hour.
    static func date(from key: String, hour: Int, minute: Int, zone: TimeZone) -> Date? {
        guard let ymd = parse(key) else { return nil }
        var components = DateComponents()
        components.year = ymd.year
        components.month = ymd.month
        components.day = ymd.day
        components.hour = hour
        components.minute = minute
        return calendar(zone).date(from: components)
    }

    // MARK: - Key arithmetic

    /// `key` offset by a whole number of days. Used by `DayWindow` for lags.
    ///
    /// Pure string arithmetic, done in UTC: a day key names a calendar date, and
    /// "the day before 2024-03-10" must not depend on whether a DST transition
    /// or a flight happened that night.
    static func offset(_ key: String, by days: Int) -> String? {
        guard let ymd = parse(key) else { return nil }
        var utc = Calendar(identifier: .gregorian)
        utc.locale = Locale(identifier: "en_US_POSIX")
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        var components = DateComponents()
        components.year = ymd.year
        components.month = ymd.month
        components.day = ymd.day
        guard let base = utc.date(from: components),
              let shifted = utc.date(byAdding: .day, value: days, to: base)
        else { return nil }
        let parts = utc.dateComponents([.year, .month, .day], from: shifted)
        return format(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    /// Whole days from `a` to `b`, positive when `b` is later.
    static func daysBetween(_ a: String, _ b: String) -> Int? {
        guard let x = parse(a), let y = parse(b) else { return nil }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let from = DateComponents(year: x.year, month: x.month, day: x.day)
        let to = DateComponents(year: y.year, month: y.month, day: y.day)
        guard let d1 = utc.date(from: from), let d2 = utc.date(from: to) else { return nil }
        return utc.dateComponents([.day], from: d1, to: d2).day
    }

    // MARK: - Display

    /// A human label for the flow header, e.g. "Wed Jul 22".
    ///
    /// Shown whenever the logical day differs from the calendar day — the
    /// after-midnight case — so a late check-in never silently logs to "today".
    static func displayLabel(for key: String) -> String {
        guard let d = date(from: key, zone: TimeZone(secondsFromGMT: 0)!) else { return key }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEE MMM d"
        return f.string(from: d)
    }

    /// A longer label, e.g. "Wednesday, July 22".
    static func longLabel(for key: String) -> String {
        guard let d = date(from: key, zone: TimeZone(secondsFromGMT: 0)!) else { return key }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEEE, MMMM d"
        return f.string(from: d)
    }

    // MARK: - Internals

    private static func calendar(_ zone: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.locale = Locale(identifier: "en_US_POSIX")
        c.timeZone = zone
        return c
    }

    /// Formatted by hand rather than through a shared `DateFormatter`.
    ///
    /// The formatter used to be a `static let` whose `timeZone` would now have
    /// to be mutated on every call — a data race waiting to happen the first
    /// time a key is produced off the main actor.
    private static func format(year: Int, month: Int, day: Int) -> String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    private static func parse(_ key: String) -> (year: Int, month: Int, day: Int)? {
        let parts = key.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
        else { return nil }
        return (year, month, day)
    }
}

/// A coarse part of the day.
///
/// Used wherever hourly resolution would invent data: fatigue, symptom onset,
/// and exercise timing. Reconstructing 17 hourly fatigue values at 11pm produces
/// fiction; four buckets produce something you actually remember.
enum DayPart: String, Codable, Hashable, CaseIterable, Sendable {
    case morning
    case afternoon
    case evening
    case night

    var label: String {
        switch self {
        case .morning:   return "Morning"
        case .afternoon: return "Afternoon"
        case .evening:   return "Evening"
        case .night:     return "Night"
        }
    }

    /// Boundaries derive from `dayStartHour` so an early riser's "morning" and
    /// the chip grid never disagree about which bucket 6am belongs to.
    static func of(_ date: Date, dayStartHour: Int, zone: TimeZone = .current) -> DayPart {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "en_US_POSIX")
        cal.timeZone = zone
        let hour = cal.component(.hour, from: date)
        return of(hour: hour, dayStartHour: dayStartHour)
    }

    static func of(hour: Int, dayStartHour: Int) -> DayPart {
        // Hours before the day start belong to the previous logical day's night.
        if hour < dayStartHour { return .night }
        switch hour {
        case ..<12:  return .morning
        case ..<17:  return .afternoon
        case ..<21:  return .evening
        default:     return .night
        }
    }

    /// A representative timestamp for this part on the given logical day.
    /// Used when a day-part answer needs to be stored as a real `startAt`.
    func representativeDate(onDayStarting dayStart: Date, dayStartHour: Int) -> Date {
        let hour: Int
        switch self {
        case .morning:   hour = max(dayStartHour, 9)
        case .afternoon: hour = 14
        case .evening:   hour = 19
        case .night:     hour = 22
        }
        return dayStart.addingTimeInterval(Double(hour) * 3600)
    }
}
