import Foundation

/// A signal over time, ready to plot.
///
/// Built as a **dense** series — one point per calendar day in the range, with
/// `value == nil` where nothing was logged — rather than as a list of the days
/// that happen to have data. A sparse series drawn as a line silently connects
/// across a week's gap and reads as continuous measurement, which is a lie the
/// chart tells for free. Dense plus nil is what lets the chart break the line.
struct TrendSeries: Identifiable {
    let id: String
    let title: String
    let unit: String

    struct Point: Identifiable {
        let id: String
        let date: Date
        let dayKey: String
        let value: Double?
        /// Centred rolling mean, for the trend overlay.
        let smoothed: Double?
    }

    let points: [Point]
    /// Where the axis should start; a sleep chart that starts at zero wastes
    /// three quarters of its height on hours nobody sleeps.
    let suggestedRange: ClosedRange<Double>?

    var present: [Point] { points.filter { $0.value != nil } }
    var count: Int { present.count }
    var mean: Double? { Stats.mean(present.compactMap(\.value)) }
    /// Mean, SD, SE and 95% CI over every logged day — for error bars and histograms.
    var summary: Stats.Summary? { Stats.summarize(present.compactMap(\.value), label: title) }
    var latest: Point? { present.last }

    /// Mean of the most recent `days` against everything before it.
    ///
    /// The one comparison worth making automatically on a personal log: "is this
    /// different from how it has been". Nil until both sides have enough in them
    /// to be worth comparing.
    func recentShift(days: Int = 14) -> (recent: Double, earlier: Double)? {
        let values = present.compactMap(\.value)
        guard values.count >= days + 7 else { return nil }
        let recent = Array(values.suffix(days))
        let earlier = Array(values.dropLast(days))
        guard let a = Stats.mean(recent), let b = Stats.mean(earlier) else { return nil }
        return (a, b)
    }
}

/// Builds the plottable series from a feature table.
enum TrendEngine {

    /// Which series to offer, and how to read each one out of a day.
    ///
    /// A table rather than a function per chart, for the same reason
    /// `Hypothesis.all` is a table: adding "screen time over time" should be four
    /// lines here, not a new view.
    struct Definition {
        let id: String
        let title: String
        let unit: String
        let value: (DayFeatures) -> Double?
        let range: ClosedRange<Double>?
        /// Smoothing window in days. 1 disables the overlay.
        var smoothing: Int = 7
    }

    static let definitions: [Definition] = [
        Definition(
            id: "sleepHours",
            title: "Sleep",
            unit: "hours",
            value: { $0.sleepHours },
            // Anchored rather than data-fitted: a fixed axis is what makes two
            // months comparable at a glance, and 3–11 covers any real night.
            range: 3...11,
            // A rolling mean through nightly sleep looks like a story the
            // nights do not actually tell.
            smoothing: 1
        ),
        Definition(
            id: "bedtime",
            title: "Bedtime",
            unit: "hour",
            value: { $0.bedTimeHour },
            range: 20...30
        ),
        Definition(
            id: "mood",
            title: "Mood",
            unit: "mood",
            value: { $0.moodMean },
            range: 1...5
        ),
        Definition(
            id: "fatigue",
            title: "Fatigue",
            unit: "of awake time",
            value: { $0.fatiguePercentAwake },
            range: 0...100
        ),
        Definition(
            id: "steps",
            title: "Steps",
            unit: "steps",
            value: { $0.steps },
            range: nil
        ),
        Definition(
            id: "screenTime",
            title: "Screen time",
            unit: "minutes",
            value: { $0.screenTimeMinutes },
            range: nil
        ),
        Definition(
            id: "caffeine",
            title: "Caffeine",
            unit: "mg",
            value: { $0.caffeineCount > 0 ? $0.caffeineDose : nil },
            range: nil
        ),
        Definition(
            id: "sunlight",
            title: "Sunlight",
            unit: "hours",
            value: { $0.sunlightHours },
            range: 0...16
        ),
        Definition(
            id: "sleepVariability",
            title: "EWMA-dev sleep length",
            unit: "hours",
            value: { $0.sleepHoursEWMADev },
            range: 0...3
        ),
        Definition(
            id: "mealTiming",
            title: "Meals off usual time",
            unit: "hours",
            value: { $0.mealTimingDeviationHours },
            range: 0...4
        ),
        Definition(
            id: "mealGap",
            title: "Longest meal gap",
            unit: "hours",
            value: { $0.longestMealGapHours },
            range: 0...14
        ),
    ]

    /// Build one series, densified across every day the log covers.
    static func series(_ definition: Definition, from rows: [DayFeatures]) -> TrendSeries {
        let byKey = Dictionary(uniqueKeysWithValues: rows.map { ($0.dayKey, $0) })
        let keys = denseKeys(rows)

        let rawValues: [Double?] = keys.map { key in
            byKey[key].flatMap(definition.value)
        }
        let smoothed = Stats.rollingMean(rawValues, window: definition.smoothing)

        let points = keys.enumerated().map { index, key in
            TrendSeries.Point(
                id: key,
                // Parsed in UTC on purpose: these are axis positions for calendar
                // dates, and re-deriving each day's real zone would make the
                // x-axis spacing jump by an hour around a flight.
                date: DayKey.date(from: key, zone: TimeZone(secondsFromGMT: 0)!) ?? .now,
                dayKey: key,
                value: rawValues[index],
                smoothed: definition.smoothing > 1 ? smoothed[index] : nil
            )
        }

        return TrendSeries(
            id: definition.id,
            title: definition.title,
            unit: definition.unit,
            points: points,
            suggestedRange: definition.range
        )
    }

    static func all(from rows: [DayFeatures]) -> [TrendSeries] {
        definitions.map { series($0, from: rows) }
    }

    /// Every day key from the first logged day to the last, gaps included.
    private static func denseKeys(_ rows: [DayFeatures]) -> [String] {
        guard let first = rows.map(\.dayKey).min(), let last = rows.map(\.dayKey).max()
        else { return [] }
        guard let span = DayKey.daysBetween(first, last), span >= 0 else { return [first] }
        // A long-dormant log should not build a ten-thousand-point array; a year
        // is more than any of these charts can usefully render anyway.
        let limit = min(span, 400)
        return (0...limit).compactMap { DayKey.offset(first, by: $0) }
    }

    // MARK: - Weekday profile

    /// Mean by day of week, for "are my weekends different" at a glance, with
    /// the spread kept for error bars. Summary labels are short weekday names.
    ///
    /// Weekday effects are the largest structure in most personal logs, and one
    /// that will confound every other comparison here until it is visible.
    static func weekdaySummaries(
        _ rows: [DayFeatures], value: (DayFeatures) -> Double?
    ) -> [(weekday: Int, summary: Stats.Summary)] {
        let symbols = Calendar(identifier: .gregorian).shortWeekdaySymbols
        return (1...7).compactMap { weekday in
            let values = rows.filter { $0.dayOfWeek == weekday }.compactMap(value)
            guard values.count >= 2, let summary = Stats.summarize(values, label: symbols[weekday - 1])
            else { return nil }
            return (weekday, summary)
        }
    }
}
