import SwiftUI

/// Card 6. Food — tap meal times on the day track, then name what and where.
///
/// No home/out/takeout chips: naming a restaurant means you ate out; leaving it
/// blank means home. That is the only distinction the restaurant analysis needs,
/// and asking for a mode on every meal was noise.
struct FoodCard: View {
    @Environment(\.palette) private var palette
    @Environment(\.logStore) private var store
    @Bindable var draft: CheckInDraft

    @State private var selection: UUID?

    /// Built once per appearance, not per keystroke. Autosave writes the meal
    /// you are typing back to the store every few hundred milliseconds, so a
    /// live read would offer your own half-typed word as the top suggestion.
    @State private var foodTrie = PrefixTrie()
    @State private var placeTrie = PrefixTrie()

    private var travel: TravelDayContext {
        TravelDayContext(dayKey: draft.dayKey, extraLegs: draft.flights.map(\.asLeg))
    }

    var body: some View {
        CheckInCardScaffold(
            kind: .food,
            subtitle: "Tap when you ate, then say what.",
            draft: draft
        ) {
            VStack(alignment: .leading, spacing: 14) {
                PointEditor(
                    points: Binding(
                        get: { draft.meals.map(\.asPoint) },
                        set: { applyPoints($0) }
                    ),
                    selection: $selection,
                    accent: palette.food,
                    emptyHint: "tap the timeline to mark a meal",
                    travel: travel
                )

                if let caption = travel.clockCaption {
                    Text(caption)
                        .font(WPFont.caption)
                        .foregroundStyle(palette.inkSoft)
                }

                if let index = selectedIndex {
                    mealFields(at: index)
                } else if !draft.meals.isEmpty {
                    Text("select a meal to name it")
                        .font(WPFont.caption)
                        .foregroundStyle(palette.inkSoft)
                }
            }
        }
        .onAppear(perform: loadHistory)
    }

    private func loadHistory() {
        guard let store else { return }
        foodTrie = store.foodTrie()
        placeTrie = store.placeTrie()
    }

    private var selectedIndex: Int? {
        guard let selection else { return nil }
        return draft.meals.firstIndex { $0.id == selection }
    }

    /// Keep label/place for points whose id survived; new taps start blank.
    private func applyPoints(_ points: [HourPoint]) {
        draft.clearNone(.food)
        let previous = Dictionary(uniqueKeysWithValues: draft.meals.map { ($0.id, $0) })
        draft.meals = points.map { point in
            if var existing = previous[point.id] {
                existing.hour = point.hour
                return existing
            }
            return .init(id: point.id, hour: point.hour)
        }
    }

    // MARK: Selected meal fields

    private func mealFields(at index: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TypeAheadField(
                text: $draft.meals[index].label,
                placeholder: "what did you eat?",
                trie: foodTrie
            )

            TypeAheadField(
                text: $draft.meals[index].placeName,
                placeholder: "restaurant (optional)",
                trie: placeTrie
            )
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(palette.food.opacity(palette.isDark ? 0.10 : 0.12))
        }
    }
}

/// A text field with prefix completions from your own history underneath.
///
/// Its own view so the completions are recomputed from the binding on every
/// keystroke, independent of whatever else the card happens to re-render.
private struct TypeAheadField: View {
    @Environment(\.palette) private var palette

    @Binding var text: String
    let placeholder: String
    let trie: PrefixTrie

    private var completions: [String] { trie.completions(for: text, limit: 3) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(placeholder, text: $text)
                .font(WPFont.body)
                .autocorrectionDisabled()
                .padding(10)
                .background { RoundedRectangle(cornerRadius: 6).fill(palette.shallow.opacity(0.5)) }
            if !completions.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(completions, id: \.self) { completion in
                            PixelChip(title: completion, accent: palette.food, isOn: false) {
                                text = completion
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }
}

/// Morning card. Pre-filled from HealthKit when available.
///
/// After a red-eye, bedtime is origin time and wake is destination time —
/// "10pm New York, 7am London" — because those are the clocks you actually
/// saw. Duration is elapsed time between the two instants, not a same-zone
/// clock subtraction.
struct SleepCard: View {
    @Environment(\.palette) private var palette
    @Bindable var draft: CheckInDraft

    private var travel: TravelDayContext {
        TravelDayContext(dayKey: draft.dayKey, extraLegs: draft.flights.map(\.asLeg))
    }

    var body: some View {
        CheckInCardScaffold(
            kind: .sleep,
            subtitle: sleepSubtitle,
            draft: draft
        ) {
            VStack(alignment: .leading, spacing: 16) {
                if let hours = sleepHours {
                    HStack(spacing: 10) {
                        Image(systemName: "moon.zzz.fill")
                            .foregroundStyle(palette.sleep)
                        Text(String(format: "%.1f hours", hours))
                            .font(WPFont.bigNumeral)
                            .foregroundStyle(palette.ink)
                    }
                }
                DatePicker(bedLabel, selection: Binding(
                    get: { draft.bedTime ?? defaultBedTime }, set: { draft.bedTime = $0 }
                ), displayedComponents: .hourAndMinute)
                    .font(WPFont.body)
                    .environment(\.timeZone, travel.bedZone)
                    .environment(\.calendar, WallClock.calendar(travel.bedZone))
                DatePicker(wakeLabel, selection: Binding(
                    get: { draft.wakeTime ?? defaultWakeTime }, set: { draft.wakeTime = $0 }
                ), displayedComponents: .hourAndMinute)
                    .font(WPFont.body)
                    .environment(\.timeZone, travel.wakeZone)
                    .environment(\.calendar, WallClock.calendar(travel.wakeZone))
            }
        }
        .onAppear(perform: seedDefaultsIfNeeded)
    }

    /// Untouched pickers still need to commit: DatePicker bindings show defaults
    /// without writing them into the draft until the wheel moves. Seed once on
    /// appear so Submit / autosave persist what the user already sees.
    private func seedDefaultsIfNeeded() {
        if draft.bedTime == nil { draft.bedTime = defaultBedTime }
        if draft.wakeTime == nil { draft.wakeTime = defaultWakeTime }
    }

    private var sleepSubtitle: String {
        if travel.bedZone.identifier != travel.wakeZone.identifier {
            let from = TimeZoneCatalog.city(travel.bedZone.identifier)
            let to = TimeZoneCatalog.city(travel.wakeZone.identifier)
            return "Bed in \(from) time, woke in \(to) time."
        }
        return "How'd you sleep?"
    }

    private var bedLabel: String {
        guard travel.bedZone.identifier != travel.wakeZone.identifier else { return "Bed" }
        return "Bed · \(TimeZoneCatalog.city(travel.bedZone.identifier))"
    }

    private var wakeLabel: String {
        guard travel.bedZone.identifier != travel.wakeZone.identifier else { return "Woke" }
        return "Woke · \(TimeZoneCatalog.city(travel.wakeZone.identifier))"
    }

    /// Elapsed time between the two instants, using each picker's zone.
    private var sleepHours: Double? {
        guard let bed = draft.bedTime, let wake = draft.wakeTime else { return nil }
        let bedHM = WallClock.hourMinute(of: bed, in: travel.bedZone)
        let wakeHM = WallClock.hourMinute(of: wake, in: travel.wakeZone)
        guard let wakeDate = WallClock.instant(
            dayKey: draft.dayKey, hour: wakeHM.hour, minute: wakeHM.minute, zone: travel.wakeZone
        ) else { return nil }
        for offset in [0, -1, -2] {
            guard let key = DayKey.offset(draft.dayKey, by: offset),
                  let bedDate = WallClock.instant(
                    dayKey: key, hour: bedHM.hour, minute: bedHM.minute, zone: travel.bedZone
                  )
            else { continue }
            let hours = wakeDate.timeIntervalSince(bedDate) / 3600
            if hours >= 0 && hours <= 18 { return hours }
        }
        return nil
    }

    private var defaultBedTime: Date {
        let previous = DayKey.offset(draft.dayKey, by: -1) ?? draft.dayKey
        return WallClock.instant(dayKey: previous, hour: 22, minute: 0, zone: travel.bedZone)
            ?? Date()
    }

    private var defaultWakeTime: Date {
        WallClock.instant(dayKey: draft.dayKey, hour: 7, minute: 30, zone: travel.wakeZone)
            ?? Date()
    }
}
