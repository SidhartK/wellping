import Foundation
import SwiftData

/// Versioned schema, wired up from day one rather than "later".
///
/// SwiftData's lightweight migration handles *additive optional* properties. It
/// does not handle a new non-optional property without a default, a rename, or a
/// changed relationship — all of which are certain to happen to this model.
/// Standing the versioning up now costs a few lines; retrofitting it onto a
/// store that holds the only copy of a year of data costs considerably more.
///
/// **Rule for every future change: new properties are optional or have a default.**
/// If that ever stops being possible, add `SchemaV2` and a migration stage here.
enum SchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { .init(1, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [LogEvent.self, Place.self, SymptomType.self]
    }
}

enum WellPingMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [SchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}

/// Builds the app's `ModelContainer`.
///
/// Kept out of the SwiftUI scene so it can also be constructed from the
/// notification handler, which background-launches the app to record a mood tap
/// without ever creating a scene.
enum ModelContainerFactory {

    static func make(inMemory: Bool = false) -> ModelContainer {
        let config = ModelConfiguration(isStoredInMemoryOnly: inMemory)
        do {
            return try ModelContainer(
                for: Schema(SchemaV1.models),
                migrationPlan: WellPingMigrationPlan.self,
                configurations: config
            )
        } catch {
            // A container that cannot open is unrecoverable and would silently
            // eat every write, so fail loudly rather than limping along.
            fatalError("Could not create ModelContainer: \(error)")
        }
    }
}
