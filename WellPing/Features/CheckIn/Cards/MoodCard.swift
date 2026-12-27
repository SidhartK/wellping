import SwiftUI

/// Card 1. One tap, then auto-advance.
///
/// Mood goes first because it is the cheapest question and one of the two
/// outcome variables — if the user bails out after one card, this is the one
/// worth having.
struct MoodCard: View {
    @Environment(\.palette) private var palette
    @Environment(\.logStore) private var store
    @Bindable var draft: CheckInDraft
    @State private var listEpoch = 0

    private var loggedMoods: [LogEvent] {
        _ = listEpoch
        return (store?.events(on: draft.dayKey, kind: .mood) ?? [])
            .filter { !$0.tags.contains(EventTag.noneReported) }
            .sorted { $0.startAt < $1.startAt }
    }

    var body: some View {
        CheckInCardScaffold(
            kind: .mood,
            subtitle: draft.mode == .morning ? "How are you starting the day?" : "How are you, in a word?",
            draft: draft
        ) {
            VStack(alignment: .leading, spacing: 12) {
                EmotionPicker(selected: draft.moodEmotion) { draft.moodEmotion = $0 }

                if !loggedMoods.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("already logged")
                            .font(WPFont.caption)
                            .foregroundStyle(palette.inkSoft)
                        ForEach(loggedMoods) { event in
                            loggedRow(event)
                        }
                    }
                }
            }
        }
    }

    private func loggedRow(_ event: LogEvent) -> some View {
        let emotion = event.label.flatMap(Emotion.init(label:))
        return HStack(spacing: 8) {
            if let emotion {
                Image(systemName: emotion.symbol)
                    .font(.system(size: 12))
                    .foregroundStyle(emotion.color.contrastingInk)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(emotion.color))
                Text(emotion.label)
                    .font(WPFont.body)
                    .foregroundStyle(palette.ink)
            } else {
                Text(event.label ?? "mood")
                    .font(WPFont.body)
                    .foregroundStyle(palette.ink)
            }
            Spacer(minLength: 0)
            Button {
                delete(event)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(palette.inkSoft.opacity(0.6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove this mood")
        }
        .padding(.vertical, 2)
    }

    private func delete(_ event: LogEvent) {
        let wasCheckInPick = event.tags.contains(EventTag.checkIn)
            && event.label == draft.moodEmotion?.rawValue
        store?.delete(event)
        if wasCheckInPick {
            draft.moodEmotion = nil
        }
        listEpoch += 1
    }
}

/// Card 2. Fatigue by day-part.
///
/// **This is the app's primary outcome variable.** The user is asymptomatic for
/// their allergens, so a reaction shows up here rather than as an acute symptom.
///
/// Four day-parts rather than hourly chips: reconstructing seventeen hourly
/// fatigue values at 11pm invents data, and invented data in the outcome
/// variable would poison every correlation downstream.
struct FatigueCard: View {
    @Environment(\.palette) private var palette
    @Bindable var draft: CheckInDraft

    var body: some View {
        CheckInCardScaffold(
            kind: .fatigue,
            subtitle: "Drag across the stretches you felt tired.",
            noneLabel: draft.fatigueSpans.isEmpty ? "Wasn't tired" : nil,
            draft: draft
        ) {
            SpanEditor(
                spans: Binding(
                    get: { draft.fatigueSpans },
                    set: { draft.clearNone(.fatigue); draft.fatigueSpans = $0 }
                ),
                accent: palette.fatigue,
                emptyHint: "drag across the stretches you were tired",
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
        }
    }
}

/// Card 3. Two toggles.
///
/// Deliberately binary — the dose does not vary day to day, so asking for mg
/// would cost taps for no variance. What matters analytically is not today's
/// boolean but **14-day adherence**: iron and vitamin D correct deficiency over
/// weeks, and both are direct causes of fatigue, so they are confounders the
/// restaurant analysis has to control for. The window is derived in
/// `DerivedFeatures`; this card only records the daily fact.
struct SupplementCard: View {
    @Environment(\.palette) private var palette
    @Bindable var draft: CheckInDraft

    var body: some View {
        CheckInCardScaffold(
            kind: .supplement,
            subtitle: "Did you take them?",
            draft: draft
        ) {
            VStack(spacing: 12) {
                toggleRow(title: "Iron", value: $draft.ironTaken)
                toggleRow(title: "Vitamin D", value: $draft.vitaminDTaken)
            }
        }
    }

    private func toggleRow(title: String, value: Binding<Bool?>) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(WPFont.bodyBold)
                .foregroundStyle(palette.ink)
            Spacer()
            PixelChip(title: "yes", accent: palette.supplement, isOn: value.wrappedValue == true) {
                draft.clearNone(.supplement)
                value.wrappedValue = value.wrappedValue == true ? nil : true
            }
            PixelChip(title: "no", accent: palette.inkSoft, isOn: value.wrappedValue == false) {
                draft.clearNone(.supplement)
                value.wrappedValue = value.wrappedValue == false ? nil : false
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(
            value.wrappedValue.map { $0 ? "taken" : "not taken" } ?? "not answered"
        )
    }
}
