import Foundation
import SwiftData

/// A place food came from.
///
/// This is a relationship target rather than a free-text field on `LogEvent`,
/// because the restaurant cross-contamination question needs stable identity.
/// Free text drifts — "Chipotle", "chipotle", "Chipotle Broadway" — and every
/// drift splits the sample for a question that already has barely enough data.
@Model
final class Place {
    /// Stable identity for analysis and for import resolution, which tries
    /// id → name → create, in that order.
    @Attribute(.unique) var id: UUID

    /// Unique so import can resolve by name, and so the same restaurant cannot
    /// be created twice by autocomplete misses.
    @Attribute(.unique) var name: String

    /// Cuisine or type — "thai", "cafe", "fast-casual".
    ///
    /// This is rung 2 of the restaurant ladder. Per-place sample size stays tiny
    /// for a long time (you visit a given restaurant maybe monthly), so grouping
    /// by category is what makes an answer reachable in months rather than years.
    var category: String?

    var lastVisited: Date?
    var createdAt: Date

    /// Deliberately **not** stored: a cached visit count goes stale the moment
    /// an event is deleted. Derived by `LogStore.visitCount(for:)` instead.
    ///
    /// Also deliberately absent: any analysis-computed score. `Analysis/` cannot
    /// import SwiftData, so engines emit `Insight`s and `LogStore` caches
    /// anything that needs persisting.

    @Relationship(deleteRule: .nullify, inverse: \LogEvent.place)
    var events: [LogEvent] = []

    init(name: String, category: String? = nil, lastVisited: Date? = nil) {
        self.id = UUID()
        self.name = name
        self.category = category
        self.lastVisited = lastVisited
        self.createdAt = .now
    }
}

/// A symptom the user has chosen to track.
///
/// Symptom types are **data, not code**, and the app ships with none defined.
/// The user is asymptomatic for their allergens — reactions surface as fatigue —
/// so a hardcoded list would be a card answered "none" every night forever.
/// But the list must be extensible, because the thing noticed in month three is
/// exactly the thing worth catching.
@Model
final class SymptomType {
    @Attribute(.unique) var id: UUID
    var name: String

    /// Archived rather than deleted: retiring a type must not orphan the events
    /// already logged against it.
    var isArchived: Bool

    var createdAt: Date

    init(name: String) {
        self.id = UUID()
        self.name = name
        self.isArchived = false
        self.createdAt = .now
    }
}

/// Normalizes free-text symptom names so spelling variants collapse.
///
/// "stomach ache", "Stomachache", and whitespace noise must not split samples
/// that are already barely large enough for analysis.
enum SymptomName {
    static let stomachache = "stomachache"

    /// Comparison key: lowercased, whitespace/hyphen stripped for stomachache
    /// variants; otherwise trimmed + lowercased.
    static func matchingKey(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let compacted = trimmed
            .lowercased()
            .replacingOccurrences(of: "-", with: "")
            .filter { !$0.isWhitespace }
        if compacted == stomachache { return stomachache }
        return trimmed.lowercased()
    }

    /// Display form written into events / SymptomType rows.
    static func displayName(for raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if matchingKey(trimmed) == stomachache { return stomachache }
        return trimmed
    }

    static func matches(_ a: String, _ b: String) -> Bool {
        matchingKey(a) == matchingKey(b)
    }
}
