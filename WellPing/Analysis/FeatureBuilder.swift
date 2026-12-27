import Foundation

/// Turns raw events into feature rows, in **two explicit passes**.
///
/// 1. **Contributors** — each writes only its own signal's fields. They are
///    order-independent and never read each other's output.
/// 2. **`DerivedFeatures`** — one place computes everything cross-signal and
///    cross-day: the caffeine-to-sleep gap, supplement adherence windows.
///
/// The split exists because per-signal contributors *cannot* compute
/// cross-signal features, and letting the caffeine contributor reach into sleep
/// events would kill the modularity on the very first derived feature.
enum FeatureBuilder {

    private static let contributors: [any FeatureContributor.Type] = [
        MoodContributor.self,
        FatigueContributor.self,
        SupplementContributor.self,
        SymptomContributor.self,
        CaffeineContributor.self,
        FoodContributor.self,
        ExerciseContributor.self,
        StepsContributor.self,
        SleepContributor.self,
        NapContributor.self,
        ScreenTimeContributor.self,
        TravelContributor.self,
        WeatherContributor.self,
    ]

    /// Build one row per day that has any events, oldest first.
    ///
    /// `homeZone` is needed only to seed the jet-lag model: without it, the first
    /// flight in the series has no "before" to be a shift away from.
    static func build(from events: [EventSnapshot], homeZone: TimeZone = .current) -> [DayFeatures] {
        let byDay = Dictionary(grouping: events, by: \.dayKey)
        let zones = ZoneTimeline(
            homeZone: homeZone,
            legs: events.compactMap(\.travelLeg)
        )

        var rows: [DayFeatures] = byDay.keys.sorted().compactMap { key in
            guard let date = DayKey.date(from: key) else { return nil }
            var features = DayFeatures(date: date, dayKey: key)
            let dayEvents = byDay[key] ?? []

            // Pass 1
            for contributor in contributors {
                let matching = dayEvents.filter { $0.kind == contributor.kind }
                guard !matching.isEmpty else { continue }
                contributor.contribute(matching, into: &features, zones: zones)
            }

            features.answered = answerStates(in: dayEvents)
            return features
        }

        // Pass 2 — needs the whole series, so it runs after every row exists.
        DerivedFeatures.apply(to: &rows, zones: zones, eventsByDay: byDay)
        return rows
    }

    private static func answerStates(in events: [EventSnapshot]) -> [EventKind: AnswerState] {
        var result: [EventKind: AnswerState] = [:]
        for kind in EventKind.allKnown {
            let matching = events.filter { $0.kind == kind }
            if matching.contains(where: { $0.tags.contains(EventTag.noneReported) }) {
                result[kind] = .explicitlyNone
            } else if !matching.isEmpty {
                result[kind] = .answered
            } else {
                result[kind] = .skipped
            }
        }
        return result
    }
}

/// Pass 2: everything that needs more than one signal, or more than one day.
enum DerivedFeatures {

    static func apply(
        to rows: inout [DayFeatures],
        zones: ZoneTimeline = ZoneTimeline(),
        eventsByDay: [String: [EventSnapshot]] = [:]
    ) {
        applySleepDebtEWMA(&rows)
        applyCaffeineEWMA(&rows)
        for index in rows.indices {
            applyFatigueEquivalent(&rows, at: index)
            applyFatiguedHours(&rows, at: index, eventsByDay: eventsByDay)
            applyCaffeineSleepGap(&rows, at: index)
            applyAdherenceWindows(&rows, at: index)
            applyJetLag(&rows, at: index, zones: zones)
            applyRecentCaffeine(&rows, at: index)
            applyWakeWindows(&rows, at: index, eventsByDay: eventsByDay, zones: zones)
            applyEveningCaffeine(&rows, at: index, eventsByDay: eventsByDay, zones: zones)
            applyExercisedYesterday(&rows, at: index)
            applySupplementFrequency7d(&rows, at: index)
        }
        applySleepDevFromMedian(&rows)
        applySleepVariabilityEWMA(&rows)
        applyCaffeineEWMABuckets(&rows)
        applyScreenStepsCells(&rows)
        applyAwakeWindows(&rows)
        applyMealTimingDeviation(&rows)
    }

    /// Awake span per day, then everything expressed against it: fatigue as a
    /// share of waking time, and sunlight that fell while awake.
    ///
    /// Tonight's bedtime is on the *next* row (sleep is filed on the wake day),
    /// matched by day key so a gap in logging cannot borrow a bedtime from a
    /// week later. A missing end uses the personal median bed or wake time.
    private static func applyAwakeWindows(_ rows: inout [DayFeatures]) {
        let typicalWake = Stats.median(rows.compactMap(\.wakeTimeHour))
        let typicalBed = Stats.median(rows.compactMap(\.bedTimeHour))
        let byKey = Dictionary(uniqueKeysWithValues: rows.map { ($0.dayKey, $0) })

        for index in rows.indices {
            let realWake = rows[index].wakeTimeHour
            let realBed = DayKey.offset(rows[index].dayKey, by: 1)
                .flatMap { byKey[$0]?.bedTimeHour }

            let window = awakeWindow(
                wake: realWake, bed: realBed,
                typicalWake: typicalWake, typicalBed: typicalBed
            )
            rows[index].awakeHours = window.map { $0.end - $0.start }
            rows[index].awakeHoursEstimated = window == nil || realWake == nil || realBed == nil

            let awake = rows[index].awakeHours ?? 16
            rows[index].fatiguePercentAwake = observedFatigue(rows[index]).map {
                min(100, max(0, $0 / awake * 100))
            }

            if realWake != nil, let window {
                rows[index].awakeSunlightHours = awakeSunlight(rows[index], from: window.start, to: window.end)
            } else {
                rows[index].awakeSunlightHours = nil
            }
        }
    }

    /// Wake → bed on the extended-hour scale, clamped to a plausible 4–22h day.
    static func awakeWindow(
        wake: Double?, bed: Double?, typicalWake: Double?, typicalBed: Double?
    ) -> (start: Double, end: Double)? {
        guard let start = wake ?? typicalWake, let rawEnd = bed ?? typicalBed else { return nil }
        let end = min(start + 22, max(start + 4, rawEnd))
        return (start, end)
    }

    /// Equivalent fatigue load when the day actually observed fatigue: answered
    /// (including an explicit none), or marked by dizziness or a nap.
    private static func observedFatigue(_ row: DayFeatures) -> Double? {
        switch row.answered[.fatigue] {
        case .answered, .explicitlyNone:
            return row.fatigueEquivalentLoad
        default:
            return (row.fatigueSymptomHours > 0 || row.napMinutes > 0) ? row.fatigueEquivalentLoad : nil
        }
    }

    /// Sunny daylight inside [start, end]. Uses the hourly profile when stored;
    /// older rows scale the daylight band by sunlight ÷ daylight instead.
    static func awakeSunlight(_ row: DayFeatures, from start: Double, to end: Double) -> Double? {
        if let byHour = row.sunlightByHour {
            return byHour.indices.reduce(0.0) { total, hour in
                let overlap = max(0, min(Double(hour + 1), end) - max(Double(hour), start))
                return total + byHour[hour] * overlap
            }
        }
        guard let daylight = row.daylightHours, daylight > 0, let sunlight = row.sunlightHours else { return nil }
        let sunrise = 12 - daylight / 2
        let sunset = 12 + daylight / 2
        let awakeInDaylight = max(0, min(sunset, end) - max(start, sunrise))
        return awakeInDaylight * min(1, max(0, sunlight / daylight))
    }

    private static func applyMealTimingDeviation(_ rows: inout [DayFeatures]) {
        let averages = MealTiming.averages(rows.map(\.mealSlotHours))
        for index in rows.indices {
            rows[index].mealTimingDeviationHours = MealTiming.deviation(rows[index].mealSlotHours, averages: averages)
        }
    }

    /// |tired ∪ nap| in hours — a nap inside a tired stretch is counted once.
    ///
    /// Gated on the fatigue card: answered or "Wasn't tired" gives a value
    /// (naps still count on a "Wasn't tired" day), skipped gives nil.
    private static func applyFatiguedHours(
        _ rows: inout [DayFeatures],
        at index: Int,
        eventsByDay: [String: [EventSnapshot]]
    ) {
        switch rows[index].answered[.fatigue] ?? .skipped {
        case .skipped:
            rows[index].fatiguedHours = nil
        case .answered, .explicitlyNone:
            let events = eventsByDay[rows[index].dayKey] ?? []
            let spans: [(start: Date, end: Date)] = events.compactMap { event in
                guard !event.isNoneReported else { return nil }
                let end: Date?
                switch event.kind {
                case .fatigue: end = event.endAt
                case .nap:     end = event.endAt ?? event.amount.map { event.startAt.addingTimeInterval($0 * 60) }
                default:       return nil
                }
                guard let end, end > event.startAt else { return nil }
                return (event.startAt, end)
            }
            rows[index].fatiguedHours = RestaurantFatigueEngine.merge(spans)
                .reduce(0) { $0 + $1.end.timeIntervalSince($1.start) / 3600 }
        }
    }

    private static func applyFatigueEquivalent(_ rows: inout [DayFeatures], at index: Int) {
        // Naps count as worse fatigue (hours), alongside dizziness bouts.
        let napHours = rows[index].napMinutes / 60
        rows[index].fatigueEquivalentLoad =
            rows[index].fatigueLoad + rows[index].fatigueSymptomHours + napHours
    }

    /// Sleep debt as an EWMA of (8h − hours slept), α = 0.4.
    ///
    /// Positive means a run of short nights; negative means a surplus. Walked
    /// oldest→newest so each day carries the debt accumulated before it plus
    /// last night. A missing sleep log leaves the EWMA unchanged (gap in the
    /// series), rather than treating the night as zero hours.
    private static func applySleepDebtEWMA(_ rows: inout [DayFeatures]) {
        let target = 8.0
        let alpha = 0.4
        var ewma: Double?
        for index in rows.indices {
            if let sleep = rows[index].sleepHours {
                let debt = target - sleep
                ewma = ewma.map { alpha * debt + (1 - alpha) * $0 } ?? debt
            }
            rows[index].sleepDebtEWMA = ewma
        }
    }

    /// EWMA of daily caffeine dose, α = 0.4. Only advances on answered /
    /// explicitly-none days so a skip does not invent a zero.
    private static func applyCaffeineEWMA(_ rows: inout [DayFeatures]) {
        let alpha = 0.4
        var ewma: Double?
        for index in rows.indices {
            let state = rows[index].answered[.caffeine] ?? .skipped
            if state == .answered || state == .explicitlyNone {
                let dose = rows[index].caffeineDose
                ewma = ewma.map { alpha * dose + (1 - alpha) * $0 } ?? dose
            }
            rows[index].caffeineEWMA = ewma
        }
    }

    /// None for ~0; Light / Medium / Heavy from terciles of non-zero EWMA.
    private static func applyCaffeineEWMABuckets(_ rows: inout [DayFeatures]) {
        let nonzero = rows.compactMap(\.caffeineEWMA).filter { $0 > 1 }.sorted()
        let t1: Double
        let t2: Double
        if nonzero.count >= 3 {
            t1 = nonzero[nonzero.count / 3]
            t2 = nonzero[(2 * nonzero.count) / 3]
        } else {
            t1 = 100
            t2 = 250
        }
        for index in rows.indices {
            guard let ewma = rows[index].caffeineEWMA else {
                rows[index].caffeineEWMABucket = nil
                continue
            }
            if ewma <= 1 {
                rows[index].caffeineEWMABucket = "None"
            } else if ewma <= t1 {
                rows[index].caffeineEWMABucket = "Light"
            } else if ewma <= t2 {
                rows[index].caffeineEWMABucket = "Medium"
            } else {
                rows[index].caffeineEWMABucket = "Heavy"
            }
        }
    }

    /// Signed (sleep − personal median). Under- and over-sleeping can have
    /// different fatigue slopes — absolute distance would force them equal.
    private static func applySleepDevFromMedian(_ rows: inout [DayFeatures]) {
        let sleeps = rows.compactMap(\.sleepHours)
        guard let median = Stats.median(sleeps) else {
            for index in rows.indices { rows[index].sleepDevFromMedian = nil }
            return
        }
        for index in rows.indices {
            rows[index].sleepDevFromMedian = rows[index].sleepHours.map { $0 - median }
        }
    }

    /// Night-to-night variability as an EWMA deviation (`Stats.ewmaDeviation`),
    /// matched by day key rather than array position so a logging gap is a gap.
    private static func applySleepVariabilityEWMA(_ rows: inout [DayFeatures]) {
        let byKey = Dictionary(uniqueKeysWithValues: rows.map { ($0.dayKey, $0) })
        func deviation(_ row: DayFeatures, _ value: (DayFeatures) -> Double?) -> Double? {
            guard let current = value(row) else { return nil }
            let history = (1...Stats.ewmaHorizon).compactMap { lag -> (lag: Int, value: Double)? in
                guard let prior = DayKey.offset(row.dayKey, by: -lag).flatMap({ byKey[$0] }).flatMap(value)
                else { return nil }
                return (lag, prior)
            }
            return Stats.ewmaDeviation(current: current, history: history)
        }
        for index in rows.indices {
            let row = rows[index]
            rows[index].wakeTimeEWMADev = deviation(row) { $0.wakeTimeHour }
            rows[index].sleepHoursEWMADev = deviation(row) { $0.sleepHours }
            rows[index].bedTimeEWMADev = deviation(row) { $0.bedTimeHour }
        }
    }

    /// Median-split 2×2 of steps × screen time.
    private static func applyScreenStepsCells(_ rows: inout [DayFeatures]) {
        let stepMed = Stats.median(rows.compactMap(\.steps))
        let screenMed = Stats.median(rows.compactMap(\.screenTimeMinutes))
        for index in rows.indices {
            guard let steps = rows[index].steps,
                  let screen = rows[index].screenTimeMinutes,
                  let stepMed, let screenMed
            else {
                rows[index].screenStepsCell = nil
                continue
            }
            let stepSide = steps >= stepMed ? "High steps" : "Low steps"
            let screenSide = screen >= screenMed ? "High screen" : "Low screen"
            rows[index].screenStepsCell = "\(stepSide) / \(screenSide)"
        }
    }

    /// Caffeine load over the previous three calendar days (not including today).
    ///
    /// Needs at least two of those three days to have an answered caffeine
    /// signal — otherwise a single logged day would look like a "streak".
    private static func applyRecentCaffeine(_ rows: inout [DayFeatures], at index: Int) {
        let byKey = Dictionary(uniqueKeysWithValues: rows.map { ($0.dayKey, $0) })
        var total = 0.0
        var answeredDays = 0
        for lag in 1...3 {
            guard let key = DayKey.offset(rows[index].dayKey, by: -lag),
                  let prior = byKey[key]
            else { continue }
            let state = prior.answered[.caffeine] ?? .skipped
            guard state == .answered || state == .explicitlyNone else { continue }
            total += prior.caffeineDose
            answeredDays += 1
        }
        rows[index].recentCaffeineMg = answeredDays >= 2 ? total : nil
    }

    /// mg with drink start (or last sip) at or after 17:00 local.
    private static func applyEveningCaffeine(
        _ rows: inout [DayFeatures],
        at index: Int,
        eventsByDay: [String: [EventSnapshot]],
        zones: ZoneTimeline
    ) {
        let state = rows[index].answered[.caffeine] ?? .skipped
        switch state {
        case .skipped:
            rows[index].eveningCaffeineMg = nil
        case .explicitlyNone:
            rows[index].eveningCaffeineMg = 0
        case .answered:
            let events = eventsByDay[rows[index].dayKey] ?? []
            rows[index].eveningCaffeineMg = events
                .filter { $0.kind == .caffeine && !$0.isNoneReported }
                .filter { event in
                    let zone = zones.zone(at: event.startAt)
                    let start = event.hourOfDay(in: zone)
                    guard let end = event.endAt else { return start >= 17 }
                    let sipHour = start + end.timeIntervalSince(event.startAt) / 3600
                    return sipHour >= 17 || start >= 17
                }
                .compactMap(\.amount)
                .reduce(0, +)
        }
    }

    private static func applyExercisedYesterday(_ rows: inout [DayFeatures], at index: Int) {
        let byKey = Dictionary(uniqueKeysWithValues: rows.map { ($0.dayKey, $0) })
        guard let key = DayKey.offset(rows[index].dayKey, by: -1),
              let prior = byKey[key]
        else {
            rows[index].exercisedYesterday = nil
            return
        }
        let state = prior.answered[.exercise] ?? .skipped
        guard state == .answered || state == .explicitlyNone else {
            rows[index].exercisedYesterday = nil
            return
        }
        rows[index].exercisedYesterday = prior.exerciseMinutes > 0
    }

    private static func applySupplementFrequency7d(_ rows: inout [DayFeatures], at index: Int) {
        let windowStart = max(0, index - 6)
        let window = rows[windowStart...index]
        var answered = 0
        var taken = 0
        for row in window {
            let iron = row.ironTaken
            let vitD = row.vitaminDTaken
            if iron == nil && vitD == nil { continue }
            answered += 1
            if iron == true || vitD == true { taken += 1 }
        }
        rows[index].supplementFrequency7d = answered >= 3
            ? Double(taken) / Double(answered)
            : nil
    }

    /// How far the body clock sat from local time on this day.
    ///
    /// Cross-day by nature — the debt was incurred by a flight that may be a week
    /// back — so it cannot be a contributor. Sampled at local noon, since a single
    /// number per day is all the resolution a linear decay model can honestly
    /// support.
    private static func applyJetLag(_ rows: inout [DayFeatures], at index: Int, zones: ZoneTimeline) {
        let noon = rows[index].date.addingTimeInterval(12 * 3600)
        let signed = zones.bodyClockOffsetHours(at: noon)
        rows[index].jetLagSigned = signed
        rows[index].jetLagHours = abs(signed)
    }

    /// Hours between the last caffeine and going to bed.
    ///
    /// Two separate fields on purpose: `lastCaffeineHourOfDay` is always
    /// available, while this one goes nil whenever sleep was not logged. A
    /// single conflated field would silently drop every row where the morning
    /// ping got missed — which is exactly the rows most likely to be interesting.
    /// Hours between the last caffeine on day D and going to bed that night.
    ///
    /// **The date arithmetic is the whole difficulty.** A sleep event is filed
    /// on the day you *woke up*, so the bedtime that follows day D's caffeine is
    /// recorded on day **D+1**'s row. Reading `bedTimeHour` off the same row
    /// would silently pair each day's caffeine with the previous night's
    /// bedtime — an off-by-one that no test of a single row would catch.
    private static func applyCaffeineSleepGap(_ rows: inout [DayFeatures], at index: Int) {
        guard let lastCaffeine = rows[index].lastCaffeineHourOfDay else {
            rows[index].caffeineToSleepGapHours = nil
            return
        }

        // The next row only describes the following night if it really is the
        // next calendar day — the series is full of gaps.
        let nextIndex = index + 1
        guard rows.indices.contains(nextIndex),
              let expectedKey = DayKey.offset(rows[index].dayKey, by: 1),
              rows[nextIndex].dayKey == expectedKey,
              let bedTime = rows[nextIndex].bedTimeHour
        else {
            rows[index].caffeineToSleepGapHours = nil
            return
        }

        rows[index].caffeineToSleepGapHours = max(0, bedTime - lastCaffeine)
    }

    /// Morning coffee = drink∩[wake, wake+2h], pro-rated by overlap fraction.
    /// Morning tiredness = fatigue overlapping the first five hours after waking.
    ///
    /// Both need a wake time, so a missed sleep log drops the pair rather than
    /// falling back to "before noon" — that fallback would mix two different
    /// questions into one column.
    private static func applyWakeWindows(
        _ rows: inout [DayFeatures],
        at index: Int,
        eventsByDay: [String: [EventSnapshot]],
        zones: ZoneTimeline
    ) {
        let events = eventsByDay[rows[index].dayKey] ?? []
        let sleep = events.first { $0.kind == .sleep && !$0.isNoneReported }
        guard let wake = sleep?.endAt else {
            rows[index].morningCaffeineMg = nil
            rows[index].fatigueHoursAfterWake = nil
            return
        }

        if rows[index].wakeTimeHour == nil {
            rows[index].wakeTimeHour = WallClock.fractionalHour(of: wake, in: zones.zone(at: wake))
        }

        let caffeineUntil = wake.addingTimeInterval(2 * 3600)
        let fatigueUntil = wake.addingTimeInterval(5 * 3600)

        switch rows[index].answered[.caffeine] ?? .skipped {
        case .skipped:
            rows[index].morningCaffeineMg = nil
        case .explicitlyNone:
            rows[index].morningCaffeineMg = 0
        case .answered:
            rows[index].morningCaffeineMg = events
                .filter { $0.kind == .caffeine && !$0.isNoneReported }
                .reduce(0.0) { total, drink in
                    total + caffeineMgCredited(
                        amount: drink.amount ?? 0,
                        start: drink.startAt,
                        end: drink.endAt,
                        windowStart: wake,
                        windowEnd: caffeineUntil
                    )
                }
        }

        switch rows[index].answered[.fatigue] ?? .skipped {
        case .skipped:
            rows[index].fatigueHoursAfterWake = nil
        case .explicitlyNone:
            rows[index].fatigueHoursAfterWake = 0
        case .answered:
            rows[index].fatigueHoursAfterWake = events
                .filter { $0.kind == .fatigue && !$0.isNoneReported }
                .reduce(0.0) { total, span in
                    guard let end = span.endAt else { return total }
                    let lo = max(span.startAt, wake)
                    let hi = min(end, fatigueUntil)
                    return total + max(0, hi.timeIntervalSince(lo) / 3600)
                }
        }
    }

    /// Rolling supplement adherence.
    ///
    /// Iron and vitamin D act over weeks, so "did you take it today" is close to
    /// useless as a predictor while "what fraction of the last fortnight" is
    /// plausibly meaningful — and is a confounder the restaurant analysis has to
    /// hold fixed.
    private static func applyAdherenceWindows(_ rows: inout [DayFeatures], at index: Int) {
        let windowStart = max(0, index - 13)
        let window = rows[windowStart...index]

        let ironAnswers = window.compactMap(\.ironTaken)
        let vitDAnswers = window.compactMap(\.vitaminDTaken)

        // Require a few real answers before reporting a rate, so one logged day
        // does not become "100% adherence".
        rows[index].ironAdherence14d = ironAnswers.count >= 3
            ? Double(ironAnswers.filter { $0 }.count) / Double(ironAnswers.count)
            : nil
        rows[index].vitaminDAdherence14d = vitDAnswers.count >= 3
            ? Double(vitDAnswers.filter { $0 }.count) / Double(vitDAnswers.count)
            : nil
    }
}

/// Credits caffeine mg by the fraction of the drink interval that overlaps a
/// wake window. Instant drinks (no `end`) get the full amount iff `start` sits
/// inside the window — so a sip at wake counts, one three hours later does not.
///
/// Drinks that started before wake but are still going get partial credit; the
/// old "start must fall inside the window" rule dropped those entirely.
func caffeineMgCredited(
    amount: Double,
    start: Date,
    end: Date?,
    windowStart: Date,
    windowEnd: Date
) -> Double {
    guard let end else {
        return (start >= windowStart && start <= windowEnd) ? amount : 0
    }
    let overlap = max(0 as TimeInterval, min(end, windowEnd).timeIntervalSince(max(start, windowStart)))
    let duration = max(1e-9, end.timeIntervalSince(start))
    return amount * (overlap / duration)
}

/// Lag machinery, in one place.
///
/// Every question worth asking here is lagged — cross-contamination surfaces
/// 0–48h later. Without a shared helper each engine would re-derive windowing
/// separately, and differently, and some of them wrongly.
struct DayWindow {
    let days: [DayFeatures]
    let anchorIndex: Int

    init(days: [DayFeatures], anchorIndex: Int) {
        self.days = days
        self.anchorIndex = anchorIndex
    }

    /// `0` is the anchor day, `-1` yesterday.
    func day(_ offset: Int) -> DayFeatures? {
        let index = anchorIndex + offset
        guard days.indices.contains(index) else { return nil }
        // Guard against gaps: an index offset is only a day offset if the keys
        // actually line up, and this data is full of skipped days.
        guard let expected = DayKey.offset(days[anchorIndex].dayKey, by: offset),
              days[index].dayKey == expected
        else { return nil }
        return days[index]
    }

    func ateAtPlace(_ id: UUID, withinDays window: Int) -> Bool {
        (0...window).contains { offset in
            day(-offset)?.places.contains { $0.id == id } ?? false
        }
    }

    func ateAtCategory(_ category: String, withinDays window: Int) -> Bool {
        (0...window).contains { offset in
            day(-offset)?.places.contains { $0.category == category } ?? false
        }
    }

    func ateOut(withinDays window: Int) -> Int {
        (0...window).reduce(0) { $0 + (day(-$1)?.ateOutOrTakeout ?? 0) }
    }

    func fatigue(on offset: Int, part: DayPart? = nil) -> Double? {
        guard let row = day(offset) else { return nil }
        if let part { return row.fatigueByPart[part] }
        return row.fatigueByPart.isEmpty ? nil : row.fatigueLoad
    }

    func fatiguePercentAwake(on offset: Int) -> Double? {
        day(offset)?.fatiguePercentAwake
    }

    func symptomLoad(_ type: String? = nil, on offset: Int, part: DayPart? = nil) -> Double {
        guard let row = day(offset) else { return 0 }
        if let type {
            let byPart = row.symptomsByType[type] ?? [:]
            if let part { return byPart[part] ?? 0 }
            return byPart.values.reduce(0, +)
        }
        if let part {
            return row.symptomsByType.values.reduce(0) { $0 + ($1[part] ?? 0) }
        }
        return row.symptomLoad
    }
}
