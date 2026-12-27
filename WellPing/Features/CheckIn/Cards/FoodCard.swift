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
    /// Restaurant meals from the previous two days, for "rest of …" chips.
    @State private var recentOut: [EventSnapshot] = []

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
        recentOut = store.recentRestaurantMeals(before: draft.dayKey)
    }

    /// A restaurant meal this one could be the rest of.
    private struct LeftoverSource: Identifiable {
        var id: String { "\(label.lowercased())|\(place.lowercased())" }
        let label: String
        let place: String
        /// "earlier", "yesterday" or a short date.
        let when: String
    }

    /// Earlier restaurant meals today (from the draft), then the last two days.
    /// One chip per dish and place, at most three.
    private func leftoverSources(for meal: CheckInDraft.MealDraft) -> [LeftoverSource] {
        let today = draft.meals
            .filter { $0.id != meal.id && $0.hour < meal.hour && !$0.isLeftovers }
            .sorted { $0.hour > $1.hour }
            .compactMap { m -> LeftoverSource? in
                let place = m.placeName.trimmingCharacters(in: .whitespacesAndNewlines)
                let label = m.label.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !place.isEmpty, !label.isEmpty else { return nil }
                return LeftoverSource(label: label, place: place, when: "earlier")
            }
        let yesterday = DayKey.offset(draft.dayKey, by: -1)
        let before = recentOut
            .filter { !$0.tags.contains(EventTag.leftovers) }
            .compactMap { e -> LeftoverSource? in
                guard let place = e.placeName, let label = e.label, !label.isEmpty else { return nil }
                let when = e.dayKey == yesterday ? "yesterday" : DayKey.displayLabel(for: e.dayKey)
                return LeftoverSource(label: label, place: place, when: when)
            }
        var seen = Set<String>()
        return (today + before).filter { seen.insert($0.id).inserted }.prefix(3).map { $0 }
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

            portionRow(at: index)
            leftoversRow(at: index)
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(palette.food.opacity(palette.isDark ? 0.10 : 0.12))
        }
    }

    private func portionRow(at index: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("how much?")
                .font(WPFont.caption)
                .foregroundStyle(palette.inkSoft)
            HStack(spacing: 8) {
                ForEach(CheckInDraft.MealDraft.portions, id: \.value) { option in
                    PixelChip(
                        title: option.title,
                        accent: palette.food,
                        isOn: draft.meals[index].portion == option.value
                    ) {
                        draft.meals[index].portion = option.value
                    }
                }
            }
        }
    }

    /// Marked leftovers: one chip to undo. Otherwise: "rest of …" chips from
    /// recent restaurant meals; tapping one fills in the dish and the place.
    @ViewBuilder
    private func leftoversRow(at index: Int) -> some View {
        let meal = draft.meals[index]
        if meal.isLeftovers {
            VStack(alignment: .leading, spacing: 6) {
                Text("leftovers")
                    .font(WPFont.caption)
                    .foregroundStyle(palette.inkSoft)
                PixelChip(
                    title: "rest of \(meal.label) · \(meal.placeName)",
                    accent: palette.food,
                    isOn: true
                ) {
                    draft.meals[index].isLeftovers = false
                }
            }
        } else {
            let sources = leftoverSources(for: meal)
            if !sources.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("leftovers?")
                        .font(WPFont.caption)
                        .foregroundStyle(palette.inkSoft)
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(sources) { source in
                                PixelChip(
                                    title: "rest of \(source.label) · \(source.place) · \(source.when)",
                                    accent: palette.food,
                                    isOn: false
                                ) {
                                    draft.meals[index].label = source.label
                                    draft.meals[index].placeName = source.place
                                    draft.meals[index].isLeftovers = true
                                }
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
            }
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
