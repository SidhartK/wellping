import SwiftUI
import SwiftData
import Charts

/// The shape of every number the analysis reads.
///
/// Before believing a correlation it helps to see what went into it: a sleep
/// column that is two clusters, a caffeine column that is mostly zeros, or a
/// screen-time column with three outliers all change what a p-value means.
/// Variables come from `HistogramCatalog`, so this screen stays in step with
/// the hypotheses and the mood-driver model rather than keeping its own list.
struct HistogramsView: View {
    @Environment(\.palette) private var palette

    @Query(sort: \LogEvent.startAt) private var allEvents: [LogEvent]

    private let settings = AppSettings.shared

    private var entries: [HistogramCatalog.Entry] {
        let snapshots = allEvents.map(\.snapshot)
        let source = HistogramCatalog.Source(
            rows: FeatureBuilder.build(from: snapshots, homeZone: settings.homeZone),
            windows: RestaurantFatigueEngine.dayOutcomes(snapshots, zones: settings.zoneTimeline)
        )
        return HistogramCatalog.entries(source)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                SkyBackground(asset: "bg_dream")

                ScrollViewReader { proxy in
                    ScrollView {
                        let entries = entries
                        let drawable = entries.filter { ($0.histogram?.summary.n ?? 0) >= 3 }
                        let waiting = entries.filter { ($0.histogram?.summary.n ?? 0) < 3 }

                        VStack(alignment: .leading, spacing: 18) {
                            Text("histograms")
                                .font(WPFont.screenTitle)
                                .frosted(.dusk)
                                .frame(maxWidth: .infinity, alignment: .center)

                            Text("Every variable the analysis uses, one bar per range of values. Bar height counts days.")
                                .font(WPFont.caption)
                                .frosted(.dusk)

                            ForEach(HistogramCatalog.groups, id: \.self) { group in
                                let items = drawable.filter { $0.variable.group == group }
                                if !items.isEmpty {
                                    VStack(alignment: .leading, spacing: 10) {
                                        Text(group.lowercased())
                                            .font(WPFont.cardTitle)
                                            .frosted(.dusk)
                                        ForEach(items) { entry in
                                            if let histogram = entry.histogram {
                                                GlassCard {
                                                    HistogramCard(
                                                        variable: entry.variable,
                                                        histogram: histogram,
                                                        accent: accent(for: group)
                                                    )
                                                }
                                                .id(entry.id)
                                            }
                                        }
                                    }
                                    .id(group)
                                }
                            }

                            if !waiting.isEmpty {
                                GlassCard {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Not enough days yet")
                                            .font(WPFont.bodyBold)
                                            .foregroundStyle(palette.ink)
                                        Text(waiting.map(\.variable.title).joined(separator: " · "))
                                            .font(WPFont.caption)
                                            .foregroundStyle(palette.inkSoft)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 32)
                        .topBarInset()
                    }
                    #if DEBUG
                    .onAppear {
                        let a = ProcessInfo.processInfo.arguments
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

    private func accent(for group: String) -> Color {
        switch group {
        case "Mood":        return palette.mood
        case "Fatigue":     return palette.fatigue
        case "Sleep":       return palette.sleep
        case "Caffeine":    return palette.caffeine
        case "Meals":       return palette.food
        case "Movement":    return palette.exercise
        case "Screens":     return palette.steps
        case "Weather":     return palette.supplement
        case "Supplements": return palette.supplement
        default:            return palette.unknown
        }
    }
}

private struct HistogramCard: View {
    @Environment(\.palette) private var palette
    let variable: HistogramCatalog.Variable
    let histogram: Histogram
    let accent: Color

    private var summary: Stats.Summary { histogram.summary }

    private var yTop: Double {
        Double(max(1, histogram.maxCount)) * 1.1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(variable.title)
                    .font(WPFont.bodyBold)
                    .foregroundStyle(palette.ink)
                Spacer(minLength: 8)
                Text(variable.unit)
                    .font(WPFont.caption)
                    .foregroundStyle(palette.inkSoft)
                    .lineLimit(1)
            }

            Chart {
                ForEach(histogram.bins) { bin in
                    let gap = (bin.upper - bin.lower) * 0.04
                    RectangleMark(
                        xStart: .value(variable.title, bin.lower + gap),
                        xEnd: .value(variable.title, bin.upper - gap),
                        yStart: .value("Days", 0),
                        yEnd: .value("Days", bin.count)
                    )
                    .foregroundStyle(accent)
                    .cornerRadius(1)
                }
            }
            .chartXScale(domain: histogram.range)
            .chartYScale(domain: 0...yTop)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 5)) { value in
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
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) {
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                        .foregroundStyle(palette.inkSoft.opacity(0.35))
                    AxisValueLabel().font(.system(size: 9, design: .monospaced))
                }
            }
            .chartPlotStyle { plot in
                plot.background(palette.inkSoft.opacity(0.05))
            }
            .frame(height: 130)
            .padding(.top, 8)

            Text("n=\(summary.n) · mean \(format(summary.mean)) · SD \(format(summary.sd, spread: true)) · bin \(format(histogram.binWidth, spread: true))")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(palette.inkSoft)
        }
    }

    private func axisLabel(_ value: Double) -> String {
        switch variable.scale {
        case .clock:   return ChartFormat.hour(value)
        case .percent: return "\(Int(value.rounded()))%"
        case .plain:   return ChartFormat.number(value)
        }
    }

    /// Spreads and widths are durations, never clock times, even on a clock variable.
    private func format(_ value: Double, spread: Bool = false) -> String {
        switch variable.scale {
        case .clock where !spread:
            let wrapped = value.truncatingRemainder(dividingBy: 24)
            let hour = Int(wrapped)
            let minute = Int(((wrapped - Double(hour)) * 60).rounded()) % 60
            let display = hour % 12 == 0 ? 12 : hour % 12
            return String(format: "%d:%02d%@", display, minute, hour < 12 ? "am" : "pm")
        case .percent where !spread:
            return "\(Int(value.rounded()))%"
        default:
            if abs(value) >= 1000 { return Int(value.rounded()).formatted() }
            return String(format: abs(value) < 10 ? "%.2f" : "%.1f", value)
        }
    }
}
