import Foundation

/// Where a day counts as a *tired day*: tired or napping for at least this long.
///
/// One constant shared by the summary and the logistic model, so the card and
/// the regression always split days the same way. "Any tiredness" turned out
/// to be ~92% of days — too lopsided to learn from — so the split sits where
/// days actually differ.
enum TiredDay {
    static let thresholdHours = 3.0

    static func isTired(_ fatiguedHours: Double) -> Bool { fatiguedHours >= thresholdHours }

    /// "3 h", for copy.
    static var label: String {
        thresholdHours == thresholdHours.rounded()
            ? "\(Int(thresholdHours)) h"
            : String(format: "%.1f h", thresholdHours)
    }
}

/// The fatigue outcome over the whole log, split at `TiredDay.thresholdHours`.
///
/// Y = hours tired or napping (|tired ∪ nap|, see `DayFeatures.fatiguedHours`).
/// The card shows how often a day crosses the line, the average on each side
/// of it, and the alert % they combine into:
///
///     mean(Y) = P(tired) × mean(Y | tired) + P(not) × mean(Y | not)
///     alert % = 100 × (1 − mean(Y) ÷ mean(awake))
///
/// The alert % is a **ratio of averages** over days where both Y and awake
/// hours exist, so numerator and denominator describe the same days.
struct FatigueSummary: Equatable {
    /// Days with the fatigue card answered (including "Wasn't tired").
    let observedDays: Int
    /// Of those, days at or over the threshold.
    let tiredDays: Int
    /// Y on tired days only. Nil when there were none.
    let hoursWhenTired: Stats.Summary?
    /// Y on the other days (zeros included). Nil when there were none.
    let hoursWhenNot: Stats.Summary?

    /// Days with both Y and awake hours — the base for the alert %.
    let pairedDays: Int
    /// Paired days whose awake hours used a typical bed or wake time.
    let estimatedAwakeDays: Int
    let meanFatiguedHours: Double?
    let meanAwakeHours: Double?

    /// P(tired day), 0–1.
    var shareTired: Double {
        observedDays > 0 ? Double(tiredDays) / Double(observedDays) : 0
    }

    /// 95% Wilson interval for `shareTired` — stays inside 0–1 at small n and
    /// extreme proportions, where the normal approximation does not.
    var shareTiredInterval: (low: Double, high: Double)? {
        guard observedDays > 0 else { return nil }
        let n = Double(observedDays)
        let p = shareTired
        let z = 1.96
        let denominator = 1 + z * z / n
        let centre = (p + z * z / (2 * n)) / denominator
        let half = z * (p * (1 - p) / n + z * z / (4 * n * n)).squareRoot() / denominator
        return (max(0, centre - half), min(1, centre + half))
    }

    /// mean(Y) ÷ mean(awake), 0–1.
    var fatiguedShareOfAwake: Double? {
        guard let y = meanFatiguedHours, let awake = meanAwakeHours, awake > 0 else { return nil }
        return min(1, max(0, y / awake))
    }

    /// The headline: share of a typical day's awake time spent alert, 0–100.
    var alertPercent: Double? {
        fatiguedShareOfAwake.map { 100 * (1 - $0) }
    }

    /// Nil when no day has the fatigue card answered.
    static func compute(_ rows: [DayFeatures]) -> FatigueSummary? {
        let observed = rows.compactMap(\.fatiguedHours)
        guard !observed.isEmpty else { return nil }
        let tired = observed.filter(TiredDay.isTired)
        let notTired = observed.filter { !TiredDay.isTired($0) }

        let paired = rows.filter { $0.fatiguedHours != nil && ($0.awakeHours ?? 0) > 0 }

        return FatigueSummary(
            observedDays: observed.count,
            tiredDays: tired.count,
            hoursWhenTired: Stats.summarize(tired, label: "hours on tired days"),
            hoursWhenNot: Stats.summarize(notTired, label: "hours on other days"),
            pairedDays: paired.count,
            estimatedAwakeDays: paired.filter(\.awakeHoursEstimated).count,
            meanFatiguedHours: Stats.mean(paired.compactMap(\.fatiguedHours)),
            meanAwakeHours: Stats.mean(paired.compactMap(\.awakeHours))
        )
    }
}
