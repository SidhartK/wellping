import SwiftUI
import SwiftData

/// Home. A pixel sky for the time of day, the slime mascot, and three clear
/// actions: the time-gated primary check-in, a quick mood, and a quick symptom.
struct TankView: View {
    @Environment(\.palette) private var palette
    @Environment(\.logStore) private var store
    @Environment(DeepLinks.self) private var deepLinks

    @Query(sort: \LogEvent.startAt) private var allEvents: [LogEvent]

    @State private var activeDraft: CheckInDraft?
    @State private var showingQuickMood = false
    @State private var showingQuickSymptom = false
    private let settings = AppSettings.shared

    private var todayKey: String { settings.todayKey }
    private var timeOfDay: TimeOfDay { .now() }

    var body: some View {
        NavigationStack {
            ZStack {
                SkyBackground(timeOfDay: timeOfDay)

                ScrollView {
                    VStack(spacing: 14) {
                        hero
                        actions
                    }
                    .padding(.horizontal, 16)
                    .topBarInset()
                    .padding(.bottom, 24)
                }
                .scrollIndicators(.hidden)
            }
            .toolbar(.hidden, for: .navigationBar)
            #if DEBUG
            .onAppear {
                let a = ProcessInfo.processInfo.arguments
                if a.contains("-openCheckIn") { openEvening() }
                else if a.contains("-openSleep") { openMorning() }
                else if a.contains("-openQuickMood") { showingQuickMood = true }
            }
            #endif
            .onAppear(perform: handleDeepLink)
            .onChange(of: deepLinks.requestID) { _, _ in handleDeepLink() }
        }
        .fullScreenCover(item: $activeDraft) { draft in
            CheckInFlow(draft: draft).environment(\.logStore, store)
        }
        .sheet(isPresented: $showingQuickMood) {
            QuickMoodSheet()
                .environment(\.logStore, store)
                .presentationDetents([.height(430)])
        }
        .sheet(isPresented: $showingQuickSymptom) {
            QuickSymptomSheet()
                .environment(\.logStore, store)
                .presentationDetents([.medium])
        }
    }

    /// Presents whatever a notification tap asked for.
    ///
    /// Only one sheet or cover can be up at a time, and asking SwiftUI for a
    /// second one while the first is showing is silently dropped — leaving the
    /// flag set, so the next tap of the same button does nothing either. So an
    /// open presentation is closed first, and the route is presented once its
    /// dismissal has finished.
    private func handleDeepLink() {
        guard let route = deepLinks.consume() else { return }
        if isShowing(route) { return }

        let somethingPresented = activeDraft != nil || showingQuickMood || showingQuickSymptom
        guard somethingPresented else {
            present(route)
            return
        }
        activeDraft = nil
        showingQuickMood = false
        showingQuickSymptom = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(650))
            present(route)
        }
    }

    private func isShowing(_ route: DeepLinks.Route) -> Bool {
        switch route {
        case .quickMood:
            return showingQuickMood
        case .checkIn(let mode):
            guard let draft = activeDraft else { return false }
            return draft.mode == mode && draft.dayKey == todayKey
        }
    }

    private func present(_ route: DeepLinks.Route) {
        switch route {
        case .quickMood:         showingQuickMood = true
        case .checkIn(.morning): openMorning()
        case .checkIn(.evening): openEvening()
        }
    }

    // MARK: Hero

    private var hero: some View {
        VStack(spacing: 10) {
            SlimeMascot(size: 168)
            Text(DayKey.displayLabel(for: todayKey))
                .font(WPFont.screenTitle)
                .frosted(timeOfDay)
            Text("good \(timeOfDay.label)")
                .font(WPFont.body)
                .frosted(timeOfDay)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    // MARK: Actions

    /// Morning / sleep CTA until mid-afternoon; evening after that (and after
    /// midnight before `dayStartHour`).
    ///
    /// Uses the **device** clock on purpose: which button to show is “what am I
    /// doing right now on this phone”, not the lived travel zone. (A London
    /// timeline while you’re in New York would otherwise hide the morning check-in for
    /// the whole NY morning.)
    private var isSleepWindow: Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "en_US_POSIX")
        cal.timeZone = .current
        let hour = cal.component(.hour, from: .now)
        // Still yesterday’s logical evening after midnight, before day start.
        if hour < settings.dayStartHour { return false }
        // Keep sleep / morning available through early afternoon — noon was too early.
        return hour < 17
    }

    private var hasSleepLogged: Bool {
        store?.answerState(for: .sleep, on: todayKey) == .answered
    }

    private var primaryTitle: String {
        if isSleepWindow {
            return hasSleepLogged ? "Edit morning check-in" : "Morning check-in"
        }
        return "Evening check-in"
    }

    private var actions: some View {
        VStack(spacing: 10) {
            PixelButton(
                title: primaryTitle,
                style: .primary,
                accent: isSleepWindow ? palette.sleep : palette.water
            ) {
                if isSleepWindow { openMorning() } else { openEvening() }
            }
            PixelButton(title: "Log a mood", style: .secondary) {
                showingQuickMood = true
            }
            PixelButton(title: "Log a symptom", style: .secondary) {
                showingQuickSymptom = true
            }
        }
    }

    private func openEvening() {
        guard let store else { return }
        activeDraft = DraftLoader.load(dayKey: todayKey, mode: .evening, store: store)
    }

    private func openMorning() {
        guard let store else { return }
        activeDraft = DraftLoader.load(
            dayKey: todayKey, mode: .morning, store: store, focusKinds: CheckInDraft.morningFocus
        )
    }
}

/// One-tap symptom log from the symptom types the user tracks.
private struct QuickSymptomSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.logStore) private var store
    @Environment(\.dismiss) private var dismiss

    @Query(sort: \SymptomType.createdAt) private var symptomTypes: [SymptomType]
    @State private var justLogged: String?

    private var activeTypes: [SymptomType] {
        symptomTypes.filter { !$0.isArchived }
    }

    var body: some View {
        VStack(spacing: 16) {
            Capsule()
                .fill(palette.inkSoft.opacity(0.4))
                .frame(width: 40, height: 5)
                .padding(.top, 10)

            Text(justLogged == nil ? "Log a symptom" : "logged — \(justLogged!)")
                .font(WPFont.cardTitle)
                .foregroundStyle(palette.ink)

            if activeTypes.isEmpty {
                Text("Add symptoms to track in Settings first.")
                    .font(WPFont.body)
                    .foregroundStyle(palette.inkSoft)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(activeTypes) { type in
                            let todayCount = store?.symptomCountToday(type.name) ?? 0
                            Button {
                                store?.logSymptom(type.name)
                                justLogged = type.name
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                                    dismiss()
                                }
                            } label: {
                                HStack {
                                    Text(type.name)
                                        .font(WPFont.body)
                                        .foregroundStyle(palette.symptom.contrastingInk)
                                    Spacer()
                                    if todayCount > 0 {
                                        Text("\(todayCount) today")
                                            .font(WPFont.caption)
                                            .foregroundStyle(palette.symptom.contrastingInk.opacity(0.8))
                                    }
                                    Image(systemName: "plus.circle.fill")
                                        .foregroundStyle(palette.symptom.contrastingInk.opacity(0.7))
                                }
                                .padding(.horizontal, 14)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 44)
                                .background {
                                    RoundedRectangle(cornerRadius: WPMetrics.cornerRadius)
                                        .fill(palette.symptom.opacity(0.85))
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }

            Spacer(minLength: 8)
        }
        .padding(.bottom, 16)
        .background(palette.foam.ignoresSafeArea())
    }
}

/// A translucent card that lets the pixel sky read through while keeping text
/// crisp. Uses a material blur plus the chunky pixel border.
struct GlassCard<Content: View>: View {
    @Environment(\.palette) private var palette
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: WPMetrics.cornerRadius)
                    .fill(palette.foam.opacity(0.82))
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: WPMetrics.cornerRadius))
            }
            .overlay {
                RoundedRectangle(cornerRadius: WPMetrics.cornerRadius)
                    .strokeBorder(palette.deepWater.opacity(0.35), lineWidth: 2)
            }
    }
}

extension CheckInDraft: Identifiable {
    var id: String {
        let focus = focusKinds?.map(\.rawValue).sorted().joined(separator: ",") ?? ""
        return dayKey + String(describing: mode) + focus
    }
}
