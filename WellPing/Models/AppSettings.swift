import Foundation
import Observation

/// User preferences.
///
/// Backed by `UserDefaults` rather than being a single-row SwiftData model:
/// five scalars in a `@Model` would buy a fetch-or-create dance on every launch
/// and a migration surface for nothing. It also has to be readable from the
/// notification handler, which runs before any SwiftUI scene exists.
///
/// (Named `AppSettings`, not `Settings`, because `Settings` shadows SwiftUI's
/// `Settings` scene type.)
@Observable
final class AppSettings {

    static let shared = AppSettings()

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Keys.eveningHour: 23,
            Keys.morningHour: 8,
            Keys.eveningEnabled: true,
            Keys.morningEnabled: true,
            Keys.middayMoodEnabled: true,
            Keys.middayMoodHour1: 12,
            Keys.middayMoodHour2: 16,
            Keys.dayStartHour: 6,
            Keys.healthKitEnabled: true,
        ])
        // The real app lives in New York. Isolated test suites keep whatever
        // the phone says so hour-of-day fixtures stay in one zone.
        if defaults === UserDefaults.standard {
            defaults.set(Self.newYorkZoneID, forKey: Keys.homeZoneID)
        }
        // Until the store has been read, "where am I" is just "home". The real
        // timeline arrives via `LogStore.refreshZoneTimeline()` on launch.
        zoneTimeline = ZoneTimeline(homeZone: TimeZone(identifier: homeZoneID) ?? .current)
    }

    private enum Keys {
        static let eveningHour = "eveningHour"
        static let morningHour = "morningHour"
        static let eveningEnabled = "eveningEnabled"
        static let morningEnabled = "morningEnabled"
        static let middayMoodEnabled = "middayMoodEnabled"
        static let middayMoodHour1 = "middayMoodHour1"
        static let middayMoodHour2 = "middayMoodHour2"
        static let dayStartHour = "dayStartHour"
        static let healthKitEnabled = "healthKitEnabled"
        static let hasOnboarded = "hasOnboarded"
        static let healthConnected = "healthConnected"
        static let homeZoneID = "homeZoneID"
        static let weatherEnabled = "weatherEnabled"
        static let weatherBackfilled = "weatherBackfilled"
        static let stepsDayKeyBackfilled = "stepsDayKeyBackfilled"
        static let stomachacheMerged = "stomachacheMerged"
        static let visibleOptionalKinds = "visibleOptionalKinds"
        static let lastAutoBackupAt = "lastAutoBackupAt"
        static let customExerciseTypes = "customExerciseTypes"
        static let lastSeenWhatsNew = "lastSeenWhatsNew"
    }

    /// The id of the last "what's new" sheet dismissed. Nil = never seen one.
    /// Read through `WhatsNewCenter`, which keeps an observable copy.
    var lastSeenWhatsNew: String? {
        get { defaults.string(forKey: Keys.lastSeenWhatsNew) }
        set { defaults.set(newValue, forKey: Keys.lastSeenWhatsNew) }
    }

    /// Whether the user has completed the Health permission prompt at least
    /// once. Persisted so imports can resume on later launches without
    /// re-requesting authorization — which is the call that can hard-crash when
    /// the entitlement is missing.
    var healthConnected: Bool {
        get { defaults.bool(forKey: Keys.healthConnected) }
        set { defaults.set(newValue, forKey: Keys.healthConnected) }
    }

    /// When the evening check-in fires. Default 11pm.
    ///
    /// Configurable partly because Sleep Focus suppresses alerts: 11pm is clear
    /// today, but moving Focus earlier — or this later — brings the collision
    /// back, and the fix is either this setting or allowlisting the app in Focus.
    var eveningHour: Int {
        get { defaults.integer(forKey: Keys.eveningHour) }
        set { defaults.set(newValue, forKey: Keys.eveningHour) }
    }

    var morningHour: Int {
        get { defaults.integer(forKey: Keys.morningHour) }
        set { defaults.set(newValue, forKey: Keys.morningHour) }
    }

    var eveningEnabled: Bool {
        get { defaults.bool(forKey: Keys.eveningEnabled) }
        set { defaults.set(newValue, forKey: Keys.eveningEnabled) }
    }

    var morningEnabled: Bool {
        get { defaults.bool(forKey: Keys.morningEnabled) }
        set { defaults.set(newValue, forKey: Keys.morningEnabled) }
    }

    /// Extra mood pings between morning and evening. Same Rough / OK / Good
    /// banner actions as the evening reminder.
    var middayMoodEnabled: Bool {
        get { defaults.bool(forKey: Keys.middayMoodEnabled) }
        set { defaults.set(newValue, forKey: Keys.middayMoodEnabled) }
    }

    var middayMoodHour1: Int {
        get { defaults.integer(forKey: Keys.middayMoodHour1) }
        set { defaults.set(newValue, forKey: Keys.middayMoodHour1) }
    }

    var middayMoodHour2: Int {
        get { defaults.integer(forKey: Keys.middayMoodHour2) }
        set { defaults.set(newValue, forKey: Keys.middayMoodHour2) }
    }

    /// When the automatic Application Support backup last succeeded.
    var lastAutoBackupAt: Date? {
        get { defaults.object(forKey: Keys.lastAutoBackupAt) as? Date }
        set { defaults.set(newValue, forKey: Keys.lastAutoBackupAt) }
    }

    /// The hour a logical day begins. Everything before it belongs to the
    /// previous day — so a 12:20am check-in logs to the night you were awake in.
    var dayStartHour: Int {
        get { defaults.integer(forKey: Keys.dayStartHour) }
        set { defaults.set(newValue, forKey: Keys.dayStartHour) }
    }

    var healthKitEnabled: Bool {
        get { defaults.bool(forKey: Keys.healthKitEnabled) }
        set { defaults.set(newValue, forKey: Keys.healthKitEnabled) }
    }

    var hasOnboarded: Bool {
        get { defaults.bool(forKey: Keys.hasOnboarded) }
        set { defaults.set(newValue, forKey: Keys.hasOnboarded) }
    }

    /// Whether to fetch daily weather for the current location.
    var weatherEnabled: Bool {
        get { defaults.bool(forKey: Keys.weatherEnabled) }
        set { defaults.set(newValue, forKey: Keys.weatherEnabled) }
    }

    /// Set once the historical backfill has run, so it does not repeat on
    /// every launch. Open-Meteo is free but not free to hammer.
    var weatherBackfilled: Bool {
        get { defaults.bool(forKey: Keys.weatherBackfilled) }
        set { defaults.set(newValue, forKey: Keys.weatherBackfilled) }
    }

    /// Set once HealthKit steps have been re-imported with noon-based day keys,
    /// so the ~60-day correction pass does not repeat every launch.
    var stepsDayKeyBackfilled: Bool {
        get { defaults.bool(forKey: Keys.stepsDayKeyBackfilled) }
        set { defaults.set(newValue, forKey: Keys.stepsDayKeyBackfilled) }
    }

    /// Set once "stomach ache" / "stomachache" variants have been merged.
    var stomachacheMerged: Bool {
        get { defaults.bool(forKey: Keys.stomachacheMerged) }
        set { defaults.set(newValue, forKey: Keys.stomachacheMerged) }
    }

    /// Optional check-in cards the user has added. Persisted so a card you
    /// bothered to add once keeps showing up.
    var visibleOptionalKinds: Set<String> {
        get { Set(defaults.stringArray(forKey: Keys.visibleOptionalKinds) ?? []) }
        set { defaults.set(Array(newValue).sorted(), forKey: Keys.visibleOptionalKinds) }
    }

    /// Extra exercise type chips beyond gym / climbing / yoga / other.
    var customExerciseTypes: [String] {
        get { defaults.stringArray(forKey: Keys.customExerciseTypes) ?? [] }
        set {
            let cleaned = newValue
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            defaults.set(Array(Set(cleaned)).sorted(), forKey: Keys.customExerciseTypes)
        }
    }

    func addCustomExerciseType(_ label: String) {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return }
        guard !CheckInDraft.ExerciseDraft.builtInTypes.contains(trimmed) else { return }
        var types = customExerciseTypes
        if !types.contains(trimmed) {
            types.append(trimmed)
            customExerciseTypes = types
        }
    }

    // MARK: Time zones and travel

    /// New York is home — jet lag and "am I abroad" are measured against it.
    static let newYorkZoneID = "America/New_York"

    /// The zone you live in — the baseline every trip departs from and returns
    /// to. Always New York; weather still uses the phone's current location.
    var homeZoneID: String {
        get { defaults.string(forKey: Keys.homeZoneID) ?? TimeZone.current.identifier }
        set { defaults.set(newValue, forKey: Keys.homeZoneID) }
    }

    var homeZone: TimeZone { TimeZone(identifier: homeZoneID) ?? .current }

    /// Where you were, when.
    ///
    /// Rebuilt from the `.travel` events by `LogStore.refreshZoneTimeline()` at
    /// launch and after any flight edit. Held here rather than in a singleton
    /// because everything that produces a day key already has a settings
    /// reference, and a day key without a zone is meaningless.
    private(set) var zoneTimeline = ZoneTimeline()

    func updateZoneTimeline(_ timeline: ZoneTimeline) {
        zoneTimeline = timeline
    }

    /// The zone you were in at a given moment.
    func zone(at date: Date = .now) -> TimeZone { zoneTimeline.zone(at: date) }

    var currentZone: TimeZone { zone(at: .now) }

    /// True while a logged flight is in the air.
    var isTravelling: Bool { zoneTimeline.legInFlight(at: .now) != nil }

    // MARK: Convenience

    /// Today's logical day key, per `dayStartHour`, in the zone you are in.
    var todayKey: String {
        DayKey.of(.now, dayStartHour: dayStartHour, zone: currentZone)
    }

    /// The logical day key for any moment, in the zone you were in then.
    func dayKey(for date: Date) -> String {
        DayKey.of(date, dayStartHour: dayStartHour, zone: zone(at: date))
    }

    /// The zone that day was lived in (sampled at local noon).
    ///
    /// Zone switches at arrival, so a departure day stays on origin time even
    /// when the flight runs past midnight — which is what keeps in-flight
    /// meals on the day you left.
    func zoneForDay(_ key: String) -> TimeZone {
        guard let rough = DayKey.date(from: key, zone: currentZone) else {
            return currentZone
        }
        return zoneTimeline.zone(at: rough.addingTimeInterval(12 * 3600))
    }

    /// Midnight starting the logical day named by `key`, in the zone that day
    /// was lived in.
    func dayStart(of key: String) -> Date? {
        // Resolve in two steps: parse in the current zone to get a rough
        // instant, ask the timeline which zone that day actually belonged to,
        // then re-parse there. One hop is enough — zones do not change twice
        // within the same day often enough to matter, and if they do, the
        // flight itself is the thing shown on the timeline.
        DayKey.date(from: key, zone: zoneForDay(key))
    }

    /// Flights that departed, arrived, or were in the air on this logical day.
    func legsTouching(dayKey key: String, extra: [TravelLeg] = []) -> [TravelLeg] {
        let all = extra + zoneTimeline.legs
        var seen = Set<UUID>()
        return all.filter { leg in
            guard seen.insert(leg.id).inserted else { return false }
            let departed = DayKey.of(leg.departAt, dayStartHour: dayStartHour, zone: leg.fromZone) == key
            let arrived = DayKey.of(leg.arriveAt, dayStartHour: dayStartHour, zone: leg.toZone) == key
            if departed || arrived { return true }
            guard let start = dayStart(of: key) else { return false }
            let windowStart = start.addingTimeInterval(Double(dayStartHour) * 3600)
            return leg.overlaps(start: windowStart, end: windowStart.addingTimeInterval(24 * 3600))
        }
    }

    /// True when the logical day differs from the wall-clock calendar day —
    /// i.e. it is after midnight but before `dayStartHour`. The check-in header
    /// shows which day it is writing to whenever this is true.
    var isPastMidnight: Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "en_US_POSIX")
        cal.timeZone = currentZone
        return cal.component(.hour, from: .now) < dayStartHour
    }
}
