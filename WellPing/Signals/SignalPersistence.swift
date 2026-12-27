import Foundation

/// Everything needed to turn a draft answer into stored events.
struct CommitContext {
    let store: LogStore
    let settings: AppSettings
    let dayKey: String
    /// Midnight of the named calendar date, in the zone that day was lived in.
    /// Span hours are offsets from here, so an hour of 26 is 2am the next day.
    let dayStart: Date
    let zone: TimeZone
    /// Draft flights not yet in the store — so sleep on the same check-in as a
    /// newly entered red-eye still sees the origin/destination split.
    var extraLegs: [TravelLeg] = []
    /// True when writing to the logical day currently in progress.
    let isToday: Bool
    /// True on Submit (and similar). Autosave passes false so typing a restaurant
    /// name does not mint Place rows for every prefix.
    let finalizing: Bool

    var dayStartHour: Int { settings.dayStartHour }

    var travel: TravelDayContext {
        TravelDayContext(dayKey: dayKey, extraLegs: extraLegs, settings: settings)
    }

    /// A fractional hour-of-day as a real instant on this day.
    func at(hours: Double) -> Date { dayStart.addingTimeInterval(hours * 3600) }

    /// Places a clock time onto this logical day, keeping the time and pinning
    /// the date — which is what a backfill needs.
    func timestamp(_ time: Date, in zone: TimeZone? = nil) -> Date {
        let z = zone ?? self.zone
        return WallClock.pin(time, toDayKey: dayKey, dayStartHour: dayStartHour, zone: z)
            ?? at(hours: 12)
    }

    func dayPart(of date: Date) -> DayPart {
        DayPart.of(date, dayStartHour: dayStartHour, zone: zone)
    }

    func dayPart(hour: Double) -> DayPart {
        DayPart.of(hour: Int(hour) % 24, dayStartHour: dayStartHour)
    }
}

/// Reading and writing one signal.
///
/// Before this existed, adding a signal meant editing three parallel switches —
/// `CheckInCommitter.write`, `DraftLoader.load`, and `CheckInDraft.hasContent` —
/// which sat in two files and were easy to leave half-updated. This mirrors the
/// `FeatureContributor` pattern on the persistence side: one small struct per
/// signal, all in one file, iterated by the committer and the loader.
protocol SignalPersistence {
    static var kind: EventKind { get }

    /// Does the draft hold an answer for this signal?
    static func hasContent(_ d: CheckInDraft) -> Bool

    /// A value that changes whenever this signal's draft state changes.
    /// Drives autosave: only kinds whose digest moved get rewritten.
    static func digest(_ d: CheckInDraft) -> Int

    /// Write the draft's answer as events. The kind has already been cleared.
    static func write(_ d: CheckInDraft, _ ctx: CommitContext)

    /// Load stored events for this kind back into a draft.
    static func load(_ events: [LogEvent], into d: CheckInDraft)

    /// Wipe this signal's draft state, for "nothing to report".
    static func clearDraft(_ d: CheckInDraft)

    /// True when the signal is **additive** — every entry is its own moment and
    /// committing must never clear what is already stored. Mood only.
    static var isAdditive: Bool { get }

    /// True when an importer also writes this kind, so a re-commit must clear
    /// only the manual rows.
    static var preservesImported: Bool { get }
}

extension SignalPersistence {
    static var isAdditive: Bool { false }
    static var preservesImported: Bool { false }
}

// MARK: - The table

extension SignalPersistence {
    /// Type-erased view, so the committer and loader can hold a heterogeneous list.
    static var erased: AnySignalPersistence {
        AnySignalPersistence(
            kind: kind,
            hasContent: hasContent,
            digest: digest,
            write: write,
            load: load,
            clearDraft: clearDraft,
            isAdditive: isAdditive,
            preservesImported: preservesImported
        )
    }
}

struct AnySignalPersistence {
    let kind: EventKind
    let hasContent: (CheckInDraft) -> Bool
    let digest: (CheckInDraft) -> Int
    let write: (CheckInDraft, CommitContext) -> Void
    let load: ([LogEvent], CheckInDraft) -> Void
    let clearDraft: (CheckInDraft) -> Void
    let isAdditive: Bool
    let preservesImported: Bool
}

enum SignalPersistenceTable {
    static let all: [AnySignalPersistence] = [
        MoodPersistence.erased,
        FatiguePersistence.erased,
        SupplementPersistence.erased,
        SymptomPersistence.erased,
        CaffeinePersistence.erased,
        ScreenTimePersistence.erased,
        FoodPersistence.erased,
        ExercisePersistence.erased,
        StepsPersistence.erased,
        NapPersistence.erased,
        SleepPersistence.erased,
        TravelPersistence.erased,
    ]

    private static let byKind: [EventKind: AnySignalPersistence] = {
        Dictionary(uniqueKeysWithValues: all.map { ($0.kind, $0) })
    }()

    static func of(_ kind: EventKind) -> AnySignalPersistence? { byKind[kind] }
}

// MARK: - Mood

struct MoodPersistence: SignalPersistence {
    static let kind = EventKind.mood
    static let isAdditive = true

    static func hasContent(_ d: CheckInDraft) -> Bool { d.moodEmotion != nil }
    static func digest(_ d: CheckInDraft) -> Int {
        var h = Hasher(); h.combine(d.moodEmotion); h.combine(d.moodNote); return h.finalize()
    }
    static func clearDraft(_ d: CheckInDraft) { d.moodEmotion = nil }

    static func write(_ d: CheckInDraft, _ ctx: CommitContext) {
        guard let emotion = d.moodEmotion else { return }
        // A mood logged in a check-in is timestamped like any moment. For a
        // same-day check-in that's now; for a backfill it's a representative
        // time on that day (by mode) so it lands on the right day.
        let part: DayPart = d.mode == .morning ? .morning : .evening
        let when = ctx.isToday
            ? Date()
            : part.representativeDate(onDayStarting: ctx.dayStart, dayStartHour: ctx.dayStartHour)
        ctx.store.replaceCheckInMood(
            dayKey: ctx.dayKey,
            part: part,
            emotion: emotion,
            at: when,
            note: d.moodNote.isEmpty ? nil : d.moodNote
        )
    }

    /// Restore this check-in's own reading so changing your mind edits it
    /// rather than stacking another. Quick moods (no check-in tag) stay out.
    static func load(_ events: [LogEvent], into d: CheckInDraft) {
        let part: DayPart = d.mode == .morning ? .morning : .evening
        let match = events.last { event in
            event.tags.contains(EventTag.checkIn) && event.dayPart == part
        } ?? events.last { $0.tags.contains(EventTag.checkIn) }
        guard let match, let label = match.label, let emotion = Emotion(label: label) else { return }
        d.moodEmotion = emotion
        if let note = match.note, d.moodNote.isEmpty { d.moodNote = note }
    }
}

// MARK: - Fatigue

struct FatiguePersistence: SignalPersistence {
    static let kind = EventKind.fatigue

    static func hasContent(_ d: CheckInDraft) -> Bool { !d.fatigueSpans.isEmpty }
    static func digest(_ d: CheckInDraft) -> Int { spanDigest(d.fatigueSpans) }
    static func clearDraft(_ d: CheckInDraft) { d.fatigueSpans.removeAll() }

    static func write(_ d: CheckInDraft, _ ctx: CommitContext) {
        for span in d.fatigueSpans {
            ctx.store.add(
                kind: .fatigue,
                startAt: ctx.at(hours: span.lo),
                dayKey: ctx.dayKey,
                endAt: ctx.at(hours: span.hi),
                dayPart: ctx.dayPart(hour: span.lo)
            )
        }
    }

    static func load(_ events: [LogEvent], into d: CheckInDraft) {
        d.fatigueSpans = events.map { spanFromInterval($0, in: d) }
    }
}

// MARK: - Supplements

struct SupplementPersistence: SignalPersistence {
    static let kind = EventKind.supplement

    static func hasContent(_ d: CheckInDraft) -> Bool {
        d.ironTaken != nil || d.vitaminDTaken != nil
    }
    static func digest(_ d: CheckInDraft) -> Int {
        var h = Hasher(); h.combine(d.ironTaken); h.combine(d.vitaminDTaken); return h.finalize()
    }
    static func clearDraft(_ d: CheckInDraft) { d.ironTaken = nil; d.vitaminDTaken = nil }

    static func write(_ d: CheckInDraft, _ ctx: CommitContext) {
        if let iron = d.ironTaken {
            ctx.store.add(kind: .supplement, startAt: ctx.at(hours: 9), dayKey: ctx.dayKey,
                          intensity: iron ? 1 : 0, label: SupplementType.iron.rawValue)
        }
        if let vitD = d.vitaminDTaken {
            ctx.store.add(kind: .supplement, startAt: ctx.at(hours: 9), dayKey: ctx.dayKey,
                          intensity: vitD ? 1 : 0, label: SupplementType.vitaminD.rawValue)
        }
    }

    static func load(_ events: [LogEvent], into d: CheckInDraft) {
        for event in events {
            let taken = (event.intensity ?? 0) == 1
            if event.label == SupplementType.iron.rawValue { d.ironTaken = taken }
            if event.label == SupplementType.vitaminD.rawValue { d.vitaminDTaken = taken }
        }
    }
}

// MARK: - Symptoms

struct SymptomPersistence: SignalPersistence {
    static let kind = EventKind.symptom

    static func hasContent(_ d: CheckInDraft) -> Bool { !d.symptoms.isEmpty }
    static func digest(_ d: CheckInDraft) -> Int {
        var h = Hasher()
        for s in d.symptoms { h.combine(s.typeName); h.combine(s.onset) }
        return h.finalize()
    }
    static func clearDraft(_ d: CheckInDraft) { d.symptoms.removeAll() }

    static func write(_ d: CheckInDraft, _ ctx: CommitContext) {
        for symptom in d.symptoms {
            ctx.store.add(
                kind: .symptom,
                startAt: symptom.onset.representativeDate(onDayStarting: ctx.dayStart,
                                                          dayStartHour: ctx.dayStartHour),
                dayKey: ctx.dayKey,
                intensity: 1,
                label: symptom.typeName,
                dayPart: symptom.onset
            )
        }
    }

    static func load(_ events: [LogEvent], into d: CheckInDraft) {
        d.symptoms = events.map {
            .init(typeName: $0.label ?? "symptom", onset: $0.dayPart ?? .evening)
        }
    }
}

// MARK: - Caffeine

struct CaffeinePersistence: SignalPersistence {
    static let kind = EventKind.caffeine

    static func hasContent(_ d: CheckInDraft) -> Bool { !d.caffeineEntries.isEmpty }
    static func digest(_ d: CheckInDraft) -> Int {
        var h = Hasher()
        for entry in d.caffeineEntries.sorted(by: { $0.lo < $1.lo }) {
            h.combine(Int((entry.lo * 100).rounded()))
            h.combine(Int((entry.hi * 100).rounded()))
            h.combine(entry.drink)
            h.combine(Int((entry.servings * 100).rounded()))
        }
        return h.finalize()
    }
    static func clearDraft(_ d: CheckInDraft) { d.caffeineEntries.removeAll() }

    static func write(_ d: CheckInDraft, _ ctx: CommitContext) {
        // Stored as an interval (start–end of sipping); the analysis reads the
        // *end* as the last sip for the caffeine-to-sleep gap. `amount` is the
        // estimated mg after servings (so a half coffee is 50, not 100).
        for entry in d.caffeineEntries {
            ctx.store.add(
                kind: .caffeine,
                startAt: ctx.at(hours: entry.lo),
                dayKey: ctx.dayKey,
                endAt: ctx.at(hours: entry.hi),
                label: entry.drink.label,
                amount: entry.mg,
                dayPart: ctx.dayPart(hour: entry.lo)
            )
        }
    }

    static func load(_ events: [LogEvent], into d: CheckInDraft) {
        d.caffeineEntries = events.map { event in
            let span: HourSpan = event.endAt == nil
                // A drink with no end was logged as an instant; give it a nominal
                // half-hour so it is visible and draggable on the timeline.
                ? HourSpan(start: hourOfDay(event.startAt, in: d), end: hourOfDay(event.startAt, in: d) + 0.5)
                : spanFromInterval(event, in: d)
            let drink = CaffeineDrink.from(label: event.label)
            // Recover half-cups from stored mg (full-cup doses are the enum values).
            let full = drink.estimatedMg
            let amount = event.amount ?? full
            let servings: Double = (full > 0 && amount <= full * 0.75) ? 0.5 : 1
            return CheckInDraft.CaffeineDraft(
                id: span.id,
                start: span.start,
                end: span.end,
                drink: drink,
                servings: servings
            )
        }
    }
}

// MARK: - Screen time

struct ScreenTimePersistence: SignalPersistence {
    static let kind = EventKind.screenTime

    static func hasContent(_ d: CheckInDraft) -> Bool { d.screenTimeMinutes != nil }
    static func digest(_ d: CheckInDraft) -> Int { d.screenTimeMinutes ?? -1 }
    static func clearDraft(_ d: CheckInDraft) { d.screenTimeMinutes = nil }

    static func write(_ d: CheckInDraft, _ ctx: CommitContext) {
        guard let minutes = d.screenTimeMinutes else { return }
        ctx.store.add(
            kind: .screenTime,
            startAt: ctx.at(hours: 21),
            dayKey: ctx.dayKey,
            label: ScreenTimeSource.manual.rawValue,
            amount: Double(minutes)
        )
    }

    static func load(_ events: [LogEvent], into d: CheckInDraft) {
        if let minutes = events.compactMap(\.amount).max() {
            d.screenTimeMinutes = Int(minutes)
        }
    }
}

// MARK: - Food

struct FoodPersistence: SignalPersistence {
    static let kind = EventKind.food

    static func hasContent(_ d: CheckInDraft) -> Bool { !d.meals.isEmpty }
    static func digest(_ d: CheckInDraft) -> Int {
        var h = Hasher()
        for m in d.meals.sorted(by: { $0.hour < $1.hour }) {
            h.combine(Int((m.hour * 100).rounded()))
            h.combine(m.label); h.combine(m.placeName)
            h.combine(m.location); h.combine(m.suspect)
            h.combine(m.portion); h.combine(m.isLeftovers)
        }
        return h.finalize()
    }
    static func clearDraft(_ d: CheckInDraft) { d.meals.removeAll() }

    static func write(_ d: CheckInDraft, _ ctx: CommitContext) {
        for meal in d.meals {
            let label = meal.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty else { continue }
            let trimmed = meal.placeName.trimmingCharacters(in: .whitespacesAndNewlines)
            // Only mint a Place on Submit. Autosave keeps the typed name as a
            // snapshot so prefixes like "Chi" never become autocomplete rows.
            let place: Place?
            let placeName: String?
            if trimmed.isEmpty {
                place = nil
                placeName = nil
            } else if ctx.finalizing {
                place = ctx.store.place(named: trimmed)
                placeName = place?.name
            } else if let existing = ctx.store.existingPlace(named: trimmed) {
                place = existing
                placeName = existing.name
            } else {
                place = nil
                placeName = trimmed
            }
            // Restaurant named → out; blank → home. The check-in no longer asks
            // for a mode chip; the place field is the whole signal. Leftovers
            // eaten at home still name the restaurant: the food is what matters.
            let location: LocationMode = trimmed.isEmpty ? .home : .out
            let startAt = ctx.at(hours: meal.hour)
            var tags: [String] = []
            if meal.suspect { tags.append(EventTag.suspectedAllergen) }
            if meal.isLeftovers { tags.append(EventTag.leftovers) }
            ctx.store.add(
                kind: .food,
                startAt: startAt,
                dayKey: ctx.dayKey,
                label: label,
                // nil = the whole meal, which is also what every older event means.
                amount: meal.portion < 1 ? meal.portion : nil,
                place: place,
                locationMode: location,
                dayPart: ctx.dayPart(hour: meal.hour),
                tags: tags,
                placeName: placeName
            )
        }
    }

    static func load(_ events: [LogEvent], into d: CheckInDraft) {
        d.meals = events.map { event in
            let placeName = event.placeNameSnapshot ?? event.place?.name ?? ""
            return .init(
                hour: hourOfDay(event.startAt, in: d),
                label: event.label ?? "",
                // A stored meal with a place but no mode came back from an
                // export or an older build; treat the place as evidence it was
                // eaten out rather than dropping the only fact available.
                location: event.locationMode ?? (placeName.isEmpty ? nil : .out),
                placeName: placeName,
                suspect: event.tags.contains(EventTag.suspectedAllergen),
                portion: event.amount.map { min(max($0, 0.5), 1) } ?? 1,
                isLeftovers: event.tags.contains(EventTag.leftovers)
            )
        }
    }
}

// MARK: - Exercise

struct ExercisePersistence: SignalPersistence {
    static let kind = EventKind.exercise
    /// HealthKit writes workouts too — clear only what a human typed.
    static let preservesImported = true

    static func hasContent(_ d: CheckInDraft) -> Bool { !d.exercises.isEmpty }
    static func digest(_ d: CheckInDraft) -> Int {
        var h = Hasher()
        for e in d.exercises { h.combine(e.type); h.combine(e.minutes); h.combine(e.dayPart) }
        return h.finalize()
    }
    static func clearDraft(_ d: CheckInDraft) { d.exercises.removeAll() }

    static func write(_ d: CheckInDraft, _ ctx: CommitContext) {
        for session in d.exercises {
            let start = session.dayPart.representativeDate(
                onDayStarting: ctx.dayStart, dayStartHour: ctx.dayStartHour
            )
            ctx.store.add(
                kind: .exercise,
                startAt: start,
                dayKey: ctx.dayKey,
                endAt: start.addingTimeInterval(Double(session.minutes) * 60),
                label: session.type,
                amount: Double(session.minutes),
                dayPart: session.dayPart
            )
        }
    }

    static func load(_ events: [LogEvent], into d: CheckInDraft) {
        // Only hand-entered sessions become draft rows. Imported workouts are
        // displayed by the card straight from the store, so they are never
        // rewritten as manual on commit.
        d.exercises = events.filter { $0.source == .manual }.map {
            .init(
                type: CheckInDraft.ExerciseDraft.normalizeType($0.label ?? "other"),
                minutes: Int($0.amount ?? $0.durationMinutes ?? 30),
                dayPart: $0.dayPart ?? .evening
            )
        }
    }
}

// MARK: - Steps

/// Manual step totals. HealthKit / Google Fit write the same kind with
/// `preservesImported` so a re-commit cannot launder an import into a typed row.
struct StepsPersistence: SignalPersistence {
    static let kind = EventKind.steps
    static let preservesImported = true

    static func hasContent(_ d: CheckInDraft) -> Bool {
        (d.manualSteps ?? 0) > 0
    }
    static func digest(_ d: CheckInDraft) -> Int {
        var h = Hasher(); h.combine(d.manualSteps); return h.finalize()
    }
    static func clearDraft(_ d: CheckInDraft) { d.manualSteps = nil }

    static func write(_ d: CheckInDraft, _ ctx: CommitContext) {
        guard let steps = d.manualSteps, steps > 0 else { return }
        ctx.store.add(
            kind: .steps,
            startAt: ctx.at(hours: 12),
            dayKey: ctx.dayKey,
            label: "manual",
            amount: Double(steps),
            source: .manual,
            externalID: "manual-steps-\(ctx.dayKey)"
        )
    }

    static func load(_ events: [LogEvent], into d: CheckInDraft) {
        d.manualSteps = events
            .filter { $0.source == .manual && !$0.tags.contains(EventTag.noneReported) }
            .compactMap(\.amount)
            .max()
            .map(Int.init)
    }
}

// MARK: - Naps

struct NapPersistence: SignalPersistence {
    static let kind = EventKind.nap

    static func hasContent(_ d: CheckInDraft) -> Bool { !d.napSpans.isEmpty }
    static func digest(_ d: CheckInDraft) -> Int { spanDigest(d.napSpans) }
    static func clearDraft(_ d: CheckInDraft) { d.napSpans.removeAll() }

    static func write(_ d: CheckInDraft, _ ctx: CommitContext) {
        for span in d.napSpans {
            let start = ctx.at(hours: span.lo)
            let end = ctx.at(hours: span.hi)
            ctx.store.add(
                kind: .nap,
                startAt: start,
                dayKey: ctx.dayKey,
                endAt: end,
                amount: max(0, end.timeIntervalSince(start) / 60),
                dayPart: ctx.dayPart(hour: span.lo)
            )
        }
    }

    static func load(_ events: [LogEvent], into d: CheckInDraft) {
        d.napSpans = events.map { spanFromInterval($0, in: d) }
    }
}

// MARK: - Sleep

struct SleepPersistence: SignalPersistence {
    static let kind = EventKind.sleep

    static func hasContent(_ d: CheckInDraft) -> Bool {
        d.bedTime != nil || d.wakeTime != nil
    }
    static func digest(_ d: CheckInDraft) -> Int {
        var h = Hasher(); h.combine(d.bedTime); h.combine(d.wakeTime)
        return h.finalize()
    }
    static func clearDraft(_ d: CheckInDraft) {
        d.bedTime = nil; d.wakeTime = nil
    }

    static func write(_ d: CheckInDraft, _ ctx: CommitContext) {
        // Stored on the **wake** day, with startAt = bedtime the evening before.
        // `DayFeatures(D).sleepHours` therefore means the night that ended on D.
        guard let bed = d.bedTime, let wake = d.wakeTime else { return }

        let travel = ctx.travel
        let bedZone = travel.bedZone
        let wakeZone = travel.wakeZone

        // Reconstruct real dates from just the clock components, each in the
        // zone that clock was showing. A red-eye bedtime is origin time; wake
        // is destination time. Interpreting both in the wake day's zone would
        // turn "10pm New York → 7am London" into a nine-hour London night.
        let bedHM = WallClock.hourMinute(of: bed, in: bedZone)
        let wakeHM = WallClock.hourMinute(of: wake, in: wakeZone)

        guard let wakeDate = WallClock.instant(
            dayKey: ctx.dayKey, hour: wakeHM.hour, minute: wakeHM.minute, zone: wakeZone
        ) else { return }

        var adjustedBed: Date?
        for offset in [0, -1, -2] {
            guard let key = DayKey.offset(ctx.dayKey, by: offset),
                  let candidate = WallClock.instant(
                    dayKey: key, hour: bedHM.hour, minute: bedHM.minute, zone: bedZone
                  )
            else { continue }
            let duration = wakeDate.timeIntervalSince(candidate)
            if duration >= 0 && duration <= 18 * 3600 {
                adjustedBed = candidate
                break
            }
        }
        let bedDate = adjustedBed ?? wakeDate.addingTimeInterval(-8 * 3600)

        ctx.store.add(
            kind: .sleep,
            startAt: bedDate,
            dayKey: ctx.dayKey,
            endAt: wakeDate
        )
    }

    static func load(_ events: [LogEvent], into d: CheckInDraft) {
        guard let sleep = events.first else { return }
        d.bedTime = sleep.startAt
        d.wakeTime = sleep.endAt
    }
}

// MARK: - Travel

struct TravelPersistence: SignalPersistence {
    static let kind = EventKind.travel

    static func hasContent(_ d: CheckInDraft) -> Bool { !d.flights.isEmpty }
    static func digest(_ d: CheckInDraft) -> Int {
        var h = Hasher()
        for f in d.flights {
            h.combine(f.departAt); h.combine(f.arriveAt)
            h.combine(f.fromZoneID); h.combine(f.toZoneID)
            h.combine(f.fromLabel); h.combine(f.toLabel)
        }
        return h.finalize()
    }
    static func clearDraft(_ d: CheckInDraft) { d.flights.removeAll() }

    static func write(_ d: CheckInDraft, _ ctx: CommitContext) {
        for flight in d.flights {
            ctx.store.addFlight(
                departAt: flight.departAt,
                arriveAt: flight.arriveAt,
                from: TimeZone(identifier: flight.fromZoneID) ?? ctx.zone,
                to: TimeZone(identifier: flight.toZoneID) ?? ctx.zone,
                fromLabel: flight.fromLabel.isEmpty ? "here" : flight.fromLabel,
                toLabel: flight.toLabel.isEmpty ? "there" : flight.toLabel
            )
        }
    }

    static func load(_ events: [LogEvent], into d: CheckInDraft) {
        d.flights = events.compactMap { event in
            guard let leg = event.travelLeg else { return nil }
            return CheckInDraft.FlightDraft(
                departAt: leg.departAt,
                arriveAt: leg.arriveAt,
                fromZoneID: leg.fromZone.identifier,
                toZoneID: leg.toZone.identifier,
                fromLabel: leg.fromLabel,
                toLabel: leg.toLabel,
                existingID: event.id
            )
        }
    }
}

// MARK: - Shared helpers

/// Order-insensitive digest of a span list — a reorder is not an edit.
private func spanDigest(_ spans: [HourSpan]) -> Int {
    spans.map { Int(($0.lo * 100).rounded()) &* 10_000 &+ Int(($0.hi * 100).rounded()) }
        .sorted()
        .reduce(17) { $0 &* 31 &+ $1 }
}

/// Fractional hour-of-day as an offset from the day's midnight in `draft.zone`.
///
/// This is the inverse of `CommitContext.at(hours:)`. Using the phone's current
/// zone — or the zone at the instant — would turn a 20:00–24:00 span into
/// 00:00–20:00 the moment a flight landed during the evening.
private func hourOfDay(_ date: Date, in draft: CheckInDraft) -> Double {
    let midnight = DayKey.date(from: draft.dayKey, zone: draft.zone) ?? date
    return date.timeIntervalSince(midnight) / 3600
}

/// Rebuilds a painted span from a stored interval.
///
/// Reconstructed from **start + duration**, never from the raw end hour: a span
/// ending at midnight is stored as next-day 00:00, whose hour-of-day is 0, which
/// would flip a 20:00–24:00 span into 00:00–20:00 — and the next autosave would
/// then persist the corruption.
private func spanFromInterval(_ event: LogEvent, in draft: CheckInDraft) -> HourSpan {
    let start = hourOfDay(event.startAt, in: draft)
    let duration = event.endAt.map { max(0, $0.timeIntervalSince(event.startAt) / 3600) } ?? 0
    return HourSpan(start: start, end: start + duration)
}

/// Where a screen-time number came from.
///
/// **There is only one case, and it is not an oversight.** iOS has no API that
/// returns Screen Time totals: `DeviceActivityReport` renders usage inside an
/// extension whose every output channel — App Group defaults, container files,
/// network, pasteboard, notifications — is silently blocked, and Apple has
/// confirmed that is deliberate and permanent. Enter it on the check-in card, or
/// via the `Log Screen Time` App Intent / Shortcut. The enum exists so that if
/// Apple ever relaxes this, it is one new case and one new writer.
enum ScreenTimeSource: String, Codable, CaseIterable, Sendable {
    case manual
}
