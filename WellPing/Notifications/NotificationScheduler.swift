import Foundation
import UserNotifications

/// Local notifications. No server, no push certificate, no network.
enum NotificationScheduler {

    enum Category {
        /// Two distinct categories rather than one, so the action handler knows
        /// which mood it is recording instead of inferring it from a request id.
        static let evening = "checkin.evening"
        static let morning = "checkin.morning"
        /// Midday mood pings open the in-app emotion picker (no banner shortcuts).
        static let middayMood = "checkin.middayMood"
    }

    enum Action {
        // iPhone shows at most four actions expanded (two on the compact
        // banner), so a 1–5 scale does not fit. Three coarse buckets do.
        // Used by morning / evening only — midday opens the full mood sheet.
        static let moodBad = "mood.bad"     // → 2
        static let moodOk = "mood.ok"       // → 3
        static let moodGood = "mood.good"   // → 4

        /// Three coarse banner actions map to three representative emotions —
        /// enough to log a mood without opening the app.
        static func emotion(for identifier: String) -> Emotion? {
            switch identifier {
            case moodBad:  return .stressed
            case moodOk:   return .calm
            case moodGood: return .happy
            default:       return nil
            }
        }
    }

    private static let eveningRequestID = "wellping.evening"
    private static let morningRequestID = "wellping.morning"
    private static let middayMood1RequestID = "wellping.middayMood.1"
    private static let middayMood2RequestID = "wellping.middayMood.2"

    private static var allRequestIDs: [String] {
        [eveningRequestID, morningRequestID, middayMood1RequestID, middayMood2RequestID]
    }

    // MARK: Setup

    static func registerCategories() {
        let actions = [
            UNNotificationAction(identifier: Action.moodBad, title: "Rough", options: []),
            UNNotificationAction(identifier: Action.moodOk, title: "OK", options: []),
            UNNotificationAction(identifier: Action.moodGood, title: "Good", options: []),
        ]

        let evening = UNNotificationCategory(
            identifier: Category.evening,
            actions: actions,
            intentIdentifiers: [],
            options: []
        )
        let morning = UNNotificationCategory(
            identifier: Category.morning,
            actions: actions,
            intentIdentifiers: [],
            options: []
        )
        // No Rough/OK/Good — tapping opens the same EmotionPicker as "Log a mood".
        let midday = UNNotificationCategory(
            identifier: Category.middayMood,
            actions: [],
            intentIdentifiers: [],
            options: []
        )

        UNUserNotificationCenter.current().setNotificationCategories([evening, morning, midday])
    }

    static func requestAuthorization() async -> Bool {
        do {
            return try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            return false
        }
    }

    static func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    // MARK: Scheduling

    /// Rewrites all scheduled pings from current settings.
    ///
    /// Always removes first: `UNCalendarNotificationTrigger`s are keyed by
    /// request id, so re-adding without removing leaves the old time in place
    /// whenever the hour changes.
    static func reschedule(settings: AppSettings = .shared) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: allRequestIDs)

        if settings.eveningEnabled {
            schedule(
                id: eveningRequestID,
                hour: settings.eveningHour,
                title: "How was today?",
                body: "A minute of tapping and you're done.",
                category: Category.evening
            )
        }

        if settings.morningEnabled {
            schedule(
                id: morningRequestID,
                hour: settings.morningHour,
                title: "Good morning — how are you?",
                body: morningBody(settings: settings),
                category: Category.morning
            )
        }

        if settings.middayMoodEnabled {
            // Deduplicate hours so two identical settings do not fire twice.
            var seen = Set<Int>()
            let slots: [(String, Int)] = [
                (middayMood1RequestID, settings.middayMoodHour1),
                (middayMood2RequestID, settings.middayMoodHour2),
            ]
            for (id, hour) in slots where seen.insert(hour).inserted {
                schedule(
                    id: id,
                    hour: hour,
                    title: "How are you right now?",
                    body: "Tap to log your mood.",
                    category: Category.middayMood
                )
            }
        }
    }

    /// The morning body, phrased to match what actually happened.
    ///
    /// The old copy said Health "has most of it", which was a promise the app
    /// could not keep: sleep only arrives from HealthKit if the permission was
    /// granted *and* something on your wrist recorded it. Told "just rate it"
    /// and then handed an empty card, you stop trusting the rest of the app's
    /// claims too — so the connected case now says "if" rather than "has", and
    /// the unconnected case asks for the times outright.
    private static func morningBody(settings: AppSettings) -> String {
        let mayHaveData = settings.healthKitEnabled && settings.healthConnected
        return mayHaveData
            ? "Pick a mood and check your night — anything Health recorded is already there."
            : "Pick a mood, then drag in when you slept."
    }

    private static func schedule(id: String, hour: Int, title: String,
                                 body: String, category: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = category

        // Note on Focus: an 11pm ping is fine while Sleep Focus starts at
        // midnight. If Focus ever moves earlier, the reliable fix is to allow
        // Well Ping in Settings → Focus → Sleep → Allowed Apps. `.timeSensitive`
        // would also work but needs an entitlement a free personal team is
        // unlikely to get.

        var components = DateComponents()
        components.hour = hour
        components.minute = 0

        let request = UNNotificationRequest(
            identifier: id,
            content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
        )
        UNUserNotificationCenter.current().add(request)
    }

    /// Fires a notification shortly from now. Debug only — an 11pm reminder
    /// cannot be tested by waiting until 11pm.
    static func fireTestNotification(after seconds: TimeInterval = 10) {
        let content = UNMutableNotificationContent()
        content.title = "Test ping"
        content.body = "If you can see this, scheduling works."
        content.sound = .default
        content.categoryIdentifier = Category.evening

        let request = UNNotificationRequest(
            identifier: "wellping.test.\(UUID().uuidString)",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        )
        UNUserNotificationCenter.current().add(request)
    }

    static func pendingRequests() async -> [UNNotificationRequest] {
        await UNUserNotificationCenter.current().pendingNotificationRequests()
    }
}

/// What a notification response should do.
///
/// Pure, so every category × action pair is testable without a
/// `UNNotificationResponse`, which cannot be constructed outside the system.
enum NotificationResponseRoute: Equatable {
    /// Bring the app forward on this screen.
    case open(DeepLinks.Route)
    /// A banner shortcut: record the mood, show nothing.
    case logMood(Emotion)
    case ignore

    static func of(category: String, action: String) -> NotificationResponseRoute {
        if action == UNNotificationDismissActionIdentifier { return .ignore }
        if let emotion = NotificationScheduler.Action.emotion(for: action) {
            return .logMood(emotion)
        }
        guard action == UNNotificationDefaultActionIdentifier else { return .ignore }
        switch category {
        case NotificationScheduler.Category.middayMood: return .open(.quickMood)
        case NotificationScheduler.Category.morning:    return .open(.checkIn(.morning))
        case NotificationScheduler.Category.evening:    return .open(.checkIn(.evening))
        default:                                        return .ignore
        }
    }
}

/// Handles notification taps and banner actions.
///
/// **Completion-handler variants, not `async`, on purpose.** This class is not
/// main-actor isolated, so the `async` requirements ran their bodies on the
/// global executor and UIKit's completion handler was invoked off the main
/// thread. UIKit holds the scene's event handling until that handler returns
/// on main; called from a background thread it never properly completes, and
/// the app opened from a tap renders but ignores every touch until relaunched.
///
/// Banner actions are non-`.foreground`, so iOS may background-launch the app
/// with no SwiftUI scene. The shared `LogStore` is injected at launch so the
/// notification path and the UI mutate the same ModelContext.
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {

    private let store: LogStore
    private let links: DeepLinks

    init(store: LogStore, links: DeepLinks = .shared) {
        self.store = store
        self.links = links
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let route = NotificationResponseRoute.of(
            category: response.notification.request.content.categoryIdentifier,
            action: response.actionIdentifier
        )
        onMain { [store, links] in
            switch route {
            case .open(let destination): links.open(destination)
            case .logMood(let emotion):  store.logMood(emotion)
            case .ignore:                break
            }
            completionHandler()
        }
    }

    /// Show the banner even while the app is open, so a ping is never silently
    /// swallowed during testing.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        onMain { completionHandler([.banner, .list, .sound]) }
    }

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }
}
