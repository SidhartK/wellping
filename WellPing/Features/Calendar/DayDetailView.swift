import SwiftUI
import SwiftData
import Charts

/// One day, in three registers: what it added up to, when things happened, and
/// everything that has no "when".
///
/// ### Why this is not just a list any more
///
/// The old version rendered every event through one timeline row, which had two
/// problems the moment there were more than a handful of signals. It printed a
/// clock time for things that do not have one — fatigue is stored at a
/// representative hour for its day-part, steps and weather at noon — so the
/// timeline confidently claimed you took your supplements at 9:00. And it never
/// showed the one number you actually open a past day to see: how long you
/// slept. A duration was derivable from two timestamps on one row, and so was
/// never stated.
///
/// So: a **summary** of the day's totals, a **timeline** containing only events
/// whose time is real, and a **facts** list for the rest, each labelled by
/// day-part rather than by a made-up hour.
///
/// ### Back navigation
///
/// The system back button exists but is unreachable: `RootView` floats
/// `TopTabBar` in a `ZStack` above the whole `TabView`, so it covers the
/// navigation bar of anything pushed inside a tab. Rather than plumb "a detail
/// is showing" up to the root to hide the bar, this screen hides the system bar
/// and draws its own back control below the overlay — self-contained, and it
/// cannot be re-broken by a change to the tab bar.
struct DayDetailView: View {
    @Environment(\.palette) private var palette
    @Environment(\.logStore) private var store
    @Environment(\.dismiss) private var dismiss

    let dayKey: String

    @Query private var dayEvents: [LogEvent]
    /// Tonight's sleep is filed on tomorrow, and it sets today's awake span.
    @Query private var nextDayEvents: [LogEvent]
    @State private var activeDraft: CheckInDraft?
    @State private var pendingDelete: LogEvent?

    private let settings = AppSettings.shared

    init(dayKey: String) {
        self.dayKey = dayKey
        _dayEvents = Query(
            filter: #Predicate<LogEvent> { $0.dayKey == dayKey },
            sort: [SortDescriptor(\LogEvent.startAt)]
        )
        let nextKey = DayKey.offset(dayKey, by: 1) ?? dayKey
        let sleepRaw = EventKind.sleep.rawValue
        _nextDayEvents = Query(
            filter: #Predicate<LogEvent> { $0.dayKey == nextKey && $0.kindRaw == sleepRaw }
        )
    }

    private var snapshots: [EventSnapshot] { dayEvents.map(\.snapshot) }

    /// The zone this day was lived in, so times read as they were experienced.
    private var zone: TimeZone {
        settings.zoneTimeline.zone(at: dayStart.addingTimeInterval(12 * 3600))
    }

    private var dayStart: Date {
        settings.dayStart(of: dayKey) ?? .now
    }

    private var features: DayFeatures? {
        FeatureBuilder.build(from: snapshots + nextDayEvents.map(\.snapshot), homeZone: settings.homeZone)
            .first { $0.dayKey == dayKey }
    }

    /// Events with a real position on the clock.
    private var timelineEvents: [EventSnapshot] {
        snapshots.filter {
            guard !$0.isNoneReported else { return false }
            switch SignalRegistry.timePlacement(for: $0.kind) {
            case .instant, .span: return true
            case .daily, .dayPart: return false
            }
        }
    }

    /// Everything else, including the explicit "none" answers — a recorded "no
    /// caffeine today" is a fact about the day and deleting it from view would
    /// make an answered day look skipped.
    private var factEvents: [EventSnapshot] {
        snapshots.filter { snapshot in
            !timelineEvents.contains { $0.id == snapshot.id }
        }
    }

    var body: some View {
        ZStack {
            palette.shallow.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: WPMetrics.sectionSpacing) {
                    backBar

                    if dayEvents.isEmpty {
                        emptyState
                    } else {
                        if let features {
                            DaySummaryGrid(
                                features: features,
                                zone: zone,
                                sleep: snapshots.first { $0.kind == .sleep && !$0.isNoneReported },
                                timeline: settings.zoneTimeline
                            )
                        }
                        timelineSection
                        factsSection
                        backfillActions
                    }
                }
                .padding(16)
                .topBarInset()
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .fullScreenCover(item: $activeDraft) { draft in
            CheckInFlow(draft: draft).environment(\.logStore, store)
        }
        .alert("Delete this entry?", isPresented: .init(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )) {
            Button("Delete", role: .destructive) {
                if let pendingDelete { store?.delete(pendingDelete) }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        }
    }

    // MARK: Header

    private var backBar: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                    Text("calendar")
                        .font(WPFont.caption)
                }
                .foregroundStyle(palette.deepWater)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background { Capsule().fill(palette.foam.opacity(0.8)) }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to the calendar")

            Spacer(minLength: 0)

            VStack(alignment: .trailing, spacing: 0) {
                Text(DayKey.longLabel(for: dayKey))
                    .font(WPFont.cardTitle)
                    .foregroundStyle(palette.ink)
                if zone.identifier != settings.homeZoneID {
                    Text("logged in \(TimeZoneCatalog.city(zone.identifier))")
                        .font(WPFont.caption)
                        .foregroundStyle(palette.inkSoft)
                }
            }
        }
    }

    private var emptyState: some View {
        PixelPanel {
            VStack(alignment: .leading, spacing: 10) {
                Text("nothing logged this day")
                    .font(WPFont.body)
                    .foregroundStyle(palette.inkSoft)
                backfillActions
            }
        }
    }

    /// Evening fills the day's cards (including naps). Overnight sleep is a
    /// morning log on the wake day, so a missed night is its own action here
    /// rather than an optional card on the evening check-in. When sleep is
    /// missing it is the primary CTA.
    @ViewBuilder
    private var backfillActions: some View {
        VStack(spacing: 10) {
            if dayEvents.isEmpty {
                PixelButton(title: "Log sleep", style: .primary, accent: palette.sleep) {
                    openSleep()
                }
                PixelButton(title: "Fill it in", style: .secondary) {
                    openCheckIn(mode: .evening)
                }
            } else if hasOvernightSleep {
                PixelButton(title: "Edit this day", style: .secondary) {
                    openCheckIn(mode: .evening)
                }
                PixelButton(title: "Edit sleep", style: .secondary) {
                    openSleep()
                }
            } else {
                PixelButton(title: "Log sleep", style: .primary, accent: palette.sleep) {
                    openSleep()
                }
                PixelButton(title: "Edit this day", style: .secondary) {
                    openCheckIn(mode: .evening)
                }
            }
        }
    }

    private var hasOvernightSleep: Bool {
        snapshots.contains { $0.kind == .sleep && !$0.isNoneReported }
    }

    // MARK: Sections

    @ViewBuilder
    private var timelineSection: some View {
        if !timelineEvents.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("when")
                PixelPanel {
                    DayTimeline(
                        events: timelineEvents,
                        dayStart: dayStart,
                        dayStartHour: settings.dayStartHour,
                        zone: zone,
                        timeline: settings.zoneTimeline
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var factsSection: some View {
        if !factEvents.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("everything else")
                PixelPanel {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(factEvents) { snapshot in
                            SignalRegistry.ui(for: snapshot.kind).timelineRow(snapshot)
                                .contextMenu { rowMenu(for: snapshot) }
                        }
                    }
                }
            }
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(WPFont.caption)
            .foregroundStyle(palette.inkSoft)
    }

    @ViewBuilder
    private func rowMenu(for snapshot: EventSnapshot) -> some View {
        Button("Edit day") { openCheckIn(mode: .evening) }
        Button(hasOvernightSleep ? "Edit sleep" : "Log sleep") {
            openSleep()
        }
        Button("Delete", role: .destructive) {
            pendingDelete = dayEvents.first { $0.id == snapshot.id }
        }
    }

    private func openCheckIn(mode: CheckInDraft.Mode) {
        guard let store else { return }
        activeDraft = DraftLoader.load(dayKey: dayKey, mode: mode, store: store)
    }

    private func openSleep() {
        guard let store else { return }
        activeDraft = DraftLoader.load(
            dayKey: dayKey, mode: .morning, store: store, focusKinds: [.sleep]
        )
    }
}

// MARK: - Summary

/// The day's totals, four to a row.
///
/// Reads from `DayFeatures` rather than from the events directly, so the number
/// shown here is by construction the same number the analysis used. A summary
/// that computes sleep hours its own way is a summary that will eventually
/// disagree with the chart two screens over, and there is no way to tell which
/// one is lying.
private struct DaySummaryGrid: View {
    @Environment(\.palette) private var palette

    let features: DayFeatures
    let zone: TimeZone
    var sleep: EventSnapshot? = nil
    var timeline: ZoneTimeline = ZoneTimeline()

    private struct Tile: Identifiable {
        let id = UUID()
        let symbol: String
        let value: String
        let caption: String
        let tint: KeyPath<WPPalette, Color>
    }

    private var tiles: [Tile] {
        var result: [Tile] = []

        if let hours = features.sleepHours {
            var caption: String
            if let sleep, let end = sleep.endAt {
                caption = EventFormat.sleepInterval(
                    start: sleep.startAt, end: end, timeline: timeline, dayZone: zone
                )
            } else {
                caption = features.bedTimeHour.map { "bed \(clock($0))" } ?? "slept"
            }
            result.append(Tile(
                symbol: "bed.double.fill",
                value: EventFormat.duration(hours: hours),
                caption: caption,
                tint: \.sleep
            ))
        }
        if let mood = features.moodMean {
            result.append(Tile(
                symbol: "face.smiling.fill",
                value: String(format: "%.1f", mood),
                caption: features.moodCount == 1 ? "mood" : "mood · \(features.moodCount) logs",
                tint: \.mood
            ))
        }
        if let percent = features.fatiguePercentAwake, features.fatigueEquivalentLoad > 0 {
            result.append(Tile(
                symbol: "moon.zzz.fill",
                value: String(format: "%.0f%%", percent),
                caption: "tired · of awake",
                tint: \.fatigue
            ))
        }
        if let steps = features.steps {
            result.append(Tile(
                symbol: "shoeprints.fill",
                value: Int(steps).formatted(),
                caption: "steps",
                tint: \.steps
            ))
        }
        if features.exerciseMinutes > 0 {
            result.append(Tile(
                symbol: "figure.run",
                value: EventFormat.duration(minutes: features.exerciseMinutes),
                caption: "exercise",
                tint: \.exercise
            ))
        }
        if features.napMinutes > 0 {
            result.append(Tile(
                symbol: "zzz",
                value: EventFormat.duration(minutes: features.napMinutes),
                caption: features.napCount == 1 ? "nap" : "\(features.napCount) naps",
                tint: \.sleep
            ))
        }
        if features.caffeineCount > 0 {
            result.append(Tile(
                symbol: "cup.and.saucer.fill",
                value: "\(Int(features.caffeineDose))mg",
                caption: features.lastCaffeineHourOfDay.map { "last \(clock($0))" } ?? "caffeine",
                tint: \.caffeine
            ))
        }
        if let minutes = features.screenTimeMinutes {
            result.append(Tile(
                symbol: "iphone",
                value: EventFormat.duration(minutes: minutes),
                caption: "screen",
                tint: \.steps
            ))
        }
        if let condition = features.weatherCondition {
            let bucket = WeatherCondition(rawValue: condition) ?? .cloudy
            result.append(Tile(
                symbol: bucket.symbol,
                value: features.tempMaxC.map { String(format: "%.0f°F", $0 * 9 / 5 + 32) } ?? condition,
                caption: features.sunlightHours.map {
                    String(format: features.sunlightIsEstimated ? "~%.1fh sunlight" : "%.1fh sunlight", $0)
                } ?? condition,
                tint: \.water
            ))
        }
        if features.travelHours > 0 {
            result.append(Tile(
                symbol: "airplane",
                value: EventFormat.duration(hours: features.travelHours),
                caption: features.zoneShiftHours == 0
                    ? "flying"
                    : String(format: "clock %+.0fh", features.zoneShiftHours),
                tint: \.unknown
            ))
        }
        // Only worth a tile once it is big enough to plausibly explain how the
        // day felt; a 20-minute residue is noise dressed up as an explanation.
        if features.jetLagHours >= 1 {
            result.append(Tile(
                symbol: "clock.badge.exclamationmark",
                value: String(format: "%.0fh", features.jetLagHours),
                caption: features.jetLagSigned < 0 ? "body behind" : "body ahead",
                tint: \.unknown
            ))
        }
        return result
    }

    var body: some View {
        if !tiles.isEmpty {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3),
                spacing: 8
            ) {
                ForEach(tiles) { tile in
                    VStack(spacing: 3) {
                        Image(systemName: tile.symbol)
                            .font(.system(size: 14))
                            .foregroundStyle(palette[keyPath: tile.tint])
                        Text(tile.value)
                            .font(WPFont.chipNumeral)
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Text(tile.caption)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(palette.inkSoft)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(palette[keyPath: tile.tint].opacity(0.14))
                    }
                }
            }
        }
    }

    /// An hour-of-day on the extended 0–30 scale features use, as a clock time.
    private func clock(_ hour: Double) -> String {
        let wrapped = hour.truncatingRemainder(dividingBy: 24)
        let h = Int(wrapped)
        let m = Int((wrapped - Double(h)) * 60)
        let display = h % 12 == 0 ? 12 : h % 12
        return String(format: "%d:%02d%@", display, m, h < 12 ? "am" : "pm")
    }
}

// MARK: - Timeline

/// The day as a clock, spans as bands and moments as dots.
///
/// The window runs from `dayStartHour` for 24 hours rather than midnight to
/// midnight, matching the logical day everything else uses — otherwise a 1am
/// bedtime lands at the very top of the chart for the day it belongs to, which
/// reads as "went to bed before waking up". Anything falling outside the window
/// is clamped to its edge rather than dropped, so a long-haul flight still shows
/// as reaching the end of the day.
private struct DayTimeline: View {
    @Environment(\.palette) private var palette

    let events: [EventSnapshot]
    let dayStart: Date
    let dayStartHour: Int
    let zone: TimeZone
    var timeline: ZoneTimeline = ZoneTimeline()

    private var windowStart: Date { dayStart.addingTimeInterval(Double(dayStartHour) * 3600) }
    private var windowHours: Double { 24 }

    private var rowHeight: CGFloat { 40 }

    private var sorted: [EventSnapshot] {
        events.sorted { $0.startAt < $1.startAt }
    }

    private var windowEnd: Date { windowStart.addingTimeInterval(windowHours * 3600) }

    var body: some View {
        Chart {
            ForEach(sorted) { event in
                let row = event.id.uuidString
                let accent = SignalRegistry.accent(for: event.kind, in: palette)
                let start = clamped(event.startAt)
                let end = event.endAt.map(clamped) ?? start

                BarMark(
                    xStart: .value("Start", windowStart),
                    xEnd: .value("End", windowEnd),
                    y: .value("Event", row),
                    height: .fixed(10)
                )
                .foregroundStyle(palette.inkSoft.opacity(0.08))
                .cornerRadius(5)
                .annotation(position: .top, alignment: .leading, spacing: 2) {
                    rowLabel(event)
                }
                .annotation(position: .top, alignment: .trailing, spacing: 2) {
                    Text(detail(event))
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(palette.inkSoft)
                        .lineLimit(1)
                }

                if end > start {
                    BarMark(
                        xStart: .value("Start", start),
                        xEnd: .value("End", max(end, start.addingTimeInterval(15 * 60))),
                        y: .value("Event", row),
                        height: .fixed(10)
                    )
                    .foregroundStyle(accent)
                    .cornerRadius(5)
                } else {
                    PointMark(x: .value("At", start), y: .value("Event", row))
                        .foregroundStyle(accent)
                        .symbolSize(70)
                }
            }
        }
        .chartXScale(domain: windowStart...windowEnd)
        .chartXAxis {
            AxisMarks(position: .top, values: gridDates) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1))
                    .foregroundStyle(palette.inkSoft.opacity(0.15))
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(hourLabel(hour(of: date)))
                            .font(.system(size: 8, design: .monospaced))
                            .foregroundStyle(palette.inkSoft)
                    }
                }
            }
        }
        .chartYAxis(.hidden)
        .frame(height: CGFloat(sorted.count) * rowHeight + 18)
    }

    /// Every six hours from the day start: four labels fit without colliding at
    /// phone width, where hourly would overlap into illegibility.
    private var gridHours: [Int] {
        stride(from: 0, through: 24, by: 6).map { dayStartHour + $0 }
    }

    private var gridDates: [Date] {
        gridHours.map { windowStart.addingTimeInterval(Double($0 - dayStartHour) * 3600) }
    }

    private func hour(of date: Date) -> Int {
        dayStartHour + Int((date.timeIntervalSince(windowStart) / 3600).rounded())
    }

    private func hourLabel(_ hour: Int) -> String {
        let h = ((hour % 24) + 24) % 24
        let display = h % 12 == 0 ? 12 : h % 12
        return "\(display)\(h < 12 ? "a" : "p")"
    }

    private func rowLabel(_ event: EventSnapshot) -> some View {
        HStack(spacing: 4) {
            Image(systemName: SignalRegistry.symbol(for: event.kind))
                .font(.system(size: 10))
                .foregroundStyle(SignalRegistry.accent(for: event.kind, in: palette))
            VStack(alignment: .leading, spacing: 0) {
                Text(EventFormat.title(event))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                if let clocks = clockCaption(event) {
                    Text(clocks)
                        .font(.system(size: 8, design: .monospaced))
                        .foregroundStyle(palette.inkSoft)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
        }
        .fixedSize()
    }

    /// An instant pinned inside the window. Clamped, not dropped.
    private func clamped(_ date: Date) -> Date {
        min(windowEnd, max(windowStart, date))
    }

    /// The right-hand column: a duration for spans, a start time for moments.
    private func detail(_ event: EventSnapshot) -> String {
        if let end = event.endAt, end > event.startAt {
            return EventFormat.duration(minutes: end.timeIntervalSince(event.startAt) / 60)
        }
        let eventZone = timeline.zone(at: event.startAt)
        return EventFormat.time(event.startAt, zone: eventZone, cityIfDifferentFrom: zone)
    }

    /// Extra clock line for flights and red-eye sleep, whose two ends live in
    /// different zones.
    private func clockCaption(_ event: EventSnapshot) -> String? {
        if let leg = event.travelLeg {
            return EventFormat.flightInterval(leg)
        }
        if event.kind == .sleep, let end = event.endAt,
           timeline.overlappingRedEye(from: event.startAt, to: end) != nil {
            return EventFormat.sleepInterval(
                start: event.startAt, end: end, timeline: timeline, dayZone: zone
            )
        }
        return nil
    }
}
