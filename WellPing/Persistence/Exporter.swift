import Foundation

/// JSON export and import.
///
/// **Both directions ship together, on purpose.** An export with no reader is
/// not a backup, and this app has no cloud: a free signing certificate can be
/// invalidated by unrelated Xcode activity, and if that ever forces a delete,
/// the data goes with it. This file is the only real recovery path.
enum Exporter {

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func makeBundle(from store: LogStore) -> ExportBundle {
        ExportBundle(
            exportedAt: .now,
            places: store.allPlaces().map {
                PlaceRef(id: $0.id, name: $0.name, category: $0.category)
            },
            symptomTypes: store.symptomTypes(includeArchived: true).map(\.name),
            events: store.allEvents().map(\.snapshot)
        )
    }

    static func exportJSON(from store: LogStore) throws -> Data {
        try encoder.encode(makeBundle(from: store))
    }

    /// Writes to a temporary file for the share sheet.
    ///
    /// Uses a unique subdirectory so a previous export with the same date-name
    /// cannot leave a stale file, and so the activity sheet always has a fresh
    /// URL to hand off.
    static func writeToTemporaryFile(from store: LogStore) throws -> URL {
        let data = try exportJSON(from: store)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let name = "WellPing-\(formatter.string(from: .now)).json"
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WellPingExport-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Overwrites the rolling latest backup under Application Support.
    ///
    /// Atomic so a crash mid-write cannot leave a half-written recovery file.
    @discardableResult
    static func writeLatestBackup(from store: LogStore) throws -> URL {
        let data = try exportJSON(from: store)
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = support.appendingPathComponent("Backups", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("WellPing-latest.json")
        try data.write(to: url, options: .atomic)
        return url
    }
}

enum Importer {

    struct Result {
        var eventsAdded = 0
        var eventsSkipped = 0
        var placesCreated = 0
        var symptomTypesCreated = 0
    }

    enum ImportError: Error, LocalizedError {
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .unreadable(let detail): return "Couldn't read that file: \(detail)"
            }
        }
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Merge a bundle into the store.
    ///
    /// **Idempotent by event id.** Re-importing the same file adds nothing,
    /// which is what makes "export → wipe → import" a safe recovery rather than
    /// a duplication risk.
    @discardableResult
    static func merge(data: Data, into store: LogStore) throws -> Result {
        let bundle: ExportBundle
        do {
            bundle = try decoder.decode(ExportBundle.self, from: data)
        } catch {
            throw ImportError.unreadable(error.localizedDescription)
        }
        return merge(bundle: bundle, into: store)
    }

    @discardableResult
    static func merge(bundle: ExportBundle, into store: LogStore) -> Result {
        var result = Result()

        // Symptom types first — events may reference them by name.
        let existingTypes = Set(store.symptomTypes(includeArchived: true).map { $0.name.lowercased() })
        for name in bundle.symptomTypes where !existingTypes.contains(name.lowercased()) {
            store.addSymptomType(named: name)
            result.symptomTypesCreated += 1
        }

        // Places: resolve by id, then by name, and only then create. Skipping
        // the id step would silently duplicate every restaurant on a real merge
        // even though an export → wipe → import round-trip still looked fine.
        var placesByID: [UUID: Place] = [:]
        let existingPlaces = store.allPlaces()
        for ref in bundle.places {
            if let match = existingPlaces.first(where: { $0.id == ref.id }) {
                placesByID[ref.id] = match
                continue
            }
            if let match = store.place(named: ref.name, category: ref.category) {
                placesByID[ref.id] = match
                if !existingPlaces.contains(where: { $0.id == match.id }) {
                    result.placesCreated += 1
                }
            }
        }

        let existingIDs = Set(store.allEvents().map(\.id))
        for snapshot in bundle.events {
            guard !existingIDs.contains(snapshot.id) else {
                result.eventsSkipped += 1
                continue
            }
            store.insert(snapshot: snapshot, place: snapshot.placeID.flatMap { placesByID[$0] })
            result.eventsAdded += 1
        }

        store.save()
        return result
    }
}
