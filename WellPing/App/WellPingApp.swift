import SwiftUI
import SwiftData
import UserNotifications

@main
struct WellPingApp: App {

    /// Built outside the scene so the same factory can serve a background
    /// launch from a notification action, which has no scene at all.
    private let container = ModelContainerFactory.make()
    private let store: LogStore
    private let settings = AppSettings.shared
    private let health = HealthImportService()
    private let googleHealth = GoogleHealthService()
    private let weather = WeatherService()
    private let notificationDelegate: NotificationDelegate
    /// Keeps `.task` and `scenePhase == .active` from stacking health/weather
    /// imports on top of each other (the freeze that looked like a hung ping).
    private let refreshGate = RefreshGate()

    @Environment(\.scenePhase) private var scenePhase
    @State private var startTab = 0

    init() {
        let store = LogStore(context: ModelContext(container))
        self.store = store

        // Same store as the UI — notification actions background-launch with no
        // scene, but must still write through one ModelContext.
        notificationDelegate = NotificationDelegate(store: store)
        UNUserNotificationCenter.current().delegate = notificationDelegate
        NotificationScheduler.registerCategories()

        if !settings.stomachacheMerged {
            store.mergeStomachacheSymptoms()
            settings.stomachacheMerged = true
        }

        #if DEBUG
        // Launch-argument hooks so the app can be driven into a given state
        // without tapping — used for screenshot checks and manual QA.
        //   -wipeOnLaunch   start from an empty store
        //   -seedOnLaunch   populate 90 days of structured fake history
        //   -startTab N     open on a given tab
        //   -scrollTo ID    Insights / Histograms: scroll a card or group into view
        //   -expandHypothesis ID   Insights: open one hypothesis card
        //   -openDay KEY    History: push the day detail for a yyyy-MM-dd key
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-wipeOnLaunch") { store.wipe() }
        if args.contains("-seedOnLaunch") {
            store.wipe()
            Seeder(store: store, settings: settings).seed()
        }
        if let index = args.firstIndex(of: "-startTab"),
           index + 1 < args.count,
           let tab = Int(args[index + 1]) {
            _startTab = State(initialValue: tab)
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView(initialTab: startTab)
                .modelContainer(container)
                .environment(\.logStore, store)
                .environment(settings)
                .environment(DeepLinks.shared)
                .environment(health)
                .environment(\.googleHealth, googleHealth)
                .environment(\.weather, weather)
                .task {
                    // Notifications are the whole delivery mechanism, so this
                    // is requested up front. (Health is not — see
                    // `refreshHealth`.) A proper explainer screen before this
                    // prompt is still owed; see DESIGN.md §6.1 G.
                    let skipPrompt = ProcessInfo.processInfo.arguments.contains("-noNotifPrompt")
                    if !skipPrompt,
                       await NotificationScheduler.authorizationStatus() == .notDetermined {
                        _ = await NotificationScheduler.requestAuthorization()
                    }
                    NotificationScheduler.reschedule(settings: settings)
                    // Let the first frame paint before HealthKit / weather work.
                    await Task.yield()
                    await runRefresh()
                }
                .onChange(of: scenePhase) { _, phase in
                    // Import on foreground so cards are already pre-filled by
                    // the time a check-in opens.
                    guard phase == .active else { return }
                    Task {
                        await runRefresh()
                        runWeeklyBackupIfNeeded()
                    }
                }
        }
    }

    /// Soft-fail weekly overwrite of Application Support/Backups/WellPing-latest.json.
    private func runWeeklyBackupIfNeeded() {
        let week: TimeInterval = 7 * 24 * 3600
        if let last = settings.lastAutoBackupAt, Date().timeIntervalSince(last) < week {
            return
        }
        do {
            _ = try Exporter.writeLatestBackup(from: store)
            settings.lastAutoBackupAt = .now
        } catch {
            // Soft-fail: a missed auto-backup must never block foregrounding.
        }
    }

    /// Single-flight refresh so launch `.task` and foreground `.active` cannot
    /// both hammer HealthKit / weather at once.
    private func runRefresh() async {
        guard refreshGate.tryEnter() else { return }
        defer { refreshGate.leave() }
        await refreshHealth()
        await refreshWeather()
    }

    /// Import, but never *request* permission here.
    ///
    /// Asking for authorization is an explicit user action in Settings — see
    /// `HealthImportService.requestAuthorization`, which can raise an
    /// uncatchable Objective-C exception when the entitlement is missing. A
    /// launch-time request would turn that into a crash loop with no way back in.
    private func refreshHealth() async {
        // After the noon day-key fix, re-import ~60 days once so wrongly keyed
        // HealthKit steps land on the correct logical day.
        let days = settings.stepsDayKeyBackfilled ? 7 : 62

        // Google Health (Fitbit) first — if it provides steps for a day,
        // HealthKit steps for the same day still import but
        // StepsContributor takes the max, so the better source wins.
        if googleHealth.isConnected {
            await googleHealth.importRecent(days: days, into: store, settings: settings)
        }

        guard settings.healthKitEnabled,
              HealthImportService.isAvailable,
              health.isAuthorized
        else { return }
        await health.importRecent(days: days, into: store)
        if !settings.stepsDayKeyBackfilled {
            settings.stepsDayKeyBackfilled = true
        }
    }

    /// Fetch today's weather, and on the first successful run, the past three
    /// months as well.
    ///
    /// The backfill is what makes the sunshine hypothesis answerable on the day
    /// the feature ships instead of in mid-autumn: weather history does not need
    /// you to have been logging to exist. It is also the reason
    /// `weatherBackfilled` is a one-shot flag — 92 days of history does not
    /// change, so asking twice is pure waste.
    private func refreshWeather() async {
        guard settings.weatherEnabled, weather.isAuthorized else { return }
        if settings.weatherBackfilled {
            await weather.importRecent(pastDays: 3, into: store, settings: settings)
        } else {
            let written = await weather.importRecent(pastDays: 92, into: store, settings: settings)
            if written > 0 { settings.weatherBackfilled = true }
        }
    }
}

/// Simple in-flight lock so concurrent refresh callers no-op.
private final class RefreshGate: @unchecked Sendable {
    private var isRunning = false
    private let lock = NSLock()

    func tryEnter() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if isRunning { return false }
        isRunning = true
        return true
    }

    func leave() {
        lock.lock()
        isRunning = false
        lock.unlock()
    }
}
