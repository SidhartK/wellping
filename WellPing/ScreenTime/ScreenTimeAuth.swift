import FamilyControls
import Foundation
import UIKit

/// Screen Time / Family Controls authorization for the in-app usage report.
///
/// This unlocks `DeviceActivityReport` so we can *display* today's total. It
/// still cannot write that number into the log — the user copies it into the
/// entry field below the report.
enum ScreenTimeAuth {

    /// Whether this build ships the `ScreenTimeReport` extension.
    ///
    /// TestFlight / App Store builds need Apple's Family Controls
    /// *distribution* entitlement; until that is granted the extension is left
    /// out of those builds. Without it there is nothing to authorize or show,
    /// so callers fall back to pointing the user at the Settings app.
    static let isAvailable: Bool = {
        let fm = FileManager.default
        let candidates = [
            Bundle.main.bundleURL.appendingPathComponent("Extensions"), // ExtensionKit
            Bundle.main.builtInPlugInsURL,                             // legacy PlugIns
        ]
        return candidates.compactMap { $0 }.contains {
            fm.fileExists(atPath: $0.appendingPathComponent("ScreenTimeReport.appex").path)
        }
    }()

    /// Opens Settings → Screen Time.
    ///
    /// `App-prefs:` is an undocumented scheme: it works on current iOS but is
    /// not public API, and App Review can reject binaries that contain it
    /// (guideline 2.5.1). If that happens, use only `appSettingsURL`.
    static let screenTimeSettingsURL = URL(string: "App-prefs:SCREEN_TIME")!

    /// Public fallback: WellPing's own page in Settings.
    static let appSettingsURL = URL(string: UIApplication.openSettingsURLString)!

    static var status: AuthorizationStatus {
        AuthorizationCenter.shared.authorizationStatus
    }

    /// Approved for the Screen Time APIs (including newer "with data access").
    static var isAuthorized: Bool {
        switch status {
        case .approved:
            return true
        case .denied, .notDetermined:
            return false
        @unknown default:
            // iOS 26.4+ `.approvedWithDataAccess` lands here.
            return true
        }
    }

    @MainActor
    static func request() async -> Bool {
        do {
            try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
            return isAuthorized
        } catch {
            return false
        }
    }
}
