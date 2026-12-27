import Foundation
import Observation

/// Ephemeral UI routing from notification taps (and similar).
///
/// Not persisted — a notification tap names a screen that only exists once a
/// scene is up, so the route waits here until Today is on screen to present it.
@Observable
final class DeepLinks {
    static let shared = DeepLinks()

    enum Route: Equatable {
        /// The full emotion picker, same as "Log a mood".
        case quickMood
        /// Today's check-in for this mode, same as the home screen's primary button.
        case checkIn(CheckInDraft.Mode)
    }

    /// The route waiting to be presented. Cleared by `consume()`.
    private(set) var pending: Route?

    /// Bumped on every `open`, never reset, so observers cannot miss a request
    /// that another observer consumed in the same update.
    private(set) var requestID = 0

    func open(_ route: Route) {
        pending = route
        requestID += 1
    }

    func consume() -> Route? {
        let route = pending
        pending = nil
        return route
    }
}
