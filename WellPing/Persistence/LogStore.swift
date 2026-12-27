import Foundation
import SwiftData

/// All writes go through here.
///
/// **The layering rule, stated honestly:** views may read with `@Query` — it is a
/// view-level SwiftData dependency and the only thing that gives free
/// auto-refresh — but every *write* goes through `LogStore`. Routing reads
/// through here too would mean hand-rolling change observation, and would turn
/// this into a god object instead of a small testable one.
///
/// Constructed from a `ModelContext`, not a singleton, so it can be built for a
/// background `ModelContainer` when a notification action launches the app with
/// no SwiftUI scene present.
@Observable
final class LogStore {

    let context: ModelContext
    let settings: AppSettings

    init(context: ModelContext, settings: AppSettings = .shared) {
        self.context = context
        self.settings = settings
        refreshZoneTimeline()
    }

    // MARK: - Reading

    func events(on dayKey: String) -> [LogEvent] {
        let descriptor = FetchDescriptor<LogEvent>(
            predicate: #Predicate { $0.dayKey == dayKey },
            sortBy: [SortDescriptor(\.startAt)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    func snapshots(on dayKey: String) -> [EventSnapshot] {
        events(on: dayKey).map(\.snapshot)
    }

    func allEvents() -> [LogEvent] {
        let descriptor = FetchDescriptor<LogEvent>(
            sortBy: [SortDescriptor(\.startAt)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    func events(on dayKey: String, kind: EventKind) -> [LogEvent] {
        events(on: dayKey).filter { $0.kind == kind }
    }

    /// How a signal was answered on a day.
    ///
    /// An explicit "none" is stored as a sentinel event carrying
    /// `EventTag.noneReported`, which keeps the single-table design intact while
    /// preserving the distinction the analysis layer depends on: "I had no
    /// caffeine" and "I was too tired to answer" must not both become zero.
    func answerState(for kind: EventKind, on dayKey: String) -> AnswerState {
        let matching = events(on: dayKey, kind: kind)
        if matching.contains(where: { $0.tags.contains(EventTag.noneReported) }) {
            return .explicitlyNone
        }
        return matching.isEmpty ? .skipped : .answered
    }

    /// Day keys in the recent lookback window that have no overnight sleep logged.
    ///
    /// Excludes today (still in progress) and days before the first logged event,
    /// so a fresh install does not invent two weeks of "missing" nights.
    func daysMissingSleep(lookingBack: Int = 14) -> [String] {
        let today = settings.todayKey
        let all = allEvents()
        guard let firstLogged = all.map(\.dayKey).min() else { return [] }
        return (1...lookingBack).compactMap { DayKey.offset(today, by: -$0) }
            .filter { $0 >= firstLogged }
            .filter { answerState(for: .sleep, on: $0) == .skipped }
    }

    // MARK: - Writing

    @discardableResult
    func add(
        kind: EventKind,
        startAt: Date,
        dayKey: String? = nil,
        endAt: Date? = nil,
        intensity: Int? = nil,
        label: String? = nil,
        amount: Double? = nil,
        place: Place? = nil,
        locationMode: LocationMode? = nil,
        dayPart: DayPart? = nil,
        source: EventSource = .manual,
        externalID: String? = nil,
        tags: [String] = [],
        note: String? = nil,
        detailsJSON: String? = nil,
        placeName: String? = nil
    ) -> LogEvent {
        // The zone matters: a key derived here while abroad must name the day
        // you were actually living, not the one back home.
        let key = dayKey ?? settings.dayKey(for: startAt)
        let event = LogEvent(
            kind: kind,
            startAt: startAt,
            dayKey: key,
            endAt: endAt,
            intensity: intensity,
            label: label,
            amount: amount,
            place: place,
            locationMode: locationMode,
            dayPart: dayPart,
            source: source,
            externalID: externalID,
            tags: tags,
            note: note,
            detailsJSON: detailsJSON
        )
        // Autosave may stash a typed restaurant name without minting a Place yet.
        if place == nil, let placeName, !placeName.isEmpty {
            event.placeNameSnapshot = placeName
        }
        context.insert(event)
        if let place {
            place.lastVisited = max(place.lastVisited ?? .distantPast, startAt)
        }
        save()
        return event
    }

    /// Log a mood the instant it's felt, at the current time.
    ///
    /// Mood is an **additive, timestamped** signal: every entry is its own
    /// moment, so you can log "how are you?" as many times a day as you like and
    /// none overwrites another. This is what makes mood-anytime work.
    @discardableResult
    func logMood(_ emotion: Emotion, at date: Date = .now) -> LogEvent {
        add(
            kind: .mood,
            startAt: date,
            intensity: emotion.valence,
            label: emotion.rawValue,
            dayPart: DayPart.of(date, dayStartHour: settings.dayStartHour, zone: settings.zone(at: date))
        )
    }

    /// Write (or replace) the single check-in mood for this day and day-part.
    ///
    /// Changing the evening-card pick must not stack a second moment, and Done
    /// must not write the same pick again. Quick moods are untagged and left
    /// alone.
    @discardableResult
    func replaceCheckInMood(
        dayKey: String,
        part: DayPart,
        emotion: Emotion,
        at date: Date,
        note: String?
    ) -> LogEvent {
        let stale = events(on: dayKey, kind: .mood).filter {
            $0.tags.contains(EventTag.checkIn) && ($0.dayPart == part || $0.dayPart == nil)
        }
        for event in stale { context.delete(event) }
        return add(
            kind: .mood,
            startAt: date,
            dayKey: dayKey,
            intensity: emotion.valence,
            label: emotion.rawValue,
            dayPart: part,
            tags: [EventTag.checkIn],
            note: note
        )
    }

    /// Today's mood moments, most recent first.
    func moodsToday() -> [LogEvent] {
        events(on: settings.todayKey, kind: .mood)
            .filter { !$0.tags.contains(EventTag.noneReported) }
            .sorted { $0.startAt > $1.startAt }
    }

    /// One-tap symptom log at the current time (e.g. "headache now").
    ///
    /// Also ensures a matching `SymptomType` exists, so the same symptom is
    /// offered in the check-in card and shows up in history — a quick log and a
    /// full log are the same underlying thing. A default severity is used so the
    /// entry actually registers in the analysis (which needs a severity).
    @discardableResult
    func logSymptom(_ name: String, severity: Int = 3, at date: Date = .now) -> LogEvent {
        let display = SymptomName.displayName(for: name)
        addSymptomType(named: display)
        return add(
            kind: .symptom,
            startAt: date,
            intensity: severity,
            label: display,
            dayPart: DayPart.of(date, dayStartHour: settings.dayStartHour, zone: settings.zone(at: date))
        )
    }

    /// Count of a given symptom logged today.
    func symptomCountToday(_ name: String) -> Int {
        events(on: settings.todayKey, kind: .symptom)
            .filter { event in
                guard let existing = event.label else { return false }
                return SymptomName.matches(existing, name)
            }
            .count
    }

    /// Record that a signal was affirmatively answered as "nothing to report".
    ///
    /// Replaces any existing answer for that kind on that day, so answering
    /// twice does not leave a stale value behind.
    func recordNone(kind: EventKind, on dayKey: String) {
        clear(kind: kind, on: dayKey)
        let day = settings.dayStart(of: dayKey) ?? .now
        _ = add(
            kind: kind,
            startAt: day.addingTimeInterval(12 * 3600),
            dayKey: dayKey,
            tags: [EventTag.noneReported]
        )
    }

    /// Remove every event of a kind on a day. Used when re-answering a card.
    func clear(kind: EventKind, on dayKey: String) {
        for event in events(on: dayKey, kind: kind) {
            context.delete(event)
        }
        save()
    }

    /// Remove events of a kind on a day that match a source (and optional
    /// `externalID`). Used by importers that must not wipe Google / manual rows
    /// when replacing their own daily total.
    func clear(kind: EventKind, on dayKey: String, source: EventSource, externalID: String? = nil) {
        for event in events(on: dayKey, kind: kind) where event.source == source {
            if let externalID, event.externalID != externalID { continue }
            context.delete(event)
        }
        save()
    }

    /// Remove only the **hand-entered** events of a kind on a day.
    ///
    /// Used when re-answering a card that shares its kind with an importer.
    /// A blanket `clear` on exercise would delete a HealthKit workout and the
    /// commit would write it back as manual — after which the importer's
    /// `externalID` dedupe would never touch it again, permanently laundering a
    /// machine record into a human one.
    func clearManual(kind: EventKind, on dayKey: String) {
        for event in events(on: dayKey, kind: kind) where event.source == .manual {
            context.delete(event)
        }
        save()
    }


    func delete(_ event: LogEvent) {
        let wasTravel = event.kind == .travel
        context.delete(event)
        save()
        if wasTravel { refreshZoneTimeline() }
    }

    /// Marks a HealthKit-derived event as hand-edited.
    ///
    /// Manual always wins: once touched, later imports skip this row rather than
    /// overwriting a human answer with a machine one.
    func markEdited(_ event: LogEvent) {
        event.sourceRaw = EventSource.manual.rawValue
        save()
    }

    func save() {
        guard context.hasChanges else { return }
        do {
            try context.save()
        } catch {
            // Surfacing this properly is a Phase 9 concern; losing a write
            // silently is not acceptable even now.
            assertionFailure("LogStore save failed: \(error)")
        }
    }

    // MARK: - Places

    /// Find an existing place by name. Does **not** create one — typing a
    /// restaurant prefix during autosave must not mint Place rows.
    func existingPlace(named rawName: String) -> Place? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return allPlaces().first {
            $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
    }

    /// Find or create a place by name.
    ///
    /// Name matching is case- and whitespace-insensitive because the entire
    /// point of the `Place` model is to stop "Chipotle" and "chipotle" from
    /// splitting a sample that is already barely large enough.
    /// Prefer `existingPlace` during autosave; call this on Submit.
    func place(named rawName: String, category: String? = nil) -> Place? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }

        if let existing = existingPlace(named: name) {
            if let category, existing.category == nil { existing.category = category }
            return existing
        }

        let place = Place(name: name, category: category)
        context.insert(place)
        save()
        return place
    }

    func allPlaces() -> [Place] {
        let descriptor = FetchDescriptor<Place>(sortBy: [SortDescriptor(\.name)])
        return (try? context.fetch(descriptor)) ?? []
    }

    /// Derived rather than stored — a cached count goes stale on delete.
    /// Leftovers are the same order eaten later, not another visit.
    func visitCount(for place: Place) -> Int {
        place.events.filter { $0.kind == .food && !$0.tags.contains(EventTag.leftovers) }.count
    }

    /// Recent restaurant meals before `dayKey` (most recent first), for the
    /// food card's "rest of …" chips. Same-day meals come from the draft.
    func recentRestaurantMeals(before dayKey: String, days: Int = 2) -> [EventSnapshot] {
        (1...max(days, 1)).compactMap { DayKey.offset(dayKey, by: -$0) }
            .flatMap { key in
                snapshots(on: key)
                    .filter(RestaurantSuspicionEngine.isRestaurantMeal)
                    .sorted { $0.startAt > $1.startAt }
            }
    }

    /// Drop Place rows that were never attached to a submitted meal (e.g. typed
    /// prefixes left behind by older autosave behaviour). Any food event keeps a
    /// place, leftovers included.
    func pruneUnusedPlaces() {
        let orphans = allPlaces().filter { !$0.events.contains { $0.kind == .food } }
        guard !orphans.isEmpty else { return }
        for place in orphans { context.delete(place) }
        save()
    }

    /// Every food you have logged, for the food card's type-ahead.
    ///
    /// The type-ahead exists because free text means a keyboard, and a keyboard
    /// at 11pm is what stops a check-in getting finished. You eat the same
    /// things constantly, so your own history is the best predictor.
    func foodTrie() -> PrefixTrie {
        PrefixTrie(foodEvents().compactMap { event in
            event.label.map { (text: $0, date: event.startAt) }
        })
    }

    /// Every restaurant a submitted meal was eaten at, one entry per visit.
    /// Only real `Place` links count — never typed-but-unsubmitted prefixes.
    func placeTrie() -> PrefixTrie {
        PrefixTrie(foodEvents().compactMap { event in
            event.place.map { (text: $0.name, date: event.startAt) }
        })
    }

    private func foodEvents() -> [LogEvent] {
        let descriptor = FetchDescriptor<LogEvent>(
            predicate: #Predicate { $0.kindRaw == "food" },
            sortBy: [SortDescriptor(\.startAt)]
        )
        return ((try? context.fetch(descriptor)) ?? [])
            .filter { !$0.tags.contains(EventTag.noneReported) }
    }

    /// Recent screen-time totals, newest first. Feeds the card's quick chips —
    /// phone use is habitual, so your own history is the best guess available.
    func recentScreenTimeMinutes(limit: Int = 30) -> [Int] {
        let descriptor = FetchDescriptor<LogEvent>(
            predicate: #Predicate { $0.kindRaw == "screenTime" },
            sortBy: [SortDescriptor(\.startAt, order: .reverse)]
        )
        return ((try? context.fetch(descriptor)) ?? [])
            .prefix(limit)
            .compactMap { $0.amount.map(Int.init) }
    }

    /// Today's step count, from whichever importer reported the most.
    func steps(on dayKey: String) -> Int? {
        events(on: dayKey, kind: .steps).compactMap(\.amount).max().map(Int.init)
    }

    // MARK: - Symptom types

    /// Active symptom types. **Ships empty**: the user is asymptomatic, so a
    /// prescribed list would be a card answered "none" every night forever. The
    /// list is extensible instead, because the thing noticed in month three is
    /// exactly the thing worth catching.
    func symptomTypes(includeArchived: Bool = false) -> [SymptomType] {
        let descriptor = FetchDescriptor<SymptomType>(sortBy: [SortDescriptor(\.createdAt)])
        let all = (try? context.fetch(descriptor)) ?? []
        return includeArchived ? all : all.filter { !$0.isArchived }
    }

    @discardableResult
    func addSymptomType(named name: String) -> SymptomType? {
        let display = SymptomName.displayName(for: name)
        guard !display.isEmpty else { return nil }
        let key = SymptomName.matchingKey(display)
        if let existing = symptomTypes(includeArchived: true).first(where: {
            SymptomName.matchingKey($0.name) == key
        }) {
            existing.name = display
            existing.isArchived = false
            save()
            return existing
        }
        let type = SymptomType(name: display)
        context.insert(type)
        save()
        return type
    }

    /// Archive rather than delete: a retired type must not orphan the events
    /// already logged against it.
    func archiveSymptomType(_ type: SymptomType) {
        type.isArchived = true
        save()
    }

    /// One-shot: collapse stomachache spelling variants into a single label /
    /// SymptomType so history and the quick logger stay aligned.
    func mergeStomachacheSymptoms() {
        let canonical = SymptomName.stomachache
        for event in allEvents() where event.kind == .symptom {
            guard let label = event.label,
                  SymptomName.matchingKey(label) == canonical else { continue }
            event.label = canonical
        }

        let duplicates = symptomTypes(includeArchived: true).filter {
            SymptomName.matchingKey($0.name) == canonical
        }
        guard !duplicates.isEmpty else {
            save()
            return
        }
        let keep = duplicates.first(where: { $0.name == canonical }) ?? duplicates[0]
        keep.name = canonical
        keep.isArchived = false
        for type in duplicates where type.id != keep.id {
            type.isArchived = true
        }
        save()
    }

    // MARK: - Travel

    /// Every logged flight, oldest first.
    func travelLegs() -> [TravelLeg] {
        let descriptor = FetchDescriptor<LogEvent>(
            predicate: #Predicate { $0.kindRaw == "travel" },
            sortBy: [SortDescriptor(\.startAt)]
        )
        return ((try? context.fetch(descriptor)) ?? []).compactMap(\.travelLeg)
    }

    /// Rebuilds "which zone was I in, when" from the logged flights.
    ///
    /// Must run after any change to a `.travel` event, because every day key
    /// written afterwards depends on it.
    func refreshZoneTimeline() {
        settings.updateZoneTimeline(
            ZoneTimeline(homeZone: settings.homeZone, legs: travelLegs())
        )
    }

    @discardableResult
    func addFlight(
        departAt: Date,
        arriveAt: Date,
        from: TimeZone,
        to: TimeZone,
        fromLabel: String,
        toLabel: String
    ) -> LogEvent {
        let details = TravelDetails(
            fromZoneID: from.identifier,
            toZoneID: to.identifier,
            fromLabel: fromLabel,
            toLabel: toLabel
        )
        // Filed under the departure day, in the departure zone: the flight is
        // part of the day you left, which is the whole point of logging it.
        let key = DayKey.of(departAt, dayStartHour: settings.dayStartHour, zone: from)
        let event = add(
            kind: .travel,
            startAt: departAt,
            dayKey: key,
            endAt: arriveAt,
            label: "\(fromLabel) → \(toLabel)",
            amount: max(0, arriveAt.timeIntervalSince(departAt) / 60),
            detailsJSON: EventDetails.encode(details)
        )
        refreshZoneTimeline()
        return event
    }

    // MARK: - Day summaries

    /// Day keys with at least one event, newest first.
    func loggedDayKeys() -> [String] {
        Array(Set(allEvents().map(\.dayKey))).sorted(by: >)
    }

    /// Whether a HealthKit sample has already been imported.
    func hasEvent(withExternalID id: String) -> Bool {
        let descriptor = FetchDescriptor<LogEvent>(
            predicate: #Predicate { $0.externalID == id }
        )
        return ((try? context.fetch(descriptor)) ?? []).isEmpty == false
    }

    /// Re-insert an event from an export, **preserving its original id** so the
    /// merge stays idempotent across repeated imports.
    func insert(snapshot: EventSnapshot, place: Place?) {
        let event = LogEvent(
            kind: snapshot.kind,
            startAt: snapshot.startAt,
            dayKey: snapshot.dayKey,
            endAt: snapshot.endAt,
            intensity: snapshot.intensity,
            label: snapshot.label,
            amount: snapshot.amount,
            place: place,
            locationMode: snapshot.locationMode,
            dayPart: snapshot.dayPart,
            source: snapshot.source,
            externalID: nil,
            tags: snapshot.tags,
            note: snapshot.note,
            detailsJSON: snapshot.detailsJSON
        )
        event.id = snapshot.id
        event.placeNameSnapshot = snapshot.placeName
        context.insert(event)
    }

    /// Deletes everything. Debug tooling and the import flow only.
    func wipe() {
        for event in allEvents() { context.delete(event) }
        for place in allPlaces() { context.delete(place) }
        for type in symptomTypes(includeArchived: true) { context.delete(type) }
        save()
        refreshZoneTimeline()
    }
}

// MARK: - Environment

import SwiftUI

private struct LogStoreKey: EnvironmentKey {
    static let defaultValue: LogStore? = nil
}

extension EnvironmentValues {
    /// Injected by `WellPingApp`, not a singleton — so tests and previews can
    /// supply an in-memory store without touching global state.
    var logStore: LogStore? {
        get { self[LogStoreKey.self] }
        set { self[LogStoreKey.self] = newValue }
    }
}
