import Foundation

/// A pure value-type view of a `LogEvent`.
///
/// This type exists to keep a hard boundary around SwiftData. `LogEvent` is a
/// `@Model`, so anything that touches it must import SwiftData — and the whole
/// point of the `Analysis/` layer is that it imports neither SwiftData nor
/// SwiftUI, so its engines are pure functions testable without a `ModelContainer`.
///
/// It doubles as the JSON export schema, so the exported format and the shape
/// analysis consumes stay in sync by construction rather than by discipline.
struct EventSnapshot: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    let kind: EventKind
    let startAt: Date
    let endAt: Date?
    let intensity: Int?
    let label: String?
    let amount: Double?
    let placeID: UUID?
    let placeName: String?
    let placeCategory: String?
    let locationMode: LocationMode?
    let dayPart: DayPart?
    let source: EventSource
    let tags: [String]
    let note: String?
    let dayKey: String

    /// Signal-owned structured payload — see `LogEvent.detailsJSON`. Optional,
    /// so an export written before it existed still decodes.
    var detailsJSON: String? = nil

    func details<T: Decodable>(_ type: T.Type) -> T? {
        EventDetails.decode(type, from: detailsJSON)
    }

    var durationMinutes: Double? {
        guard let endAt else { return nil }
        return endAt.timeIntervalSince(startAt) / 60
    }

    /// Hour of day as a fractional number, e.g. 14.5 for 2:30pm.
    ///
    /// Defaults to the phone's zone for call sites that have no better opinion.
    /// Analysis and history should pass the zone that was in effect at `startAt`.
    var hourOfDay: Double { hourOfDay(in: .current) }

    func hourOfDay(in zone: TimeZone) -> Double {
        WallClock.fractionalHour(of: startAt, in: zone)
    }

    var isSuspectFlagged: Bool { tags.contains(EventTag.suspectedAllergen) }

    var isNoneReported: Bool { tags.contains(EventTag.noneReported) }

    /// A `.travel` snapshot as the zone resolver wants it. Nil for anything else.
    ///
    /// Mirrors `LogEvent.travelLeg` so the analysis layer can rebuild the zone
    /// timeline from an event stream alone — including one read out of a JSON
    /// export, with no store present.
    var travelLeg: TravelLeg? {
        guard kind == .travel, let end = endAt, let d = details(TravelDetails.self) else {
            return nil
        }
        return TravelLeg(
            id: id,
            departAt: startAt,
            arriveAt: end,
            fromZone: d.fromZone,
            toZone: d.toZone,
            fromLabel: d.fromLabel,
            toLabel: d.toLabel
        )
    }

    /// Whether this meal is usable by the restaurant ladder.
    ///
    /// Unknown-location meals are excluded rather than defaulted into the home
    /// bucket: silently treating "didn't say" as "cooked at home" would bias the
    /// comparison in exactly the direction that hides the effect being looked for.
    var hasKnownLocation: Bool { locationMode != nil }
}

/// A place, flattened for analysis. `Analysis/` never sees the `Place` model.
struct PlaceRef: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let category: String?
}

/// Everything needed to rebuild a store, and the on-disk export format.
///
/// Versioned so a future schema change can migrate an old backup rather than
/// rejecting it — the file may be the only surviving copy of the data.
struct ExportBundle: Codable, Sendable {
    var formatVersion: Int = 1
    var exportedAt: Date
    var places: [PlaceRef]
    var symptomTypes: [String]
    var events: [EventSnapshot]
}
