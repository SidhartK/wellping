import Foundation

/// Time zones, in the two shapes a picker actually needs.
///
/// Two lists rather than one, because the two questions are different. Choosing
/// where you *live* happens once and must include everywhere — so that list is
/// the full set, grouped by region. Choosing where a flight *lands* happens at
/// 11pm with a boarding pass in hand, and a four-hundred-row wheel is unusable
/// then — so that list is short and covers the cases that come up, with the
/// current and home zones always in it.
enum TimeZoneCatalog {

    struct Zone: Hashable, Identifiable {
        let identifier: String
        var id: String { identifier }

        var timeZone: TimeZone { TimeZone(identifier: identifier) ?? .current }

        /// City plus current offset, e.g. "Tokyo (GMT+9)".
        ///
        /// The offset is the disambiguator that matters: "Phoenix" and "Denver"
        /// are the same string-length of information and a different hour.
        var displayName: String {
            String(format: "%@ (GMT%+g)", city, offsetHours)
        }

        var city: String {
            identifier.split(separator: "/").last
                .map { $0.replacingOccurrences(of: "_", with: " ") } ?? identifier
        }

        var region: String {
            identifier.split(separator: "/").first.map(String.init) ?? "Other"
        }

        /// Rounded to the nearest quarter hour, which covers Kathmandu and
        /// Chatham without printing a pointless ".0" for everywhere else.
        var offsetHours: Double {
            (Double(timeZone.secondsFromGMT()) / 3600 * 4).rounded() / 4
        }
    }

    /// The short list, for flight entry.
    static var common: [Zone] {
        let ids = [
            TimeZone.current.identifier,
            AppSettings.shared.homeZoneID,
            "America/Los_Angeles", "America/Denver", "America/Chicago",
            "America/New_York", "America/Sao_Paulo",
            "Europe/London", "Europe/Paris", "Europe/Athens",
            "Africa/Johannesburg",
            "Asia/Dubai", "Asia/Kolkata", "Asia/Bangkok",
            "Asia/Shanghai", "Asia/Tokyo",
            "Australia/Sydney", "Pacific/Auckland", "UTC",
        ]
        var seen = Set<String>()
        return ids
            .filter { seen.insert($0).inserted && TimeZone(identifier: $0) != nil }
            .map(Zone.init)
    }

    /// Everything, by region, for the home-zone picker.
    static var grouped: [(region: String, zones: [Zone])] {
        let zones = TimeZone.knownTimeZoneIdentifiers
            .map(Zone.init)
            // Legacy aliases like "US/Pacific" and the bare "GMT0" family are
            // duplicates of a canonical region/city entry, and only make the
            // list longer to scroll.
            .filter { $0.identifier.contains("/") && $0.region != "US" && $0.region != "Etc" }
        return Dictionary(grouping: zones, by: \.region)
            .map { (region: $0.key, zones: $0.value.sorted { $0.city < $1.city }) }
            .sorted { $0.region < $1.region }
    }

    /// A compact label for display, e.g. "Tokyo · GMT+9".
    static func shortLabel(_ zone: TimeZone) -> String {
        let z = Zone(identifier: zone.identifier)
        return String(format: "%@ · GMT%+g", z.city, z.offsetHours)
    }

    static func city(_ identifier: String) -> String {
        Zone(identifier: identifier).city
    }
}
