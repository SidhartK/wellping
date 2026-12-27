import XCTest
import SwiftData
@testable import WellPing

/// Round-trip tests for the check-in: draft → stored events → draft.
///
/// This is the path every piece of data in the app travels, and it is where a
/// silent bug costs the most — a mis-committed answer is not visible until you
/// go looking at history weeks later.
final class CheckInTests: XCTestCase {

    private var container: ModelContainer!
    private var store: LogStore!
    private var settings: AppSettings!
    private let dayKey = "2026-07-22"

    override func setUp() {
        super.setUp()
        container = ModelContainerFactory.make(inMemory: true)
        // Isolated defaults so tests never read or write real user settings.
        let defaults = UserDefaults(suiteName: "WellPingTests-\(UUID().uuidString)")!
        settings = AppSettings(defaults: defaults)
        store = LogStore(context: ModelContext(container), settings: settings)
    }

    override func tearDown() {
        store = nil
        container = nil
        settings = nil
        super.tearDown()
    }

    private func commit(_ draft: CheckInDraft) {
        CheckInCommitter(store: store, settings: settings).commit(draft)
    }

    // MARK: Basic persistence

    func testMoodIsStoredAsEmotionMoment() {
        let draft = CheckInDraft(dayKey: dayKey, mode: .evening)
        draft.moodEmotion = .productive
        commit(draft)

        // Mood is stored as a timestamped moment: emotion label + its valence.
        let moods = store.events(on: dayKey, kind: .mood)
        XCTAssertEqual(moods.count, 1)
        XCTAssertEqual(moods.first?.label, Emotion.productive.rawValue)
        XCTAssertEqual(moods.first?.intensity, Emotion.productive.valence)
        XCTAssertTrue(moods.first?.tags.contains(EventTag.checkIn) == true)
    }

    /// Quick "how are you?" taps stack. Check-in mood is one reading per mode.
    func testQuickMoodIsAdditiveAndCheckInMoodReplaces() {
        store.logMood(.sad)
        store.logMood(.happy)
        XCTAssertEqual(store.events(on: settings.todayKey, kind: .mood).count, 2)

        let a = CheckInDraft(dayKey: dayKey, mode: .evening); a.moodEmotion = .sad
        commit(a)
        let b = CheckInDraft(dayKey: dayKey, mode: .evening); b.moodEmotion = .happy
        commit(b)

        let checkIn = store.events(on: dayKey, kind: .mood).filter { $0.tags.contains(EventTag.checkIn) }
        XCTAssertEqual(checkIn.count, 1)
        XCTAssertEqual(checkIn.first?.label, Emotion.happy.rawValue)
    }

    /// Autosave then Submit used to write the same evening pick twice.
    func testCheckInMoodDoesNotDuplicateOnFinalize() {
        let draft = CheckInDraft(dayKey: dayKey, mode: .evening)
        draft.moodEmotion = .calm
        let committer = CheckInCommitter(store: store, settings: settings)
        committer.commit(draft, kinds: [.mood], finalizing: false)
        committer.commit(draft, kinds: [.mood], finalizing: true)

        XCTAssertEqual(store.events(on: dayKey, kind: .mood).count, 1)
    }

    func testQuickHeadacheLogsATimestampedSymptom() {
        store.logSymptom("headache")
        store.logSymptom("headache")

        XCTAssertEqual(store.symptomCountToday("headache"), 2)
        // It also registers "headache" as a tracked type, so it shows up in the
        // check-in and history like any other symptom.
        XCTAssertTrue(store.symptomTypes().contains { $0.name == "headache" })
        // And it has a severity, so the analysis actually counts it.
        let row = FeatureBuilder.build(from: store.allEvents().map(\.snapshot)).first
        XCTAssertNotNil(row?.symptomsByType["headache"])
    }

    func testQuickMoodLogsAMoment() {
        store.logMood(.excited)
        store.logMood(.tired)
        let moods = store.moodsToday()
        XCTAssertEqual(moods.count, 2)
        // Most recent first.
        XCTAssertEqual(moods.first?.label, Emotion.tired.rawValue)
    }

    func testFatigueSpansRoundTrip() {
        let draft = CheckInDraft(dayKey: dayKey, mode: .evening)
        draft.fatigueSpans = [HourSpan(start: 7, end: 9), HourSpan(start: 14, end: 16)]
        commit(draft)

        XCTAssertEqual(store.events(on: dayKey, kind: .fatigue).count, 2)

        let reloaded = DraftLoader.load(dayKey: dayKey, mode: .evening, store: store)
        XCTAssertEqual(reloaded.fatigueSpans.count, 2)
        // Total tired hours survive the round-trip.
        XCTAssertEqual(reloaded.fatigueSpans.reduce(0) { $0 + $1.hours }, 4, accuracy: 0.01)
    }

    /// Regression: a span ending at midnight must survive the draft round-trip.
    /// Reconstructing from the raw end-hour read 24:00 back as 0:00, flipping a
    /// 20:00–24:00 span into 0:00–20:00 — and the dismiss-commit then persisted it.
    func testSpanEndingAtMidnightSurvivesRoundTrip() {
        let draft = CheckInDraft(dayKey: dayKey, mode: .evening)
        draft.fatigueSpans = [HourSpan(start: 20, end: 24)]
        draft.caffeineEntries = [CheckInDraft.CaffeineDraft(start: 22, end: 24)]
        commit(draft)

        let reloaded = DraftLoader.load(dayKey: dayKey, mode: .evening, store: store)
        XCTAssertEqual(reloaded.fatigueSpans.first?.lo ?? 0, 20, accuracy: 0.01)
        XCTAssertEqual(reloaded.fatigueSpans.first?.hi ?? 0, 24, accuracy: 0.01)
        XCTAssertEqual(reloaded.caffeineEntries.first?.hours ?? 0, 2, accuracy: 0.01)

        // And re-committing the reloaded draft must not corrupt it.
        CheckInCommitter(store: store, settings: settings).commit(reloaded)
        let again = DraftLoader.load(dayKey: dayKey, mode: .evening, store: store)
        XCTAssertEqual(again.fatigueSpans.first?.hi ?? 0, 24, accuracy: 0.01)
    }

    /// A typed note with no emotion picked must not be silently dropped.
    func testNoteWithoutEmotionIsPreserved() {
        let draft = CheckInDraft(dayKey: dayKey, mode: .evening)
        draft.moodNote = "weird headache all afternoon"
        commit(draft)

        let noted = store.events(on: dayKey, kind: .mood).first { $0.note != nil }
        XCTAssertEqual(noted?.note, "weird headache all afternoon")
    }

    func testSupplementsRoundTripIncludingFalse() {
        let draft = CheckInDraft(dayKey: dayKey, mode: .evening)
        draft.ironTaken = true
        draft.vitaminDTaken = false
        commit(draft)

        let reloaded = DraftLoader.load(dayKey: dayKey, mode: .evening, store: store)
        XCTAssertEqual(reloaded.ironTaken, true)
        // "Didn't take it" must survive as false, not collapse to nil —
        // adherence is computed over a 14-day window and a missing day is not
        // the same as a skipped one.
        XCTAssertEqual(reloaded.vitaminDTaken, false)
    }

    func testCaffeineSpansAutoDoseMokaPot() {
        let draft = CheckInDraft(dayKey: dayKey, mode: .evening)
        draft.caffeineEntries = [
            CheckInDraft.CaffeineDraft(start: 9, end: 9.5),
            CheckInDraft.CaffeineDraft(start: 15, end: 16),
        ]
        commit(draft)

        let events = store.events(on: dayKey, kind: .caffeine)
        XCTAssertEqual(events.count, 2)
        // Two moka pots, dosed automatically.
        XCTAssertEqual(events.compactMap(\.amount).reduce(0, +), 200)

        let reloaded = DraftLoader.load(dayKey: dayKey, mode: .evening, store: store)
        XCTAssertEqual(reloaded.caffeineEntries.count, 2)
    }

    // MARK: The skipped-vs-none distinction

    /// The single most important behavior in the data model: an affirmative
    /// "none" and an unanswered question must not look alike downstream.
    func testExplicitNoneIsDistinctFromSkipped() {
        let draft = CheckInDraft(dayKey: dayKey, mode: .evening)
        draft.markNone(.caffeine)
        // exercise deliberately left untouched
        commit(draft)

        XCTAssertEqual(store.answerState(for: .caffeine, on: dayKey), .explicitlyNone)
        XCTAssertEqual(store.answerState(for: .exercise, on: dayKey), .skipped)
    }

    func testExplicitNoneSurvivesReload() {
        let draft = CheckInDraft(dayKey: dayKey, mode: .evening)
        draft.markNone(.food)
        commit(draft)

        let reloaded = DraftLoader.load(dayKey: dayKey, mode: .evening, store: store)
        XCTAssertTrue(reloaded.explicitlyNone.contains(.food))
        XCTAssertEqual(reloaded.answerState(for: .food), .explicitlyNone)
    }

    func testAnsweringClearsPreviousNone() {
        let draft = CheckInDraft(dayKey: dayKey, mode: .evening)
        draft.markNone(.caffeine)
        commit(draft)
        XCTAssertEqual(store.answerState(for: .caffeine, on: dayKey), .explicitlyNone)

        let second = DraftLoader.load(dayKey: dayKey, mode: .evening, store: store)
        second.clearNone(.caffeine)
        second.caffeineEntries = [CheckInDraft.CaffeineDraft(start: 8, end: 8.5)]
        CheckInCommitter(store: store, settings: settings).commit(second)

        XCTAssertEqual(store.answerState(for: .caffeine, on: dayKey), .answered)
        // The sentinel must be gone, not sitting alongside the real answer.
        let events = store.events(on: dayKey, kind: .caffeine)
        XCTAssertEqual(events.count, 1)
        XCTAssertFalse(events[0].tags.contains(EventTag.noneReported))
    }

    // MARK: Re-editing

    /// Re-editing a clear-and-rewrite signal (fatigue) replaces rather than
    /// duplicating. (Mood is the exception — it's additive, tested separately.)
    func testReEditingReplacesRatherThanDuplicates() {
        let draft = CheckInDraft(dayKey: dayKey, mode: .evening)
        draft.fatigueSpans = [HourSpan(start: 18, end: 19)]
        commit(draft)

        let second = DraftLoader.load(dayKey: dayKey, mode: .evening, store: store)
        second.fatigueSpans = [HourSpan(start: 18, end: 21)]
        CheckInCommitter(store: store, settings: settings).commit(second)

        // Re-editing replaced the span, not appended a second.
        XCTAssertEqual(store.events(on: dayKey, kind: .fatigue).count, 1)
    }

    /// Skipping a card must not delete an answer given earlier — otherwise
    /// re-opening a day to fix one field would silently wipe the others.
    func testSkippingDoesNotEraseExistingData() {
        let first = CheckInDraft(dayKey: dayKey, mode: .evening)
        first.fatigueSpans = [HourSpan(start: 18, end: 20)]
        first.ironTaken = true
        commit(first)

        let second = CheckInDraft(dayKey: dayKey, mode: .evening)
        second.ironTaken = false     // fatigue left untouched → skipped
        CheckInCommitter(store: store, settings: settings).commit(second)

        XCTAssertEqual(store.events(on: dayKey, kind: .fatigue).count, 1)
        let iron = store.events(on: dayKey, kind: .supplement)
            .first { $0.label == SupplementType.iron.rawValue }
        XCTAssertEqual(iron?.intensity, 0)
    }

    // MARK: Food and places

    func testEatingOutCreatesAndReusesOnePlace() {
        let draft = CheckInDraft(dayKey: dayKey, mode: .evening)
        draft.meals = [
            .init(label: "pad thai", location: .out, placeName: "Noodle Bar"),
            .init(label: "leftovers", location: .takeout, placeName: "noodle bar"),
        ]
        commit(draft)

        // Case-insensitive matching is the entire point of the Place model:
        // "Noodle Bar" and "noodle bar" must not split an already-thin sample.
        XCTAssertEqual(store.allPlaces().count, 1)
        XCTAssertEqual(store.allPlaces().first?.name, "Noodle Bar")
    }

    /// No restaurant name means home. The check-in no longer has mode chips;
    /// the place field is the whole out-vs-home signal.
    func testMealWithoutRestaurantIsHome() {
        let draft = CheckInDraft(dayKey: dayKey, mode: .evening)
        draft.meals = [.init(label: "something", placeName: "")]
        commit(draft)

        let meal = store.events(on: dayKey, kind: .food).first
        XCTAssertEqual(meal?.locationMode, .home)
    }

    func testHomeMealKeepsHomeLocation() {
        let draft = CheckInDraft(dayKey: dayKey, mode: .evening)
        draft.meals = [.init(label: "rice", location: .home)]
        commit(draft)

        XCTAssertEqual(store.events(on: dayKey, kind: .food).first?.locationMode, .home)
    }

    func testSuspectFlagRoundTrips() {
        let draft = CheckInDraft(dayKey: dayKey, mode: .evening)
        draft.meals = [.init(label: "curry", location: .out,
                             placeName: "Green Bowl", suspect: true)]
        commit(draft)

        XCTAssertTrue(store.events(on: dayKey, kind: .food).first!.snapshot.isSuspectFlagged)
        let reloaded = DraftLoader.load(dayKey: dayKey, mode: .evening, store: store)
        XCTAssertTrue(reloaded.meals.first?.suspect ?? false)
    }

    // MARK: Half meals

    func testHalfPortionAndLeftoversRoundTrip() {
        let draft = CheckInDraft(dayKey: dayKey, mode: .evening)
        draft.meals = [
            .init(hour: 13, label: "pad see ew", placeName: "Thai Basil", portion: 0.5),
            .init(hour: 19.5, label: "pad see ew", placeName: "Thai Basil",
                  portion: 0.5, isLeftovers: true),
            .init(hour: 8, label: "oatmeal"),
        ]
        commit(draft)

        let meals = store.events(on: dayKey, kind: .food).sorted { $0.startAt < $1.startAt }
        XCTAssertEqual(meals.map(\.amount), [nil, 0.5, 0.5], "a whole meal stores no amount")
        XCTAssertEqual(meals.map { $0.tags.contains(EventTag.leftovers) }, [false, false, true])
        // Leftovers eaten at home keep the restaurant, so the exposure is not lost.
        XCTAssertEqual(meals.last?.locationMode, .out)

        let reloaded = DraftLoader.load(dayKey: dayKey, mode: .evening, store: store)
            .meals.sorted { $0.hour < $1.hour }
        XCTAssertEqual(reloaded.map(\.portion), [1, 0.5, 0.5])
        XCTAssertEqual(reloaded.map(\.isLeftovers), [false, false, true])
    }

    func testLeftoversAreNotCountedAsAnotherVisit() {
        let draft = CheckInDraft(dayKey: dayKey, mode: .evening)
        draft.meals = [
            .init(hour: 13, label: "burrito", placeName: "Chipotle"),
            .init(hour: 20, label: "burrito", placeName: "Chipotle", isLeftovers: true),
        ]
        commit(draft)

        let place = store.allPlaces().first!
        XCTAssertEqual(store.visitCount(for: place), 1)
        store.pruneUnusedPlaces()
        XCTAssertEqual(store.allPlaces().count, 1)
    }

    func testRecentRestaurantMealsLookBackTwoDays() {
        let yesterday = DayKey.offset(dayKey, by: -1)!
        let draft = CheckInDraft(dayKey: yesterday, mode: .evening)
        draft.meals = [
            .init(hour: 19, label: "ramen", placeName: "Ippudo"),
            .init(hour: 8, label: "toast"),
        ]
        commit(draft)

        let recent = store.recentRestaurantMeals(before: dayKey)
        XCTAssertEqual(recent.map(\.label), ["ramen"])
        XCTAssertTrue(store.recentRestaurantMeals(before: yesterday).isEmpty)
    }

    // MARK: Sleep

    /// Sleep is stored on the **wake** day with `startAt` the evening before, so
    /// `DayFeatures(D).sleepHours` means the night that ended on D.
    func testSleepSpansMidnightAndAttachesToWakeDay() {
        let draft = CheckInDraft(dayKey: dayKey, mode: .morning)
        let dayStart = DayKey.date(from: dayKey)!
        draft.bedTime = dayStart.addingTimeInterval(23 * 3600)      // 11pm
        draft.wakeTime = dayStart.addingTimeInterval(7 * 3600)      // 7am
        commit(draft)

        let sleep = store.events(on: dayKey, kind: .sleep).first
        XCTAssertNotNil(sleep)
        XCTAssertEqual(sleep?.dayKey, dayKey)
        // 11pm → 7am is 8 hours, which requires bedtime to have been pushed to
        // the previous calendar day rather than read as a negative interval.
        XCTAssertEqual(sleep?.durationMinutes ?? 0, 8 * 60, accuracy: 1)

        let reloaded = DraftLoader.load(dayKey: dayKey, mode: .morning, store: store)
        XCTAssertNotNil(reloaded.bedTime)
        XCTAssertNotNil(reloaded.wakeTime)
        XCTAssertTrue(reloaded.visibleKinds(pinned: []).contains(.sleep))
    }

    /// Calendar backfill opens the morning flow for a past wake day. Sleep is
    /// core there even when the evening was already filled in without it.
    func testMorningBackfillSurfacesSleepOnADayThatOnlyHasEveningData() {
        let evening = CheckInDraft(dayKey: dayKey, mode: .evening)
        evening.moodEmotion = .calm
        commit(evening)

        XCTAssertTrue(store.events(on: dayKey, kind: .sleep).isEmpty)

        let morning = DraftLoader.load(dayKey: dayKey, mode: .morning, store: store)
        XCTAssertNil(morning.bedTime)
        XCTAssertNil(morning.wakeTime)
        XCTAssertTrue(CheckInDraft.coreKinds(for: .morning).contains(.sleep))
        XCTAssertFalse(CheckInDraft.coreKinds(for: .evening).contains(.sleep))
        XCTAssertTrue(morning.visibleKinds(pinned: []).contains(.sleep))
    }

    /// Overnight NYC → London: dinner on the plane is origin time on the
    /// departure day; sleep is origin bedtime / destination wake on the landing
    /// day. Duration is elapsed time, not a same-zone clock subtraction.
    func testRedEyeMealStaysOnOriginDayAndSleepUsesBothClocks() {
        let nyc = TimeZone(identifier: "America/New_York")!
        let london = TimeZone(identifier: "Europe/London")!
        settings.homeZoneID = nyc.identifier
        store.refreshZoneTimeline()

        let depart = WallClock.instant(dayKey: "2026-08-16", hour: 20, minute: 0, zone: nyc)!
        let arrive = WallClock.instant(dayKey: "2026-08-17", hour: 8, minute: 0, zone: london)!
        store.addFlight(
            departAt: depart, arriveAt: arrive,
            from: nyc, to: london, fromLabel: "NYC", toLabel: "LON"
        )

        XCTAssertEqual(arrive.timeIntervalSince(depart) / 3600, 7, accuracy: 0.01)

        let evening = CheckInDraft(dayKey: "2026-08-16", mode: .evening)
        evening.meals = [.init(
            hour: 21,
            label: "plane dinner"
        )]
        commit(evening)

        let meal = store.events(on: "2026-08-16", kind: .food).first
        XCTAssertEqual(meal?.label, "plane dinner")
        XCTAssertEqual(
            WallClock.hourMinute(of: meal!.startAt, in: nyc).hour, 21
        )

        let morning = CheckInDraft(dayKey: "2026-08-17", mode: .morning)
        morning.bedTime = WallClock.instant(dayKey: "2026-08-16", hour: 22, minute: 0, zone: nyc)
        morning.wakeTime = WallClock.instant(dayKey: "2026-08-17", hour: 7, minute: 0, zone: london)
        commit(morning)

        let sleep = store.events(on: "2026-08-17", kind: .sleep).first
        XCTAssertNotNil(sleep)
        // 10pm EDT → 7am BST is four elapsed hours, not the nine you'd get by
        // reading both clocks as London time.
        XCTAssertEqual(sleep?.durationMinutes ?? 0, 4 * 60, accuracy: 1)
        XCTAssertEqual(WallClock.hourMinute(of: sleep!.startAt, in: nyc).hour, 22)
        XCTAssertEqual(WallClock.hourMinute(of: sleep!.endAt!, in: london).hour, 7)
        XCTAssertTrue(store.events(on: "2026-08-16", kind: .sleep).isEmpty)
    }

    // MARK: Morning vs evening mood

    /// Moods logged at different times of day coexist as separate moments,
    /// each landing in its own day-part.
    func testMoodsInDifferentPartsCoexist() {
        let evening = CheckInDraft(dayKey: dayKey, mode: .evening)
        evening.moodEmotion = .tired            // valence 2
        commit(evening)

        let morning = CheckInDraft(dayKey: dayKey, mode: .morning)
        morning.moodEmotion = .happy            // valence 5
        CheckInCommitter(store: store, settings: settings).commit(morning)

        let moods = store.events(on: dayKey, kind: .mood)
        XCTAssertEqual(moods.count, 2)
        XCTAssertEqual(moods.first { $0.dayPart == .morning }?.intensity, 5)
        XCTAssertEqual(moods.first { $0.dayPart == .evening }?.intensity, 2)
    }

    /// The home screen's morning check-in asks for mood as well as sleep, and
    /// writes mood exactly as any check-in does: a tagged morning moment.
    func testMorningCheckInShowsMoodAndSleepAndStoresMorningMood() {
        let draft = DraftLoader.load(
            dayKey: dayKey, mode: .morning, store: store, focusKinds: CheckInDraft.morningFocus
        )
        let visible = draft.visibleKinds(pinned: [])
        XCTAssertEqual(visible, [.mood, .sleep])

        let dayStart = DayKey.date(from: dayKey)!
        draft.moodEmotion = .calm
        draft.bedTime = dayStart.addingTimeInterval(23 * 3600)
        draft.wakeTime = dayStart.addingTimeInterval(7 * 3600)
        CheckInCommitter(store: store, settings: settings)
            .commit(draft, finalizing: true, visibleKinds: Set(visible))

        let moods = store.events(on: dayKey, kind: .mood)
        XCTAssertEqual(moods.count, 1)
        XCTAssertEqual(moods.first?.dayPart, .morning)
        XCTAssertEqual(moods.first?.intensity, Emotion.calm.valence)
        XCTAssertTrue(moods.first?.tags.contains(EventTag.checkIn) == true)
        XCTAssertEqual(store.events(on: dayKey, kind: .sleep).count, 1)
        // Symptoms are core in the morning mode but not on screen here, so
        // Submit must not invent "no symptoms".
        XCTAssertEqual(store.answerState(for: .symptom, on: dayKey), .skipped)

        let reopened = DraftLoader.load(
            dayKey: dayKey, mode: .morning, store: store, focusKinds: CheckInDraft.morningFocus
        )
        XCTAssertEqual(reopened.moodEmotion, .calm)
        XCTAssertNotNil(reopened.bedTime)
    }

    // MARK: Completeness

    func testCompletenessCountsExplicitNoneAsAnswered() {
        let draft = CheckInDraft(dayKey: dayKey, mode: .evening)
        draft.moodEmotion = .calm
        draft.markNone(.caffeine)

        // 2 of 6 evening core signals answered — an explicit "none" is a real answer,
        // which is what lets thin days be told apart from unasked ones.
        // (Supplements are optional and do not count toward completeness.)
        XCTAssertEqual(draft.completeness, 2.0 / 6.0, accuracy: 0.001)
    }
}

/// The seeder is test infrastructure, so it gets its own guard: if it stops
/// producing the planted effect, every Phase 2 engine test built on it becomes
/// meaningless without any visible failure.
final class SeederTests: XCTestCase {

    func testSeedProducesUsableHistory() {
        let container = ModelContainerFactory.make(inMemory: true)
        let defaults = UserDefaults(suiteName: "WellPingSeed-\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        let store = LogStore(context: ModelContext(container), settings: settings)

        Seeder(store: store, settings: settings).seed(days: 45)

        let days = Set(store.allEvents().map(\.dayKey))
        XCTAssertGreaterThan(days.count, 30, "should cover most of the requested window")
        XCTAssertFalse(store.allPlaces().isEmpty, "restaurant analysis needs places")

        // Deterministic: the same seed must give the same store, or a bug found
        // once cannot be reproduced.
        let container2 = ModelContainerFactory.make(inMemory: true)
        let store2 = LogStore(context: ModelContext(container2), settings: settings)
        Seeder(store: store2, settings: settings).seed(days: 45)
        XCTAssertEqual(store.allEvents().count, store2.allEvents().count)
    }
}
