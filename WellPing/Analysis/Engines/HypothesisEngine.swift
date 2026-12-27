import Foundation

/// A question the app is trying to answer about you.
///
/// ### Why hypotheses are declared, not written
///
/// Every one of these could be a bespoke function that pulls two columns and
/// prints a sentence. Declaring them instead buys three things that matter more
/// than the saved lines: a hypothesis cannot be added without also stating its
/// minimum sample size, its units and its plain-English reading, all of which
/// are easy to omit and dangerous to omit; every hypothesis is scored by the
/// same code, so one cannot quietly use Pearson on ordinal data while its
/// neighbour uses Spearman; and the list itself is the roadmap, so what the app
/// *intends* to answer is visible even before there is enough data to answer it.
///
/// ### Why "not enough data yet" is a first-class result
///
/// The failure mode of a personal-analytics screen is to show a strong-looking
/// number from eleven days and let the user reorganise their life around noise.
/// `Verdict` therefore has `.insufficient` alongside the real answers, carrying
/// how many more days are needed, and the UI renders it as a normal outcome
/// rather than hiding the row.
///
/// ### Numbering
///
/// `number` is written into each entry, never derived from its position, so
/// "H13" keeps meaning the same question when entries are added, reordered or
/// retired. A retired number is not reused.
///
/// Multi-predictor mood ranking (permutation importance) ships separately in
/// `MoodDriverEngine` and appears on Insights automatically at ≥60 mood days.
struct Hypothesis: Identifiable {

    enum Shape {
        /// Two continuous-ish columns, scored by correlation.
        case correlation(
            x: (DayFeatures) -> Double?,
            y: (DayFeatures) -> Double?,
            method: Stats.Method
        )
        /// A yes/no split on the predictor, scored by comparing group means.
        case split(
            group: (DayFeatures) -> Bool?,
            value: (DayFeatures) -> Double?,
            trueLabel: String,
            falseLabel: String
        )
        /// Today's predictor against a later day's outcome.
        case lagged(
            x: (DayFeatures) -> Double?,
            y: (DayFeatures) -> Double?,
            days: Int,
            method: Stats.Method
        )
        /// Lagged correlation with one continuous confounder removed from the
        /// outcome day (e.g. eating out → next-day fatigue | sleep that night).
        case laggedPartial(
            x: (DayFeatures) -> Double?,
            y: (DayFeatures) -> Double?,
            controllingFor: (DayFeatures) -> Double?,
            days: Int,
            method: Stats.Method
        )
        /// Discrete buckets → mean outcome per bucket (bar chart).
        /// Optional `continuousX` places day dots on a numeric axis (e.g. fractional
        /// cups) while bars still mark the bucket averages.
        case categorical(
            bucket: (DayFeatures) -> String?,
            value: (DayFeatures) -> Double?,
            orderedLabels: [String]?,
            continuousX: ((DayFeatures) -> Double?)?
        )
        /// y ~ a + β₁·x₁ + β₂·x₂ in natural units (two-factor OLS).
        case twoFactor(
            x1: (DayFeatures) -> Double?,
            x2: (DayFeatures) -> Double?,
            y: (DayFeatures) -> Double?,
            x1Label: String,
            x2Label: String,
            x1Unit: String,
            x2Unit: String
        )
        /// Hinge regression: separate slopes below and above a knot, so a
        /// U-shape is not averaged into a flat line.
        case piecewise(
            x: (DayFeatures) -> Double?,
            y: (DayFeatures) -> Double?,
            knot: Knot
        )
    }

    enum Knot {
        /// The median x of the pairs being fitted — "my usual".
        case median
        case fixed(Double)
    }

    /// The values an axis can take, so charts never draw mood 0 or fatigue 120%.
    enum Axis {
        /// The 1–5 mood scale.
        case mood
        /// 0–100.
        case percent
        /// Hours, minutes, mg, counts: never below zero.
        case nonNegative
        /// Clock hours or signed quantities.
        case unbounded

        var bounds: (low: Double?, high: Double?) {
            switch self {
            case .mood:        return (1, 5)
            case .percent:     return (0, 100)
            case .nonNegative: return (0, nil)
            case .unbounded:   return (nil, nil)
            }
        }

        /// A padded data range, held inside the bounds.
        func domain(for values: [Double]) -> ClosedRange<Double> {
            if case .mood = self { return 1...5 }
            let low = values.min() ?? bounds.low ?? 0
            let high = values.max() ?? bounds.high ?? 1
            let pad = max((high - low) * 0.08, high == low ? 1 : 0)
            let lower = bounds.low.map { max($0, low - pad) } ?? (low - pad)
            let upper = bounds.high.map { min($0, high + pad) } ?? (high + pad)
            return lower...max(upper, lower + 1e-6)
        }
    }

    /// Registry key, used by tests and debug flags.
    let id: String
    /// Stable display number, shown as "H\(number)".
    let number: Int
    /// Compact "predictor → outcome" name.
    let question: String
    /// The x axis, named for a chart label.
    let xLabel: String
    let yLabel: String
    /// What β is "per", e.g. "hour" (scaled by `xStep`).
    let xUnit: String
    /// What β is measured in, e.g. "mood (1–5)".
    let yUnit: String
    /// What a *positive* relationship would mean, in plain words. Rendered when
    /// the result is positive; `negativeReading` when it is not.
    let positiveReading: String
    let negativeReading: String
    /// Days of usable pairs before a result is shown at all.
    let minimumSample: Int
    let shape: Shape
    /// Grouping for the UI. Free text so a new theme needs no enum case.
    let theme: String
    /// Plain-English methodology shown when a card is expanded.
    let howComputed: String
    var xAxis: Axis = .nonNegative
    var yAxis: Axis = .mood
    /// β is reported per this many `xUnit`s (per 100 mg rather than per mg).
    var xStep: Double = 1

    var code: String { "H\(number)" }

    /// "per hour", "per 100 mg".
    var perX: String {
        guard xStep != 1 else { return "per \(xUnit)" }
        let step = xStep == xStep.rounded() ? "\(Int(xStep))" : String(format: "%.1f", xStep)
        return xUnit.hasPrefix("%") ? "per \(step)\(xUnit)" : "per \(step) \(xUnit)"
    }

    // MARK: - Helpers

    private static let fatigueFoldNote =
        "Fatigue % awake = hours marked tired plus dizziness bouts (~1 h each) and nap time, divided by hours awake (wake → bedtime), 0–100. Missing bed or wake times use your typical ones."

    private static let clipNote =
        "Before fitting, predictor and outcome are each clipped to mean ± 3 SD of the days used (clipped ±3σ)."

    private static let ewmaNote =
        "EWMA-dev = √(Σ w_k·(x₋ₖ − x)² / Σ w_k) over the previous 28 days, w_k = 0.85^(k−1) (α = 0.15, ~2-week window): how far this night sits from recent nights, in hours. Needs 5 prior nights, 3 of them in the last 14."

    private static let fatigueYLabel = "Fatigue (% of awake time)"
    private static let fatigueUnit = "% of awake time"
    private static let moodUnit = "mood (1–5)"
    private static let eveningMoodUnit = "evening mood (1–5)"

    /// Includes true zeros (explicit none) so "I felt fine" days count.
    private static func fatigueY(_ row: DayFeatures) -> Double? {
        row.fatiguePercentAwake
    }

    private static func answered(_ kind: EventKind, _ row: DayFeatures) -> Bool {
        let state = row.answered[kind] ?? .skipped
        return state == .answered || state == .explicitlyNone
    }

    private static func morningCoffeeBucket(_ mg: Double) -> String {
        let cups = (mg / (CaffeineDrink.mokaPot.estimatedMg / 2)).rounded() / 2
        if cups == 0 { return "None" }
        if cups == 0.5 { return "½ cup" }
        if cups == 1 { return "1 cup" }
        if cups == cups.rounded() { return "\(Int(cups)) cups" }
        return "\(Int(cups.rounded(.down)))½ cups"
    }

    private static func vitaminBucket(_ freq: Double) -> String {
        switch freq {
        case ..<0.34: return "Rare"
        case ..<0.67: return "Some days"
        default: return "Most days"
        }
    }

    static func mealCountBucket(_ count: Int) -> String {
        switch count {
        case ..<3: return "<3 meals"
        case 3:    return "3 meals"
        default:   return "4+ meals"
        }
    }

    // MARK: - The list

    /// The hypotheses currently under test, in number order. The old
    /// all-day-sunlight question was folded into H13 (awake sunlight).
    static let all: [Hypothesis] = [

        // MARK: Sleep

        Hypothesis(
            id: "fatigue.sleepOptimal",
            number: 1,
            question: "sleep length → fatigue % awake",
            xLabel: "Sleep (h)",
            yLabel: fatigueYLabel,
            xUnit: "hour",
            yUnit: fatigueUnit,
            positiveReading: "Longer nights go with more tiredness.",
            negativeReading: "Longer nights go with less tiredness.",
            minimumSample: 21,
            shape: .piecewise(x: { $0.sleepHours }, y: fatigueY, knot: .median),
            theme: "Sleep",
            howComputed: "Hinge regression split at your median night: fatigue ≈ a + β_below·min(h − median, 0) + β_above·max(h − median, 0). β_below is the change per extra hour on nights shorter than usual, β_above per extra hour on nights longer than usual. p for each β is two-sided; the verdict Bonferroni-corrects for the two slopes. \(clipNote) \(fatigueFoldNote)",
            yAxis: .percent
        ),

        Hypothesis(
            id: "mood.sleepOptimal",
            number: 2,
            question: "sleep length → mood",
            xLabel: "Sleep (h)",
            yLabel: "Mood (1–5)",
            xUnit: "hour",
            yUnit: moodUnit,
            positiveReading: "Longer nights go with better mood.",
            negativeReading: "Longer nights go with worse mood.",
            minimumSample: 21,
            shape: .piecewise(x: { $0.sleepHours }, y: { $0.moodMean }, knot: .median),
            theme: "Sleep",
            howComputed: "Hinge regression split at your median night: mood ≈ a + β_below·min(h − median, 0) + β_above·max(h − median, 0). Mood is the day's average on the 1–5 scale. \(clipNote)"
        ),

        Hypothesis(
            id: "fatigue.sleepDebtEWMA",
            number: 3,
            question: "sleep-debt EWMA → fatigue % awake",
            xLabel: "Sleep debt EWMA (h short of 8 h)",
            yLabel: fatigueYLabel,
            xUnit: "hour of debt",
            yUnit: fatigueUnit,
            positiveReading: "A run of short nights (hours short of 8h) goes with more tiredness today — the debt is showing up.",
            negativeReading: "Sleep shortfall is not tracking with how tired the day feels; something else is driving fatigue.",
            minimumSample: 21,
            shape: .correlation(x: { $0.sleepDebtEWMA }, y: fatigueY, method: .pearson),
            theme: "Sleep",
            howComputed: "EWMA (α = 0.4) of (8 − sleep hours). Positive = a run of nights short of 8 h; negative = surplus. Pearson r; β from OLS. \(clipNote) \(fatigueFoldNote)",
            xAxis: .unbounded,
            yAxis: .percent
        ),

        Hypothesis(
            id: "mood.wakeConsistency",
            number: 4,
            question: "EWMA-dev wake time → mood",
            xLabel: "EWMA-dev wake time (h)",
            yLabel: "Mood (1–5)",
            xUnit: "hour",
            yUnit: moodUnit,
            positiveReading: "Wake times further from your recent ones go with a better mood — not the expected direction.",
            negativeReading: "Wake times closer to your recent ones go with a better mood.",
            minimumSample: 21,
            shape: .correlation(x: { $0.wakeTimeEWMADev }, y: { $0.moodMean }, method: .spearman),
            theme: "Sleep",
            howComputed: "\(ewmaNote) Applied to wake clock time. Mood is the day's average. Spearman ρ; β from OLS. \(clipNote)"
        ),

        Hypothesis(
            id: "mood.sleepVariability",
            number: 5,
            question: "EWMA-dev sleep length → mood",
            xLabel: "EWMA-dev sleep length (h)",
            yLabel: "Mood (1–5)",
            xUnit: "hour",
            yUnit: moodUnit,
            positiveReading: "Nights unlike your recent ones go with a better mood — not the expected direction.",
            negativeReading: "Nights like your recent ones go with a better mood.",
            minimumSample: 21,
            shape: .correlation(x: { $0.sleepHoursEWMADev }, y: { $0.moodMean }, method: .spearman),
            theme: "Sleep",
            howComputed: "\(ewmaNote) Applied to sleep length. Spearman ρ; β from OLS. \(clipNote)"
        ),

        Hypothesis(
            id: "fatigue.sleepVariability",
            number: 6,
            question: "EWMA-dev sleep length → fatigue % awake",
            xLabel: "EWMA-dev sleep length (h)",
            yLabel: fatigueYLabel,
            xUnit: "hour",
            yUnit: fatigueUnit,
            positiveReading: "Nights unlike your recent ones go with more tiredness.",
            negativeReading: "Nights unlike your recent ones go with less tiredness — not the expected direction.",
            minimumSample: 21,
            shape: .correlation(x: { $0.sleepHoursEWMADev }, y: fatigueY, method: .spearman),
            theme: "Sleep",
            howComputed: "\(ewmaNote) Applied to sleep length. Spearman ρ; β from OLS. \(clipNote) \(fatigueFoldNote)",
            yAxis: .percent
        ),

        Hypothesis(
            id: "mood.bedtimeVariability",
            number: 7,
            question: "EWMA-dev bedtime → mood",
            xLabel: "EWMA-dev bedtime (h)",
            yLabel: "Mood (1–5)",
            xUnit: "hour",
            yUnit: moodUnit,
            positiveReading: "Bedtimes further from your recent ones go with a better mood — not the expected direction.",
            negativeReading: "Bedtimes closer to your recent ones go with a better mood.",
            minimumSample: 21,
            shape: .correlation(x: { $0.bedTimeEWMADev }, y: { $0.moodMean }, method: .spearman),
            theme: "Sleep",
            howComputed: "\(ewmaNote) Applied to bedtime (past midnight counted as 24+). Spearman ρ; β from OLS. \(clipNote)"
        ),

        Hypothesis(
            id: "fatigue.bedtimeVariability",
            number: 8,
            question: "EWMA-dev bedtime → fatigue % awake",
            xLabel: "EWMA-dev bedtime (h)",
            yLabel: fatigueYLabel,
            xUnit: "hour",
            yUnit: fatigueUnit,
            positiveReading: "Bedtimes further from your recent ones go with more tiredness.",
            negativeReading: "Bedtimes further from your recent ones go with less tiredness — not the expected direction.",
            minimumSample: 21,
            shape: .correlation(x: { $0.bedTimeEWMADev }, y: fatigueY, method: .spearman),
            theme: "Sleep",
            howComputed: "\(ewmaNote) Applied to bedtime. Spearman ρ; β from OLS. \(clipNote) \(fatigueFoldNote)",
            yAxis: .percent
        ),

        // MARK: Caffeine

        Hypothesis(
            id: "fatigue.morningCaffeine",
            number: 9,
            question: "morning caffeine (first 2 h awake) → fatigue % first 5 h",
            xLabel: "Morning coffee (cups)",
            yLabel: "Fatigue (% of first 5 waking hours)",
            xUnit: "cup",
            yUnit: "% of first 5 waking hours",
            positiveReading: "More coffee right after waking goes with *more* early-day tiredness — not the expected direction.",
            negativeReading: "Less coffee in the first two hours after waking goes with more tiredness in the next five hours, which matches the hypothesis.",
            minimumSample: 21,
            shape: .categorical(
                bucket: { row in row.morningCaffeineMg.map(morningCoffeeBucket) },
                value: { $0.fatiguePercentAfterWake },
                orderedLabels: ["None", "½ cup", "1 cup", "1½ cups", "2 cups"],
                continuousX: { row in
                    row.morningCaffeineMg.map { $0 / CaffeineDrink.mokaPot.estimatedMg }
                }
            ),
            theme: "Caffeine",
            howComputed: "Caffeine mg credited in the first 2 hours after wake, pro-rated by drink∩window overlap; cups = mg/100. Outcome = share of the first 5 waking hours marked tired (%). Bars compare the highest and lowest buckets (Welch); β is OLS across days. \(clipNote)",
            yAxis: .percent
        ),

        Hypothesis(
            id: "fatigue.caffeineEWMA",
            number: 10,
            question: "caffeine EWMA → fatigue % awake",
            xLabel: "Caffeine EWMA (mg)",
            yLabel: fatigueYLabel,
            xUnit: "mg",
            yUnit: fatigueUnit,
            positiveReading: "Heavier recent caffeine goes with more tiredness today.",
            negativeReading: "Heavier recent caffeine goes with *less* tiredness today — or the buckets look flat.",
            minimumSample: 21,
            shape: .categorical(
                bucket: { $0.caffeineEWMABucket },
                value: fatigueY,
                orderedLabels: ["None", "Light", "Medium", "Heavy"],
                continuousX: { $0.caffeineEWMA }
            ),
            theme: "Caffeine",
            howComputed: "EWMA (α = 0.4) of daily caffeine mg; advances only on answered/none days. Bars bucket None/Light/Medium/Heavy by terciles of non-zero EWMA; β is OLS on continuous EWMA mg. \(clipNote) \(fatigueFoldNote)",
            yAxis: .percent,
            xStep: 100
        ),

        Hypothesis(
            id: "sleep.eveningCaffeineBedtime",
            number: 11,
            question: "evening caffeine → same-night bedtime",
            xLabel: "Evening caffeine (mg, after 5pm)",
            yLabel: "Bedtime (clock h)",
            xUnit: "mg",
            yUnit: "h later bedtime",
            positiveReading: "More evening caffeine goes with a later bedtime that night.",
            negativeReading: "More evening caffeine goes with an earlier bedtime that night — or no clear shift.",
            minimumSample: 21,
            shape: .lagged(x: { $0.eveningCaffeineMg }, y: { $0.bedTimeHour }, days: 1, method: .spearman),
            theme: "Caffeine",
            howComputed: "Evening caffeine = mg from drinks starting at or after 17:00. Sleep is filed on the wake morning, so that night's bedtime is on the next day-row (lag +1). Spearman ρ; β from OLS. \(clipNote)",
            yAxis: .unbounded,
            xStep: 100
        ),

        Hypothesis(
            id: "mood.eveningCaffeineMorning",
            number: 12,
            question: "evening caffeine → next-morning mood",
            xLabel: "Evening caffeine (mg, after 5pm)",
            yLabel: "Next-morning mood (1–5)",
            xUnit: "mg",
            yUnit: "morning mood (1–5)",
            positiveReading: "More evening caffeine goes with a better next-morning mood — not the expected direction.",
            negativeReading: "More evening caffeine goes with a worse next-morning mood.",
            minimumSample: 21,
            shape: .lagged(x: { $0.eveningCaffeineMg }, y: { $0.moodMorning }, days: 1, method: .spearman),
            theme: "Caffeine",
            howComputed: "Evening caffeine mg (drinks starting ≥17:00) vs next morning's mood (lag +1). Spearman ρ; β from OLS. \(clipNote)",
            xStep: 100
        ),

        // MARK: Weather / sunlight

        Hypothesis(
            id: "mood.awakeSunlight",
            number: 13,
            question: "awake sunlight h → mood",
            xLabel: "Sunlight while awake (h)",
            yLabel: "Mood (1–5)",
            xUnit: "hour of sunlight",
            yUnit: moodUnit,
            positiveReading: "More waking hours of sunlight go with a better mood.",
            negativeReading: "More waking hours of sunlight do not go with a better mood.",
            minimumSample: 21,
            shape: .correlation(x: { $0.awakeSunlightHours }, y: { $0.moodMean }, method: .spearman),
            theme: "Weather",
            howComputed: "Sunny hours between waking and bedtime, hour by hour: an hour counts as sunny when it is daylight with under 0.1 mm rain, no fog/rain/snow code and under 50% cloud (sunrise/sunset hours fractionally). Days stored before hourly weather scale daylight by the daily sunshine share. Needs a logged wake time. Spearman ρ; β from OLS. \(clipNote)"
        ),

        // MARK: Movement

        Hypothesis(
            id: "mood.exerciseSameDay",
            number: 14,
            question: "exercise (any vs none) → mood",
            xLabel: "Exercised",
            yLabel: "Mood (1–5)",
            xUnit: "exercise day",
            yUnit: moodUnit,
            positiveReading: "Exercise days have a better mood than rest days.",
            negativeReading: "Exercise days have a worse mood than rest days.",
            minimumSample: 21,
            shape: .split(
                group: { row in answered(.exercise, row) ? row.exerciseMinutes > 0 : nil },
                value: { $0.moodMean },
                trueLabel: "Exercised",
                falseLabel: "Rested"
            ),
            theme: "Movement",
            howComputed: "Split on whether any exercise was logged that day (answered or explicitly none) vs the day's average mood. Welch t-test. \(clipNote)"
        ),

        Hypothesis(
            id: "mood.exerciseNextDay",
            number: 15,
            question: "exercise min → next-day mood",
            xLabel: "Exercise (min)",
            yLabel: "Next-day mood (1–5)",
            xUnit: "min",
            yUnit: "next-day mood (1–5)",
            positiveReading: "More exercise today goes with a better mood tomorrow.",
            negativeReading: "More exercise today goes with a worse mood tomorrow.",
            minimumSample: 21,
            shape: .lagged(
                x: { row in answered(.exercise, row) ? row.exerciseMinutes : nil },
                y: { $0.moodMean },
                days: 1,
                method: .spearman
            ),
            theme: "Movement",
            howComputed: "Exercise minutes today vs tomorrow's average mood (lag +1). Spearman ρ; β from OLS. \(clipNote)",
            xStep: 30
        ),

        Hypothesis(
            id: "mood.climbingVsGym",
            number: 16,
            question: "exercise type → mood",
            xLabel: "Exercise type",
            yLabel: "Mood (1–5)",
            xUnit: "type",
            yUnit: moodUnit,
            positiveReading: "The best exercise type looks better than the worst.",
            negativeReading: "The exercise types look similar.",
            minimumSample: 28,
            shape: .categorical(
                bucket: { row in
                    guard answered(.exercise, row) else { return nil }
                    if row.climbingMinutes > 0 { return "Climbing" }
                    if row.gymMinutes > 0 { return "Gym" }
                    if row.yogaMinutes > 0 { return "Yoga" }
                    if row.exerciseMinutes > 0 { return "Other" }
                    return "None"
                },
                value: { $0.moodMean },
                orderedLabels: ["Climbing", "Gym", "Yoga", "Other", "None"],
                continuousX: nil
            ),
            theme: "Movement",
            howComputed: "Bucket by exercise type (climbing / gym / yoga / other / none) when exercise was answered; mean mood per bucket. The highest and lowest buckets are compared (Welch). \(clipNote)"
        ),

        // MARK: Screens

        Hypothesis(
            id: "symptom.screenHeadache",
            number: 17,
            question: "screen time h → headache severity",
            xLabel: "Screen time (h)",
            yLabel: "Headache (severity sum)",
            xUnit: "hour of screen time",
            yUnit: "headache severity",
            positiveReading: "More screen time goes with more headache.",
            negativeReading: "More screen time does not go with more headache.",
            minimumSample: 21,
            shape: .correlation(
                x: { $0.screenTimeMinutes.map { $0 / 60 } },
                y: { row in
                    if row.headacheLoad > 0 { return row.headacheLoad }
                    return answered(.symptom, row) ? 0 : nil
                },
                method: .spearman
            ),
            theme: "Screens",
            howComputed: "Screen time hours vs headache severity summed over the day (0 when symptoms were answered with none). Spearman ρ; β from OLS. \(clipNote)",
            yAxis: .nonNegative
        ),

        Hypothesis(
            id: "mood.screenStepsTogether",
            number: 18,
            question: "steps + screen time → mood",
            xLabel: "Steps & screen",
            yLabel: "Mood (1–5)",
            xUnit: "unit",
            yUnit: moodUnit,
            positiveReading: "At least one of steps or screen time shows a clear link with mood.",
            negativeReading: "Neither steps nor screen time shows a clear link with mood once the other is held fixed.",
            minimumSample: 28,
            shape: .twoFactor(
                x1: { $0.steps.map { $0 / 1000 } },
                x2: { $0.screenTimeMinutes.map { $0 / 60 } },
                y: { $0.moodMean },
                x1Label: "Steps",
                x2Label: "Screen time",
                x1Unit: "1k steps",
                x2Unit: "hour"
            ),
            theme: "Screens",
            howComputed: "Two-factor OLS: mood ≈ a + β₁·(steps ÷ 1000) + β₂·(screen hours). Each β is the mood change per 1k steps or per screen hour while holding the other fixed. The verdict Bonferroni-corrects for two slopes. \(clipNote)"
        ),

        // MARK: Food / supplements

        Hypothesis(
            id: "fatigue.mealCount",
            number: 19,
            question: "meals/day (<3, 3, 4+) → fatigue % awake",
            xLabel: "Meals per day",
            yLabel: fatigueYLabel,
            xUnit: "meal",
            yUnit: fatigueUnit,
            positiveReading: "Days with more meals are more tiring.",
            negativeReading: "Days with fewer meals are more tiring.",
            minimumSample: 21,
            shape: .categorical(
                bucket: { row in answered(.food, row) ? mealCountBucket(row.mealCount) : nil },
                value: fatigueY,
                orderedLabels: ["<3 meals", "3 meals", "4+ meals"],
                continuousX: nil
            ),
            theme: "Food",
            howComputed: "Days bucketed as <3, exactly 3, or 4+ meals (when food was answered). The highest and lowest buckets are compared (Welch). \(clipNote) \(fatigueFoldNote)",
            yAxis: .percent
        ),

        Hypothesis(
            id: "mood.mealTimingDeviation",
            number: 20,
            question: "meal-time deviation → evening mood",
            xLabel: "Meal-time deviation (h)",
            yLabel: "Evening mood (1–5)",
            xUnit: "hour",
            yUnit: eveningMoodUnit,
            positiveReading: "Meals further from your usual times go with a better evening mood — not the expected direction.",
            negativeReading: "Meals further from your usual breakfast/lunch/dinner times go with a worse evening mood.",
            minimumSample: 21,
            shape: .correlation(x: { $0.mealTimingDeviationHours }, y: { $0.moodEvening }, method: .spearman),
            theme: "Food",
            howComputed: "Each day's first meal in the breakfast (04–11), lunch (11–16) and dinner (17+) windows is compared with your average time for that slot; x is the mean absolute difference in hours (needs 2 slots). Outcome = the last mood logged in the evening. Spearman ρ; β from OLS. \(clipNote)"
        ),

        Hypothesis(
            id: "mood.mealGap",
            number: 21,
            question: "longest meal gap → evening mood",
            xLabel: "Longest gap between meals (h)",
            yLabel: "Evening mood (1–5)",
            xUnit: "hour",
            yUnit: eveningMoodUnit,
            positiveReading: "Longer gaps between meals go with a better evening mood — not the expected direction.",
            negativeReading: "Longer gaps between meals go with a worse evening mood.",
            minimumSample: 21,
            shape: .correlation(x: { $0.longestMealGapHours }, y: { $0.moodEvening }, method: .spearman),
            theme: "Food",
            howComputed: "Longest stretch between consecutive logged meals that day (needs 2 meals; after-midnight meals count as late the same day). Outcome = the last mood logged in the evening. Spearman ρ; β from OLS. \(clipNote)"
        ),

        Hypothesis(
            id: "fatigue.lateLunch",
            number: 22,
            question: "lunch time → fatigue % noon–3pm",
            xLabel: "Lunch time (clock h)",
            yLabel: "Fatigue (% of noon–3pm)",
            xUnit: "hour later",
            yUnit: "% of noon–3pm",
            positiveReading: "Later lunch goes with more tiredness between noon and 3.",
            negativeReading: "Later lunch goes with *less* noon–3 tiredness — or no clear link.",
            minimumSample: 21,
            shape: .correlation(
                x: { $0.lunchHour },
                y: { row in
                    if let percent = row.fatiguePercentNoonTo3 { return percent }
                    return (row.answered[.fatigue] == .explicitlyNone || row.answered[.fatigue] == .answered) ? 0 : nil
                },
                method: .spearman
            ),
            theme: "Food",
            howComputed: "Lunch time = earliest meal with local hour in [11, 17). Outcome = share of noon–15:00 marked tired, % (0 if fatigue was answered with none). Spearman ρ; β from OLS. \(clipNote)",
            xAxis: .unbounded,
            yAxis: .percent
        ),

        Hypothesis(
            id: "mood.vitaminsFreq",
            number: 23,
            question: "vitamin days / 7 → mood",
            xLabel: "Vitamin days, last 7",
            yLabel: "Mood (1–5)",
            xUnit: "bucket",
            yUnit: moodUnit,
            positiveReading: "More frequent vitamins go with a better mood.",
            negativeReading: "More frequent vitamins go with a worse mood — or look flat.",
            minimumSample: 21,
            shape: .categorical(
                bucket: { row in row.supplementFrequency7d.map(vitaminBucket) },
                value: { $0.moodMean },
                orderedLabels: ["Rare", "Some days", "Most days"],
                continuousX: nil
            ),
            theme: "Supplements",
            howComputed: "Share of the last 7 answered days with iron or vitamin D, bucketed Rare (<⅓) / Some days / Most days (≥⅔), vs the day's average mood. Highest vs lowest bucket (Welch). \(clipNote)"
        ),

        // MARK: Cross-outcome / travel

        Hypothesis(
            id: "mood.vsFatigue",
            number: 24,
            question: "fatigue % awake → mood",
            xLabel: fatigueYLabel,
            yLabel: "Mood (1–5)",
            xUnit: "% of awake time",
            yUnit: moodUnit,
            positiveReading: "Higher tiredness goes with a better mood — not the expected direction.",
            negativeReading: "Higher tiredness goes with a worse mood.",
            minimumSample: 21,
            shape: .correlation(x: fatigueY, y: { $0.moodMean }, method: .spearman),
            theme: "Rhythm",
            howComputed: "Spearman ρ of the day's average mood vs fatigue % awake; β from OLS. \(clipNote) \(fatigueFoldNote)",
            xAxis: .percent,
            xStep: 10
        ),

        Hypothesis(
            id: "fatigue.jetLag",
            number: 25,
            question: "jet lag h → fatigue % awake",
            xLabel: "Jet lag (h)",
            yLabel: fatigueYLabel,
            xUnit: "hour of jet lag",
            yUnit: fatigueUnit,
            positiveReading: "More jet lag goes with more tiredness.",
            negativeReading: "Jet lag is not tracking with tiredness in this log.",
            minimumSample: 21,
            shape: .correlation(x: { $0.jetLagHours > 0 ? $0.jetLagHours : nil }, y: fatigueY, method: .spearman),
            theme: "Travel",
            howComputed: "Unsigned jet-lag hours (body clock vs local) on travel-affected days. Spearman ρ; β from OLS. \(clipNote) \(fatigueFoldNote)",
            yAxis: .percent
        ),

        Hypothesis(
            id: "mood.firstMealLate",
            number: 26,
            question: "first meal time → mood before 3pm",
            xLabel: "First meal (clock h)",
            yLabel: "Mood before 3pm (1–5)",
            xUnit: "hour later",
            yUnit: "mood before 3pm (1–5)",
            positiveReading: "A later first meal goes with a better morning-to-early-afternoon mood — not the expected direction.",
            negativeReading: "A later first meal goes with a worse mood before 3pm.",
            minimumSample: 21,
            shape: .correlation(
                x: { row in answered(.food, row) ? row.firstMealHour : nil },
                y: { $0.moodBefore3pm },
                method: .spearman
            ),
            theme: "Food",
            howComputed: "First meal = earliest meal logged that day (after-midnight snacks count as late the day before). Outcome = average of mood moments logged before 15:00. Spearman ρ; β from OLS. \(clipNote)",
            xAxis: .unbounded
        ),
    ]
}

// MARK: - Results

/// What came back from testing a hypothesis.
struct HypothesisResult: Identifiable {
    let hypothesis: Hypothesis
    var id: String { hypothesis.id }

    enum Verdict {
        /// Not enough complete pairs yet. Carries what there is and what is needed.
        case insufficient(have: Int, need: Int)
        /// A relationship that clears p < 0.05.
        case supported
        /// A real-looking relationship that does not clear significance.
        case suggestive
        /// Enough data, and nothing there.
        case noEffect
    }

    /// y ≈ a + β₁·x₁ + β₂·x₂ in natural units.
    struct TwoFactorFit {
        let label1: String
        let label2: String
        let unit1: String
        let unit2: String
        let regression: Stats.Regression
        /// β × SD(x) ÷ SD(y): comparable across the two predictors.
        let standardized1: Double
        let standardized2: Double

        var n: Int { regression.n }
        var rSquared: Double { regression.rSquared }
        var beta1: Double { regression.coefficients[1] }
        var beta2: Double { regression.coefficients[2] }
        var p1: Double { regression.pValues[1] }
        var p2: Double { regression.pValues[2] }
        var ci1: (low: Double, high: Double) { regression.confidenceInterval(coefficient: 1) }
        var ci2: (low: Double, high: Double) { regression.confidenceInterval(coefficient: 2) }
    }

    let verdict: Verdict
    let correlation: Stats.Correlation?
    let difference: Stats.GroupDifference?
    let twoFactor: TwoFactorFit?
    /// The (clipped) pairs behind the verdict, for the scatter plot.
    let points: [(x: Double, y: Double)]
    /// Bucketed observations for categorical / bar charts.
    /// Optional `continuousX` places that day on a numeric axis when available.
    let categoryPoints: [(bucket: String, y: Double, continuousX: Double?)]
    /// β sentences with 95% CIs in natural units. Nil until there is a fit.
    let resultText: String?
    /// OLS of y on x in natural units (β = y change per unit x), on the same
    /// points as the verdict. Laggedpartial fits [x, control]; splits fit a 0/1 dummy.
    var regression: Stats.Regression? = nil
    /// Two-slope fit for `.piecewise` hypotheses.
    var hinge: Stats.HingeRegression? = nil
    /// Mean ± SE / CI per bucket (split arms or categorical buckets), in display order.
    var groupSummaries: [Stats.Summary] = []

    var sampleSize: Int {
        if let twoFactor { return twoFactor.n }
        if let hinge { return hinge.n }
        return correlation?.n ?? difference?.n ?? max(points.count, categoryPoints.count)
    }

    /// One sentence, safe to show to a person.
    var headline: String {
        switch verdict {
        case .insufficient(let have, let need):
            let more = max(0, need - have)
            return more == 1
                ? "One more day with both logged and this can be answered."
                : "\(more) more days with both logged and this can be answered."
        case .supported:
            return reading
        case .suggestive:
            if usesResultTextAsReading { return "Leaning towards yes, but not solidly. \(reading)" }
            return "Leaning towards yes, but not solidly: \(reading.lowercasedFirst)"
        case .noEffect:
            return "No clear pattern on \(sampleSize) days."
        }
    }

    private var usesResultTextAsReading: Bool { resultText != nil && (twoFactor != nil || hinge != nil) }

    /// The direction-appropriate plain-English reading.
    private var reading: String {
        if usesResultTextAsReading, let resultText { return resultText }
        let isPositive: Bool
        if let correlation { isPositive = correlation.r > 0 }
        else if let difference { isPositive = difference.difference > 0 }
        else { return hypothesis.question }
        return isPositive ? hypothesis.positiveReading : hypothesis.negativeReading
    }

    /// Short numbers line: R², n and p for whichever fit applies. β lives in `resultText`.
    var statisticLine: String? {
        let clip = "clipped ±3σ"
        if let hinge {
            return String(
                format: "R²=%.2f · n=%d (%d below, %d above the %.1f h median) · ",
                hinge.rSquared, hinge.n, hinge.nBelow, hinge.nAbove, hinge.knot
            ) + clip
        }
        if let twoFactor {
            return String(format: "R²=%.2f · n=%d · ", twoFactor.rSquared, twoFactor.n) + clip
        }
        if let correlation {
            let isPartial: Bool = {
                if case .laggedPartial = hypothesis.shape { return true }
                return false
            }()
            let symbol: String = {
                if isPartial { return correlation.method == .spearman ? "partial ρ" : "partial r" }
                return correlation.method == .spearman ? "ρ" : "r"
            }()
            var parts = [String(format: "%@=%.2f", symbol, correlation.r), "p=\(Self.formatP(correlation.p))"]
            if let regression { parts.append(String(format: "R²=%.2f", regression.rSquared)) }
            parts.append("n=\(correlation.n)")
            parts.append(clip)
            return parts.joined(separator: " · ")
        }
        if let difference {
            return "n=\(difference.n) · Welch p=\(Self.formatP(difference.p)) · \(clip)"
        }
        if !categoryPoints.isEmpty {
            return "n=\(categoryPoints.count)"
        }
        return nil
    }

    static func formatP(_ p: Double) -> String {
        if p < 0.001 { return "<0.001" }
        return String(format: "%.3f", p)
    }

    /// Signed, with precision that suits the magnitude.
    static func signed(_ value: Double) -> String {
        let magnitude = abs(value)
        if magnitude >= 100 { return String(format: "%+.0f", value) }
        if magnitude >= 10 { return String(format: "%+.1f", value) }
        if magnitude >= 0.01 || magnitude == 0 { return String(format: "%+.2f", value) }
        return String(format: "%+.2g", value)
    }

    /// "β = +0.30 mood (1–5) per hour (95% CI +0.05 to +0.55, p=0.020)"
    static func betaPhrase(
        _ beta: Double, ci: (low: Double, high: Double), p: Double, yUnit: String, per: String
    ) -> String {
        "β = \(signed(beta)) \(yUnit) \(per) (95% CI \(signed(ci.low)) to \(signed(ci.high)), p=\(formatP(p)))"
    }

    /// "Exercised − Rested: +0.30 mood (1–5) (95% CI +0.05 to +0.55, p=0.020)"
    static func differencePhrase(_ difference: Stats.GroupDifference, yUnit: String) -> String {
        let ci = difference.differenceCI
        return "\(difference.labelA) − \(difference.labelB): \(signed(difference.difference)) \(yUnit) (95% CI \(signed(ci.low)) to \(signed(ci.high)), p=\(formatP(difference.p)))"
    }
}

// MARK: - The engine

/// Scores every hypothesis against a feature series.
///
/// A pure function of `[DayFeatures]`, which is the point: the same call works on
/// the live store, on a JSON export in a test, and on seeded fake data, with no
/// simulator and no SwiftData in sight. Every fit sees its inputs clipped to
/// ±3σ (`Stats.winsorize`) first.
enum HypothesisEngine {

    static func run(_ rows: [DayFeatures], hypotheses: [Hypothesis] = Hypothesis.all) -> [HypothesisResult] {
        hypotheses.map { evaluate($0, on: rows) }
    }

    static func evaluate(_ hypothesis: Hypothesis, on rows: [DayFeatures]) -> HypothesisResult {
        switch hypothesis.shape {
        case .correlation(let x, let y, let method):
            return scoreCorrelation(hypothesis, pairs: Paired.build(rows, x: x, y: y), method: method)

        case .lagged(let x, let y, let days, let method):
            return scoreCorrelation(hypothesis, pairs: Paired.lagged(rows, lag: days, x: x, y: y), method: method)

        case .laggedPartial(let x, let y, let controllingFor, let days, let method):
            let triples = Paired.laggedControlled(rows, lag: days, x: x, y: y, controllingFor: controllingFor)
            let xs = Stats.winsorize(triples.map(\.x))
            let ys = Stats.winsorize(triples.map(\.y))
            let zs = Stats.winsorize(triples.map(\.z))
            let clipped = triples.indices.map { (x: xs[$0], y: ys[$0], z: zs[$0]) }
            let pairs = clipped.map { (x: $0.x, y: $0.y) }
            guard clipped.count >= hypothesis.minimumSample,
                  let correlation = Stats.partialCorrelate(clipped, method: method)
            else {
                return insufficient(hypothesis, have: clipped.count, points: pairs)
            }
            return HypothesisResult(
                hypothesis: hypothesis,
                verdict: verdict(p: correlation.p, magnitude: abs(correlation.r), threshold: 0.2),
                correlation: correlation,
                difference: nil,
                twoFactor: nil,
                points: pairs,
                categoryPoints: [],
                resultText: nil,
                regression: Stats.ols(X: clipped.map { [$0.x, $0.z] }, y: clipped.map(\.y))
            )

        case .split(let group, let value, let trueLabel, let falseLabel):
            var labelled: [(isIn: Bool, y: Double)] = []
            for row in rows {
                guard let isIn = group(row), let observed = value(row) else { continue }
                labelled.append((isIn, observed))
            }
            let clippedY = Stats.winsorize(labelled.map(\.y))
            let inGroup = labelled.indices.filter { labelled[$0].isIn }.map { clippedY[$0] }
            let outGroup = labelled.indices.filter { !labelled[$0].isIn }.map { clippedY[$0] }

            guard labelled.count >= hypothesis.minimumSample,
                  let difference = Stats.compare(inGroup, outGroup, labelA: trueLabel, labelB: falseLabel)
            else {
                return insufficient(hypothesis, have: labelled.count)
            }
            return HypothesisResult(
                hypothesis: hypothesis,
                verdict: verdict(p: difference.p, magnitude: abs(difference.effectSize), threshold: 0.2),
                correlation: nil,
                difference: difference,
                twoFactor: nil,
                points: [],
                categoryPoints:
                    inGroup.map { (bucket: trueLabel, y: $0, continuousX: nil) }
                    + outGroup.map { (bucket: falseLabel, y: $0, continuousX: nil) },
                resultText: HypothesisResult.differencePhrase(difference, yUnit: hypothesis.yUnit) + ".",
                regression: Stats.regress(inGroup.map { (x: 1, y: $0) } + outGroup.map { (x: 0, y: $0) }),
                groupSummaries: [difference.summaryA, difference.summaryB]
            )

        case .piecewise(let x, let y, let knot):
            return scorePiecewise(hypothesis, pairs: Paired.build(rows, x: x, y: y), knot: knot)

        case .categorical(let bucket, let value, let orderedLabels, let continuousX):
            return scoreCategorical(
                hypothesis, rows: rows, bucket: bucket, value: value,
                orderedLabels: orderedLabels, continuousX: continuousX
            )

        case .twoFactor(let x1, let x2, let y, let x1Label, let x2Label, let x1Unit, let x2Unit):
            return scoreTwoFactor(
                hypothesis, rows: rows, x1: x1, x2: x2, y: y,
                labels: (x1Label, x2Label), units: (x1Unit, x2Unit)
            )
        }
    }

    private static func insufficient(
        _ hypothesis: Hypothesis,
        have: Int,
        points: [(x: Double, y: Double)] = [],
        categoryPoints: [(bucket: String, y: Double, continuousX: Double?)] = []
    ) -> HypothesisResult {
        HypothesisResult(
            hypothesis: hypothesis,
            verdict: .insufficient(have: have, need: hypothesis.minimumSample),
            correlation: nil,
            difference: nil,
            twoFactor: nil,
            points: points,
            categoryPoints: categoryPoints,
            resultText: nil
        )
    }

    private static func scoreTwoFactor(
        _ hypothesis: Hypothesis,
        rows: [DayFeatures],
        x1: (DayFeatures) -> Double?,
        x2: (DayFeatures) -> Double?,
        y: (DayFeatures) -> Double?,
        labels: (String, String),
        units: (String, String)
    ) -> HypothesisResult {
        var raw: [(a: Double, b: Double, y: Double)] = []
        for row in rows {
            guard let a = x1(row), let b = x2(row), let outcome = y(row) else { continue }
            raw.append((a, b, outcome))
        }
        guard raw.count >= hypothesis.minimumSample else {
            return insufficient(hypothesis, have: raw.count)
        }

        let aVals = Stats.winsorize(raw.map(\.a))
        let bVals = Stats.winsorize(raw.map(\.b))
        let yVals = Stats.winsorize(raw.map(\.y))
        guard let aSD = Stats.standardDeviation(aVals), aSD > 1e-9,
              let bSD = Stats.standardDeviation(bVals), bSD > 1e-9,
              let ySD = Stats.standardDeviation(yVals), ySD > 1e-9,
              let ols = Stats.ols(X: raw.indices.map { [aVals[$0], bVals[$0]] }, y: yVals)
        else {
            return insufficient(hypothesis, have: raw.count)
        }

        let fit = HypothesisResult.TwoFactorFit(
            label1: labels.0, label2: labels.1,
            unit1: units.0, unit2: units.1,
            regression: ols,
            standardized1: ols.coefficients[1] * aSD / ySD,
            standardized2: ols.coefficients[2] * bSD / ySD
        )

        let text = "Holding the other fixed: \(labels.0.lowercased()) "
            + HypothesisResult.betaPhrase(fit.beta1, ci: fit.ci1, p: fit.p1, yUnit: hypothesis.yUnit, per: "per \(units.0)")
            + "; \(labels.1.lowercased()) "
            + HypothesisResult.betaPhrase(fit.beta2, ci: fit.ci2, p: fit.p2, yUnit: hypothesis.yUnit, per: "per \(units.1)")
            + String(format: ". R²=%.2f · n=%d · clipped ±3σ.", fit.rSquared, fit.n)

        return HypothesisResult(
            hypothesis: hypothesis,
            verdict: verdict(
                p: min(1, 2 * min(fit.p1, fit.p2)),
                magnitude: max(abs(fit.standardized1), abs(fit.standardized2)),
                threshold: 0.2
            ),
            correlation: nil,
            difference: nil,
            twoFactor: fit,
            points: [],
            categoryPoints: [],
            resultText: text
        )
    }

    private static func scoreCategorical(
        _ hypothesis: Hypothesis,
        rows: [DayFeatures],
        bucket: (DayFeatures) -> String?,
        value: (DayFeatures) -> Double?,
        orderedLabels: [String]?,
        continuousX: ((DayFeatures) -> Double?)?
    ) -> HypothesisResult {
        var labels: [String] = []
        var rawY: [Double] = []
        var rawX: [Double?] = []
        for row in rows {
            guard let label = bucket(row), let observed = value(row) else { continue }
            labels.append(label)
            rawY.append(observed)
            rawX.append(continuousX?(row) ?? nil)
        }

        let ys = Stats.winsorize(rawY)
        let presentX = rawX.compactMap { $0 }
        let clippedX = Stats.winsorize(presentX)
        var xIterator = clippedX.makeIterator()
        let xs: [Double?] = rawX.map { $0 == nil ? nil : xIterator.next() }

        let categoryPoints = labels.indices.map { (bucket: labels[$0], y: ys[$0], continuousX: xs[$0]) }
        let continuousPoints = labels.indices.compactMap { index -> (x: Double, y: Double)? in
            xs[index].map { (x: $0, y: ys[index]) }
        }

        var groups: [String: [Double]] = [:]
        for point in categoryPoints {
            groups[point.bucket, default: []].append(point.y)
        }

        let total = categoryPoints.count
        let viable = groups.filter { $0.value.count >= 3 }

        guard total >= hypothesis.minimumSample, viable.count >= 2 else {
            return insufficient(hypothesis, have: total, points: continuousPoints, categoryPoints: categoryPoints)
        }

        let ranked = viable.compactMap { label, values -> (String, Double, [Double])? in
            guard let m = Stats.mean(values) else { return nil }
            return (label, m, values)
        }.sorted { $0.1 < $1.1 }

        guard let low = ranked.first, let high = ranked.last,
              let difference = Stats.compare(high.2, low.2, labelA: high.0, labelB: low.0)
        else {
            return insufficient(hypothesis, have: total, points: continuousPoints, categoryPoints: categoryPoints)
        }

        var orderedCategory = categoryPoints
        if let orderedLabels {
            orderedCategory.sort { a, b in
                let ia = orderedLabels.firstIndex(of: a.bucket) ?? Int.max
                let ib = orderedLabels.firstIndex(of: b.bucket) ?? Int.max
                if ia != ib { return ia < ib }
                return a.y < b.y
            }
        }

        let labelOrder: [String] = {
            let present = groups.keys.sorted()
            guard let orderedLabels else { return present }
            return orderedLabels.filter { groups[$0] != nil } + present.filter { !orderedLabels.contains($0) }
        }()

        let regression = continuousPoints.count >= hypothesis.minimumSample ? Stats.regress(continuousPoints) : nil
        var text = HypothesisResult.differencePhrase(difference, yUnit: hypothesis.yUnit) + "."
        if let regression {
            text += " Across days: " + slopePhrase(regression, hypothesis) + "."
        }

        return HypothesisResult(
            hypothesis: hypothesis,
            verdict: verdict(p: difference.p, magnitude: abs(difference.effectSize), threshold: 0.2),
            correlation: nil,
            difference: difference,
            twoFactor: nil,
            points: continuousPoints,
            categoryPoints: orderedCategory,
            resultText: text,
            regression: regression,
            groupSummaries: labelOrder.compactMap { Stats.summarize(groups[$0] ?? [], label: $0) }
        )
    }

    private static func scorePiecewise(
        _ hypothesis: Hypothesis,
        pairs: [(x: Double, y: Double)],
        knot: Hypothesis.Knot
    ) -> HypothesisResult {
        let clipped = Stats.winsorize(pairs)
        let split: Double? = {
            switch knot {
            case .median: return Stats.median(clipped.map(\.x))
            case .fixed(let value): return value
            }
        }()
        guard clipped.count >= hypothesis.minimumSample, let split,
              let hinge = Stats.hingeRegress(clipped, knot: split)
        else {
            return insufficient(hypothesis, have: clipped.count, points: clipped)
        }

        return HypothesisResult(
            hypothesis: hypothesis,
            verdict: verdict(
                p: min(1, 2 * min(hinge.pBelow, hinge.pAbove)),
                magnitude: hinge.rSquared.squareRoot(),
                threshold: 0.2
            ),
            correlation: nil,
            difference: nil,
            twoFactor: nil,
            points: clipped,
            categoryPoints: [],
            resultText: hingeText(hinge, hypothesis),
            hinge: hinge
        )
    }

    /// Both slopes in the two-factor style, in natural units.
    static func hingeText(_ hinge: Stats.HingeRegression, _ hypothesis: Hypothesis) -> String {
        let knot = String(format: "%.1f h", hinge.knot)
        let per = hypothesis.perX
        return "Each extra hour below \(knot): "
            + HypothesisResult.betaPhrase(hinge.betaBelow, ci: hinge.ciBelow, p: hinge.pBelow, yUnit: hypothesis.yUnit, per: per)
            + ". Each extra hour above \(knot): "
            + HypothesisResult.betaPhrase(hinge.betaAbove, ci: hinge.ciAbove, p: hinge.pAbove, yUnit: hypothesis.yUnit, per: per)
            + String(format: ". R²=%.2f · n=%d · clipped ±3σ.", hinge.rSquared, hinge.n)
    }

    private static func scoreCorrelation(
        _ hypothesis: Hypothesis,
        pairs: [(x: Double, y: Double)],
        method: Stats.Method
    ) -> HypothesisResult {
        let clipped = Stats.winsorize(pairs)
        guard clipped.count >= hypothesis.minimumSample,
              let correlation = Stats.correlate(clipped, method: method)
        else {
            return insufficient(hypothesis, have: clipped.count, points: clipped)
        }

        let regression = Stats.regress(clipped)
        return HypothesisResult(
            hypothesis: hypothesis,
            verdict: verdict(p: correlation.p, magnitude: abs(correlation.r), threshold: 0.2),
            correlation: correlation,
            difference: nil,
            twoFactor: nil,
            points: clipped,
            categoryPoints: [],
            resultText: regression.map { slopePhrase($0, hypothesis) + "." },
            regression: regression
        )
    }

    /// The one-predictor slope, scaled to `xStep`.
    private static func slopePhrase(_ regression: Stats.Regression, _ hypothesis: Hypothesis) -> String {
        let step = hypothesis.xStep
        let ci = regression.confidenceInterval(coefficient: 1)
        return HypothesisResult.betaPhrase(
            regression.slope * step,
            ci: (ci.low * step, ci.high * step),
            p: regression.slopeP,
            yUnit: hypothesis.yUnit,
            per: hypothesis.perX
        )
    }

    /// Three-way call rather than a bare significance test.
    ///
    /// `.suggestive` exists because with forty days a real moderate effect
    /// routinely lands at p ≈ 0.1, and calling that "no effect" is as misleading
    /// as calling it proven. The magnitude floor stops a large sample from
    /// promoting a trivial r of 0.05 into a finding just because p crossed 0.05.
    private static func verdict(p: Double, magnitude: Double, threshold: Double) -> HypothesisResult.Verdict {
        if p < 0.05 && magnitude >= threshold { return .supported }
        if p < 0.2 && magnitude >= threshold { return .suggestive }
        return .noEffect
    }
}

private extension String {
    var lowercasedFirst: String {
        guard let first else { return self }
        return first.lowercased() + dropFirst()
    }
}
