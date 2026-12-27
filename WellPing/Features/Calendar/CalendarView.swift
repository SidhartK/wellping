import SwiftUI
import SwiftData

/// Month grid, then day detail.
///
/// **One channel only.** Each cell shows mood as water fill plus a ring meaning
/// "logged at all". An earlier design also packed six per-kind color pips into
/// each cell; at 44pt that is visual mush, and two of the accents were nearly
/// indistinguishable at that size. The per-kind breakdown lives one tap deeper,
/// where there is room for it.
///
/// **Unlogged never looks like a bad day.** No data renders as a dashed empty
/// outline; mood 1 renders as real, full-color, shallow water.
struct CalendarView: View {
    @Environment(\.palette) private var palette
    @Environment(\.logStore) private var store

    @Query(sort: \LogEvent.startAt) private var allEvents: [LogEvent]

    @State private var monthAnchor = Date()
    @State private var selectedDayKey: String?

    private let settings = AppSettings.shared

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.locale = Locale(identifier: "en_US_POSIX")
        c.timeZone = settings.currentZone
        return c
    }

    var body: some View {
        NavigationStack {
            ZStack {
                palette.shallow.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: WPMetrics.sectionSpacing) {
                        Text("history")
                            .font(WPFont.screenTitle)
                            .foregroundStyle(palette.ink)
                        monthHeader
                        grid
                        legend
                    }
                    .padding(16)
                    .topBarInset()
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            #if DEBUG
            .onAppear {
                let a = ProcessInfo.processInfo.arguments
                if let i = a.firstIndex(of: "-openDay"), i + 1 < a.count { selectedDayKey = a[i + 1] }
            }
            #endif
            .navigationDestination(item: $selectedDayKey) { key in
                DayDetailView(dayKey: key)
            }
        }
    }

    // MARK: Header

    private var monthHeader: some View {
        HStack {
            Button { shiftMonth(-1) } label: {
                Image(systemName: "chevron.left").foregroundStyle(palette.ink)
            }
            Spacer()
            Text(monthTitle)
                .font(WPFont.cardTitle)
                .foregroundStyle(palette.ink)
            Spacer()
            Button { shiftMonth(1) } label: {
                Image(systemName: "chevron.right").foregroundStyle(palette.ink)
            }
            .disabled(isCurrentMonth)
            .opacity(isCurrentMonth ? 0.3 : 1)
        }
    }

    private var monthTitle: String {
        let f = DateFormatter()
        f.dateFormat = "MMMM yyyy"
        return f.string(from: monthAnchor)
    }

    private var isCurrentMonth: Bool {
        calendar.isDate(monthAnchor, equalTo: .now, toGranularity: .month)
    }

    private func shiftMonth(_ delta: Int) {
        if let next = calendar.date(byAdding: .month, value: delta, to: monthAnchor) {
            monthAnchor = next
        }
    }

    // MARK: Grid

    private var grid: some View {
        PixelPanel {
            VStack(spacing: 10) {
                HStack {
                    ForEach(weekdaySymbols, id: \.self) { symbol in
                        Text(symbol)
                            .font(WPFont.caption)
                            .foregroundStyle(palette.inkSoft)
                            .frame(maxWidth: .infinity)
                    }
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 6) {
                    ForEach(gridDays, id: \.self) { day in
                        if let day {
                            dayCell(day)
                        } else {
                            Color.clear.frame(height: 46)
                        }
                    }
                }
            }
        }
    }

    private var weekdaySymbols: [String] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.veryShortWeekdaySymbols
    }

    /// Days of the displayed month, padded with nils so the first lands on the
    /// correct weekday column.
    private var gridDays: [Date?] {
        guard let interval = calendar.dateInterval(of: .month, for: monthAnchor) else { return [] }
        let firstWeekday = calendar.component(.weekday, from: interval.start) - 1
        let dayCount = calendar.range(of: .day, in: .month, for: monthAnchor)?.count ?? 30

        var result: [Date?] = Array(repeating: nil, count: firstWeekday)
        for offset in 0..<dayCount {
            result.append(calendar.date(byAdding: .day, value: offset, to: interval.start))
        }
        return result
    }

    private func dayCell(_ date: Date) -> some View {
        // Use noon so DayKey.of maps to the correct calendar day. The grid
        // generates dates at midnight (00:00), which is before dayStartHour (6),
        // so DayKey.of would map it to the *previous* logical day — shifting
        // every cell back by one and showing July 31 data on the August 1 cell.
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date
        let key = settings.dayKey(for: noon)
        let events = allEvents.filter { $0.dayKey == key }
        let mood = eveningMood(in: events)
        let hasData = !events.isEmpty
        let hasSleep = events.contains { $0.kind == .sleep && !$0.tags.contains(EventTag.noneReported) }
        let isFuture = date > .now

        return Button {
            selectedDayKey = key
        } label: {
            ZStack {
                // A future day is not a missed day. Only days that have already
                // happened get the dashed "unlogged" outline; days still to come
                // render as plain empty space, so the calendar never implies you
                // failed to log tomorrow.
                if isFuture {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(palette.shallow.opacity(0.25))
                } else {
                    WaterFillBar(
                        value: mood.map { Double($0 - 1) / 4.0 },
                        accent: palette.mood
                    )
                }

                VStack(spacing: 2) {
                    Text("\(calendar.component(.day, from: date))")
                        .font(WPFont.chipNumeral)
                        .foregroundStyle(mood == nil ? palette.inkSoft : palette.ink)

                    // "Logged at all" ring — distinguishes a day that was
                    // answered but has no mood from one never touched.
                    if hasData && mood == nil {
                        Circle()
                            .strokeBorder(palette.water, lineWidth: 2)
                            .frame(width: 6, height: 6)
                    } else if hasData && !hasSleep {
                        // Soft cue that overnight sleep is still missing.
                        Image(systemName: "moon")
                            .font(.system(size: 7, weight: .semibold))
                            .foregroundStyle(palette.sleep.opacity(0.85))
                    }
                }
            }
            .frame(height: 46)
        }
        .buttonStyle(.plain)
        .disabled(isFuture)
        .accessibilityLabel(DayKey.displayLabel(for: key))
        .accessibilityValue(mood.map { "mood \($0) of 5" } ?? (hasData ? "logged, no mood" : "not logged"))
    }

    private func eveningMood(in events: [LogEvent]) -> Int? {
        events.first { $0.kind == .mood && $0.dayPart != .morning }?.intensity
    }

    private var legend: some View {
        HStack(spacing: 16) {
            legendItem(color: palette.mood, label: "mood")
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(palette.inkSoft.opacity(0.5),
                                  style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
                    .frame(width: 14, height: 14)
                Text("not logged")
                    .font(WPFont.caption)
                    .foregroundStyle(palette.inkSoft)
            }
        }
    }

    private func legendItem(color: Color, label: String) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3)
                .fill(color)
                .frame(width: 14, height: 14)
            Text(label)
                .font(WPFont.caption)
                .foregroundStyle(palette.inkSoft)
        }
    }
}

