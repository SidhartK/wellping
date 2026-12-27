import SwiftUI
import SwiftData

/// Card 4. Skipped entirely until the user defines a symptom type.
///
/// The app ships with **no symptom types**. The user is asymptomatic for their
/// allergens — reactions surface as fatigue — so a prescribed list would be a
/// card answered "none" every night forever, which is pure friction.
///
/// But the list has to be extensible, because the thing noticed in month three
/// is exactly the thing worth catching. So types are data, added in one tap,
/// and this card stays out of the way until there is something to ask about.
struct SymptomCard: View {
    @Environment(\.palette) private var palette
    @Environment(\.logStore) private var store
    @Bindable var draft: CheckInDraft

    @Query(sort: \SymptomType.createdAt) private var allTypes: [SymptomType]

    @State private var isAddingType = false
    @State private var newTypeName = ""

    private var activeTypes: [SymptomType] { allTypes.filter { !$0.isArchived } }

    var body: some View {
        CheckInCardScaffold(
            kind: .symptom,
            subtitle: activeTypes.isEmpty ? nil : "Anything to note?",
            noneLabel: activeTypes.isEmpty ? nil : "Nothing today",
            draft: draft
        ) {
            if activeTypes.isEmpty {
                emptyState
            } else {
                populated
            }
        }
        .alert("Track a new symptom", isPresented: $isAddingType) {
            TextField("e.g. brain fog", text: $newTypeName)
            Button("Add") {
                store?.addSymptomType(named: newTypeName)
                newTypeName = ""
            }
            Button("Cancel", role: .cancel) { newTypeName = "" }
        } message: {
            Text("It'll appear on this card from now on.")
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("You're not tracking any symptoms yet — that's fine. Fatigue and mood are already being recorded.")
                .font(WPFont.body)
                .foregroundStyle(palette.inkSoft)

            PixelButton(
                title: "Track a symptom",
                style: .secondary,
                icon: Sprites.cross
            ) {
                isAddingType = true
            }
        }
    }

    private var populated: some View {
        VStack(alignment: .leading, spacing: 14) {
            FlowLayout(spacing: WPMetrics.chipSpacing) {
                ForEach(activeTypes) { type in
                    PixelChip(
                        title: type.name,
                        accent: palette.symptom,
                        isOn: isSelected(type.name)
                    ) {
                        toggle(type.name)
                    }
                }
            }

            ForEach($draft.symptoms) { $symptom in
                VStack(alignment: .leading, spacing: 8) {
                    Text(symptom.typeName)
                        .font(WPFont.bodyBold)
                        .foregroundStyle(palette.ink)

                    // Onset matters for lag analysis: a 7am symptom is evidence
                    // about *yesterday's* dinner, an 8pm one about today's lunch.
                    HStack(spacing: 6) {
                        Text("started")
                            .font(WPFont.caption)
                            .foregroundStyle(palette.inkSoft)
                        ForEach(DayPart.allCases, id: \.self) { part in
                            PixelChip(
                                title: part.label,
                                accent: palette.symptom,
                                isOn: symptom.onset == part
                            ) {
                                symptom.onset = part
                            }
                        }
                    }
                }
                .padding(.top, 4)
            }

            Button {
                isAddingType = true
            } label: {
                Text("+ track another symptom")
                    .font(WPFont.caption)
                    .foregroundStyle(palette.inkSoft)
            }
            .buttonStyle(.plain)
        }
    }

    private func isSelected(_ name: String) -> Bool {
        draft.symptoms.contains { $0.typeName == name }
    }

    private func toggle(_ name: String) {
        draft.clearNone(.symptom)
        if let index = draft.symptoms.firstIndex(where: { $0.typeName == name }) {
            draft.symptoms.remove(at: index)
        } else {
            draft.symptoms.append(.init(typeName: name))
        }
    }
}

/// A simple wrapping layout for chip rows.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth == .infinity ? x : maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
