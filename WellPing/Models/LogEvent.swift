import Foundation
import SwiftData

/// One logged thing, at one time.
///
/// Every tracked signal — mood, fatigue, caffeine, food, supplements, symptoms,
/// exercise, steps, sleep — is a row in this one table, distinguished by `kind`.
///
/// **Why one model instead of nine?**
/// - Adding a signal costs one `EventKind` + one `Signals/` file + one
///   `Analysis/Contributors/` file. No migration, no new store, no new queries.
/// - The calendar and the stats layer both want "everything on day D", which is
///   one fetch here and a nine-way join otherwise.
/// - Correlation analysis wants a flat event stream, which is what this already is.
///
/// The cost is nil-able fields. That cost is contained by never letting views or
/// analysis read this type directly: they see `EventSnapshot` (a plain value
/// type) instead, and all mutation goes through `LogStore`.
@Model
final class LogEvent {

    /// Unique so JSON import can merge by id and stay idempotent.
    /// SwiftData does not enforce uniqueness on a plain `UUID` without this.
    @Attribute(.unique) var id: UUID

    /// Stored as a raw string, not an enum, so an unrecognized value read from
    /// an older or newer store degrades gracefully instead of failing to decode.
    var kindRaw: String

    /// When the thing happened. For backfilled entries this is in the past;
    /// compare with `createdAt` to tell backfill from same-day logging.
    var startAt: Date

    /// Set for intervals (sleep, and exercise when a real range is known).
    var endAt: Date?

    /// 1...5. Mood, fatigue level, exercise effort, sleep quality, symptom severity.
    var intensity: Int?

    /// Free-form secondary identity: "latte", "pad thai", "running", "iron".
    /// Interpretation belongs to the signal.
    var label: String?

    /// Kind-dependent magnitude. The unit is owned by the signal descriptor:
    /// caffeine → mg, exercise → minutes, steps → step count.
    /// Deliberately untyped; a mild EAV smell, acceptable at this scale.
    var amount: Double?

    // MARK: Food

    var place: Place?

    /// Frozen copy of the place name at write time, so an export stays readable
    /// even if the `Place` is later renamed or removed.
    var placeNameSnapshot: String?

    var locationModeRaw: String?

    // MARK: Timing granularity

    /// Coarse timing, for signals where hourly resolution would invent data
    /// (fatigue, symptom onset, exercise).
    var dayPartRaw: String?

    // MARK: Provenance

    var sourceRaw: String

    /// `HKSample` UUID for HealthKit-derived events. Dedupes re-imports.
    var externalID: String?

    /// Comma-joined. Small enough that a relationship would be overkill.
    var tagsRaw: String

    var note: String?

    /// When this row was written, as opposed to when the event happened.
    var createdAt: Date

    /// Logical day, frozen at write time. See `DayKey`.
    var dayKey: String

    /// Signal-owned structured payload, as JSON.
    ///
    /// **A last resort, and deliberately the only one.** Travel needs two time
    /// zone identifiers; weather needs temperatures, cloud cover and daylight
    /// hours. Neither fits `intensity`/`label`/`amount`, and bolting six
    /// single-purpose columns onto a table shared by thirteen signals is worse
    /// than one opaque column used by two of them. Read it through the typed
    /// accessors below — never by parsing this string at a call site.
    var detailsJSON: String?

    init(
        kind: EventKind,
        startAt: Date,
        dayKey: String,
        endAt: Date? = nil,
        intensity: Int? = nil,
        label: String? = nil,
        amount: Double? = nil,
        place: Place? = nil,
        locationMode: LocationMode? = nil,
        dayPart: DayPart? = nil,
        source: EventSource = .manual,
        externalID: String? = nil,
        tags: [String] = [],
        note: String? = nil,
        detailsJSON: String? = nil
    ) {
        self.id = UUID()
        self.kindRaw = kind.rawValue
        self.startAt = startAt
        self.endAt = endAt
        self.intensity = intensity
        self.label = label
        self.amount = amount
        self.place = place
        self.placeNameSnapshot = place?.name
        self.locationModeRaw = locationMode?.rawValue
        self.dayPartRaw = dayPart?.rawValue
        self.sourceRaw = source.rawValue
        self.externalID = externalID
        self.tagsRaw = tags.joined(separator: ",")
        self.note = note
        self.createdAt = .now
        self.dayKey = dayKey
        self.detailsJSON = detailsJSON
    }
}

// MARK: - Structured details

/// Encoding and decoding for `LogEvent.detailsJSON`.
///
/// One shared coder pair so the on-disk shape cannot drift between the two
/// signals that use it.
enum EventDetails {

    static func encode<T: Encodable>(_ value: T?) -> String? {
        guard let value else { return nil }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decode<T: Decodable>(_ type: T.Type, from json: String?) -> T? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }
}

// MARK: - Typed accessors

extension LogEvent {
    var kind: EventKind { EventKind(rawValue: kindRaw) }

    var source: EventSource { EventSource(rawValue: sourceRaw) ?? .manual }

    var locationMode: LocationMode? {
        locationModeRaw.flatMap(LocationMode.init(rawValue:))
    }

    var dayPart: DayPart? {
        dayPartRaw.flatMap(DayPart.init(rawValue:))
    }

    var tags: [String] {
        tagsRaw.isEmpty ? [] : tagsRaw.split(separator: ",").map(String.init)
    }

    /// True when this row was written on a later day than the one it describes.
    var isBackfilled: Bool {
        createdAt.timeIntervalSince(startAt) > 60 * 60 * 12
    }

    /// Interval length in minutes, when both ends are known.
    var durationMinutes: Double? {
        guard let endAt else { return nil }
        return endAt.timeIntervalSince(startAt) / 60
    }

    func details<T: Decodable>(_ type: T.Type) -> T? {
        EventDetails.decode(type, from: detailsJSON)
    }

    func setDetails<T: Encodable>(_ value: T?) {
        detailsJSON = EventDetails.encode(value)
    }

    /// A `.travel` event as the zone resolver wants it. Nil for anything else,
    /// or for a flight written without its zone payload.
    var travelLeg: TravelLeg? {
        guard kind == .travel,
              let end = endAt,
              let d = details(TravelDetails.self)
        else { return nil }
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

    /// The pure value-type projection handed to analysis, export, and any view
    /// that does not need a live SwiftData object.
    var snapshot: EventSnapshot {
        EventSnapshot(
            id: id,
            kind: kind,
            startAt: startAt,
            endAt: endAt,
            intensity: intensity,
            label: label,
            amount: amount,
            placeID: place?.id,
            placeName: placeNameSnapshot ?? place?.name,
            placeCategory: place?.category,
            locationMode: locationMode,
            dayPart: dayPart,
            source: source,
            tags: tags,
            note: note,
            dayKey: dayKey,
            detailsJSON: detailsJSON
        )
    }
}

// MARK: - Well-known tags

enum EventTag {
    /// User flagged this meal as one they suspect. Kept as a *covariate* for
    /// analysis, never as the signal — "I flagged this" is a hypothesis, not an
    /// observation, and regressing on it mostly measures one's own priors.
    static let suspectedAllergen = "suspected-allergen"

    /// Marks a sentinel event meaning "this signal was affirmatively answered as
    /// nothing to report today", as distinct from having been skipped.
    ///
    /// Storing it as a tagged event rather than a separate table keeps the
    /// single-log design intact while preserving the distinction the analysis
    /// layer depends on — "no caffeine" and "didn't answer" must not both read
    /// as zero.
    static let noneReported = "none-reported"

    /// Mood logged from a check-in card (morning or evening), as opposed to a
    /// quick "how are you?" tap. Check-in mood is one reading per mode: changing
    /// your mind replaces it. Quick moods stay additive.
    static let checkIn = "check-in"

    /// A meal that is the rest of an earlier restaurant meal (takeout split
    /// across sittings). It carries that restaurant's place, so the restaurant
    /// engines treat it as continued exposure; `visitCount` leaves it out so
    /// one order is not counted as two visits.
    static let leftovers = "leftovers"
}
