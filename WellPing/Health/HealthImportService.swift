import Foundation
import HealthKit

/// Reads steps, workouts, and sleep from Apple Health.
///
/// Acts as a **fallback** behind `GoogleHealthService`, which reads Fitbit
/// data directly from Google Health. Any data source that writes to Apple
/// Health (Apple Watch, phone pedometer, etc.) is picked up here.
///
/// **Read-only.** The app requests no share permissions and never writes to Health.
@Observable
final class HealthImportService {

    private let healthStore = HKHealthStore()
    private let settings: AppSettings

    var lastImportError: String?
    var isAuthorized = false

    init(settings: AppSettings = .shared) {
        self.settings = settings
        // Restore the connected state rather than re-requesting authorization
        // on every launch.
        self.isAuthorized = settings.healthConnected
    }

    static var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private var readTypes: Set<HKObjectType> {
        var types: Set<HKObjectType> = []
        if let steps = HKQuantityType.quantityType(forIdentifier: .stepCount) {
            types.insert(steps)
        }
        if let sleep = HKCategoryType.categoryType(forIdentifier: .sleepAnalysis) {
            types.insert(sleep)
        }
        types.insert(HKObjectType.workoutType())
        return types
    }

    /// Ask for read access.
    ///
    /// **Never called automatically on launch.** It is triggered only by an
    /// explicit "Connect Apple Health" tap, for two reasons: a cold permission
    /// prompt at first launch is bad manners, and — more importantly — this call
    /// raises an Objective-C `NSException` rather than returning an error when
    /// the HealthKit entitlement is missing from the signed build. Swift cannot
    /// catch that, so an unguarded call on launch is an unrecoverable crash
    /// loop. Free-team signing makes a missing entitlement a live possibility,
    /// so the call is wrapped and the failure is reported rather than fatal.
    func requestAuthorization() async -> Bool {
        guard Self.isAvailable else {
            lastImportError = "Health data isn't available on this device."
            return false
        }

        let types = readTypes
        var thrown: Error?
        var authorizationError: Error?

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let box = ResumeOnce(continuation)
            do {
                // Bridges to a throwing call: the `NSError **` + `BOOL` pair is
                // imported by Swift as `throws`.
                try WPObjCException.run {
                    self.healthStore.requestAuthorization(toShare: [], read: types) { _, error in
                        authorizationError = error
                        box.resume()
                    }
                }
            } catch {
                // The exception fires synchronously, so the completion handler
                // never runs — resume here instead or the task hangs forever.
                thrown = error
                box.resume()
            }
        }

        if let thrown {
            lastImportError = """
            Health access was refused by the system: \(thrown.localizedDescription) \
            This usually means the HealthKit entitlement isn't in the signed build.
            """
            isAuthorized = false
            return false
        }

        if let authorizationError {
            lastImportError = authorizationError.localizedDescription
            isAuthorized = false
            return false
        }

        lastImportError = nil
        isAuthorized = true
        settings.healthConnected = true
        return true
    }

    // MARK: Import

    /// Pulls the last `days` days into the store.
    ///
    /// Safe to call repeatedly: every imported event carries the `HKSample`
    /// UUID as `externalID`, and existing rows with a matching id are skipped.
    @discardableResult
    func importRecent(days: Int = 7, into store: LogStore) async -> Int {
        guard settings.healthKitEnabled, Self.isAvailable, isAuthorized else { return 0 }

        let end = Date()
        guard let start = Calendar.current.date(byAdding: .day, value: -days, to: end) else {
            return 0
        }

        var imported = 0
        imported += await importSteps(from: start, to: end, into: store)
        imported += await importWorkouts(from: start, to: end, into: store)
        imported += await importSleep(from: start, to: end, into: store)
        return imported
    }

    private func importSteps(from start: Date, to end: Date, into store: LogStore) async -> Int {
        guard let type = HKQuantityType.quantityType(forIdentifier: .stepCount) else { return 0 }

        let interval = DateComponents(day: 1)
        let query = HKStatisticsCollectionQuery(
            quantityType: type,
            quantitySamplePredicate: HKQuery.predicateForSamples(withStart: start, end: end),
            options: .cumulativeSum,
            anchorDate: Calendar.current.startOfDay(for: start),
            intervalComponents: interval
        )

        // Collect on the HK callback queue, then hop to MainActor before any
        // LogStore mutation — ModelContext is main-actor-bound and writing from
        // here is what froze the UI on notification / foreground refresh.
        let collected: [(startDate: Date, steps: Double)] = await withCheckedContinuation { continuation in
            query.initialResultsHandler = { _, results, _ in
                guard let results else {
                    continuation.resume(returning: [])
                    return
                }
                var items: [(Date, Double)] = []
                results.enumerateStatistics(from: start, to: end) { statistics, _ in
                    guard let sum = statistics.sumQuantity() else { return }
                    items.append((statistics.startDate, sum.doubleValue(for: .count())))
                }
                continuation.resume(returning: items)
            }
            healthStore.execute(query)
        }

        return await MainActor.run {
            var count = 0
            for item in collected {
                // Statistics buckets start at midnight. DayKey subtracts
                // dayStartHour (6), so a midnight instant maps to the *previous*
                // logical day. Sample at noon — same trick as GoogleHealthService.
                let sample = item.startDate.addingTimeInterval(12 * 3600)
                let key = settings.dayKey(for: sample)
                let extID = "steps-\(key)"
                // Replace only this importer's row; preserve Google Fit / manual.
                store.clear(kind: .steps, on: key, source: .healthKit, externalID: extID)
                store.add(
                    kind: .steps,
                    startAt: sample,
                    dayKey: key,
                    amount: item.steps,
                    source: .healthKit,
                    externalID: extID
                )
                count += 1
            }
            return count
        }
    }

    private func importWorkouts(from start: Date, to end: Date, into store: LogStore) async -> Int {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end)

        let workouts: [HKWorkout] = await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: HKObjectType.workoutType(),
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, _ in
                continuation.resume(returning: (samples as? [HKWorkout]) ?? [])
            }
            healthStore.execute(query)
        }

        return await MainActor.run {
            var count = 0
            for workout in workouts {
                let externalID = workout.uuid.uuidString
                guard !store.hasEvent(withExternalID: externalID) else { continue }

                let key = settings.dayKey(for: workout.startDate)
                store.add(
                    kind: .exercise,
                    startAt: workout.startDate,
                    dayKey: key,
                    endAt: workout.endDate,
                    label: workout.workoutActivityType.wpLabel,
                    amount: workout.duration / 60,
                    dayPart: DayPart.of(
                        workout.startDate,
                        dayStartHour: settings.dayStartHour,
                        zone: settings.zone(at: workout.startDate)
                    ),
                    source: .healthKit,
                    externalID: externalID
                )
                count += 1
            }
            return count
        }
    }

    private func importSleep(from start: Date, to end: Date, into store: LogStore) async -> Int {
        guard let type = HKCategoryType.categoryType(forIdentifier: .sleepAnalysis) else { return 0 }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end)

        let samples: [HKCategorySample] = await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, _ in
                continuation.resume(returning: (samples as? [HKCategorySample]) ?? [])
            }
            healthStore.execute(query)
        }

        // Health emits many fragments per night (core/deep/REM/awake).
        // Collapse to one interval per wake-day, which is the shape the
        // rest of the app expects.
        let asleep = samples.filter { $0.value != HKCategoryValueSleepAnalysis.inBed.rawValue }
        let byDay = Dictionary(grouping: asleep) {
            settings.dayKey(for: $0.endDate)
        }

        return await MainActor.run {
            var count = 0
            for (key, group) in byDay {
                guard let first = group.map(\.startDate).min(),
                      let last = group.map(\.endDate).max()
                else { continue }

                // Never overwrite a hand-entered answer with a machine one.
                let existing = store.events(on: key, kind: .sleep)
                if existing.contains(where: { $0.source == .manual }) { continue }
                for event in existing { store.delete(event) }

                store.add(
                    kind: .sleep,
                    startAt: first,
                    dayKey: key,
                    endAt: last,
                    source: .healthKit,
                    externalID: "sleep-\(key)"
                )
                count += 1
            }
            return count
        }
    }
}

/// Guarantees a continuation is resumed exactly once.
///
/// Both the completion handler and the exception path can reach the same
/// continuation; resuming twice is a hard crash and resuming zero times hangs
/// the task, so the choice is made in one place.
private final class ResumeOnce: @unchecked Sendable {
    private let continuation: CheckedContinuation<Void, Never>
    private var hasResumed = false
    private let lock = NSLock()

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func resume() {
        lock.lock()
        defer { lock.unlock() }
        guard !hasResumed else { return }
        hasResumed = true
        continuation.resume()
    }
}

private extension HKWorkoutActivityType {
    var wpLabel: String {
        switch self {
        case .running:            return "run"
        case .walking, .hiking:   return "walk"
        case .cycling:            return "cycle"
        case .yoga:               return "yoga"
        case .traditionalStrengthTraining, .functionalStrengthTraining:
            return "gym"
        default:                  return "other"
        }
    }
}
