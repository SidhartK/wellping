import Foundation

/// One day, flattened into numbers.
///
/// **This is the contract between logging and analysis.** Phase 2 engines
/// consume `[DayFeatures]` and nothing else — no SwiftData, no SwiftUI, no
/// `LogEvent`. That is what makes them pure functions, testable without a
/// simulator, and portable to a notebook via the JSON export.
struct DayFeatures: Equatable {

    let date: Date
    let dayKey: String
    let dayOfWeek: Int
    let isWeekend: Bool

    // MARK: Outcomes

    var moodEvening: Double?
    var moodMorning: Double?
    /// Average valence across every mood moment logged that day — the headline
    /// mood outcome now that mood can be logged any number of times a day.
    var moodMean: Double?
    var moodCount: Int = 0
    /// Average of mood moments logged before 15:00 local.
    var moodBefore3pm: Double?

    /// **The primary outcome.** The user is asymptomatic for their allergens, so
    /// exposure surfaces as fatigue rather than acute symptoms.
    var fatigueByPart: [DayPart: Double] = [:]
    var fatigueLoad: Double = 0
    /// Hours marked tired, plus dizziness bouts and nap time as hour-equivalents.
    /// Hypotheses about fatigue should prefer this over raw `fatigueLoad`.
    var fatigueEquivalentLoad: Double = 0
    /// Dizziness contribution alone (folded into `fatigueEquivalentLoad` in pass 2).
    var fatigueSymptomHours: Double = 0
    /// Hours awake: this morning's wake to tonight's bedtime (which is filed on
    /// the next day's row). Falls back to personal typical bed/wake times.
    var awakeHours: Double?
    /// True when `awakeHours` used a typical bed or wake time rather than both real ones.
    var awakeHoursEstimated = false
    /// **The fatigue outcome.** `fatigueEquivalentLoad` as a percentage of
    /// `awakeHours`, 0–100. Nil when fatigue was not observed that day.
    var fatiguePercentAwake: Double?

    /// Hours tired **or** napping, with overlaps counted once: |tired ∪ nap|.
    ///
    /// The quantity the fatigue model predicts. Dizziness is deliberately left
    /// out (it carries no duration), and sleep is left out so it can stay a
    /// predictor. Nil unless the fatigue card was answered — naps alone cannot
    /// tell "not tired" from "didn't log".
    var fatiguedHours: Double?

    /// **The headline fatigue outcome.** Share of awake time spent alert:
    /// 100 × (1 − fatiguedHours ÷ awakeHours), clamped to 0–100.
    var alertPercent: Double? {
        guard let fatigued = fatiguedHours, let awake = awakeHours, awake > 0 else { return nil }
        return min(100, max(0, 100 * (1 - fatigued / awake)))
    }

    /// Keyed by day-part, not summed: a symptom at 7am is evidence about
    /// *yesterday's* dinner, the same symptom at 8pm about today's lunch.
    /// Collapsing them would make the lag machinery unable to tell the two
    /// hypotheses apart.
    var symptomsByType: [String: [DayPart: Double]] = [:]
    var symptomLoad: Double = 0
    /// Headache severity sum — kept separate from fatigue equivalent.
    var headacheLoad: Double = 0

    // MARK: Predictors

    var sleepHours: Double?          // the night that ENDED on this date
    /// Bedtime as an hour-of-day on a 0–24 scale extended past midnight
    /// (00:30 becomes 24.5), so "later than 23:00" compares numerically.
    var bedTimeHour: Double?
    /// Wake time as hour-of-day (0–24), from the sleep span that ended this morning.
    var wakeTimeHour: Double?
    /// EWMA deviation of this morning's wake time from recent wake times, hours
    /// (see `Stats.ewmaDeviation`; lower = more consistent).
    var wakeTimeEWMADev: Double?
    /// EWMA deviation of last night's sleep length from recent nights, hours.
    var sleepHoursEWMADev: Double?
    /// EWMA deviation of last night's bedtime (extended hour) from recent bedtimes, hours.
    var bedTimeEWMADev: Double?
    /// sleepHours − personal median (signed). Under- and over-sleeping need
    /// separate slopes — absolute distance would force them equal.
    var sleepDevFromMedian: Double?

    var caffeineDose: Double = 0     // estimated mg — see `CaffeineDrink`
    var caffeineCount: Int = 0
    var lastCaffeineHourOfDay: Double?      // always available when any drink logged
    var caffeineToSleepGapHours: Double?    // nil when sleep is unlogged
    /// mg sipped in the first two hours after waking. Nil until that night's
    /// wake time is known (and caffeine was answered). Zero is a real "none".
    var morningCaffeineMg: Double?
    /// Sum of caffeine mg over the previous three calendar days (not today).
    var recentCaffeineMg: Double?
    /// EWMA of daily caffeine dose, α = 0.4 (answered / explicitly-none days only).
    var caffeineEWMA: Double?
    /// None / Light / Medium / Heavy — from EWMA terciles of non-zero days.
    var caffeineEWMABucket: String?
    /// mg with drink start at or after 17:00 local.
    var eveningCaffeineMg: Double?
    /// EWMA of sleep debt (target 8h − hours slept), α = 0.4.
    /// Positive = hours short of 8h; negative = extra sleep beyond 8h.
    var sleepDebtEWMA: Double?

    /// Tired hours overlapping the first five hours after waking.
    var fatigueHoursAfterWake: Double?
    /// Tired share of the first five waking hours, 0–100.
    var fatiguePercentAfterWake: Double? {
        fatigueHoursAfterWake.map { min(100, $0 / 5 * 100) }
    }

    /// Tired hours overlapping noon–15:00 (late-lunch hypothesis).
    var fatigueNoonTo3Hours: Double?
    /// Tired share of noon–15:00, 0–100.
    var fatiguePercentNoonTo3: Double? {
        fatigueNoonTo3Hours.map { min(100, $0 / 3 * 100) }
    }

    var ironTaken: Bool?
    var vitaminDTaken: Bool?
    /// Iron and vitamin D correct deficiency over *weeks*, so the daily boolean
    /// barely predicts today. Adherence over a window is the feature that
    /// matters — and it is a confounder the restaurant analysis must control for.
    var ironAdherence14d: Double?
    var vitaminDAdherence14d: Double?
    /// Fraction of the last 7 answered days with iron or vitamin D taken.
    var supplementFrequency7d: Double?

    var steps: Double?
    var exerciseMinutes: Double = 0
    var climbingMinutes: Double = 0
    var gymMinutes: Double = 0
    var yogaMinutes: Double = 0
    /// Whether yesterday had any exercise minutes (nil when yesterday is missing).
    var exercisedYesterday: Bool?

    var napMinutes: Double = 0
    var napCount: Int = 0

    /// Minutes of phone use. Hand-entered — see `ScreenTimeSource`.
    var screenTimeMinutes: Double?
    /// Median-split 2×2 cell, e.g. "Low steps / High screen".
    var screenStepsCell: String?

    // MARK: Travel and the body clock

    /// Hours spent in the air on this day.
    var travelHours: Double = 0
    /// Net wall-clock jump from flights landing on this day. Positive is east.
    var zoneShiftHours: Double = 0
    /// How far the circadian clock is from local time, unsigned.
    ///
    /// Zero on a settled day, so it is safe to use as a covariate on every row
    /// rather than only on travel days.
    var jetLagHours: Double = 0
    /// Signed version: negative means the body is behind the clock (flew east).
    var jetLagSigned: Double = 0

    // MARK: Weather

    /// **The headline weather predictor.** Daylight hours that were neither
    /// rainy nor cloudy, from hourly conditions (see `WeatherDetails.HourlyWeather.isSunny`).
    var sunlightHours: Double?
    /// Per clock hour (24 entries), the sunny-daylight share of that hour.
    /// Nil on days stored before hourly weather existed.
    var sunlightByHour: [Double]?
    /// True when `sunlightHours` fell back to Open-Meteo's daily sunshine duration.
    var sunlightIsEstimated = false
    /// Sunlight as a share of daylight, 0–1 — comparable across seasons.
    var sunlightFraction: Double?
    /// Sunlight hours that fell while awake (wake → bedtime).
    var awakeSunlightHours: Double?
    var sunshineHours: Double?
    /// Civil daylight length from weather, hours.
    var daylightHours: Double?
    var cloudCoverPercent: Double?
    var tempMaxC: Double?
    var tempMinC: Double?
    var precipitationMM: Double?
    /// Coarse bucket: "clear", "cloudy", "rain", "snow", "fog".
    var weatherCondition: String?

    var mealCount: Int = 0
    /// Sample SD of meal clock hours (≥2 meals).
    var mealTimeSpreadHours: Double?
    /// Clock hours of every meal, ascending. Past-midnight meals read as 24+.
    var mealHours: [Double] = []
    /// Earliest meal of the day, clock hour. Nil when no meal was logged.
    var firstMealHour: Double? { mealHours.first }
    /// First meal in each slot's window (see `MealTiming.slot(forHour:)`).
    var mealSlotHours: [MealSlot: Double] = [:]
    /// Mean |slot hour − personal average for that slot| across the day's
    /// breakfast/lunch/dinner. Needs two slots, so one meal cannot look "regular".
    var mealTimingDeviationHours: Double?
    /// Longest gap between consecutive meals (≥2 meals).
    var longestMealGapHours: Double?
    /// Earliest meal hour in [11, 17) — proxy for lunch timing. Nil if none.
    var lunchHour: Double?
    /// True when no meal landed in the ~11–15 lunch window.
    var missedLunchByAfternoon: Bool?
    var mealsByLocation: [LocationMode: Int] = [:]
    var places: [PlaceRef] = []
    var suspectFlags: Int = 0

    // MARK: Bookkeeping

    /// Per-signal answer state. Engines filter on the signal they care about
    /// rather than on a whole-day average — most thin days are thin in only one
    /// or two signals, so this preserves usable sample size.
    var answered: [EventKind: AnswerState] = [:]

    /// How much of the evening check-in was actually answered, 0–1.
    ///
    /// Counts **core** signals only, matching `CheckInDraft.completeness`. Naps
    /// and flights are not daily questions, and a day with neither is a complete
    /// day; including them would turn this into "how many cards did you scroll
    /// past" and would drop every historical row's score the moment a new
    /// optional card is added.
    var completeness: Double {
        let kinds = CheckInDraft.coreKinds(for: .evening)
        guard !kinds.isEmpty else { return 0 }
        let total = kinds.reduce(0.0) { $0 + (answered[$1] ?? .skipped).completenessWeight }
        return total / Double(kinds.count)
    }

    /// Meals whose location is actually known.
    ///
    /// Unknown-location meals are excluded from the restaurant comparison
    /// rather than defaulted into "home" — silently bucketing unknown as home
    /// biases the comparison in exactly the direction that hides an effect.
    var mealsWithKnownLocation: Int {
        mealsByLocation.values.reduce(0, +)
    }

    var ateOutOrTakeout: Int {
        (mealsByLocation[.out] ?? 0) + (mealsByLocation[.takeout] ?? 0)
    }

    init(date: Date, dayKey: String) {
        self.date = date
        self.dayKey = dayKey
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "en_US_POSIX")
        let weekday = cal.component(.weekday, from: date)
        self.dayOfWeek = weekday
        self.isWeekend = weekday == 1 || weekday == 7
    }
}

/// Contributes one signal's fields to a day's feature row.
///
/// **Pass-1 rule: a contributor writes only its own fields and must never read
/// a field another contributor wrote.** Contributors are order-independent.
/// Anything cross-signal belongs in `DerivedFeatures` (pass 2) — the
/// silent-ordering-bug version of this is very hard to debug later.
protocol FeatureContributor {
    static var kind: EventKind { get }
    static func contribute(_ events: [EventSnapshot], into features: inout DayFeatures, zones: ZoneTimeline)
}
