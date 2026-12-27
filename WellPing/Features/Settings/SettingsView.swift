import SwiftUI
import SwiftData

struct SettingsView: View {
    @Environment(\.palette) private var palette
    @Environment(\.logStore) private var store
    @Environment(HealthImportService.self) private var health
    @Environment(\.googleHealth) private var googleHealth
    @Environment(\.weather) private var weather
    @Environment(\.openURL) private var openURL

    @Query(sort: \Place.name) private var places: [Place]
    @Query(sort: \SymptomType.createdAt) private var symptomTypes: [SymptomType]

    @State private var settings = AppSettings.shared
    @State private var isAddingSymptom = false
    @State private var newSymptomName = ""
    @State private var isImporting = false
    @State private var shareFile: ShareableFile?
    @State private var importMessage: String?
    @State private var confirmWipe = false
    @State private var confirmSeed = false
    @State private var confirmImport = false
    @State private var confirmDisconnectGoogle = false
    @State private var backupMessage: String?

    var body: some View {
        NavigationStack {
            formSections
                .toolbar(.hidden, for: .navigationBar)
                .safeAreaInset(edge: .top) { Color.clear.frame(height: 54) }
                .modifier(ReminderRescheduleModifier(settings: settings))
                .sheet(item: $shareFile) { file in
                    ActivityShareSheet(items: [file.url]) { shareFile = nil }
                }
                .fileImporter(isPresented: $isImporting, allowedContentTypes: [.json]) { result in
                    handleImport(result)
                }
                .modifier(SettingsAlertsModifier(
                    importMessage: $importMessage,
                    backupMessage: $backupMessage,
                    isAddingSymptom: $isAddingSymptom,
                    newSymptomName: $newSymptomName,
                    onAddSymptom: {
                        store?.addSymptomType(named: newSymptomName)
                        newSymptomName = ""
                    }
                ))
                .modifier(SettingsConfirmModifier(
                    confirmImport: $confirmImport,
                    confirmDisconnectGoogle: $confirmDisconnectGoogle,
                    confirmSeed: $confirmSeed,
                    confirmWipe: $confirmWipe,
                    onImport: { isImporting = true },
                    onDisconnect: { googleHealth?.disconnect() },
                    onSeed: {
                        guard let store else { return }
                        Seeder(store: store, settings: settings).seed()
                    },
                    onWipe: { store?.wipe() }
                ))
        }
    }

    // MARK: Form

    @ViewBuilder
    private var formSections: some View {
        Form {
            Section {
                Text("settings")
                    .font(WPFont.screenTitle)
                    .foregroundStyle(.primary)
                    .listRowBackground(Color.clear)
            }
            remindersSection
            dayBoundarySection
            homeZoneSection
            weatherSection
            googleHealthSection
            appleHealthSection
            screenTimeSection
            symptomsSection
            placesSection
            backupSection
            whatsNewSection
            privacySection
            #if DEBUG
            devToolsSection
            #endif
        }
    }

    private var remindersSection: some View {
        Section("Reminders") {
            Toggle("Evening check-in", isOn: $settings.eveningEnabled)
            Picker("Evening time", selection: $settings.eveningHour) {
                ForEach(17...23, id: \.self) { Text(hourLabel($0)).tag($0) }
            }
            Toggle("Morning check-in", isOn: $settings.morningEnabled)
            Picker("Morning time", selection: $settings.morningHour) {
                ForEach(5...11, id: \.self) { Text(hourLabel($0)).tag($0) }
            }
            Toggle("Midday mood pings", isOn: $settings.middayMoodEnabled)
            if settings.middayMoodEnabled {
                Picker("First ping", selection: $settings.middayMoodHour1) {
                    ForEach(11...15, id: \.self) { Text(hourLabel($0)).tag($0) }
                }
                Picker("Second ping", selection: $settings.middayMoodHour2) {
                    ForEach(14...18, id: \.self) { Text(hourLabel($0)).tag($0) }
                }
            }
        }
    }

    private var whatsNewSection: some View {
        @Bindable var center = WhatsNewCenter.shared
        return Section {
            Toggle("Seen \u{201C}\(WhatsNew.title)\u{201D}", isOn: $center.hasSeenCurrent)
            Button("Show it now") { center.showNow() }
        } header: {
            Text("What's new")
        } footer: {
            Text("Turn this off and the update notes pop up again the next time you open the app.")
        }
    }

    private var dayBoundarySection: some View {
        Section {
            Picker("Day starts at", selection: $settings.dayStartHour) {
                ForEach(3...9, id: \.self) { Text(hourLabel($0)).tag($0) }
            }
        } header: {
            Text("Day boundary")
        } footer: {
            Text("Anything logged before this hour counts as the previous day, so a check-in finished after midnight lands on the night you were awake in.")
        }
    }

    private var googleHealthSection: some View {
        Section {
            if let gh = googleHealth {
                if gh.isConnected {
                    HStack {
                        Text("Connected")
                        Spacer()
                        Button("Import now") {
                            guard let store else { return }
                            Task { await gh.importRecent(into: store, settings: settings) }
                        }
                        .font(.caption)
                    }
                    Button("Disconnect", role: .destructive) {
                        confirmDisconnectGoogle = true
                    }
                    .font(.caption)
                } else if gh.isConfigured {
                    Button("Connect Google Health") {
                        Task { await gh.signIn() }
                    }
                } else {
                    Text("Set your client ID in GoogleHealthService.swift to enable.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let error = gh.lastError {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            }
        } header: {
            Text("Google Health (Fitbit)")
        } footer: {
            Text("Reads steps and exercise from Google Health, where your Fitbit data lives. Falls back to Apple Health if no Google data is available for a day.")
        }
    }

    private var appleHealthSection: some View {
        Section {
            Toggle("Read from Apple Health", isOn: $settings.healthKitEnabled)

            if settings.healthKitEnabled {
                if health.isAuthorized {
                    HStack {
                        Text("Connected")
                        Spacer()
                        Button("Import now") {
                            guard let store else { return }
                            Task { await health.importRecent(into: store) }
                        }
                        .font(.caption)
                    }
                } else {
                    Button("Connect Apple Health") {
                        Task { _ = await health.requestAuthorization() }
                    }
                }
            }

            if let error = health.lastImportError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Apple Health (fallback)")
        } footer: {
            Text("Steps and workouts from Apple Health. Used as a fallback when Google Health doesn't have data for a day. Nothing is ever written back.")
        }
    }

    private var screenTimeSection: some View {
        Section {
            if !ScreenTimeAuth.isAvailable {
                Button("Open Screen Time") {
                    openURL(ScreenTimeAuth.screenTimeSettingsURL) { accepted in
                        if !accepted { openURL(ScreenTimeAuth.appSettingsURL) }
                    }
                }
                Text("This version can't show Screen Time in the check-in. Look up the day's total in Settings → Screen Time and enter it on the card.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if ScreenTimeAuth.isAuthorized {
                Text("Screen Time access is on. The evening check-in shows today's total; enter the same number below it so it can be logged.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Button("Allow Screen Time display") {
                    Task { _ = await ScreenTimeAuth.request() }
                }
                Text("Well Ping can show today's total in the check-in, but Apple still won't let the app save it automatically — you'll type it in right underneath.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Screen Time")
        }
    }

    private var symptomsSection: some View {
        Section {
            if symptomTypes.filter({ !$0.isArchived }).isEmpty {
                Text("None yet")
                    .foregroundStyle(.secondary)
            }
            ForEach(symptomTypes.filter { !$0.isArchived }) { type in
                Text(type.name)
            }
            .onDelete { indexSet in
                let active = symptomTypes.filter { !$0.isArchived }
                for index in indexSet {
                    store?.archiveSymptomType(active[index])
                }
            }
            Button("Add a symptom to track") { isAddingSymptom = true }
        } header: {
            Text("Symptoms")
        } footer: {
            Text("Starts empty on purpose. Fatigue and mood already cover the main outcomes — add something here only if you notice a specific reaction worth tracking.")
        }
    }

    private var placesSection: some View {
        Section("Places") {
            if places.isEmpty {
                Text("None yet").foregroundStyle(.secondary)
            }
            ForEach(places) { place in
                HStack {
                    Text(place.name)
                    Spacer()
                    Text("\(store?.visitCount(for: place) ?? 0) visits")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var backupSection: some View {
        Section {
            Button("Backup now") { writeLatestBackup() }
            Button("Export a backup") { makeExport() }
            Button("Import a backup") { confirmImport = true }
            if let last = settings.lastAutoBackupAt {
                Text("Last auto-backup: \(backupDateLabel(last))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Text("No auto-backup yet")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Backup")
        } footer: {
            Text("There is no cloud copy of this data. Backup now overwrites the on-device latest file; Export writes a shareable JSON. Import merges a file back, and re-importing the same file changes nothing.")
        }
    }

    private var privacySection: some View {
        Section {
            Text("Well Ping stores everything on this phone. There is no account and no server of ours.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text("Two features reach the internet, both off unless you turn them on, and both only to pull data in: Google Health, and the weather lookup, which sends a city-level latitude and longitude and nothing else. Nothing you log ever leaves the phone.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("Privacy")
        }
    }

    #if DEBUG
    private var devToolsSection: some View {
        Section("Dev tools") {
            Button("Seed 45 days of fake data") { confirmSeed = true }
            Button("Wipe everything", role: .destructive) { confirmWipe = true }
            Button("Fire a test notification (10s)") {
                NotificationScheduler.fireTestNotification()
            }
        }
    }
    #endif

    // MARK: Home zone

    /// Where "home" is, and where the app currently thinks you are.
    private var homeZoneSection: some View {
        Section {
            HStack {
                Text("Home time zone")
                Spacer()
                Text("New York")
                    .foregroundStyle(.secondary)
            }

            if settings.currentZone.identifier != settings.homeZoneID {
                HStack {
                    Text("Currently in")
                    Spacer()
                    Text(TimeZoneCatalog.shortLabel(settings.currentZone))
                        .foregroundStyle(.secondary)
                }
            }

            let flights = store?.travelLegs() ?? []
            if !flights.isEmpty {
                NavigationLink {
                    FlightListView(legs: flights)
                } label: {
                    HStack {
                        Text("Flights logged")
                        Spacer()
                        Text("\(flights.count)").foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Travel")
        } footer: {
            Text("Add flights from the check-in's \"+\" button. Days you log abroad are filed under the local date there, and jet lag is tracked as a factor for a few days after you land.")
        }
    }

    // MARK: Weather

    private var weatherSection: some View {
        Section {
            Toggle("Daily weather", isOn: $settings.weatherEnabled)
                .onChange(of: settings.weatherEnabled) { _, isOn in
                    guard isOn, let weather else { return }
                    if !weather.isAuthorized { weather.requestAuthorization() }
                }

            if settings.weatherEnabled, let weather {
                if weather.isAuthorized {
                    HStack {
                        Text(weather.isFetching ? "Fetching…" : "Location allowed")
                        Spacer()
                        Button("Fetch now") {
                            guard let store else { return }
                            Task {
                                await weather.importRecent(
                                    pastDays: 92, into: store, settings: settings
                                )
                                settings.weatherBackfilled = true
                            }
                        }
                        .font(.caption)
                    }
                } else {
                    Button("Allow location") { weather.requestAuthorization() }
                }
                if let error = weather.lastError {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            }
        } header: {
            Text("Weather")
        } footer: {
            Text("Looks up the day's hourly cloud, rain and temperature for wherever the phone is right now — not home in New York — to count sunlight hours: daylight hours with under 50% cloud cover and under 0.1 mm of rain. Location is used at city-level accuracy, is never stored, and turning this on backfills the last three months so the sunlight question has an answer straight away.")
        }
    }

    private func hourLabel(_ hour: Int) -> String {
        let display = hour % 12 == 0 ? 12 : hour % 12
        return "\(display):00 \(hour < 12 ? "AM" : "PM")"
    }

    private func backupDateLabel(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f.string(from: date)
    }

    private func writeLatestBackup() {
        guard let store else { return }
        do {
            _ = try Exporter.writeLatestBackup(from: store)
            settings.lastAutoBackupAt = .now
            backupMessage = "Latest backup saved on this phone."
        } catch {
            backupMessage = "Backup failed: \(error.localizedDescription)"
        }
    }

    private func makeExport() {
        guard let store else { return }
        do {
            let url = try Exporter.writeToTemporaryFile(from: store)
            shareFile = ShareableFile(url: url)
        } catch {
            importMessage = "Export failed: \(error.localizedDescription)"
        }
    }

    private func handleImport(_ result: Result<URL, Error>) {
        guard let store else { return }
        do {
            let url = try result.get()
            let needsScope = url.startAccessingSecurityScopedResource()
            defer { if needsScope { url.stopAccessingSecurityScopedResource() } }

            let data = try Data(contentsOf: url)
            let outcome = try Importer.merge(data: data, into: store)
            importMessage = """
            Added \(outcome.eventsAdded) entries, skipped \(outcome.eventsSkipped) already present.
            """
        } catch {
            importMessage = error.localizedDescription
        }
    }
}

// MARK: - Modifiers (keep body type-checkable)

private struct ReminderRescheduleModifier: ViewModifier {
    var settings: AppSettings

    func body(content: Content) -> some View {
        content
            .onChange(of: settings.eveningEnabled) { _, _ in reschedule() }
            .onChange(of: settings.eveningHour) { _, _ in reschedule() }
            .onChange(of: settings.morningEnabled) { _, _ in reschedule() }
            .onChange(of: settings.morningHour) { _, _ in reschedule() }
            .onChange(of: settings.middayMoodEnabled) { _, _ in reschedule() }
            .onChange(of: settings.middayMoodHour1) { _, _ in reschedule() }
            .onChange(of: settings.middayMoodHour2) { _, _ in reschedule() }
    }

    private func reschedule() {
        NotificationScheduler.reschedule(settings: settings)
    }
}

private struct SettingsAlertsModifier: ViewModifier {
    @Binding var importMessage: String?
    @Binding var backupMessage: String?
    @Binding var isAddingSymptom: Bool
    @Binding var newSymptomName: String
    var onAddSymptom: () -> Void

    func body(content: Content) -> some View {
        content
            .alert("Import", isPresented: Binding(
                get: { importMessage != nil },
                set: { if !$0 { importMessage = nil } }
            )) {
                Button("OK", role: .cancel) { importMessage = nil }
            } message: {
                Text(importMessage ?? "")
            }
            .alert("Backup", isPresented: Binding(
                get: { backupMessage != nil },
                set: { if !$0 { backupMessage = nil } }
            )) {
                Button("OK", role: .cancel) { backupMessage = nil }
            } message: {
                Text(backupMessage ?? "")
            }
            .alert("Track a new symptom", isPresented: $isAddingSymptom) {
                TextField("e.g. brain fog", text: $newSymptomName)
                Button("Add", action: onAddSymptom)
                Button("Cancel", role: .cancel) { newSymptomName = "" }
            }
    }
}

private struct SettingsConfirmModifier: ViewModifier {
    @Binding var confirmImport: Bool
    @Binding var confirmDisconnectGoogle: Bool
    @Binding var confirmSeed: Bool
    @Binding var confirmWipe: Bool
    var onImport: () -> Void
    var onDisconnect: () -> Void
    var onSeed: () -> Void
    var onWipe: () -> Void

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                "Import a backup?",
                isPresented: $confirmImport,
                titleVisibility: .visible
            ) {
                Button("Choose file…", action: onImport)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Import merges events into your current log. Existing entries with the same id are left alone; this cannot be undone as a single step.")
            }
            .confirmationDialog(
                "Disconnect Google Health?",
                isPresented: $confirmDisconnectGoogle,
                titleVisibility: .visible
            ) {
                Button("Disconnect", role: .destructive, action: onDisconnect)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Stops reading Fitbit data through Google. Already imported entries stay on this phone.")
            }
            #if DEBUG
            .confirmationDialog(
                "Seed fake data?",
                isPresented: $confirmSeed,
                titleVisibility: .visible
            ) {
                Button("Seed 45 days", action: onSeed)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Adds about 45 days of fabricated history on top of whatever is already logged. This is for development only.")
            }
            .confirmationDialog(
                "Wipe everything?",
                isPresented: $confirmWipe,
                titleVisibility: .visible
            ) {
                Button("Wipe everything", role: .destructive, action: onWipe)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Permanently deletes every event, place, and symptom type on this phone. There is no undo — export a backup first if you need one.")
            }
            #endif
    }
}
