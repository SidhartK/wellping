import Foundation

/// One contributor per signal. Adding a tracked signal means adding one struct
/// here and one entry in `FeatureBuilder.contributors`.
///
/// Note what is absent: no SwiftUI, no SwiftData, no `LogEvent`. These operate
/// on `EventSnapshot` values, which is what keeps the analysis layer testable
/// without a `ModelContainer`.

struct MoodContributor: FeatureContributor {
    static let kind = EventKind.mood

    static func contribute(_ events: [EventSnapshot], into f: inout DayFeatures, zones: ZoneTimeline) {
        let moments = events
            .filter { !$0.tags.contains(EventTag.noneReported) }
            .sorted { $0.startAt < $1.startAt }
        let valences = moments.compactMap(\.intensity).map(Double.init)
        guard !valences.isEmpty else { return }

        // The day's headline mood: average of every moment logged.
        f.moodMean = valences.reduce(0, +) / Double(valences.count)
        f.moodCount = valences.count

        let beforeThree = moments.compactMap { moment -> Double? in
            guard let v = moment.intensity else { return nil }
            let hour = MealTiming.normalized(moment.hourOfDay(in: zones.zone(at: moment.startAt)))
            return hour < 15 ? Double(v) : nil
        }
        f.moodBefore3pm = Stats.mean(beforeThree)

        // Latest reading within each window, kept for split analyses.
        for m in moments {
            guard let v = m.intensity.map(Double.init) else { continue }
            switch m.dayPart {
            case .morning:            f.moodMorning = v
            case .evening, .night:    f.moodEvening = v
            default:                  break
            }
        }
    }
}

struct FatigueContributor: FeatureContributor {
    static let kind = EventKind.fatigue

    /// Day-part hour bounds (start-of-day–relative). Kept simple and fixed; the
    /// spans are already coarse so exact boundaries don't matter much.
    private static let partBounds: [(DayPart, ClosedRange<Double>)] = [
        (.morning, 6...12), (.afternoon, 12...17), (.evening, 17...21), (.night, 21...30),
    ]

    static func contribute(_ events: [EventSnapshot], into f: inout DayFeatures, zones: ZoneTimeline) {
        let spans = events.filter { !$0.tags.contains(EventTag.noneReported) }
            .compactMap { e -> (Double, Double)? in
                guard let end = e.endAt else { return nil }
                let zone = zones.zone(at: e.startAt)
                let start = e.hourOfDay(in: zone)
                return (start, start + end.timeIntervalSince(e.startAt) / 3600)
            }
        guard !spans.isEmpty else { return }

        // Tiredness is measured as *hours tired* per part — a natural load metric
        // now that it's painted as spans rather than rated on a scale.
        for (part, bounds) in partBounds {
            let hours = spans.reduce(0.0) { acc, span in
                let lo = max(span.0, bounds.lowerBound)
                let hi = min(span.1, bounds.upperBound)
                return acc + max(0, hi - lo)
            }
            if hours > 0 { f.fatigueByPart[part] = hours }
        }
        f.fatigueLoad = spans.reduce(0.0) { $0 + max(0, $1.1 - $1.0) }

        // Noon–3 tired hours for the late-lunch hypothesis (finer than afternoon).
        let noonTo3 = spans.reduce(0.0) { acc, span in
            let lo = max(span.0, 12.0)
            let hi = min(span.1, 15.0)
            return acc + max(0, hi - lo)
        }
        f.fatigueNoonTo3Hours = noonTo3
    }
}

struct SupplementContributor: FeatureContributor {
    static let kind = EventKind.supplement

    static func contribute(_ events: [EventSnapshot], into f: inout DayFeatures, zones _: ZoneTimeline) {
        for event in events {
            let taken = (event.intensity ?? 0) == 1
            switch event.label {
            case SupplementType.iron.rawValue:     f.ironTaken = taken
            case SupplementType.vitaminD.rawValue: f.vitaminDTaken = taken
            default: break
            }
        }
    }
}

struct SymptomContributor: FeatureContributor {
    static let kind = EventKind.symptom

    static func contribute(_ events: [EventSnapshot], into f: inout DayFeatures, zones _: ZoneTimeline) {
        for event in events {
            guard let name = event.label, let severity = event.intensity else { continue }
            let part = event.dayPart ?? .evening
            f.symptomsByType[name, default: [:]][part] = Double(severity)
            f.symptomLoad += Double(severity)

            // Dizziness reads as fatigue-equivalent hours; headache stays
            // its own outcome. Letter-compact matching mirrors stomachache detection.
            if isFatigueEquivalentSymptom(name) {
                f.fatigueSymptomHours += max(1.0, Double(severity))
            }
            if isHeadache(name) {
                f.headacheLoad += Double(severity)
            }
        }
    }

    /// Letter-compact, case-insensitive: "dizziness", "dizzy".
    ///
    /// Matches on `"dizz"` (not `"dizzy"`) so both "dizzy" and "dizziness" hit —
    /// the latter does not contain the substring "dizzy".
    static func isFatigueEquivalentSymptom(_ label: String?) -> Bool {
        guard let raw = label?.lowercased() else { return false }
        let compact = raw.filter { $0.isLetter }
        return compact.contains("dizz")
    }

    static func isHeadache(_ label: String?) -> Bool {
        guard let raw = label?.lowercased() else { return false }
        let compact = raw.filter { $0.isLetter }
        if compact.contains("headache") { return true }
        if compact.contains("migraine") { return true }
        return false
    }
}

struct CaffeineContributor: FeatureContributor {
    static let kind = EventKind.caffeine

    static func contribute(_ events: [EventSnapshot], into f: inout DayFeatures, zones: ZoneTimeline) {
        let pots = events.filter { !$0.tags.contains(EventTag.noneReported) }
        f.caffeineCount = pots.count
        f.caffeineDose = pots.compactMap(\.amount).reduce(0, +)
        // Last *sip* — the end of the latest window — is what matters for the
        // caffeine-to-sleep gap, not when the pot was started.
        f.lastCaffeineHourOfDay = pots.map { pot in
            let start = pot.hourOfDay(in: zones.zone(at: pot.startAt))
            guard let end = pot.endAt else { return start }
            return start + end.timeIntervalSince(pot.startAt) / 3600
        }.max()
    }
}

struct FoodContributor: FeatureContributor {
    static let kind = EventKind.food

    static func contribute(_ events: [EventSnapshot], into f: inout DayFeatures, zones: ZoneTimeline) {
        let meals = events.filter { !$0.tags.contains(EventTag.noneReported) }
        f.mealCount = meals.count
        f.suspectFlags = meals.filter(\.isSuspectFlagged).count

        let hours = meals.map { $0.hourOfDay(in: zones.zone(at: $0.startAt)) }
        if hours.count >= 2 {
            f.mealTimeSpreadHours = Stats.standardDeviation(hours)
        }
        f.mealHours = hours.map(MealTiming.normalized).sorted()
        f.mealSlotHours = MealTiming.slotHours(hours)
        f.longestMealGapHours = MealTiming.longestGap(hours)

        // Explicit none = no lunch; answered meals with nothing in 11–15 = missed.
        // Skipped food leaves the flag nil so a thin day is not a false positive.
        if events.contains(where: \.isNoneReported) && meals.isEmpty {
            f.missedLunchByAfternoon = true
        } else if !meals.isEmpty {
            f.missedLunchByAfternoon = !hours.contains { $0 >= 11 && $0 < 15 }
        }

        // Lunch timing = earliest meal in 11–17 (how late did lunch land).
        // Starts at 11 so a typical breakfast cannot register as lunch.
        if let lunch = hours.filter({ $0 >= 11 && $0 < 17 }).min() {
            f.lunchHour = lunch
        }

        for meal in meals {
            // Only meals with a resolved location count toward the comparison.
            if let mode = meal.locationMode {
                f.mealsByLocation[mode, default: 0] += 1
            }
            if let id = meal.placeID, let name = meal.placeName {
                let ref = PlaceRef(id: id, name: name, category: meal.placeCategory)
                if !f.places.contains(ref) { f.places.append(ref) }
            }
        }
    }
}

struct ExerciseContributor: FeatureContributor {
    static let kind = EventKind.exercise

    static func contribute(_ events: [EventSnapshot], into f: inout DayFeatures, zones _: ZoneTimeline) {
        let sessions = events.filter { !$0.tags.contains(EventTag.noneReported) }
        for session in sessions {
            let minutes = session.amount ?? session.durationMinutes ?? 0
            f.exerciseMinutes += minutes
            switch CheckInDraft.ExerciseDraft.normalizeType(session.label ?? "other") {
            case "climbing": f.climbingMinutes += minutes
            case "gym":      f.gymMinutes += minutes
            case "yoga":     f.yogaMinutes += minutes
            default:         break
            }
        }
    }
}

struct StepsContributor: FeatureContributor {
    static let kind = EventKind.steps

    static func contribute(_ events: [EventSnapshot], into f: inout DayFeatures, zones _: ZoneTimeline) {
        if let total = events.compactMap(\.amount).max() {
            f.steps = total
        }
    }
}

struct NapContributor: FeatureContributor {
    static let kind = EventKind.nap

    static func contribute(_ events: [EventSnapshot], into f: inout DayFeatures, zones _: ZoneTimeline) {
        let naps = events.filter { !$0.tags.contains(EventTag.noneReported) }
        f.napCount = naps.count
        f.napMinutes = naps.compactMap { $0.amount ?? $0.durationMinutes }.reduce(0, +)
    }
}

struct ScreenTimeContributor: FeatureContributor {
    static let kind = EventKind.screenTime

    static func contribute(_ events: [EventSnapshot], into f: inout DayFeatures, zones _: ZoneTimeline) {
        // Max rather than sum: a day has one screen-time total, and a re-answer
        // that somehow left two rows should read as one number, not double.
        if let minutes = events.filter({ !$0.isNoneReported }).compactMap(\.amount).max() {
            f.screenTimeMinutes = minutes
        }
    }
}

struct TravelContributor: FeatureContributor {
    static let kind = EventKind.travel

    static func contribute(_ events: [EventSnapshot], into f: inout DayFeatures, zones _: ZoneTimeline) {
        let legs = events.compactMap(\.travelLeg)
        f.travelHours = legs.reduce(0) { $0 + $1.durationHours }
        f.zoneShiftHours = legs.reduce(0) { $0 + $1.zoneShiftHours }
        // `jetLagHours` is deliberately *not* set here: it depends on flights on
        // other days, so it belongs in pass 2. A contributor that reached back
        // across days would be exactly the ordering bug the two-pass split exists
        // to prevent.
    }
}

struct WeatherContributor: FeatureContributor {
    static let kind = EventKind.weather

    static func contribute(_ events: [EventSnapshot], into f: inout DayFeatures, zones _: ZoneTimeline) {
        guard let event = events.first(where: { !$0.isNoneReported }),
              let details = event.details(WeatherDetails.self)
        else { return }

        f.weatherCondition = event.label
        f.sunshineHours = details.sunshineHours
        f.daylightHours = details.daylightHours
        f.cloudCoverPercent = details.cloudCoverPercent
        f.tempMaxC = details.tempMaxC
        f.tempMinC = details.tempMinC
        f.precipitationMM = details.precipitationMM
        f.sunlightByHour = details.sunlightByHour
        f.sunlightHours = details.sunlightHoursOrEstimate
        f.sunlightIsEstimated = !details.hasHourly && f.sunlightHours != nil
        if let sunlight = f.sunlightHours, let daylight = details.daylightHours, daylight > 0 {
            f.sunlightFraction = min(1, max(0, sunlight / daylight))
        }
    }
}

struct SleepContributor: FeatureContributor {
    static let kind = EventKind.sleep

    static func contribute(_ events: [EventSnapshot], into f: inout DayFeatures, zones: ZoneTimeline) {
        guard let sleep = events.first(where: { !$0.tags.contains(EventTag.noneReported) })
        else { return }
        if let minutes = sleep.durationMinutes, minutes > 0 {
            f.sleepHours = minutes / 60
        }

        // Bedtime in the zone you were in when you went to bed — origin time
        // on a red-eye — so the caffeine-gap on the departure day stays in
        // the same clock. Extended past midnight so 00:30 reads as 24.5.
        if let end = sleep.endAt {
            let hour = sleep.hourOfDay(in: zones.zone(at: sleep.startAt))
            f.bedTimeHour = hour < 12 ? hour + 24 : hour
            f.wakeTimeHour = WallClock.fractionalHour(of: end, in: zones.zone(at: end))
        }
    }
}
