import SwiftUI

/// The check-in, as one continuous scroll.
///
/// Every visible signal's card is stacked top to bottom — you scroll rather than
/// tap Next, so you can answer in any order, skip freely by scrolling past, and
/// see the whole thing at once. Order still puts the cheapest, most valuable
/// questions first (mood, sleep, fatigue) so a half-finished scroll still leaves
/// good data.
///
/// **Answers are saved as you enter them**, by `DraftAutosaver` — not on submit,
/// and not only on dismiss. Closing the app mid-check-in loses nothing, and
/// anything entered at lunch is already there when the evening flow opens.
///
/// **Optional cards start hidden.** Nap, gym and travel are not daily questions,
/// so they live behind the pinned "+" bar at the bottom rather than as cards you
/// scroll past every night.
struct CheckInFlow: View {
    @Environment(\.palette) private var palette
    @Environment(\.logStore) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var draft: CheckInDraft
    @State private var autosaver: DraftAutosaver?
    @State private var isPickingCard = false
    @State private var hasFinalized = false

    private let settings = AppSettings.shared

    init(draft: CheckInDraft) {
        _draft = State(initialValue: draft)
    }

    /// Optional cards the user has pinned for good, from settings.
    private var pinnedKinds: Set<EventKind> {
        Set(settings.visibleOptionalKinds.map(EventKind.init(rawValue:)))
    }

    private var visibleKinds: [EventKind] {
        draft.visibleKinds(pinned: pinnedKinds)
    }

    /// Optional cards for this mode that are not currently on screen.
    private var addableKinds: [EventKind] {
        let shown = Set(visibleKinds)
        return CheckInDraft.optionalKinds(for: draft.mode).filter { !shown.contains($0) }
    }

    var body: some View {
        ZStack {
            SkyBackground()

            VStack(spacing: 0) {
                header

                ScrollView {
                    VStack(spacing: 14) {
                        ForEach(visibleKinds, id: \.self) { kind in
                            GlassCard {
                                SignalRegistry.ui(for: kind).checkInCard(draft)
                            }
                        }
                        doneSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        // Pinned rather than at the end of the scroll: an "add a card" control
        // you have to scroll to the bottom to reach is a control you forget
        // exists. Hidden entirely for focused (sleep-only) check-ins.
        .safeAreaInset(edge: .bottom) {
            if draft.focusKinds == nil { addBar }
        }
        .onAppear(perform: startAutosaving)
        .onDisappear(perform: abandonIfNeeded)
        .sheet(isPresented: $isPickingCard) {
            CardPicker(kinds: addableKinds, pinned: pinnedKinds) { kind, pin in
                draft.addedKinds.insert(kind)
                if pin {
                    var pinnedSet = settings.visibleOptionalKinds
                    pinnedSet.insert(kind.rawValue)
                    settings.visibleOptionalKinds = pinnedSet
                }
            }
            .presentationDetents([.medium])
        }
    }

    // MARK: Header

    private var header: some View {
        HStack {
            Button { closeWithoutSubmitting() } label: {
                Text("close")
                    .font(WPFont.caption)
                    .frosted()
            }
            .buttonStyle(.plain)

            Spacer()

            VStack(spacing: 1) {
                Text(headerLabel)
                    .font(WPFont.cardTitle)
                    .foregroundStyle(.white)
                    .frosted()
                if let zoneNote {
                    Text(zoneNote)
                        .font(.system(size: 10, design: .monospaced))
                        .frosted()
                }
            }

            Spacer()

            Button {
                submit(); dismiss()
            } label: {
                Text("submit")
                    .font(WPFont.caption)
                    .frosted()
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private var headerLabel: String {
        let isBackfill = draft.dayKey != settings.todayKey || settings.isPastMidnight
        if draft.focusKinds == Set([.sleep]) {
            if isBackfill { return DayKey.displayLabel(for: draft.dayKey) }
            return draft.hasContent(for: .sleep) ? "Edit sleep" : "Log sleep"
        }
        if draft.focusKinds == CheckInDraft.morningFocus {
            if isBackfill { return DayKey.displayLabel(for: draft.dayKey) }
            return "Good morning"
        }
        if isBackfill { return DayKey.displayLabel(for: draft.dayKey) }
        return draft.mode == .morning ? "Good morning" : "Evening check-in"
    }

    /// Shown when the day being logged is not home, or a flight touches it —
    /// that is exactly when "which clock am I using" stops being obvious.
    private var zoneNote: String? {
        let travel = TravelDayContext(dayKey: draft.dayKey, extraLegs: draft.flights.map(\.asLeg))
        if let caption = travel.clockCaption { return caption }
        if travel.dayZone.identifier != settings.homeZoneID {
            return TimeZoneCatalog.city(travel.dayZone.identifier)
        }
        return nil
    }

    // MARK: Add bar

    private var addBar: some View {
        HStack(spacing: 10) {
            if addableKinds.isEmpty {
                Text("every card is showing")
                    .font(WPFont.caption)
                    .foregroundStyle(palette.inkSoft)
            } else {
                Button {
                    isPickingCard = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .bold))
                        Text("add a card")
                            .font(WPFont.bodyBold)
                    }
                    .foregroundStyle(palette.foreground(on: palette.water))
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                    .background {
                        Capsule().fill(palette.water)
                    }
                }
                .buttonStyle(.plain)

                // The two or three most likely additions, one tap each.
                ForEach(addableKinds.prefix(3), id: \.self) { kind in
                    Button {
                        draft.addedKinds.insert(kind)
                    } label: {
                        Image(systemName: SignalRegistry.symbol(for: kind))
                            .font(.system(size: 14))
                            .foregroundStyle(palette.ink)
                            .frame(width: 38, height: 38)
                            .background {
                                Circle().fill(palette.foam.opacity(0.9))
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add \(SignalRegistry.title(for: kind))")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    // MARK: Submit

    private var doneSection: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("anything worth remembering?")
                    .font(WPFont.caption)
                    .foregroundStyle(palette.inkSoft)
                TextField("optional note", text: $draft.moodNote, axis: .vertical)
                    .font(WPFont.body)
                    .lineLimit(1...3)
                    .foregroundStyle(palette.ink)

                PixelButton(title: "Submit", style: .primary, accent: palette.water) {
                    submit(); dismiss()
                }
                .padding(.top, 4)

                Text("Submit records blank cards as none. Close keeps what you entered and leaves the rest unanswered.")
                    .font(WPFont.caption)
                    .foregroundStyle(palette.inkSoft)
            }
        }
    }

    // MARK: Persistence

    private func startAutosaving() {
        guard autosaver == nil, let store else { return }
        autosaver = DraftAutosaver(
            draft: draft,
            committer: CheckInCommitter(store: store, settings: settings),
            visibleKinds: { Set(draft.visibleKinds(pinned: pinnedKinds)) }
        )
    }

    /// Writes anything outstanding and applies the blank-means-none rule.
    ///
    /// Submit only. Close and a torn-down cover keep already-entered answers
    /// (autosave) but do not convert untouched cards into "none".
    private func submit() {
        guard !hasFinalized else { return }
        hasFinalized = true
        autosaver?.finalizeNow()
        autosaver?.stop()
    }

    private func closeWithoutSubmitting() {
        guard !hasFinalized else { dismiss(); return }
        hasFinalized = true
        autosaver?.abandon()
        dismiss()
    }

    private func abandonIfNeeded() {
        guard !hasFinalized else { return }
        hasFinalized = true
        autosaver?.abandon()
    }
}

/// The sheet behind the "+" — which hidden card to bring in.
private struct CardPicker: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    let kinds: [EventKind]
    let pinned: Set<EventKind>
    let onAdd: (EventKind, Bool) -> Void

    @State private var keepShowing = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(kinds, id: \.self) { kind in
                        Button {
                            onAdd(kind, keepShowing)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: SignalRegistry.symbol(for: kind))
                                    .frame(width: 24)
                                Text(SignalRegistry.title(for: kind))
                                Spacer()
                                Image(systemName: "plus.circle")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } footer: {
                    Text("These stay hidden unless you add them, or unless the day already has one logged.")
                }

                Section {
                    Toggle("Keep showing it from now on", isOn: $keepShowing)
                } footer: {
                    Text("On means the card appears in every future check-in. Off means just this one.")
                }
            }
            .navigationTitle("Add a card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
