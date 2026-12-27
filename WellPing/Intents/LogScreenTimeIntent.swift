import AppIntents
import SwiftData

/// The only practical way to "import" Screen Time into WellPing.
///
/// Apple will not let an app read Screen Time totals (the report extension can
/// *render* them but cannot write them anywhere the host can see). Shortcuts,
/// however, can prompt you for a number — or, if you already have it on the
/// clipboard from Settings, paste it — and this intent writes it straight into
/// the log for today.
struct LogScreenTimeIntent: AppIntent {
    static var title: LocalizedStringResource = "Log Screen Time"
    static var description = IntentDescription(
        "Save a day's phone Screen Time total into WellPing."
    )
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Minutes", description: "Total screen time for the day, in minutes")
    var minutes: Int

    @Parameter(title: "Day", description: "Defaults to today")
    var day: Date?

    static var parameterSummary: some ParameterSummary {
        Summary("Log \(\.$minutes) minutes of screen time for \(\.$day)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let clamped = max(0, min(24 * 60, minutes))
        let container = ModelContainerFactory.make()
        let store = LogStore(context: ModelContext(container))
        let settings = AppSettings.shared
        let when = day ?? .now
        let dayKey = settings.dayKey(for: when)
        let dayStart = settings.dayStart(of: dayKey) ?? when

        store.clearManual(kind: .screenTime, on: dayKey)
        store.add(
            kind: .screenTime,
            startAt: dayStart.addingTimeInterval(21 * 3600),
            dayKey: dayKey,
            label: ScreenTimeSource.manual.rawValue,
            amount: Double(clamped)
        )

        let hours = clamped / 60
        let rest = clamped % 60
        let label = rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
        return .result(dialog: "Logged \(label) of screen time for \(dayKey).")
    }
}

struct WellPingShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: LogScreenTimeIntent(),
            phrases: [
                "Log screen time in \(.applicationName)",
                "Save screen time to \(.applicationName)",
            ],
            shortTitle: "Log Screen Time",
            systemImageName: "iphone"
        )
    }
}
