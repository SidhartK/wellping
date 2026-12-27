import Foundation

/// One variable's distribution, binned for a histogram.
///
/// Pure and view-free like the rest of `Analysis/`, so the binning rule can be
/// tested without a simulator. Bins are half-open `[lower, upper)` except the
/// last, which also holds the maximum.
struct Histogram: Equatable {

    struct Bin: Identifiable, Equatable {
        var id: Int { index }
        let index: Int
        let lower: Double
        let upper: Double
        let count: Int

        var midpoint: Double { (lower + upper) / 2 }
    }

    enum Binning: Equatable {
        /// Width 2·IQR·n^(−1/3), rounded to a 1/2/2.5/5 step so edges land on readable values.
        case freedmanDiaconis
        /// Fixed-width bins with an edge at `origin` — for clocks, percentages and discrete scales.
        case fixed(width: Double, origin: Double)
    }

    let bins: [Bin]
    let summary: Stats.Summary

    var binWidth: Double { bins.first.map { $0.upper - $0.lower } ?? 0 }
    var range: ClosedRange<Double> { (bins.first?.lower ?? 0)...(bins.last?.upper ?? 1) }
    var maxCount: Int { bins.map(\.count).max() ?? 0 }

    static let defaultMaximumBins = 30

    /// Nil for an empty sample. Non-finite values are dropped.
    static func make(
        _ values: [Double],
        binning: Binning = .freedmanDiaconis,
        maximumBins: Int = defaultMaximumBins
    ) -> Histogram? {
        let finite = values.filter(\.isFinite)
        guard let low = finite.min(), let high = finite.max(),
              let summary = Stats.summarize(finite)
        else { return nil }

        var width: Double
        var origin: Double
        switch binning {
        case .freedmanDiaconis:
            width = freedmanDiaconisWidth(finite) ?? 1
            origin = 0
        case .fixed(let fixedWidth, let fixedOrigin):
            width = fixedWidth > 0 ? fixedWidth : 1
            origin = fixedOrigin
        }

        var start = edge(below: low, width: width, origin: origin)
        var count = binIndex(high, start: start, width: width) + 1
        if count > max(1, maximumBins) {
            width *= (Double(count) / Double(max(1, maximumBins))).rounded(.up)
            start = edge(below: low, width: width, origin: origin)
            count = binIndex(high, start: start, width: width) + 1
        }

        var counts = [Int](repeating: 0, count: count)
        for value in finite {
            counts[min(count - 1, binIndex(value, start: start, width: width))] += 1
        }

        let bins = counts.enumerated().map { index, n in
            Bin(
                index: index,
                lower: start + Double(index) * width,
                upper: start + Double(index + 1) * width,
                count: n
            )
        }
        return Histogram(bins: bins, summary: summary)
    }

    /// Nil when there is no spread at all. Falls back to Sturges' rule when the
    /// middle half of the data is tied (IQR = 0) but the tails are not.
    static func freedmanDiaconisWidth(_ values: [Double]) -> Double? {
        let sorted = values.filter(\.isFinite).sorted()
        guard let low = sorted.first, let high = sorted.last, high > low else { return nil }
        let n = Double(sorted.count)
        let iqr = quantile(sorted, 0.75) - quantile(sorted, 0.25)
        let raw = iqr > 0
            ? 2 * iqr / pow(n, 1.0 / 3)
            : (high - low) / (log2(n).rounded(.up) + 1)
        return niceStep(raw)
    }

    /// Linear-interpolation quantile (R type 7) of an already sorted sample.
    static func quantile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return .nan }
        let position = p * Double(sorted.count - 1)
        let lower = Int(position.rounded(.down))
        let upper = min(sorted.count - 1, lower + 1)
        let fraction = position - Double(lower)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * fraction
    }

    /// The smallest of 1, 2, 2.5, 5 × 10ᵏ that is at least `raw`.
    static func niceStep(_ raw: Double) -> Double {
        guard raw > 0, raw.isFinite else { return 1 }
        let magnitude = pow(10, (log10(raw)).rounded(.down))
        for multiple in [1.0, 2, 2.5, 5, 10] where multiple * magnitude >= raw * (1 - 1e-9) {
            return multiple * magnitude
        }
        return 10 * magnitude
    }

    private static func edge(below value: Double, width: Double, origin: Double) -> Double {
        origin + ((value - origin) / width + 1e-9).rounded(.down) * width
    }

    private static func binIndex(_ value: Double, start: Double, width: Double) -> Int {
        max(0, Int(((value - start) / width + 1e-9).rounded(.down)))
    }
}

// MARK: - Catalog

/// Every variable the analysis reads, as something a histogram can be drawn of.
///
/// Built from the same `DayFeatures` fields the hypotheses, the mood-driver
/// model and the trend charts use. Ids match `MoodDriverEngine.predictors` and
/// `TrendEngine.definitions` where the variable is shared, which is what the
/// coverage test checks.
enum HistogramCatalog {

    enum Scale: Equatable {
        case plain
        /// Hour of day; values past 24 are after midnight.
        case clock
        case percent
    }

    /// What a variable is read from: the day table, plus the 9am–9pm next-day
    /// windows the slump analysis builds from raw events.
    struct Source {
        let rows: [DayFeatures]
        var windows: [RestaurantFatigueEngine.DayOutcome] = []
    }

    struct Variable: Identifiable {
        let id: String
        let title: String
        let unit: String
        let group: String
        let binning: Histogram.Binning
        var scale: Scale = .plain
        let values: (Source) -> [Double]
    }

    struct Entry: Identifiable {
        var id: String { variable.id }
        let variable: Variable
        let histogram: Histogram?
    }

    static let groups = ["Mood", "Fatigue", "Sleep", "Caffeine", "Meals", "Movement", "Screens", "Weather", "Supplements", "Travel"]

    static func entries(_ source: Source) -> [Entry] {
        variables.map { variable in
            Entry(variable: variable, histogram: Histogram.make(variable.values(source), binning: variable.binning))
        }
    }

    private static func daily(_ value: @escaping (DayFeatures) -> Double?) -> (Source) -> [Double] {
        { source in source.rows.compactMap(value) }
    }

    private static func answered(_ kind: EventKind, _ row: DayFeatures) -> Bool {
        let state = row.answered[kind] ?? .skipped
        return state == .answered || state == .explicitlyNone
    }

    private static func slot(_ slot: MealSlot) -> (Source) -> [Double] {
        daily { $0.mealSlotHours[slot] }
    }

    static let variables: [Variable] = [
        Variable(id: "mood", title: "Mood (day average)", unit: "1–5", group: "Mood",
                 binning: .fixed(width: 0.5, origin: 0.75), values: daily { $0.moodMean }),
        Variable(id: "moodMorning", title: "Morning mood", unit: "1–5", group: "Mood",
                 binning: .fixed(width: 1, origin: 0.5), values: daily { $0.moodMorning }),
        Variable(id: "moodBefore3pm", title: "Mood before 3pm", unit: "1–5", group: "Mood",
                 binning: .fixed(width: 0.5, origin: 0.75), values: daily { $0.moodBefore3pm }),
        Variable(id: "moodEvening", title: "Evening mood", unit: "1–5", group: "Mood",
                 binning: .fixed(width: 1, origin: 0.5), values: daily { $0.moodEvening }),

        Variable(id: "fatigue", title: "Fatigue", unit: "% of awake time", group: "Fatigue",
                 binning: .fixed(width: 10, origin: 0), scale: .percent, values: daily { $0.fatiguePercentAwake }),
        Variable(id: "fatigueAfterWake", title: "Fatigue, first 5 waking hours", unit: "% tired", group: "Fatigue",
                 binning: .fixed(width: 10, origin: 0), scale: .percent, values: daily { $0.fatiguePercentAfterWake }),
        Variable(id: "fatigueNoonTo3", title: "Fatigue, noon–3pm", unit: "% tired", group: "Fatigue",
                 binning: .fixed(width: 10, origin: 0), scale: .percent, values: daily { $0.fatiguePercentNoonTo3 }),
        Variable(id: "slumpWindowHours", title: "Tired, napping or asleep, 9am–9pm", unit: "hours", group: "Fatigue",
                 binning: .fixed(width: 0.5, origin: 0), values: { $0.windows.map(\.slumpHours) }),
        Variable(id: "headache", title: "Headache load", unit: "severity sum", group: "Fatigue",
                 binning: .fixed(width: 1, origin: -0.5),
                 values: daily { row in
                     if row.headacheLoad > 0 { return row.headacheLoad }
                     return answered(.symptom, row) ? 0 : nil
                 }),

        Variable(id: "sleepHours", title: "Sleep", unit: "hours", group: "Sleep",
                 binning: .fixed(width: 0.5, origin: 0), values: daily { $0.sleepHours }),
        Variable(id: "bedtime", title: "Bedtime", unit: "clock", group: "Sleep",
                 binning: .fixed(width: 0.5, origin: 0), scale: .clock, values: daily { $0.bedTimeHour }),
        Variable(id: "wakeTime", title: "Wake time", unit: "clock", group: "Sleep",
                 binning: .fixed(width: 0.5, origin: 0), scale: .clock, values: daily { $0.wakeTimeHour }),
        Variable(id: "sleepVariability", title: "EWMA-dev sleep length", unit: "hours", group: "Sleep",
                 binning: .freedmanDiaconis, values: daily { $0.sleepHoursEWMADev }),
        Variable(id: "bedtimeVariability", title: "EWMA-dev bedtime", unit: "hours", group: "Sleep",
                 binning: .freedmanDiaconis, values: daily { $0.bedTimeEWMADev }),
        Variable(id: "wakeConsistency", title: "EWMA-dev wake time", unit: "hours", group: "Sleep",
                 binning: .freedmanDiaconis, values: daily { $0.wakeTimeEWMADev }),
        Variable(id: "sleepDebtEWMA", title: "Sleep debt (EWMA)", unit: "hours short of 8h", group: "Sleep",
                 binning: .freedmanDiaconis, values: daily { $0.sleepDebtEWMA }),
        Variable(id: "napMinutes", title: "Naps", unit: "minutes", group: "Sleep",
                 binning: .fixed(width: 15, origin: 0),
                 values: daily { $0.napMinutes }),

        Variable(id: "caffeine", title: "Caffeine per day", unit: "mg", group: "Caffeine",
                 binning: .fixed(width: 25, origin: 0), values: daily { $0.caffeineCount > 0 ? $0.caffeineDose : nil }),
        Variable(id: "caffeineEWMA", title: "Recent caffeine (EWMA)", unit: "mg", group: "Caffeine",
                 binning: .freedmanDiaconis, values: daily { $0.caffeineEWMA }),
        Variable(id: "morningCaffeine", title: "Morning caffeine", unit: "mg, first 2h awake", group: "Caffeine",
                 binning: .fixed(width: 25, origin: 0), values: daily { $0.morningCaffeineMg }),
        Variable(id: "eveningCaffeine", title: "Evening caffeine", unit: "mg after 5pm", group: "Caffeine",
                 binning: .fixed(width: 25, origin: 0), values: daily { $0.eveningCaffeineMg }),

        Variable(id: "mealCount", title: "Meals per day", unit: "meals", group: "Meals",
                 binning: .fixed(width: 1, origin: -0.5),
                 values: daily { answered(.food, $0) ? Double($0.mealCount) : nil }),
        Variable(id: "firstMealHour", title: "First meal time", unit: "clock", group: "Meals",
                 binning: .fixed(width: 0.5, origin: 0), scale: .clock,
                 values: daily { answered(.food, $0) ? $0.firstMealHour : nil }),
        Variable(id: "breakfastHour", title: "Breakfast time", unit: "clock", group: "Meals",
                 binning: .fixed(width: 0.5, origin: 0), scale: .clock, values: slot(.breakfast)),
        Variable(id: "lunchSlotHour", title: "Lunch time", unit: "clock", group: "Meals",
                 binning: .fixed(width: 0.5, origin: 0), scale: .clock, values: slot(.lunch)),
        Variable(id: "dinnerHour", title: "Dinner time", unit: "clock", group: "Meals",
                 binning: .fixed(width: 0.5, origin: 0), scale: .clock, values: slot(.dinner)),
        Variable(id: "lunchHour", title: "First meal 11am–5pm", unit: "clock", group: "Meals",
                 binning: .fixed(width: 0.5, origin: 0), scale: .clock, values: daily { $0.lunchHour }),
        Variable(id: "mealTiming", title: "Meal-time deviation", unit: "hours", group: "Meals",
                 binning: .fixed(width: 0.25, origin: 0), values: daily { $0.mealTimingDeviationHours }),
        Variable(id: "mealGap", title: "Longest meal gap", unit: "hours", group: "Meals",
                 binning: .fixed(width: 0.5, origin: 0), values: daily { $0.longestMealGapHours }),

        Variable(id: "steps", title: "Steps", unit: "steps", group: "Movement",
                 binning: .freedmanDiaconis, values: daily { $0.steps }),
        Variable(id: "exerciseMinutes", title: "Exercise", unit: "minutes", group: "Movement",
                 binning: .freedmanDiaconis,
                 values: daily { answered(.exercise, $0) ? $0.exerciseMinutes : nil }),
        Variable(id: "climbingMinutes", title: "Climbing", unit: "minutes", group: "Movement",
                 binning: .freedmanDiaconis,
                 values: daily { answered(.exercise, $0) ? $0.climbingMinutes : nil }),

        Variable(id: "screenTime", title: "Screen time", unit: "hours", group: "Screens",
                 binning: .fixed(width: 0.5, origin: 0), values: daily { $0.screenTimeMinutes.map { $0 / 60 } }),

        Variable(id: "sunlight", title: "Sunlight", unit: "hours", group: "Weather",
                 binning: .fixed(width: 1, origin: 0), values: daily { $0.sunlightHours }),
        Variable(id: "awakeSunlight", title: "Sunlight while awake", unit: "hours", group: "Weather",
                 binning: .fixed(width: 1, origin: 0), values: daily { $0.awakeSunlightHours }),

        Variable(id: "vitamins", title: "Vitamin frequency, 7 days", unit: "share of days", group: "Supplements",
                 binning: .fixed(width: 1.0 / 7, origin: -1.0 / 14), values: daily { $0.supplementFrequency7d }),

        Variable(id: "jetLag", title: "Jet lag (travel-affected days)", unit: "hours", group: "Travel",
                 binning: .fixed(width: 1, origin: 0), values: daily { $0.jetLagHours > 0 ? $0.jetLagHours : nil }),
    ]
}
