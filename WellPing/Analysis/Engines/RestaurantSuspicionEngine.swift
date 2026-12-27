import Foundation

/// Places that keep showing up in the hours before a stomachache.
///
/// ### Why this is not a correlation
///
/// A restaurant you visit twice a month cannot accumulate the sample a Spearman
/// test needs. What *can* be asked, honestly, is: "did I eat here in the
/// gluten-reaction window before a stomachache, more than once?" Two hits is
/// still a coincidence; it is also the lowest bar at which a list is worth
/// looking at instead of noise.
///
/// ### The window
///
/// Acute GI symptoms after gluten, in people with coeliac disease on a GFD:
/// median onset ~1 hour (range 10 min–48 h); most within 4 hours; nearly all
/// acute reactions within 24 hours (Silvester et al. 2016; later adult and
/// paediatric surveys agree). Check-in stomachaches are bucketed by day-part
/// and meal clocks are often a couple of hours off, so the lookback is 24 h
/// plus slack, and a short *forward* slack covers "evening" logged at 7pm for
/// a dinner that was actually at 9pm.
enum RestaurantSuspicionEngine {

    /// 24 h of documented onset plus 4 h for late logging / day-part buckets.
    static let lookback: TimeInterval = 28 * 3600
    /// Meal timestamp may sit after the symptom's representative hour.
    static let forwardSlack: TimeInterval = 4 * 3600
    /// Consecutive stomachache logs closer than this are one episode.
    /// Daily evening logs of the same bout stay together; a gap longer than
    /// a day-and-a-half is a new onset.
    static let episodeGap: TimeInterval = 36 * 3600
    /// A place only appears after this many distinct episodes.
    static let minimumHits = 2

    struct Suspect: Identifiable, Equatable {
        var id: String { key }
        /// Stable grouping key (place id, or a normalised name).
        let key: String
        let name: String
        /// Distinct stomachache episodes this place preceded.
        let hits: Int
        let lastHitAt: Date
    }

    static func run(_ events: [EventSnapshot]) -> [Suspect] {
        let meals = events.filter(isRestaurantMeal)
        let episodes = stomachacheEpisodes(in: events)
        guard !episodes.isEmpty, !meals.isEmpty else { return [] }

        var hits: [String: (name: String, episodeIDs: Set<UUID>, last: Date)] = [:]

        for episode in episodes {
            var seenThisEpisode = Set<String>()
            let windowStart = episode.firstAt.addingTimeInterval(-lookback)
            let windowEnd = episode.firstAt.addingTimeInterval(forwardSlack)
            for meal in meals where meal.startAt >= windowStart && meal.startAt <= windowEnd {
                let identity = placeIdentity(meal)
                guard seenThisEpisode.insert(identity.key).inserted else { continue }
                var entry = hits[identity.key] ?? (name: identity.name, episodeIDs: [], last: episode.firstAt)
                entry.episodeIDs.insert(episode.id)
                if episode.firstAt > entry.last { entry.last = episode.firstAt }
                hits[identity.key] = entry
            }
        }

        return hits.compactMap { key, value in
            let count = value.episodeIDs.count
            guard count >= minimumHits else { return nil }
            return Suspect(key: key, name: value.name, hits: count, lastHitAt: value.last)
        }
        .sorted {
            if $0.hits != $1.hits { return $0.hits > $1.hits }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    // MARK: - Stomachaches

    static func isStomachache(_ label: String?) -> Bool {
        guard let raw = label?.lowercased() else { return false }
        let compact = raw.filter { $0.isLetter }
        if compact.contains("stomach") { return true }
        if compact.contains("tummy") { return true }
        if compact.contains("abdominal") { return true }
        return false
    }

    private struct Episode {
        let id: UUID
        let firstAt: Date
    }

    /// Earliest log of each bout. Repeat logs while symptoms are still running
    /// do not open a new lookback — that would blame every restaurant eaten
    /// *during* a reaction.
    private static func stomachacheEpisodes(in events: [EventSnapshot]) -> [Episode] {
        let logs = events
            .filter { $0.kind == .symptom && !$0.isNoneReported && isStomachache($0.label) }
            .sorted { $0.startAt < $1.startAt }
        guard !logs.isEmpty else { return [] }

        var episodes: [Episode] = []
        var currentFirst = logs[0].startAt
        var currentLast = logs[0].startAt
        episodes.append(Episode(id: logs[0].id, firstAt: currentFirst))

        for log in logs.dropFirst() {
            if log.startAt.timeIntervalSince(currentLast) > episodeGap {
                currentFirst = log.startAt
                episodes.append(Episode(id: log.id, firstAt: currentFirst))
            }
            currentLast = log.startAt
        }
        return episodes
    }

    // MARK: - Meals

    static func isRestaurantMeal(_ event: EventSnapshot) -> Bool {
        guard event.kind == .food, !event.isNoneReported else { return false }
        let name = event.placeName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !name.isEmpty
    }

    static func placeIdentity(_ meal: EventSnapshot) -> (key: String, name: String) {
        let name = meal.placeName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "restaurant"
        if let id = meal.placeID {
            return (id.uuidString, name)
        }
        return (name.lowercased(), name)
    }
}
