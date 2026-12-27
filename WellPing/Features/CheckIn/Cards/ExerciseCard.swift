import SwiftUI
import SwiftData

/// Exercise — confirm what Health found, add what it missed.
///
/// The design always intended this card to be *confirmation* rather than entry
/// ("Health says a 32-min run. Right?"), and the registry has had an `.exercise`
/// entry since the beginning — but its `checkInCard` returned `EmptyView`, so
/// with no Fitbit connected there was no way to record a gym session at all.
///
/// Two halves, deliberately separate:
///
/// - **Imported workouts** are read straight from the store and shown read-only.
///   They never enter the draft, because committing would rewrite them as manual
///   and the importer's `externalID` dedupe would then never skip them again —
///   permanently laundering a machine record into a human one.
/// - **Manual sessions** live in the draft. Type and duration, as chips.
struct ExerciseCard: View {
    @Environment(\.palette) private var palette
    @Environment(\.logStore) private var store
    @Bindable var draft: CheckInDraft

    @State private var isAdding = false
    @State private var newSession = CheckInDraft.ExerciseDraft()
    @State private var isEditingSteps = false
    @State private var isAddingType = false
    @State private var newTypeName = ""
    private let settings = AppSettings.shared

    private var accent: Color { palette.exercise }

    private var imported: [LogEvent] {
        (store?.events(on: draft.dayKey, kind: .exercise) ?? [])
            .filter { $0.source != .manual && !$0.tags.contains(EventTag.noneReported) }
    }

    /// Steps from Health / Google Fit only — never the hand-entered draft value.
    private var importedSteps: Int? {
        (store?.events(on: draft.dayKey, kind: .steps) ?? [])
            .filter { $0.source != .manual }
            .compactMap(\.amount)
            .max()
            .map(Int.init)
    }

    var body: some View {
        CheckInCardScaffold(
            kind: .exercise,
            subtitle: "Anything that got you moving?",
            noneLabel: draft.exercises.isEmpty && imported.isEmpty ? "Didn't exercise" : nil,
            draft: draft
        ) {
            VStack(alignment: .leading, spacing: 12) {
                stepsSection

                ForEach(imported) { event in
                    importedRow(event)
                }

                ForEach(draft.exercises) { session in
                    manualRow(session)
                }

                if isAdding {
                    entryForm
                } else {
                    PixelButton(title: "+ Add a session", style: .secondary) {
                        newSession = CheckInDraft.ExerciseDraft()
                        isAdding = true
                    }
                }
            }
        }
        .alert("Add an exercise type", isPresented: $isAddingType) {
            TextField("e.g. swim", text: $newTypeName)
            Button("Add") {
                settings.addCustomExerciseType(newTypeName)
                let added = newTypeName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !added.isEmpty { newSession.type = added }
                newTypeName = ""
            }
            Button("Cancel", role: .cancel) { newTypeName = "" }
        } message: {
            Text("It’ll show up as a chip whenever you log exercise.")
        }
    }

    // MARK: Steps

    /// Steps are their own signal, not exercise — but they belong on this card,
    /// because "did I move today" is one question and splitting it across two
    /// places is how a number nobody looks at gets collected.
    @ViewBuilder
    private var stepsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let importedSteps {
                stepsBanner(count: importedSteps, source: "Health")
            } else if let manual = draft.manualSteps, manual > 0, !isEditingSteps {
                Button {
                    isEditingSteps = true
                } label: {
                    stepsBanner(count: manual, source: "entered")
                }
                .buttonStyle(.plain)
            } else if !isEditingSteps {
                Button {
                    isEditingSteps = true
                    if draft.manualSteps == nil { draft.manualSteps = 5_000 }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "shoeprints.fill")
                            .foregroundStyle(palette.steps)
                        Text("Add step count")
                            .font(WPFont.body)
                            .foregroundStyle(palette.ink)
                        Spacer()
                        Image(systemName: "plus.circle.fill")
                            .foregroundStyle(palette.steps)
                    }
                    .padding(10)
                    .background {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(palette.steps.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    }
                }
                .buttonStyle(.plain)
            }

            if isEditingSteps {
                stepsEditor
            }
        }
    }

    private func stepsBanner(count: Int, source: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "shoeprints.fill")
                .foregroundStyle(palette.steps)
            Text(count.formatted(.number.grouping(.automatic)))
                .font(WPFont.bodyBold)
                .foregroundStyle(palette.ink)
            Text("steps")
                .font(WPFont.caption)
                .foregroundStyle(palette.inkSoft)
            Spacer()
            Text(source)
                .font(WPFont.caption)
                .foregroundStyle(palette.inkSoft)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background { Capsule().fill(palette.steps.opacity(0.25)) }
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: 8).fill(palette.steps.opacity(palette.isDark ? 0.10 : 0.14))
        }
    }

    private var stepsEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(importedSteps == nil
                   ? "How many steps today?"
                   : "Health already has a count — enter one only if you want a floor when Health is missing.")
                .font(WPFont.caption)
                .foregroundStyle(palette.inkSoft)

            HStack(spacing: 6) {
                ForEach([3_000, 5_000, 7_500, 10_000, 12_000], id: \.self) { n in
                    PixelChip(
                        title: n >= 10_000 ? "\(n / 1000)k" : "\(n)",
                        accent: palette.steps,
                        isOn: draft.manualSteps == n
                    ) {
                        draft.clearNone(.steps)
                        draft.manualSteps = n
                    }
                }
            }

            HStack(spacing: 12) {
                Button {
                    draft.clearNone(.steps)
                    draft.manualSteps = max(0, (draft.manualSteps ?? 0) - 500)
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.title2)
                        .foregroundStyle(palette.steps)
                }
                .buttonStyle(.plain)

                Text((draft.manualSteps ?? 0).formatted(.number.grouping(.automatic)))
                    .font(WPFont.bigNumeral)
                    .foregroundStyle(palette.ink)
                    .frame(minWidth: 80)

                Button {
                    draft.clearNone(.steps)
                    draft.manualSteps = (draft.manualSteps ?? 0) + 500
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.title2)
                        .foregroundStyle(palette.steps)
                }
                .buttonStyle(.plain)

                Spacer()

                PixelButton(title: "Done", style: .secondary) {
                    if (draft.manualSteps ?? 0) <= 0 { draft.manualSteps = nil }
                    isEditingSteps = false
                }
            }
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: 8).fill(palette.steps.opacity(palette.isDark ? 0.10 : 0.14))
        }
    }

    // MARK: Rows

    private func importedRow(_ event: LogEvent) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.seal.fill")
                .foregroundStyle(accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.label ?? "workout")
                    .font(WPFont.body)
                    .foregroundStyle(palette.ink)
                Text("\(Int(event.amount ?? event.durationMinutes ?? 0)) min · from Health")
                    .font(WPFont.caption)
                    .foregroundStyle(palette.inkSoft)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
    }

    private func manualRow(_ session: CheckInDraft.ExerciseDraft) -> some View {
        HStack(spacing: 10) {
            Text(session.type)
                .font(WPFont.body)
                .foregroundStyle(palette.ink)
            Text("\(session.minutes) min")
                .font(WPFont.caption)
                .foregroundStyle(palette.inkSoft)
            Text(session.dayPart.label.lowercased())
                .font(WPFont.caption)
                .foregroundStyle(palette.inkSoft)
            Spacer(minLength: 0)
            Button {
                draft.exercises.removeAll { $0.id == session.id }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(palette.inkSoft.opacity(0.6))
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 3)
    }

    // MARK: Entry

    /// Reads `customExerciseTypes` so SwiftUI refreshes when a type is added.
    private var exerciseTypeChips: [String] {
        _ = settings.customExerciseTypes
        return CheckInDraft.ExerciseDraft.types
    }

    private var entryForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            FlowLayout(spacing: 6) {
                ForEach(exerciseTypeChips, id: \.self) { type in
                    PixelChip(title: type, accent: accent, isOn: newSession.type == type) {
                        newSession.type = type
                    }
                }
                PixelChip(title: "+ type", accent: accent, isOn: false) {
                    isAddingType = true
                }
            }

            HStack(spacing: 6) {
                ForEach([15, 30, 45, 60, 90], id: \.self) { minutes in
                    PixelChip(
                        title: minutes >= 60 ? "\(minutes / 60)h" : "\(minutes)m",
                        accent: accent,
                        isOn: newSession.minutes == minutes
                    ) {
                        newSession.minutes = minutes
                    }
                }
            }

            HStack(spacing: 6) {
                ForEach(DayPart.allCases, id: \.self) { part in
                    PixelChip(title: part.label, accent: accent, isOn: newSession.dayPart == part) {
                        newSession.dayPart = part
                    }
                }
            }

            HStack(spacing: 10) {
                PixelButton(title: "Add", style: .primary, accent: accent) {
                    draft.clearNone(.exercise)
                    draft.exercises.append(newSession)
                    isAdding = false
                }
                PixelButton(title: "Cancel", style: .ghost) { isAdding = false }
            }
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 8).fill(accent.opacity(palette.isDark ? 0.10 : 0.12))
        }
    }
}
