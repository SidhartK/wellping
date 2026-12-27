import SwiftUI

/// Caffeine — painted as the windows you sipped over, one span per drink.
///
/// Each span defaults to a full coffee (the usual moka pot ≈ 100mg). Tap the
/// chip under a span to cycle coffee/tea and full/half. Tea is 2 tsp black tea
/// steeped in a cup with milk (~50mg full).
struct CaffeineCard: View {
    @Environment(\.palette) private var palette
    @Bindable var draft: CheckInDraft

    var body: some View {
        CheckInCardScaffold(
            kind: .caffeine,
            subtitle: "Drag a window for each drink. Tap the chip to change coffee/tea or half.",
            noneLabel: draft.caffeineEntries.isEmpty ? "No caffeine today" : nil,
            draft: draft
        ) {
            VStack(alignment: .leading, spacing: 10) {
                SpanEditor(
                    spans: Binding(
                        get: { draft.caffeineEntries.map(\.asSpan) },
                        set: { applySpans($0) }
                    ),
                    accent: palette.caffeine,
                    emptyHint: "drag a window for each drink",
                    travel: TravelDayContext(
                        dayKey: draft.dayKey, extraLegs: draft.flights.map(\.asLeg)
                    )
                )
                if let caption = TravelDayContext(
                    dayKey: draft.dayKey, extraLegs: draft.flights.map(\.asLeg)
                ).clockCaption {
                    Text(caption)
                        .font(WPFont.caption)
                        .foregroundStyle(palette.inkSoft)
                }

                if !draft.caffeineEntries.isEmpty {
                    drinkChips
                    let mg = Int(draft.caffeineEntries.reduce(0) { $0 + $1.mg }.rounded())
                    Text("☕ \(draft.caffeineEntries.count) drink\(draft.caffeineEntries.count == 1 ? "" : "s") · ~\(mg)mg")
                        .font(WPFont.caption)
                        .foregroundStyle(palette.inkSoft)
                }
            }
        }
    }

    /// One tappable chip per span — cycles coffee/tea × full/half.
    private var drinkChips: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(draft.caffeineEntries) { entry in
                HStack(spacing: 8) {
                    Text(timeRange(entry))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.inkSoft)
                        .frame(width: 90, alignment: .leading)

                    PixelChip(
                        title: entry.chipLabel,
                        accent: palette.caffeine,
                        isOn: true
                    ) {
                        cycle(entry.id)
                    }

                    Text("~\(Int(entry.mg.rounded()))mg")
                        .font(WPFont.caption)
                        .foregroundStyle(palette.inkSoft)

                    Spacer(minLength: 0)
                }
            }
        }
    }

    /// Keep drink/servings for spans whose id survived the edit; new spans
    /// default to a full coffee.
    private func applySpans(_ spans: [HourSpan]) {
        draft.clearNone(.caffeine)
        let previous = Dictionary(uniqueKeysWithValues: draft.caffeineEntries.map { ($0.id, $0) })
        draft.caffeineEntries = spans.map { span in
            if let existing = previous[span.id] {
                return CheckInDraft.CaffeineDraft(
                    id: span.id,
                    start: span.start,
                    end: span.end,
                    drink: existing.drink,
                    servings: existing.servings
                )
            }
            return CheckInDraft.CaffeineDraft(span: span)
        }
    }

    private func cycle(_ id: UUID) {
        guard let index = draft.caffeineEntries.firstIndex(where: { $0.id == id }) else { return }
        draft.clearNone(.caffeine)
        draft.caffeineEntries[index].cycleDrink()
    }

    private func timeRange(_ entry: CheckInDraft.CaffeineDraft) -> String {
        "\(clock(entry.lo))–\(clock(entry.hi))"
    }

    private func clock(_ hour: Double) -> String {
        let h = Int(hour) % 24
        let m = Int((hour.truncatingRemainder(dividingBy: 1)) * 60)
        let period = h >= 12 ? "p" : "a"
        let twelve = h % 12 == 0 ? 12 : h % 12
        return m == 0 ? "\(twelve)\(period)" : String(format: "%d:%02d%@", twelve, m, period)
    }
}

/// Naps, on the same timeline as everything else time-shaped.
///
/// This used to be a pair of `DatePicker`s and an "+ Add nap" button — three
/// separate interaction models for the same question that fatigue and caffeine
/// already answered by dragging. One control, one mental model.
struct NapCard: View {
    @Environment(\.palette) private var palette
    @Bindable var draft: CheckInDraft

    var body: some View {
        CheckInCardScaffold(
            kind: .nap,
            subtitle: "Drag when you were asleep.",
            noneLabel: draft.napSpans.isEmpty ? "No naps" : nil,
            draft: draft
        ) {
            VStack(alignment: .leading, spacing: 10) {
                SpanEditor(
                    spans: Binding(
                        get: { draft.napSpans },
                        set: { draft.clearNone(.nap); draft.napSpans = $0 }
                    ),
                    accent: palette.sleep,
                    emptyHint: "drag when you were asleep",
                    travel: TravelDayContext(
                        dayKey: draft.dayKey, extraLegs: draft.flights.map(\.asLeg)
                    )
                )
                if let caption = TravelDayContext(
                    dayKey: draft.dayKey, extraLegs: draft.flights.map(\.asLeg)
                ).clockCaption {
                    Text(caption)
                        .font(WPFont.caption)
                        .foregroundStyle(palette.inkSoft)
                }

                if !draft.napSpans.isEmpty {
                    let minutes = Int(draft.napSpans.reduce(0) { $0 + $1.hours } * 60)
                    Text("\(minutes) min napped")
                        .font(WPFont.caption)
                        .foregroundStyle(palette.inkSoft)
                }
            }
        }
    }
}
