import Foundation

/// Restaurants followed by a worse *next* day: more of 9am–9pm spent tired,
/// napping or asleep.
///
/// The stomachache list (`RestaurantSuspicionEngine`) catches acute reactions.
/// This one catches the slower signal the user is asymptomatic for — exposure
/// surfacing as a flat, sleepy next day.
///
/// ### The window
///
/// 09:00–21:00 local on the day after the meal. Fixed rather than wake-to-bed
/// so that sleeping in or going to bed early *counts*. The outcome is one
/// number: hours of the window covered by tired spans, naps or sleep, taken as
/// a union so a nap inside a tired span is counted once.
///
/// ### The test
///
/// A restaurant is listed only when its next days are significantly *higher*
/// than every other logged day: one-sided Welch t, then Benjamini–Hochberg
/// across every restaurant that had enough visits to be tested, at a 5% false
/// discovery rate. Testing ten places at p < 0.05 each would flag one by chance
/// about every other time; the correction is what stops that.
enum RestaurantFatigueEngine {

    static let windowStartHour = 9
    static let windowEndHour = 21
    /// Next days with an outcome before a place is tested — Welch needs three.
    static let minimumVisits = 3
    /// Other days needed to say what "usual" is.
    static let minimumBaseline = 5
    /// Benjamini–Hochberg false discovery rate across the restaurants tested.
    static let falseDiscoveryRate = 0.05

    /// One day's 9–9 window.
    struct DayOutcome: Equatable {
        let dayKey: String
        /// Tired hours not already spent asleep.
        let tiredHours: Double
        /// Sleep and nap hours, merged.
        let asleepHours: Double
        /// Hours of the window tired, napping or asleep, with overlaps counted once.
        var slumpHours: Double { tiredHours + asleepHours }
    }

    struct Suspect: Identifiable {
        var id: String { key }
        let key: String
        let name: String
        /// Next-day outcomes after eating here, oldest first — the per-visit series.
        let outcomes: [DayOutcome]
        let after: Stats.Summary
        let baseline: Stats.Summary
        let difference: Stats.GroupDifference
        /// One-sided Welch p for "higher after eating here".
        let pOneSided: Double
        /// Benjamini–Hochberg adjusted `pOneSided` across every restaurant tested.
        let pAdjusted: Double

        var visits: Int { outcomes.count }
        var excessHours: Double { after.mean - baseline.mean }
        var isSignificant: Bool { pAdjusted < RestaurantFatigueEngine.falseDiscoveryRate && excessHours > 0 }
    }

    struct Report {
        /// Restaurants that clear the corrected one-sided test.
        let suspects: [Suspect]
        /// Every restaurant with enough visits to be tested.
        let tested: [Suspect]
        /// Every day with a 9–9 outcome — the baseline distribution.
        let days: [DayOutcome]
    }

    static func run(_ events: [EventSnapshot], zones: ZoneTimeline = ZoneTimeline()) -> [Suspect] {
        report(events, zones: zones).suspects
    }

    static func report(_ events: [EventSnapshot], zones: ZoneTimeline = ZoneTimeline()) -> Report {
        let outcomes = dayOutcomes(events, zones: zones)
        let byKey = Dictionary(uniqueKeysWithValues: outcomes.map { ($0.dayKey, $0) })

        var visitDays: [String: (name: String, days: Set<String>)] = [:]
        for meal in events where RestaurantSuspicionEngine.isRestaurantMeal(meal) {
            let identity = RestaurantSuspicionEngine.placeIdentity(meal)
            visitDays[identity.key, default: (identity.name, [])].days.insert(meal.dayKey)
        }

        typealias Candidate = (key: String, name: String, after: [DayOutcome], difference: Stats.GroupDifference)
        let candidates: [Candidate] = visitDays.compactMap { key, value in
            let nextKeys = Set(value.days.compactMap { DayKey.offset($0, by: 1) })
            let after = nextKeys.sorted().compactMap { byKey[$0] }
            let others = outcomes.filter { !nextKeys.contains($0.dayKey) }
            guard after.count >= minimumVisits, others.count >= minimumBaseline,
                  let difference = Stats.compare(
                      after.map(\.slumpHours), others.map(\.slumpHours),
                      labelA: value.name, labelB: "Other days"
                  )
            else { return nil }
            return (key, value.name, after, difference)
        }

        let adjusted = Stats.benjaminiHochberg(candidates.map(\.difference.pAGreater))
        let tested = zip(candidates, adjusted).map { candidate, pAdjusted in
            Suspect(
                key: candidate.key,
                name: candidate.name,
                outcomes: candidate.after,
                after: candidate.difference.summaryA,
                baseline: candidate.difference.summaryB,
                difference: candidate.difference,
                pOneSided: candidate.difference.pAGreater,
                pAdjusted: pAdjusted
            )
        }
        .sorted {
            if $0.pAdjusted != $1.pAdjusted { return $0.pAdjusted < $1.pAdjusted }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

        return Report(suspects: tested.filter(\.isSignificant), tested: tested, days: outcomes)
    }

    // MARK: - Windows

    /// A 9–9 outcome for every day whose fatigue was answered (spans or an
    /// explicit none) — without that, "no tired spans" cannot be told apart
    /// from "didn't log".
    static func dayOutcomes(_ events: [EventSnapshot], zones: ZoneTimeline) -> [DayOutcome] {
        let answeredDays = Set(events.filter { $0.kind == .fatigue }.map(\.dayKey))
        let tired = intervals(events.filter { $0.kind == .fatigue })
        let asleep = merge(intervals(events.filter { $0.kind == .sleep || $0.kind == .nap }))

        return answeredDays.sorted().compactMap { key in
            guard let window = window(on: key, zones: zones) else { return nil }
            return outcome(dayKey: key, window: window, tired: tired, asleep: asleep)
        }
    }

    static func window(on dayKey: String, zones: ZoneTimeline) -> (start: Date, end: Date)? {
        guard let noonHome = DayKey.date(from: dayKey, hour: 12, minute: 0, zone: zones.homeZone) else { return nil }
        let zone = zones.zone(at: noonHome)
        guard let start = DayKey.date(from: dayKey, hour: windowStartHour, minute: 0, zone: zone),
              let end = DayKey.date(from: dayKey, hour: windowEndHour, minute: 0, zone: zone)
        else { return nil }
        return (start, end)
    }

    /// Tired time that overlaps sleep is not counted as tired — it is already
    /// in `asleepHours` — so the two add up to the union.
    static func outcome(
        dayKey: String,
        window: (start: Date, end: Date),
        tired: [(start: Date, end: Date)],
        asleep: [(start: Date, end: Date)]
    ) -> DayOutcome {
        let tiredInWindow = clip(merge(tired), to: window)
        let asleepInWindow = clip(merge(asleep), to: window)
        let tiredWhileAsleep = intersect(tiredInWindow, asleepInWindow)
        return DayOutcome(
            dayKey: dayKey,
            tiredHours: max(0, total(tiredInWindow) - total(tiredWhileAsleep)),
            asleepHours: total(asleepInWindow)
        )
    }

    // MARK: - Interval arithmetic

    private static func intervals(_ events: [EventSnapshot]) -> [(start: Date, end: Date)] {
        events.compactMap { event in
            guard !event.isNoneReported, let end = event.endAt, end > event.startAt else { return nil }
            return (event.startAt, end)
        }
    }

    static func merge(_ spans: [(start: Date, end: Date)]) -> [(start: Date, end: Date)] {
        var result: [(start: Date, end: Date)] = []
        for span in spans.sorted(by: { $0.start < $1.start }) {
            if let last = result.last, span.start <= last.end {
                result[result.count - 1].end = max(last.end, span.end)
            } else {
                result.append(span)
            }
        }
        return result
    }

    private static func clip(
        _ spans: [(start: Date, end: Date)], to window: (start: Date, end: Date)
    ) -> [(start: Date, end: Date)] {
        spans.compactMap { span in
            let start = max(span.start, window.start)
            let end = min(span.end, window.end)
            return end > start ? (start, end) : nil
        }
    }

    private static func intersect(
        _ a: [(start: Date, end: Date)], _ b: [(start: Date, end: Date)]
    ) -> [(start: Date, end: Date)] {
        a.flatMap { clip(b, to: $0) }
    }

    private static func total(_ spans: [(start: Date, end: Date)]) -> Double {
        spans.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) / 3600 }
    }
}
