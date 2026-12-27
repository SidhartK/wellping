import SwiftUI
import SwiftData
import Charts

/// What the log has to say.
///
/// Two sections, in order of how often you would want them: **trends** (what
/// has been happening) and **questions** (the hypotheses, answered or waiting).
///
/// The screen is built to be honest before it is impressive. Every claim carries
/// its sample size, unanswerable questions are shown as unanswerable rather than
/// hidden, and the caveat about correlation is stated once at the top rather than
/// buried. A personal-analytics screen that overstates its confidence is worse
/// than no screen at all, because it gets acted on.
struct InsightsView: View {
    @Environment(\.palette) private var palette

    @Query(sort: \LogEvent.startAt) private var allEvents: [LogEvent]

    @State private var selectedSeriesID = "sleepHours"
    @State private var expandedHypothesis: String?
    @State private var showsNoPattern = false

    private let settings = AppSettings.shared

    private var snapshots: [EventSnapshot] { allEvents.map(\.snapshot) }

    private var features: [DayFeatures] {
        FeatureBuilder.build(from: snapshots, homeZone: settings.homeZone)
    }

    private var suspects: [RestaurantSuspicionEngine.Suspect] {
        RestaurantSuspicionEngine.run(snapshots)
    }

    private var slumpSuspects: [RestaurantFatigueEngine.Suspect] {
        RestaurantFatigueEngine.run(snapshots, zones: settings.zoneTimeline)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                SkyBackground(asset: "bg_dream")

                ScrollViewReader { proxy in
                    ScrollView {
                        let rows = features
                        VStack(alignment: .leading, spacing: 18) {
                            Text("insights")
                                .font(WPFont.screenTitle)
                                .frosted(.dusk)
                                .frame(maxWidth: .infinity, alignment: .center)

                            if rows.count < 5 {
                                earlyDaysCard(rows)
                                suspiciousSection
                                slumpSection
                            } else {
                                trendsSection(rows)
                                fatigueSection(rows)
                                moodDriversSection(rows)
                                suspiciousSection
                                slumpSection
                                questionsSection(rows)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 32)
                        .topBarInset()
                    }
                    #if DEBUG
                    .onAppear {
                        let a = ProcessInfo.processInfo.arguments
                        if let i = a.firstIndex(of: "-expandHypothesis"), i + 1 < a.count {
                            expandedHypothesis = a[i + 1]
                            showsNoPattern = true
                        }
                        if let i = a.firstIndex(of: "-scrollTo"), i + 1 < a.count {
                            let target = a[i + 1]
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                                proxy.scrollTo(target, anchor: .top)
                            }
                        }
                    }
                    #endif
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    // MARK: Early days

    private func earlyDaysCard(_ rows: [DayFeatures]) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                SlimeMascot(size: 90)
                    .frame(maxWidth: .infinity, alignment: .center)
                Text("\(rows.count) \(rows.count == 1 ? "day" : "days") logged")
                    .font(WPFont.bodyBold)
                    .foregroundStyle(palette.ink)
                Text("Charts appear at five days. The first real answers need around three weeks, and the ones comparing groups — sunny against grey, eating out against eating in — need about six.")
                    .font(WPFont.caption)
                    .foregroundStyle(palette.inkSoft)
            }
        }
    }

    // MARK: Trends

    private func trendsSection(_ rows: [DayFeatures]) -> some View {
        let series = TrendEngine.all(from: rows).filter { $0.count >= 3 }
        let selected = series.first { $0.id == selectedSeriesID } ?? series.first

        return VStack(alignment: .leading, spacing: 10) {
            sectionHeader("over time")

            if series.isEmpty {
                GlassCard {
                    Text("Nothing has been logged often enough to draw yet.")
                        .font(WPFont.caption)
                        .foregroundStyle(palette.inkSoft)
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(series) { item in
                            Button {
                                selectedSeriesID = item.id
                            } label: {
                                Text(item.title)
                                    .font(WPFont.caption)
                                    .foregroundStyle(
                                        item.id == selected?.id
                                            ? palette.foreground(on: palette.water)
                                            : palette.ink
                                    )
                                    .padding(.horizontal, 12)
                                    .frame(height: 30)
                                    .background {
                                        Capsule().fill(
                                            item.id == selected?.id
                                                ? palette.water
                                                : palette.foam.opacity(0.75)
                                        )
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 2)
                }

                if let selected {
                    GlassCard {
                        TrendChartCard(series: selected)
                    }
                }

                GlassCard {
                    SleepDetailCard(rows: rows)
                }

                if rows.filter({ $0.sunlightByHour != nil }).count >= 5 {
                    GlassCard {
                        SunlightProfileCard(rows: rows)
                    }
                    .id("sunlight")
                }
            }
        }
    }

    // MARK: Fatigue

    @ViewBuilder
    private func fatigueSection(_ rows: [DayFeatures]) -> some View {
        if let summary = FatigueSummary.compute(rows), summary.observedDays >= 3 {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader("fatigue")
                GlassCard {
                    FatigueSummaryCard(summary: summary)
                }

                switch FatigueOnsetEngine.run(rows) {
                case .ready(let result):
                    Text("What goes with a tired day (\(TiredDay.label) or more tired or napping), all five habits weighed together.")
                        .font(WPFont.caption)
                        .frosted(.dusk)
                    GlassCard {
                        FatigueOnsetCard(result: result)
                    }
                case .insufficient(let have, let tired, let untired):
                    GlassCard {
                        Text(onsetWaitingText(have: have, tired: tired, untired: untired))
                            .font(WPFont.caption)
                            .foregroundStyle(palette.inkSoft)
                    }
                }
            }
            .id("fatigue")
        }
    }

    /// Names what is actually missing: "N more days" misleads when the
    /// shortfall is one kind of day, which only arrives at its own pace.
    private func onsetWaitingText(have: Int, tired: Int, untired: Int) -> String {
        let need = FatigueOnsetEngine.minimumPerOutcome
        let line = TiredDay.label
        func days(_ n: Int) -> String { n == 1 ? "1 more day" : "\(n) more days" }
        var missing: [String] = []
        if have < FatigueOnsetEngine.minimumSample {
            missing.append(days(FatigueOnsetEngine.minimumSample - have) + " with sleep and habits logged")
        }
        if tired < need { missing.append(days(need - tired) + " of \(line) or more") }
        if untired < need { missing.append(days(need - untired) + " under \(line)") }
        let sofar = "\(have) so far: \(tired) tired days, \(untired) under \(line)"
        guard !missing.isEmpty else {
            return "What goes with a tired day isn't ready yet (\(sofar))."
        }
        return "What goes with a tired day appears after " + missing.joined(separator: " and ") + " (\(sofar))."
    }

    // MARK: Questions

    private func questionsSection(_ rows: [DayFeatures]) -> some View {
        let results = HypothesisEngine.run(rows)
            .filter(isVisibleHypothesis)
        // Answered first, waiting last. Within the answered group the order is
        // the declaration order, which is roughly "most asked for" — sorting by
        // effect size would put whatever is currently noisiest at the top and
        // make the screen look different every day.
        let ranked = results.sorted { a, b in
            rank(a.verdict) < rank(b.verdict)
        }
        let active = ranked.filter { !isNoEffect($0.verdict) }
        let noPattern = ranked.filter { isNoEffect($0.verdict) }

        return Group {
            if !ranked.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader("questions")

                    Text("These are correlations from your own log, not experiments. They can tell you what goes together; they cannot tell you which one caused the other.")
                        .font(WPFont.caption)
                        .frosted(.dusk)

                    ForEach(active) { result in
                        hypothesisCard(result)
                    }

                    if !noPattern.isEmpty {
                        DisclosureGroup("No clear pattern (\(noPattern.count))", isExpanded: $showsNoPattern) {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(noPattern) { result in
                                    hypothesisCard(result)
                                }
                            }
                            .padding(.top, 6)
                        }
                        .font(WPFont.body)
                        .foregroundStyle(palette.inkSoft)
                        .tint(palette.inkSoft)
                    }
                }
            }
        }
    }

    private func hypothesisCard(_ result: HypothesisResult) -> some View {
        GlassCard {
            HypothesisRow(
                result: result,
                isExpanded: expandedHypothesis == result.id
            ) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    expandedHypothesis = expandedHypothesis == result.id ? nil : result.id
                }
            }
        }
        .id(result.id)
    }

    private func isNoEffect(_ verdict: HypothesisResult.Verdict) -> Bool {
        if case .noEffect = verdict { return true }
        return false
    }

    /// Hide far-off hypotheses. Show once answerable, or when only one more
    /// usable day is needed ("One more day… and this can be answered").
    private func isVisibleHypothesis(_ result: HypothesisResult) -> Bool {
        switch result.verdict {
        case .supported, .suggestive, .noEffect:
            return true
        case .insufficient(let have, let need):
            return need - have <= 1
        }
    }

    private func rank(_ verdict: HypothesisResult.Verdict) -> Int {
        switch verdict {
        case .supported:     return 0
        case .suggestive:    return 1
        case .noEffect:      return 2
        case .insufficient:  return 3
        }
    }

    // MARK: Mood drivers

    @ViewBuilder
    private func moodDriversSection(_ rows: [DayFeatures]) -> some View {
        if let ranking = MoodDriverEngine.run(rows) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader("what moves mood")

                Text("A ranking of which logged habits best predict your day-to-day mood, from your own data. It appears automatically once you have enough mood days. Correlation still isn’t causation.")
                    .font(WPFont.caption)
                    .frosted(.dusk)

                GlassCard {
                    MoodDriversCard(ranking: ranking)
                }
            }
            .id("drivers")
        } else {
            let remaining = MoodDriverEngine.daysUntilReady(rows)
            // Only tease the section when you’re getting close, so early days stay quiet.
            if remaining > 0, remaining <= 20 {
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader("what moves mood")
                    GlassCard {
                        Text("Mood-driver ranking unlocks after \(MoodDriverEngine.minimumSample) days with a mood log. About \(remaining) more to go.")
                            .font(WPFont.body)
                            .foregroundStyle(palette.inkSoft)
                    }
                }
            }
        }
    }

    // MARK: Suspicious restaurants

    @ViewBuilder
    private var suspiciousSection: some View {
        let list = suspects
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader("suspicious restaurants")

                Text("Places you ate in the hours before a stomachache, at least twice. Celiac reactions usually start within an hour or two of gluten — often inside 24 hours. The window is a bit wider to allow for messy meal and symptom times.")
                    .font(WPFont.caption)
                    .frosted(.dusk)

                GlassCard {
                    SuspiciousRestaurantsCard(suspects: list)
                }
            }
        }
    }

    @ViewBuilder
    private var slumpSection: some View {
        let list = slumpSuspects
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader("next-day slump")

                Text("Places followed by significantly more hours tired, napping or asleep between 9am and 9pm the next day than on every other logged day. One-sided Welch t-test, Benjamini–Hochberg corrected across every place with at least \(RestaurantFatigueEngine.minimumVisits) visits (5% false discovery rate).")
                    .font(WPFont.caption)
                    .frosted(.dusk)

                GlassCard {
                    SlumpRestaurantsCard(suspects: list)
                }
            }
            .id("slump")
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(WPFont.cardTitle)
            .frosted(.dusk)
    }
}

// MARK: - Trend chart

/// One signal over time: raw points only.
///
/// No rolling-mean, average or “best fit” overlay — those invent a smooth
/// story that isn’t in the data and read as regression lines.
private struct TrendChartCard: View {
    @Environment(\.palette) private var palette
    let series: TrendSeries

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(series.title)
                    .font(WPFont.bodyBold)
                    .foregroundStyle(palette.ink)
                Spacer()
                Text("\(series.count) days")
                    .font(WPFont.caption)
                    .foregroundStyle(palette.inkSoft)
            }

            Chart {
                ForEach(series.present) { point in
                    PointMark(
                        x: .value("Day", point.date),
                        y: .value(series.title, point.value ?? 0)
                    )
                    .foregroundStyle(palette.water.opacity(0.55))
                    .symbolSize(22)
                }
            }
            .chartYScale(domain: yDomain)
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                        .foregroundStyle(palette.inkSoft.opacity(0.35))
                    AxisValueLabel {
                        if let raw = value.as(Double.self) {
                            Text(axisLabel(raw))
                                .font(.system(size: 9, design: .monospaced))
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                        .foregroundStyle(palette.inkSoft.opacity(0.35))
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                        .font(.system(size: 9, design: .monospaced))
                }
            }
            .frame(height: 160)

            summaryLine
            ChartNote("Dots are days.")
        }
    }

    /// Prefer the definition's fixed range, but never clip real data out of
    /// view. Every series is a count, duration, clock time or 1–5 score, so the
    /// axis never dips below zero.
    private var yDomain: ClosedRange<Double> {
        let values = series.present.compactMap(\.value)
        guard let low = values.min(), let high = values.max() else { return 0...1 }
        if let suggested = series.suggestedRange {
            return min(low, suggested.lowerBound)...max(high, suggested.upperBound)
        }
        let padding = max(1, (high - low) * 0.15)
        return max(0, low - padding)...(high + padding)
    }

    private func axisLabel(_ value: Double) -> String {
        switch series.id {
        case "bedtime":
            // Stored on an extended scale so 00:30 sorts after 23:00; wrap it
            // back to a clock for display.
            let hour = Int(value) % 24
            let display = hour % 12 == 0 ? 12 : hour % 12
            return "\(display)\(hour < 12 ? "a" : "p")"
        case "steps":
            return value >= 1000 ? "\(Int(value / 1000))k" : "\(Int(value))"
        case "screenTime":
            return "\(Int(value / 60))h"
        case "fatigue":
            return "\(Int(value))%"
        default:
            return value == value.rounded() ? "\(Int(value))" : String(format: "%.1f", value)
        }
    }

    @ViewBuilder
    private var summaryLine: some View {
        if let mean = series.mean {
            let shift = series.recentShift()
            Text(summaryText(mean: mean, shift: shift))
                .font(WPFont.caption)
                .foregroundStyle(palette.inkSoft)
        }
    }

    private func summaryText(mean: Double, shift: (recent: Double, earlier: Double)?) -> String {
        var text = "Average \(format(mean)) \(series.unit)."
        if let shift {
            let delta = shift.recent - shift.earlier
            // A tenth of the earlier mean: below that, day-to-day noise in a
            // fortnight will produce a "change" every time you look.
            if abs(delta) > abs(shift.earlier) * 0.1 {
                text += " Last two weeks ran \(format(abs(delta))) \(delta > 0 ? "higher" : "lower") than before."
            } else {
                text += " Steady over the last two weeks."
            }
        }
        return text
    }

    private func format(_ value: Double) -> String {
        switch series.id {
        case "steps":      return Int(value).formatted()
        case "screenTime": return EventFormat.duration(minutes: value)
        case "fatigue":    return "\(Int(value.rounded()))%"
        case "bedtime":
            let hour = Int(value) % 24
            let minute = Int((value - value.rounded(.down)) * 60)
            let display = hour % 12 == 0 ? 12 : hour % 12
            return String(format: "%d:%02d%@", display, minute, hour < 12 ? "am" : "pm")
        default:           return String(format: "%.1f", value)
        }
    }
}

// MARK: - Sleep detail

/// The sleep-specific views a single line chart cannot give: how each night's
/// span sat on the clock, and how the week is shaped.
///
/// The span chart is the one the user asked for by name. It answers "is my
/// schedule drifting", which a duration series structurally cannot — two people
/// can both average seven hours with completely different bedtimes.
private struct SleepDetailCard: View {
    @Environment(\.palette) private var palette
    let rows: [DayFeatures]

    private struct Night: Identifiable {
        let id: String
        let date: Date
        let bedHour: Double
        let wakeHour: Double
    }

    /// The last eight weeks at most: beyond that the bars are sub-pixel.
    private var nights: [Night] {
        rows.suffix(56).compactMap { row in
            guard let bed = row.bedTimeHour, let hours = row.sleepHours else { return nil }
            return Night(id: row.dayKey, date: row.date, bedHour: bed, wakeHour: bed + hours)
        }
    }

    private var weekdayProfile: [(weekday: Int, summary: Stats.Summary)] {
        TrendEngine.weekdaySummaries(rows) { $0.sleepHours }
    }

    private var weekdayDomain: ClosedRange<Double> {
        0...max(10, weekdayProfile.map(\.summary.mean).max() ?? 10)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if nights.count >= 4 {
                VStack(alignment: .leading, spacing: 6) {
                    Text("when you slept")
                        .font(WPFont.bodyBold)
                        .foregroundStyle(palette.ink)

                    Chart {
                        ForEach(nights) { night in
                            BarMark(
                                x: .value("Night", night.date, unit: .day),
                                yStart: .value("Bed", night.bedHour),
                                yEnd: .value("Wake", night.wakeHour),
                                width: .fixed(4)
                            )
                            .foregroundStyle(palette.sleep)
                            .cornerRadius(2)
                        }
                    }
                    .chartYScale(domain: sleepDomain)
                    .chartYAxis {
                        AxisMarks(position: .leading, values: sleepAxisValues) { value in
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                                .foregroundStyle(palette.inkSoft.opacity(0.35))
                            AxisValueLabel {
                                if let raw = value.as(Double.self) {
                                    Text(clockLabel(raw))
                                        .font(.system(size: 9, design: .monospaced))
                                }
                            }
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                                .foregroundStyle(palette.inkSoft.opacity(0.35))
                            AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                                .font(.system(size: 9, design: .monospaced))
                        }
                    }
                    .frame(height: 150)

                    ChartNote("Each bar is one night, from lights-out to waking.")
                }
            }

            if weekdayProfile.count >= 5 {
                VStack(alignment: .leading, spacing: 6) {
                    Text("by day of the week")
                        .font(WPFont.bodyBold)
                        .foregroundStyle(palette.ink)

                    Chart(weekdayProfile, id: \.weekday) { entry in
                        BarMark(
                            x: .value("Day", entry.summary.label),
                            y: .value("Hours", entry.summary.mean)
                        )
                        .foregroundStyle(palette.sleep.opacity(0.8))
                        .cornerRadius(3)
                    }
                    .chartYScale(domain: weekdayDomain)
                    .chartYAxis {
                        AxisMarks(position: .leading, values: [0, 4, 8]) {
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                                .foregroundStyle(palette.inkSoft.opacity(0.35))
                            AxisValueLabel().font(.system(size: 9, design: .monospaced))
                        }
                    }
                    .chartXAxis {
                        AxisMarks { _ in
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                                .foregroundStyle(palette.inkSoft.opacity(0.35))
                            AxisValueLabel().font(.system(size: 9, design: .monospaced))
                        }
                    }
                    .frame(height: 120)

                    ChartNote("Average sleep per weekday, hours.")
                }
            }
        }
    }

    /// Padded to whole hours around the observed range so the gridlines land on
    /// clock times rather than on 22:37.
    private var sleepDomain: ClosedRange<Double> {
        let beds = nights.map(\.bedHour)
        let wakes = nights.map(\.wakeHour)
        guard let low = beds.min(), let high = wakes.max() else { return 21...32 }
        return low.rounded(.down)...high.rounded(.up)
    }

    private var sleepAxisValues: [Double] {
        let domain = sleepDomain
        return stride(
            from: domain.lowerBound.rounded(.down),
            through: domain.upperBound,
            by: 2
        ).map { $0 }
    }

    private func clockLabel(_ value: Double) -> String {
        ChartFormat.hour(value)
    }
}

// MARK: - Fatigue summary

/// The two-part fatigue outcome in three numbers: how often you were tired at
/// all, how long it lasted when you were, and the alert share of awake time
/// those combine into. See `FatigueSummary`.
private struct FatigueSummaryCard: View {
    @Environment(\.palette) private var palette
    let summary: FatigueSummary

    private struct Stat: Identifiable {
        let id: String
        let value: String
        let caption: String
        let detail: String?
    }

    private var stats: [Stat] {
        var result = [Stat(
            id: "share",
            value: percent(summary.shareTired * 100),
            caption: "days tired",
            detail: summary.shareTiredInterval.map {
                "\(percent($0.low * 100))–\(percent($0.high * 100))"
            }
        )]
        result.append(Stat(
            id: "conditional",
            value: summary.hoursWhenTired.map { EventFormat.duration(hours: $0.mean) } ?? "—",
            caption: "when tired",
            detail: summary.hoursWhenTired?.confidenceInterval.map {
                "\(hours($0.low))–\(hours($0.high)) h"
            }
        ))
        result.append(Stat(
            id: "conditionalNot",
            value: summary.hoursWhenNot.map { EventFormat.duration(hours: $0.mean) } ?? "—",
            caption: "under \(TiredDay.label)",
            detail: summary.hoursWhenNot?.confidenceInterval.map {
                "\(hours($0.low))–\(hours($0.high)) h"
            }
        ))
        result.append(Stat(
            id: "alert",
            value: summary.alertPercent.map(percent) ?? "—",
            caption: "alert · of awake",
            detail: nil
        ))
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ForEach(stats) { stat in
                    VStack(spacing: 3) {
                        Text(stat.value)
                            .font(WPFont.chipNumeral)
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Text(stat.caption)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(palette.inkSoft)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        if let detail = stat.detail {
                            Text(detail)
                                .font(.system(size: 8, design: .monospaced))
                                .foregroundStyle(palette.inkSoft.opacity(0.8))
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(palette.fatigue.opacity(0.14))
                    }
                }
            }

            ChartNote(note)
        }
    }

    private var note: String {
        var text = "A tired day = \(TiredDay.label) or more tired or napping, overlaps counted once. "
        text += "\(summary.tiredDays) of \(summary.observedDays) answered days had more than \(TiredDay.label). "
        text += "Small numbers under each tile are the likely range."
        if let y = summary.meanFatiguedHours, let awake = summary.meanAwakeHours {
            text += " Alert = 1 − average tired (\(hours(y)) h) ÷ average awake (\(hours(awake)) h)"
            text += " over \(summary.pairedDays) days"
            if summary.estimatedAwakeDays > 0 {
                text += ", \(summary.estimatedAwakeDays) using your typical bed or wake time"
            }
            text += "."
        }
        return text
    }

    private func percent(_ value: Double) -> String {
        String(format: "%.0f%%", value)
    }

    private func hours(_ value: Double) -> String {
        String(format: "%.1f", max(0, value))
    }
}

// MARK: - Fatigue onset model

/// Forest plot of odds ratios per SD (comparable across habits), then each
/// effect in its own units. Log x axis so 0.5× and 2× sit equally far from 1.
private struct FatigueOnsetCard: View {
    @Environment(\.palette) private var palette
    let result: FatigueOnsetEngine.Result

    private var domain: ClosedRange<Double> {
        let lows = result.effects.map(\.oddsRatioPerSDCI.low)
        let highs = result.effects.map(\.oddsRatioPerSDCI.high)
        let low = min(0.5, lows.min() ?? 0.5)
        let high = max(2, highs.max() ?? 2)
        let reach = max(1 / low, high)          // symmetric about 1 on the log scale
        return (1 / min(reach, 20))...min(reach, 20)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if result.isEarlyRead {
                Text("Early read — ranges are wide. Firmer at \(FatigueOnsetEngine.confidentSample) days (\(FatigueOnsetEngine.confidentSample - result.n) to go).")
                    .font(WPFont.caption)
                    .foregroundStyle(palette.ink)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(palette.fatigue.opacity(0.18)))
            }

            Text("\(result.n) days · \(result.tiredDays) tired days · \(Int((result.baselineProbability * 100).rounded()))% chance on a typical day")
                .font(WPFont.caption)
                .foregroundStyle(palette.inkSoft)

            Chart(result.effects) { effect in
                RuleMark(
                    xStart: .value("Low", clamp(effect.oddsRatioPerSDCI.low)),
                    xEnd: .value("High", clamp(effect.oddsRatioPerSDCI.high)),
                    y: .value("Habit", effect.label)
                )
                .lineStyle(StrokeStyle(lineWidth: 2))
                .foregroundStyle(color(effect).opacity(0.6))

                PointMark(
                    x: .value("Odds ratio", clamp(effect.oddsRatioPerSD)),
                    y: .value("Habit", effect.label)
                )
                .symbolSize(60)
                .foregroundStyle(color(effect))

                RuleMark(x: .value("No effect", 1))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .foregroundStyle(palette.inkSoft.opacity(0.6))
            }
            .chartXScale(domain: domain, type: .log)
            .chartXAxis {
                AxisMarks(values: [0.25, 0.5, 1, 2, 4].filter { domain.contains($0) }) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                        .foregroundStyle(palette.inkSoft.opacity(0.35))
                    AxisValueLabel {
                        if let raw = value.as(Double.self) {
                            Text(raw < 1 ? String(format: "%.2g×", raw) : String(format: "%.0f×", raw))
                                .font(.system(size: 9, design: .monospaced))
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) {
                    AxisValueLabel().font(.system(size: 10, design: .monospaced))
                }
            }
            .frame(height: CGFloat(result.effects.count) * 30 + 28)

            ChartNote("Biggest effects first. Dot: how the odds of a tired day shift with more of the habit, the others held fixed; line: likely range. Amber = more tired days, blue = fewer, grey = can't tell yet.")

            VStack(alignment: .leading, spacing: 6) {
                ForEach(result.effects) { effect in
                    Text("\(effect.label): odds ×\(ratio(effect.oddsRatio)) \(effect.perStep) (likely \(ratio(effect.oddsRatioCI.low))–\(ratio(effect.oddsRatioCI.high)))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !result.dropped.isEmpty {
                ChartNote("Left out: " + result.dropped.map { "\($0.label) (\($0.reason))" }.joined(separator: "; ") + ".")
            }
        }
    }

    private func color(_ effect: FatigueOnsetEngine.Effect) -> Color {
        if effect.oddsRatioPerSDCI.low > 1 { return palette.caffeine }
        if effect.oddsRatioPerSDCI.high < 1 { return palette.water }
        return palette.inkSoft.opacity(0.7)
    }

    private func clamp(_ value: Double) -> Double {
        min(domain.upperBound, max(domain.lowerBound, value))
    }

    private func ratio(_ value: Double) -> String {
        value >= 10 ? String(format: "%.0f", value) : String(format: "%.2f", value)
    }
}

// MARK: - Sunlight by hour

/// When in the day the sunlight usually falls: the sunny share of each clock
/// hour, averaged over every logged day with hourly weather (whole history,
/// awake or not — this is the weather, not time spent outside).
private struct SunlightProfileCard: View {
    @Environment(\.palette) private var palette
    let rows: [DayFeatures]

    private var days: [[Double]] {
        rows.compactMap(\.sunlightByHour).filter { $0.count == 24 }
    }

    private var profile: [(hour: Int, summary: Stats.Summary)] {
        let days = days
        return (0..<24).compactMap { hour in
            let values = days.map { $0[hour] }
            guard values.contains(where: { $0 > 0 }),
                  let summary = Stats.summarize(values.map { $0 * 100 }, label: "\(hour)")
            else { return nil }
            return (hour, summary)
        }
    }

    var body: some View {
        let profile = profile
        VStack(alignment: .leading, spacing: 6) {
            Text("sunny share of each hour · average of all \(days.count) days")
                .font(WPFont.bodyBold)
                .foregroundStyle(palette.ink)

            Chart(profile, id: \.hour) { entry in
                RectangleMark(
                    xStart: .value("Hour", Double(entry.hour) - 0.35),
                    xEnd: .value("Hour", Double(entry.hour) + 0.35),
                    yStart: .value("Sunny", 0),
                    yEnd: .value("Sunny", entry.summary.mean)
                )
                .foregroundStyle(palette.supplement)
                .cornerRadius(2)
            }
            .chartYScale(domain: 0...100)
            .chartXScale(domain: Double((profile.first?.hour ?? 0) - 1)...Double((profile.last?.hour ?? 23) + 1))
            .chartYAxis {
                AxisMarks(position: .leading, values: [0, 50, 100]) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                        .foregroundStyle(palette.inkSoft.opacity(0.35))
                    AxisValueLabel {
                        if let raw = value.as(Double.self) {
                            Text("\(Int(raw))%").font(.system(size: 9, design: .monospaced))
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: 3)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                        .foregroundStyle(palette.inkSoft.opacity(0.35))
                    AxisValueLabel {
                        if let raw = value.as(Double.self) {
                            Text(ChartFormat.hour(raw)).font(.system(size: 9, design: .monospaced))
                        }
                    }
                }
            }
            .frame(height: 130)

            ChartNote("For each clock hour, the share of it that was sunny daylight (under 50% cloud, no rain), averaged over every logged day with hourly weather — not just today, and not only hours you were awake.")
        }
    }
}

// MARK: - Hypothesis row

private struct HypothesisRow: View {
    @Environment(\.palette) private var palette
    let result: HypothesisResult
    let isExpanded: Bool
    let onTap: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onTap) {
                HStack(alignment: .top, spacing: 10) {
                    badge
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(result.hypothesis.code)
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(palette.inkSoft)
                            Text(result.hypothesis.question)
                                .font(WPFont.bodyBold)
                                .foregroundStyle(palette.ink)
                                .multilineTextAlignment(.leading)
                        }
                        Text(result.headline)
                            .font(WPFont.body)
                            .foregroundStyle(palette.inkSoft)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.inkSoft)
                }
            }
            .buttonStyle(.plain)

            if isExpanded {
                chartContent

                if let text = result.resultText, !result.headline.contains(text) {
                    Text(text)
                        .font(WPFont.caption)
                        .foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let stats = result.statisticLine {
                    Text(stats)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("How this is counted")
                        .font(WPFont.caption)
                        .foregroundStyle(palette.inkSoft)
                    Text(result.hypothesis.howComputed)
                        .font(WPFont.body)
                        .foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private var chartContent: some View {
        switch result.hypothesis.shape {
        case .categorical:
            if result.categoryPoints.count >= 5 {
                CategoryMeanChart(
                    xLabel: result.hypothesis.xLabel,
                    yLabel: result.hypothesis.yLabel,
                    yAxis: result.hypothesis.yAxis,
                    categoryPoints: result.categoryPoints,
                    continuousPoints: result.points,
                    summaries: result.groupSummaries,
                    orderedLabels: {
                        if case .categorical(_, _, let ordered, _) = result.hypothesis.shape {
                            return ordered
                        }
                        return nil
                    }()
                )
            }
        case .split:
            if let difference = result.difference {
                GroupBars(difference: difference, yAxis: result.hypothesis.yAxis, yUnit: result.hypothesis.yUnit)
            }
        case .correlation, .lagged, .laggedPartial:
            if result.points.count >= 5 {
                ScatterChart(result: result)
            }
        case .twoFactor:
            if let fit = result.twoFactor {
                TwoFactorCoeffCard(fit: fit, yUnit: result.hypothesis.yUnit)
            }
        case .piecewise:
            if result.points.count >= 5 {
                ScatterChart(result: result)
            }
        }
    }

    private var badge: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 24, height: 24)
            .background { Circle().fill(tint.opacity(0.18)) }
    }

    private var symbol: String {
        switch result.verdict {
        case .supported:    return "checkmark"
        case .suggestive:   return "questionmark"
        case .noEffect:     return "minus"
        case .insufficient: return "hourglass"
        }
    }

    private var tint: Color {
        switch result.verdict {
        case .supported:    return palette.water
        case .suggestive:   return palette.caffeine
        case .noEffect:     return palette.inkSoft
        case .insufficient: return palette.inkSoft
        }
    }
}

/// Standardised β bars for a two-factor OLS, so steps and screen time share
/// one axis. The natural-unit βs with their CIs are in the result text.
private struct TwoFactorCoeffCard: View {
    @Environment(\.palette) private var palette
    let fit: HypothesisResult.TwoFactorFit
    let yUnit: String

    private struct Row: Identifiable {
        var id: String { label }
        let label: String
        let beta: Double
    }

    private var rows: [Row] {
        [
            Row(label: fit.label1, beta: fit.standardized1),
            Row(label: fit.label2, beta: fit.standardized2),
        ]
    }

    private var maxAbs: Double {
        max(0.35, rows.map { abs($0.beta) }.max() ?? 0.35) * 1.1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Standardised effects (holding the other fixed)")
                .font(WPFont.caption)
                .foregroundStyle(palette.inkSoft)

            Chart(rows) { row in
                BarMark(
                    x: .value("β", row.beta),
                    y: .value("Habit", row.label),
                    height: .fixed(14)
                )
                .foregroundStyle(row.beta >= 0 ? palette.water : palette.caffeine)
                .cornerRadius(3)

                RuleMark(x: .value("Zero", 0))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .foregroundStyle(palette.inkSoft.opacity(0.6))
            }
            .chartXScale(domain: -maxAbs...maxAbs)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 5)) {
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                        .foregroundStyle(palette.inkSoft.opacity(0.35))
                    AxisValueLabel().font(.system(size: 9, design: .monospaced))
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) {
                    AxisValueLabel().font(.system(size: 10, design: .monospaced))
                }
            }
            .frame(height: 90)

            ChartNote("Bar: SDs of \(yUnit) per SD of the habit, so the two can share an axis. Right of zero: more of the habit, higher \(yUnit).")
        }
    }
}

/// The pairs behind a correlation. Overlapping values are drawn as a bubble
/// sized by how many days landed there.
///
/// The fitted line is the same OLS (or two-slope hinge) fit the result text
/// reports; no confidence band. Partial fits with a control variable get no
/// line: their slope is not a slope of these two axes.
private struct ScatterChart: View {
    @Environment(\.palette) private var palette
    let result: HypothesisResult

    private struct Bubble: Identifiable {
        let id: String
        let x: Double
        let y: Double
        let count: Int
    }

    private struct FitPoint: Identifiable {
        let id: Int
        let x: Double
        let y: Double
    }

    private var hypothesis: Hypothesis { result.hypothesis }
    private var xDomain: ClosedRange<Double> { hypothesis.xAxis.domain(for: result.points.map(\.x)) }
    private var yDomain: ClosedRange<Double> { hypothesis.yAxis.domain(for: result.points.map(\.y)) }

    /// Fit sampled across the observed x range, stopping where it leaves the outcome's valid range.
    private var fitLine: [FitPoint] {
        let xs = result.points.map(\.x)
        guard let lo = xs.min(), let hi = xs.max(), hi > lo else { return [] }
        var grid = (0...40).map { lo + (hi - lo) * Double($0) / 40 }
        let predict: (Double) -> Double
        if let hinge = result.hinge {
            if hinge.knot > lo, hinge.knot < hi { grid = (grid + [hinge.knot]).sorted() }
            predict = hinge.y(at:)
        } else if let regression = result.regression, regression.predictorCount == 1 {
            predict = { regression.predict([$0]) }
        } else {
            return []
        }
        let domain = yDomain
        return grid.enumerated().compactMap { index, x in
            let y = predict(x)
            return domain.contains(y) ? FitPoint(id: index, x: x, y: y) : nil
        }
    }

    /// Group near-identical pairs so stacked nights read as one mark, not a blob.
    private var bubbles: [Bubble] {
        var buckets: [String: (x: Double, y: Double, count: Int)] = [:]
        for point in result.points {
            let x = (point.x * 4).rounded() / 4
            let y = (point.y * 4).rounded() / 4
            let key = "\(x)|\(y)"
            if let existing = buckets[key] {
                buckets[key] = (existing.x, existing.y, existing.count + 1)
            } else {
                buckets[key] = (x, y, 1)
            }
        }
        return buckets.sorted { $0.key < $1.key }.map { key, value in
            Bubble(id: key, x: value.x, y: value.y, count: value.count)
        }
    }

    var body: some View {
        let fit = fitLine
        VStack(alignment: .leading, spacing: 6) {
            Chart {
                ForEach(bubbles) { bubble in
                    PointMark(
                        x: .value(hypothesis.xLabel, bubble.x),
                        y: .value(hypothesis.yLabel, bubble.y)
                    )
                    .foregroundStyle(palette.water.opacity(bubble.count > 1 ? 0.7 : 0.5))
                    .symbolSize(CGFloat(20 + bubble.count * 14))
                }
                ForEach(fit) { point in
                    LineMark(
                        x: .value(hypothesis.xLabel, point.x),
                        y: .value("Fit", point.y),
                        series: .value("Line", "fit")
                    )
                    .lineStyle(StrokeStyle(lineWidth: 2))
                    .foregroundStyle(palette.deepWater)
                }
            }
            .chartXScale(domain: xDomain)
            .chartYScale(domain: yDomain)
            .chartXAxisLabel(hypothesis.xLabel, position: .bottom)
            .chartYAxisLabel(hypothesis.yLabel, position: .leading)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 5)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                        .foregroundStyle(palette.inkSoft.opacity(0.35))
                    AxisValueLabel {
                        if let raw = value.as(Double.self) {
                            Text(xTick(raw))
                                .font(.system(size: 9, design: .monospaced))
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                        .foregroundStyle(palette.inkSoft.opacity(0.35))
                    AxisValueLabel {
                        if let raw = value.as(Double.self) {
                            Text(yTick(raw))
                                .font(.system(size: 9, design: .monospaced))
                        }
                    }
                }
            }
            .chartPlotStyle { plot in
                plot.background(palette.inkSoft.opacity(0.05)).clipped()
            }
            .frame(height: 160)

            if hypothesis.id == "fatigue.sleepDebtEWMA" {
                Text("Positive = hours short of 8h. Negative = extra sleep.")
                    .font(WPFont.caption)
                    .foregroundStyle(palette.inkSoft)
            }
            if bubbles.contains(where: { $0.count > 1 }) {
                Text("Larger dots are days that landed on the same values.")
                    .font(WPFont.caption)
                    .foregroundStyle(palette.inkSoft)
            }
            if !fit.isEmpty {
                ChartNote(result.hinge != nil
                    ? "Line: two-slope fit, bending at your usual night. Values clipped ±3σ."
                    : "Line: least-squares fit. Values clipped ±3σ.")
            }
        }
    }

    private static let clockXAxes: Set<String> = ["fatigue.lateLunch", "mood.firstMealLate"]
    private static let clockYAxes: Set<String> = ["sleep.eveningCaffeineBedtime"]

    private func xTick(_ raw: Double) -> String {
        if Self.clockXAxes.contains(hypothesis.id) { return ChartFormat.hour(raw) }
        switch hypothesis.id {
        case "fatigue.sleepDebtEWMA":
            if abs(raw) < 0.05 { return "0" }
            return raw > 0
                ? String(format: "+%.1f", raw)
                : String(format: "%.1f", raw)
        default:
            return raw == raw.rounded() ? "\(Int(raw))" : String(format: "%.1f", raw)
        }
    }

    private func yTick(_ raw: Double) -> String {
        if Self.clockYAxes.contains(hypothesis.id) { return ChartFormat.hour(raw) }
        return raw == raw.rounded() ? "\(Int(raw))" : String(format: "%.1f", raw)
    }
}

/// Mean outcome per discrete bucket — morning coffee, EWMA load, steps, etc.
///
/// Bars are bucket averages with 95% CI whiskers. Dots are days: on a
/// continuous axis (fractional cups) when available, otherwise stacked on the
/// bucket label. No OLS fit line.
private struct CategoryMeanChart: View {
    @Environment(\.palette) private var palette
    let xLabel: String
    let yLabel: String
    let yAxis: Hypothesis.Axis
    let categoryPoints: [(bucket: String, y: Double, continuousX: Double?)]
    let continuousPoints: [(x: Double, y: Double)]
    let summaries: [Stats.Summary]
    let orderedLabels: [String]?

    private var useContinuousAxis: Bool { continuousPoints.count >= 5 }

    private var yDomain: ClosedRange<Double> {
        yAxis.domain(for: categoryPoints.map(\.y) + [yAxis.bounds.low ?? 0])
    }

    private struct BucketBar: Identifiable {
        var id: String { label }
        let label: String
        let x: Double
        let summary: Stats.Summary
        var mean: Double { summary.mean }
        var count: Int { summary.n }
    }

    private struct ScatterDot: Identifiable {
        let id: String
        let x: Double
        let y: Double
        let count: Int
    }

    /// Cup-ish centers for known coffee labels; otherwise evenly spaced indices.
    private func fallbackBarX(for label: String, index: Int) -> Double {
        switch label {
        case "None": return 0
        case "½ cup": return 0.5
        case "1 cup": return 1
        case "1½ cups": return 1.5
        case "2 cups": return 2
        default: return Double(index)
        }
    }

    private var bars: [BucketBar] {
        var groupedY: [String: [Double]] = [:]
        var groupedX: [String: [Double]] = [:]
        for point in categoryPoints {
            groupedY[point.bucket, default: []].append(point.y)
            if let x = point.continuousX {
                groupedX[point.bucket, default: []].append(x)
            }
        }
        let order: [String] = {
            if let orderedLabels {
                return orderedLabels.filter { groupedY[$0] != nil }
                    + groupedY.keys.filter { !(orderedLabels.contains($0)) }.sorted()
            }
            return Array(groupedY.keys).sorted()
        }()
        return order.enumerated().compactMap { index, label in
            let values = groupedY[label] ?? []
            guard let summary = summaries.first(where: { $0.label == label })
                ?? Stats.summarize(values, label: label)
            else { return nil }
            let xs = groupedX[label] ?? []
            let x: Double = {
                if useContinuousAxis, let meanX = Stats.mean(xs) {
                    return meanX
                }
                return fallbackBarX(for: label, index: index)
            }()
            return BucketBar(label: label, x: x, summary: summary)
        }
    }

    private var continuousDots: [ScatterDot] {
        var buckets: [String: (x: Double, y: Double, count: Int)] = [:]
        for point in continuousPoints {
            let x = (point.x * 20).rounded() / 20  // 0.05-cup bins
            let y = (point.y * 4).rounded() / 4
            let key = "\(x)|\(y)"
            if let existing = buckets[key] {
                buckets[key] = (existing.x, existing.y, existing.count + 1)
            } else {
                buckets[key] = (x, y, 1)
            }
        }
        return buckets.sorted { $0.key < $1.key }.map { key, value in
            ScatterDot(id: key, x: value.x, y: value.y, count: value.count)
        }
    }

    private var categoricalDots: [ScatterDot] {
        var result: [ScatterDot] = []
        for bar in bars {
            var yBuckets: [String: (y: Double, count: Int)] = [:]
            for point in categoryPoints where point.bucket == bar.label {
                let rounded = (point.y * 4).rounded() / 4
                let key = String(rounded)
                if let existing = yBuckets[key] {
                    yBuckets[key] = (existing.y, existing.count + 1)
                } else {
                    yBuckets[key] = (rounded, 1)
                }
            }
            for (key, value) in yBuckets {
                result.append(ScatterDot(
                    id: "\(bar.label)-\(key)",
                    x: bar.x,
                    y: value.y,
                    count: value.count
                ))
            }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Chart {
                ForEach(bars) { bar in
                    RectangleMark(
                        xStart: .value(xLabel, bar.x - barHalfWidth),
                        xEnd: .value(xLabel, bar.x + barHalfWidth),
                        yStart: .value("Mean", yDomain.lowerBound),
                        yEnd: .value("Mean", bar.mean)
                    )
                    .foregroundStyle(palette.water.opacity(0.28))
                    .cornerRadius(3)
                }

                ForEach(useContinuousAxis ? continuousDots : categoricalDots) { dot in
                    PointMark(
                        x: .value(xLabel, dot.x),
                        y: .value(yLabel, dot.y)
                    )
                    .foregroundStyle(palette.water.opacity(dot.count > 1 ? 0.8 : 0.55))
                    .symbolSize(CGFloat(18 + dot.count * 12))
                }

                ForEach(bars) { bar in
                    if let ci = bar.summary.plottedInterval(within: yDomain) {
                        ErrorBarMark(
                            xLabel: xLabel, x: bar.x,
                            low: ci.low, high: ci.high,
                            color: palette.deepWater
                        )
                    }
                    PointMark(x: .value(xLabel, bar.x), y: .value("Mean", bar.mean))
                        .symbol(ErrorBarCap())
                        .symbolSize(CGSize(width: 18, height: 2.5))
                        .foregroundStyle(palette.deepWater)
                }
            }
            .chartXScale(domain: xDomain)
            .chartYScale(domain: yDomain)
            .chartXAxisLabel(xLabel, position: .bottom)
            .chartYAxisLabel(yLabel, position: .leading)
            .chartXAxis {
                AxisMarks(values: xTickValues) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                        .foregroundStyle(palette.inkSoft.opacity(0.35))
                    AxisValueLabel {
                        if let raw = value.as(Double.self) {
                            Text(xTickLabel(raw))
                                .font(.system(size: 9, design: .monospaced))
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                        .foregroundStyle(palette.inkSoft.opacity(0.35))
                    AxisValueLabel {
                        if let raw = value.as(Double.self) {
                            Text(raw == raw.rounded() ? "\(Int(raw))" : String(format: "%.1f", raw))
                                .font(.system(size: 9, design: .monospaced))
                        }
                    }
                }
            }
            .chartPlotStyle { plot in
                plot.background(palette.inkSoft.opacity(0.05))
            }
            .frame(height: 170)

            ChartNote((useContinuousAxis
                 ? "Dots are days (true amount). Bars are bucket averages; whiskers: 95% CI of each average (mean ± t·SD/√n)."
                 : "Bars are averages; whiskers: 95% CI of each average (mean ± t·SD/√n). Dots are days.")
                 + (bars.contains { $0.count < Stats.Summary.minimumPlottedN }
                    ? " No whisker below \(Stats.Summary.minimumPlottedN) days." : ""))
        }
    }

    private var xTickValues: [Double] {
        if useContinuousAxis {
            let xs = continuousPoints.map(\.x) + bars.map(\.x)
            guard let lo = xs.min(), let hi = xs.max() else { return bars.map(\.x) }
            // Prefer half-cup ticks when this looks like coffee cups.
            if hi <= 3.5 {
                let start = (lo * 2).rounded(.down) / 2
                let end = (hi * 2).rounded(.up) / 2
                var ticks: [Double] = []
                var t = start
                while t <= end + 0.001 {
                    ticks.append(t)
                    t += 0.5
                }
                return ticks
            }
            return bars.map(\.x)
        }
        return bars.map(\.x)
    }

    /// Half a bar, in x-axis units: bars share the axis with the day dots, so
    /// their width has to follow the data's spacing rather than a point size.
    private var barHalfWidth: Double {
        let xs = bars.map(\.x).sorted()
        let gaps = zip(xs, xs.dropFirst()).map { $1 - $0 }.filter { $0 > 0 }
        return (gaps.min() ?? 1) * (useContinuousAxis ? 0.3 : 0.28)
    }

    private var xDomain: ClosedRange<Double> {
        let xs = xTickValues + (useContinuousAxis ? continuousPoints.map(\.x) : [])
        let lo = xs.min() ?? 0
        let hi = xs.max() ?? 1
        let pad = max(0.25, (hi - lo) * 0.06, barHalfWidth * 1.2)
        return (lo - pad)...(hi + pad)
    }

    private func xTickLabel(_ raw: Double) -> String {
        if useContinuousAxis {
            if abs(raw) < 0.01 { return "0" }
            if abs(raw - 0.5) < 0.01 { return "½" }
            if abs(raw - 1.5) < 0.01 { return "1½" }
            if abs(raw - raw.rounded()) < 0.01 { return "\(Int(raw.rounded()))" }
            return ChartFormat.number(raw)
        }
        if let bar = bars.first(where: { abs($0.x - raw) < 0.01 }) {
            return "\(bar.label) (\(bar.count))"
        }
        return String(format: "%.1f", raw)
    }
}

/// Two group means side by side, for a `.split` hypothesis, each with its 95% CI.
private struct GroupBars: View {
    @Environment(\.palette) private var palette
    let difference: Stats.GroupDifference
    let yAxis: Hypothesis.Axis
    let yUnit: String

    private var bars: [Stats.Summary] { [difference.summaryA, difference.summaryB] }

    private func label(_ summary: Stats.Summary) -> String { "\(summary.label) (\(summary.n))" }

    private var yDomain: ClosedRange<Double> {
        let tops = bars.map { $0.confidenceInterval?.high ?? $0.mean }
        return yAxis.domain(for: tops + bars.map(\.mean) + [yAxis.bounds.low ?? 0])
    }

    var body: some View {
        let domain = yDomain
        VStack(alignment: .leading, spacing: 6) {
            Chart(bars, id: \.label) { bar in
                BarMark(
                    x: .value("Group", label(bar)),
                    yStart: .value("Base", domain.lowerBound),
                    yEnd: .value("Mean", bar.mean)
                )
                .foregroundStyle(palette.water.opacity(0.8))
                .cornerRadius(3)

                let ci = bar.plottedInterval(within: domain)
                if let ci {
                    ErrorBarMark(
                        xLabel: "Group", x: label(bar),
                        low: ci.low, high: ci.high,
                        color: palette.ink.opacity(0.75), capWidth: 14
                    )
                }

                PointMark(x: .value("Group", label(bar)), y: .value("Top", ci?.high ?? bar.mean))
                    .opacity(0)
                    .annotation(position: .top, spacing: 2) {
                        Text(String(format: "%.2f", bar.mean))
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(palette.inkSoft)
                    }
            }
            .chartYScale(domain: domain)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) {
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                        .foregroundStyle(palette.inkSoft.opacity(0.35))
                    AxisValueLabel().font(.system(size: 9, design: .monospaced))
                }
            }
            .frame(height: 140)

            ChartNote("Bars: average \(yUnit). Whiskers: 95% CI of each average (mean ± t·SD/√n), not the spread of days.")
        }
    }
}

// MARK: - Mood drivers

private struct MoodDriversCard: View {
    @Environment(\.palette) private var palette
    let ranking: MoodDriverEngine.Ranking

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(ranking.n) mood days · \(ranking.predictorsUsed) habits")
                .font(WPFont.caption)
                .foregroundStyle(palette.inkSoft)

            Chart(topDrivers) { driver in
                BarMark(
                    x: .value("Share", driver.share),
                    y: .value("Habit", rowLabel(driver)),
                    height: .fixed(12)
                )
                .foregroundStyle(barColor(driver.direction))
                .cornerRadius(3)
            }
            .chartXScale(domain: 0...shareDomainTop)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                        .foregroundStyle(palette.inkSoft.opacity(0.35))
                    AxisValueLabel {
                        if let raw = value.as(Double.self) {
                            Text("\(Int((raw * 100).rounded()))%")
                                .font(.system(size: 9, design: .monospaced))
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) {
                    AxisValueLabel().font(.system(size: 10, design: .monospaced))
                }
            }
            .frame(height: CGFloat(topDrivers.count) * 28 + 24)

            ChartNote("Bar: share of the model’s predictive power; blue goes with better mood, amber with worse, grey is mixed.")
        }
    }

    private var topDrivers: [MoodDriverEngine.Driver] { Array(ranking.drivers.prefix(8)) }

    private var shareDomainTop: Double {
        min(1, max(0.1, (topDrivers.map(\.share).max() ?? 0.1) * 1.1))
    }

    private func rowLabel(_ driver: MoodDriverEngine.Driver) -> String {
        let rank = (topDrivers.firstIndex(of: driver) ?? 0) + 1
        return "\(rank). \(driver.label)"
    }

    private func barColor(_ direction: Double) -> Color {
        if direction > 0.05 { return palette.water }
        if direction < -0.05 { return palette.caffeine }
        return palette.inkSoft.opacity(0.5)
    }
}

// MARK: - Suspicious restaurants

private struct SuspiciousRestaurantsCard: View {
    @Environment(\.palette) private var palette
    let suspects: [RestaurantSuspicionEngine.Suspect]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(suspects) { suspect in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.food)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(suspect.name)
                            .font(WPFont.bodyBold)
                            .foregroundStyle(palette.ink)
                        Text(hitLine(suspect.hits))
                            .font(WPFont.caption)
                            .foregroundStyle(palette.inkSoft)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func hitLine(_ hits: Int) -> String {
        hits == 2
            ? "Ate here before 2 stomachaches"
            : "Ate here before \(hits) stomachaches"
    }
}

private struct SlumpRestaurantsCard: View {
    @Environment(\.palette) private var palette
    let suspects: [RestaurantFatigueEngine.Suspect]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(suspects) { suspect in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "moon.zzz.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.fatigue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(suspect.name)
                            .font(WPFont.bodyBold)
                            .foregroundStyle(palette.ink)
                        Text(line(suspect))
                            .font(WPFont.caption)
                            .foregroundStyle(palette.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }

                SlumpComparisonChart(
                    after: suspect.after,
                    usual: suspect.baseline,
                    visits: suspect.outcomes.map(\.slumpHours)
                )
            }

            ChartNote("Hours of the next day's 9am–9pm spent tired, napping or asleep (overlaps counted once), after eating here vs every other logged day. Dots: each visit. Whiskers: 95% CI of each average.")
        }
    }

    private func line(_ suspect: RestaurantFatigueEngine.Suspect) -> String {
        let ci = suspect.difference.differenceCI
        return String(
            format: "Day after %d visits: %.1f h vs %.1f h usually (+%.1f h, 95%% CI %+.1f to %+.1f) · one-sided p=%@, BH-adjusted p=%@",
            suspect.visits, suspect.after.mean, suspect.baseline.mean, suspect.excessHours, ci.low, ci.high,
            HypothesisResult.formatP(suspect.pOneSided), HypothesisResult.formatP(suspect.pAdjusted)
        )
    }
}

/// After-visit mean against the usual mean for the next-day slump hours.
private struct SlumpComparisonChart: View {
    @Environment(\.palette) private var palette
    let after: Stats.Summary
    let usual: Stats.Summary
    let visits: [Double]

    private var afterLabel: String { "after (\(after.n))" }
    private var usualLabel: String { "usual (\(usual.n))" }

    private var domain: ClosedRange<Double> {
        let window = Double(RestaurantFatigueEngine.windowEndHour - RestaurantFatigueEngine.windowStartHour)
        let tops = [after, usual].map { $0.confidenceInterval?.high ?? $0.mean } + visits
        return 0...min(window, max(1, (tops.max() ?? 1) * 1.1))
    }

    var body: some View {
        let domain = domain
        Chart {
            ForEach([(afterLabel, after), (usualLabel, usual)], id: \.0) { label, summary in
                BarMark(x: .value("Days", label), y: .value("Hours", summary.mean))
                    .foregroundStyle(label == afterLabel ? palette.fatigue : palette.water.opacity(0.7))
                    .cornerRadius(3)
                if let ci = summary.plottedInterval(within: domain) {
                    ErrorBarMark(
                        xLabel: "Days", x: label,
                        low: ci.low, high: ci.high,
                        color: palette.ink.opacity(0.75), capWidth: 12
                    )
                }
            }
            ForEach(Array(visits.enumerated()), id: \.offset) { _, value in
                PointMark(x: .value("Days", afterLabel), y: .value("Visit", value))
                    .foregroundStyle(palette.ink.opacity(0.45))
                    .symbolSize(18)
            }
        }
        .chartYScale(domain: domain)
        .chartYAxisLabel("hours, 9am–9pm", position: .leading)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) {
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                    .foregroundStyle(palette.inkSoft.opacity(0.35))
                AxisValueLabel().font(.system(size: 9, design: .monospaced))
            }
        }
        .chartXAxis {
            AxisMarks {
                AxisValueLabel().font(.system(size: 9, design: .monospaced))
            }
        }
        .frame(height: 120)
    }
}
