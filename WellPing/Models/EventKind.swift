import Foundation

/// The type of a logged event.
///
/// This is a `RawRepresentable` struct rather than an `enum` on purpose:
/// - unknown raw values (written by a newer build, or arriving via import) are
///   representable for free, with no `.unknown` case to special-case everywhere
/// - `Hashable`/`Codable` come free, so it works as a dictionary key
/// - `allKnown` replaces `CaseIterable`, which an enum with an associated-value
///   case could not provide
///
/// Any kind with no entry in `SignalRegistry` renders through a fallback
/// descriptor rather than crashing. See `SignalRegistry.ui(for:)`.
struct EventKind: RawRepresentable, Hashable, Codable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    static let mood       = EventKind(rawValue: "mood")
    static let fatigue    = EventKind(rawValue: "fatigue")
    static let caffeine   = EventKind(rawValue: "caffeine")
    static let food       = EventKind(rawValue: "food")
    static let supplement = EventKind(rawValue: "supplement")
    static let symptom    = EventKind(rawValue: "symptom")
    static let exercise   = EventKind(rawValue: "exercise")
    static let steps      = EventKind(rawValue: "steps")
    static let sleep      = EventKind(rawValue: "sleep")
    static let nap        = EventKind(rawValue: "nap")

    /// Minutes of phone use. Entered by hand — iOS gives no programmatic read
    /// of Screen Time, by design. See `ScreenTimeSource`.
    static let screenTime = EventKind(rawValue: "screenTime")

    /// A flight. `startAt`/`endAt` are the absolute departure and arrival
    /// instants; the zones either end live in `TravelDetails`.
    static let travel     = EventKind(rawValue: "travel")

    /// One row per day, fetched rather than asked for. See `WeatherDetails`.
    static let weather    = EventKind(rawValue: "weather")

    /// Every kind this build knows about, in check-in order.
    static let allKnown: [EventKind] = [
        .mood, .fatigue, .supplement, .symptom,
        .caffeine, .food, .screenTime, .exercise, .steps,
        .sleep, .nap, .travel, .weather,
    ]

    var isKnown: Bool { Self.allKnown.contains(self) }
}

extension EventKind: CustomStringConvertible {
    var description: String { rawValue }
}

/// Where an event came from. Manual answers are never overwritten by an import.
enum EventSource: String, Codable, Hashable, Sendable {
    case manual
    case healthKit
}

/// Where a meal was eaten.
///
/// Three states, not two: takeout is restaurant food eaten at home and carries
/// the same cross-contamination risk, so a home/out binary cannot express it.
///
/// A `nil` location means *unknown*, never home — see `DayFeatures` and the
/// restaurant ladder, which exclude unknown-location meals rather than
/// defaulting them into the home bucket.
enum LocationMode: String, Codable, Hashable, CaseIterable, Sendable {
    case home
    case out
    case takeout

    var attachesPlace: Bool { self != .home }

    var label: String {
        switch self {
        case .home:    return "Home"
        case .out:     return "Ate out"
        case .takeout: return "Takeout"
        }
    }
}

/// Whether a signal was answered, affirmatively answered as "none", or skipped.
///
/// The distinction is load-bearing: "no caffeine today" and "too tired to answer"
/// must not both become `caffeineDose = 0`, or the analysis layer silently treats
/// unasked questions as zeros.
enum AnswerState: String, Codable, Hashable, Sendable {
    case answered
    case explicitlyNone
    case skipped

    /// Contribution to a day's `completeness` score. An explicit "none" is a
    /// complete answer — it carries just as much information as a value.
    var completenessWeight: Double {
        switch self {
        case .answered, .explicitlyNone: return 1
        case .skipped:                   return 0
        }
    }
}
