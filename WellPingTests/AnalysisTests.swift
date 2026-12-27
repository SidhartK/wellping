import XCTest
import SwiftData
@testable import WellPing

/// Tests for the seam Phase 2 will be built on.
///
/// These matter more than they look: an error here does not crash anything, it
/// just quietly produces wrong feature values, and the first symptom would be a
/// confidently-worded false insight months from now.
final class FeatureBuilderTests: XCTestCase {

    private var container: ModelContainer!
    private var store: LogStore!
    private var settings: AppSettings!

    override func setUp() {
        super.setUp()
        container = ModelContainerFactory.make(inMemory: true)
        let defaults = UserDefaults(suiteName: "WellPingAnalysis-\(UUID().uuidString)")!
        settings = AppSettings(defaults: defaults)
        store = LogStore(context: ModelContext(container), settings: settings)
    }

    override func tearDown() {
        store = nil; container = nil; settings = nil
        super.tearDown()
    }

    private func build() -> [DayFeatures] {
        FeatureBuilder.build(from: store.allEvents().map(\.snapshot))
    }

    // MARK: Basic extraction

    func testMoodSplitsIntoMorningAndEvening() {
        let key = "2026-07-10"
        let draftEvening = CheckInDraft(dayKey: key, mode: .evening)
        draftEvening.moodEmotion = .tired        // valence 2
        CheckInCommitter(store: store, settings: settings).commit(draftEvening)

        let draftMorning = CheckInDraft(dayKey: key, mode: .morning)
        draftMorning.moodEmotion = .happy        // valence 5
        CheckInCommitter(store: store, settings: settings).commit(draftMorning)

        let row = build().first { $0.dayKey == key }
        XCTAssertEqual(row?.moodEvening, 2)
        XCTAssertEqual(row?.moodMorning, 5)
        XCTAssertEqual(row?.moodMean, 3.5)       // average of every moment
        XCTAssertEqual(row?.moodCount, 2)
    }

    func testFatigueSpansBucketIntoParts() {
        let key = "2026-07-10"
        let draft = CheckInDraft(dayKey: key, mode: .evening)
        // 2h in the morning (7–9), 1h in the afternoon (13–14).
        draft.fatigueSpans = [HourSpan(start: 7, end: 9), HourSpan(start: 13, end: 14)]
        CheckInCommitter(store: store, settings: settings).commit(draft)

        let row = build().first { $0.dayKey == key }
        // Tiredness is measured as hours tired.
        XCTAssertEqual(row?.fatigueLoad ?? 0, 3, accuracy: 0.01)
        XCTAssertEqual(row?.fatigueEquivalentLoad ?? 0, 3, accuracy: 0.01)
        XCTAssertEqual(row?.fatigueByPart[.morning] ?? 0, 2, accuracy: 0.01)
        XCTAssertEqual(row?.fatigueByPart[.afternoon] ?? 0, 1, accuracy: 0.01)
    }

    func testDizzinessRaisesFatigueEquivalentButNotRawLoad() {
        let key = "2026-07-10"
        store.addSymptomType(named: "dizziness")
        let draft = CheckInDraft(dayKey: key, mode: .evening)
        draft.fatigueSpans = [HourSpan(start: 10, end: 11)] // 1h tired
        draft.symptoms = [
            CheckInDraft.SymptomDraft(typeName: "dizziness", onset: .afternoon)
        ]
        CheckInCommitter(store: store, settings: settings).commit(draft)

        let row = build().first { $0.dayKey == key }
        XCTAssertEqual(row?.fatigueLoad ?? 0, 1, accuracy: 0.01)
        // Persistence writes intensity 1 → max(1, 1) = 1 hour equivalent.
        XCTAssertEqual(row?.fatigueSymptomHours ?? 0, 1, accuracy: 0.01)
        XCTAssertEqual(row?.fatigueEquivalentLoad ?? 0, 2, accuracy: 0.01)
        XCTAssertEqual(row?.headacheLoad ?? 0, 0, accuracy: 0.01)
    }

    func testHeadacheLoadStaysSeparateFromFatigueEquivalent() {
        let key = "2026-07-10"
        store.addSymptomType(named: "headache")
        let draft = CheckInDraft(dayKey: key, mode: .evening)
        draft.symptoms = [
            CheckInDraft.SymptomDraft(typeName: "headache", onset: .evening)
        ]
        CheckInCommitter(store: store, settings: settings).commit(draft)

        let row = build().first { $0.dayKey == key }
        XCTAssertEqual(row?.headacheLoad ?? 0, 1, accuracy: 0.01)
        XCTAssertEqual(row?.fatigueEquivalentLoad ?? 0, 0, accuracy: 0.01)
    }

    func testClimbingAndGymMinutesSplitByLabel() {
        let key = "2026-07-10"
        let draft = CheckInDraft(dayKey: key, mode: .evening)
        draft.exercises = [
            CheckInDraft.ExerciseDraft(type: "climbing", minutes: 40),
            CheckInDraft.ExerciseDraft(type: "gym", minutes: 25),
        ]
        CheckInCommitter(store: store, settings: settings).commit(draft)

        let row = build().first { $0.dayKey == key }
        XCTAssertEqual(row?.climbingMinutes ?? 0, 40, accuracy: 0.01)
        XCTAssertEqual(row?.gymMinutes ?? 0, 25, accuracy: 0.01)
        XCTAssertEqual(row?.exerciseMinutes ?? 0, 65, accuracy: 0.01)
    }

    func testCaffeineEWMAAndBuckets() {
        for (offset, cups) in [(0, 0), (1, 1), (2, 3), (3, 2)] {
            let key = DayKey.offset("2026-07-10", by: offset)!
            let draft = CheckInDraft(dayKey: key, mode: .evening)
            if cups == 0 {
                draft.markNone(.caffeine)
            } else {
                draft.caffeineEntries = (0..<cups).map { i in
                    CheckInDraft.CaffeineDraft(start: 9 + Double(i), end: 9.5 + Double(i))
                }
            }
            CheckInCommitter(store: store, settings: settings).commit(draft)
        }

        let rows = build()
        let last = rows.first { $0.dayKey == "2026-07-13" }
        XCTAssertNotNil(last?.caffeineEWMA)
        XCTAssertNotNil(last?.caffeineEWMABucket)
    }

    /// Every id with its pinned number. Numbers never move or get reused.
    static let pinnedNumbers: [String: Int] = [
        "fatigue.sleepOptimal": 1, "mood.sleepOptimal": 2, "fatigue.sleepDebtEWMA": 3,
        "mood.wakeConsistency": 4, "mood.sleepVariability": 5, "fatigue.sleepVariability": 6,
        "mood.bedtimeVariability": 7, "fatigue.bedtimeVariability": 8,
        "fatigue.morningCaffeine": 9, "fatigue.caffeineEWMA": 10,
        "sleep.eveningCaffeineBedtime": 11, "mood.eveningCaffeineMorning": 12,
        "mood.awakeSunlight": 13,
        "mood.exerciseSameDay": 14, "mood.exerciseNextDay": 15, "mood.climbingVsGym": 16,
        "symptom.screenHeadache": 17, "mood.screenStepsTogether": 18,
        "fatigue.mealCount": 19, "mood.mealTimingDeviation": 20, "mood.mealGap": 21,
        "fatigue.lateLunch": 22, "mood.vitaminsFreq": 23,
        "mood.vsFatigue": 24, "fatigue.jetLag": 25, "mood.firstMealLate": 26,
    ]

    func testHypothesisRegistryIncludesExpectedIDs() {
        let ids = Set(Hypothesis.all.map(\.id))
        XCTAssertEqual(ids, Set(Self.pinnedNumbers.keys))
        for removed in [
            "fatigue.sleepHours", "mood.sunshine", "mood.screenTime", "mood.sunlightHours",
            "mood.screenStepsInteraction", "mood.steps",
            "mood.weekendVsWeekday", "sleep.eveningCaffeine", "mood.eveningCaffeineMediated",
            "fatigue.caffeineToSleepGap", "fatigue.recentCaffeine", "fatigue.missedLunch",
            "mood.awakeDaylight", "fatigue.mealTiming",
        ] {
            XCTAssertFalse(ids.contains(removed), "unexpected hypothesis \(removed)")
        }
        XCTAssertEqual(Hypothesis.all.count, 26)
        for id in ["fatigue.sleepOptimal", "mood.sleepOptimal"] {
            guard case .piecewise = Hypothesis.all.first(where: { $0.id == id })?.shape else {
                return XCTFail("\(id) should be a hinge regression")
            }
        }
        XCTAssertTrue(Hypothesis.all.allSatisfy { !$0.howComputed.isEmpty })
        guard let ewma = Hypothesis.all.first(where: { $0.id == "fatigue.caffeineEWMA" }),
              case .categorical(_, _, _, let continuousX) = ewma.shape
        else {
            return XCTFail("fatigue.caffeineEWMA missing or wrong shape")
        }
        XCTAssertNotNil(continuousX, "caffeineEWMA should plot continuous mg")
    }

    func testHypothesisNumbersAreUniqueAndPinned() {
        let numbers = Hypothesis.all.map(\.number)
        XCTAssertEqual(Set(numbers).count, numbers.count)
        for hypothesis in Hypothesis.all {
            XCTAssertEqual(hypothesis.number, Self.pinnedNumbers[hypothesis.id], hypothesis.id)
            XCTAssertEqual(hypothesis.code, "H\(hypothesis.number)")
        }
        XCTAssertEqual(Set(Hypothesis.all.map(\.question)).count, Hypothesis.all.count)
    }

    func testHypothesisNamesAndUnitsArePrecise() {
        for hypothesis in Hypothesis.all {
            XCTAssertTrue(hypothesis.question.contains("→"), hypothesis.id)
            XCTAssertFalse(hypothesis.question.contains("?"), hypothesis.id)
            for text in [hypothesis.yUnit, hypothesis.xUnit, hypothesis.howComputed, hypothesis.question] {
                XCTAssertFalse(text.range(of: "points", options: .caseInsensitive) != nil, "\(hypothesis.id): \(text)")
                XCTAssertFalse(text.contains("pts"), hypothesis.id)
            }
        }
    }

    func testEveningMoodHypothesesUseEveningMood() {
        var row = DayFeatures(date: .now, dayKey: "2026-01-01")
        row.moodEvening = 2
        row.moodMean = 4
        row.mealTimingDeviationHours = 1
        row.longestMealGapHours = 6
        for id in ["mood.mealTimingDeviation", "mood.mealGap"] {
            guard case .correlation(_, let y, _) = Hypothesis.all.first(where: { $0.id == id })!.shape else {
                return XCTFail("\(id) should be a correlation")
            }
            XCTAssertEqual(y(row), 2, id)
        }
    }

    func testFatigueEquivalentSymptomMatchingIsLetterCompact() {
        XCTAssertTrue(SymptomContributor.isFatigueEquivalentSymptom("Dizziness"))
        XCTAssertTrue(SymptomContributor.isFatigueEquivalentSymptom("dizzy spell"))
        XCTAssertFalse(SymptomContributor.isFatigueEquivalentSymptom("apps"))
        XCTAssertFalse(SymptomContributor.isFatigueEquivalentSymptom("headache"))
        XCTAssertTrue(SymptomContributor.isHeadache("Migraine"))
    }

    func testNapsAddToFatigueEquivalentLoad() {
        let key = "2026-07-11"
        let zone = settings.currentZone
        let noon = DayKey.date(from: key, hour: 12, minute: 0, zone: zone)!
        store.add(
            kind: .fatigue,
            startAt: noon,
            dayKey: key,
            endAt: noon.addingTimeInterval(2 * 3600),
            source: .manual
        )
        store.add(
            kind: .nap,
            startAt: noon.addingTimeInterval(3 * 3600),
            dayKey: key,
            endAt: noon.addingTimeInterval(3.5 * 3600),
            amount: 30,
            source: .manual
        )
        let row = build().first { $0.dayKey == key }
        XCTAssertEqual(row?.fatigueLoad ?? -1, 2, accuracy: 0.01)
        XCTAssertEqual(row?.napMinutes ?? -1, 30, accuracy: 0.01)
        XCTAssertEqual(row?.fatigueEquivalentLoad ?? -1, 2.5, accuracy: 0.01)
    }

    func testCaffeineDoseAndCountFromMokaPots() {
        let key = "2026-07-10"
        let draft = CheckInDraft(dayKey: key, mode: .evening)
        draft.caffeineEntries = [
            CheckInDraft.CaffeineDraft(start: 9, end: 9.5),
            CheckInDraft.CaffeineDraft(start: 15, end: 16),
        ]
        CheckInCommitter(store: store, settings: settings).commit(draft)

        let row = build().first { $0.dayKey == key }
        XCTAssertEqual(row?.caffeineCount, 2)
        XCTAssertEqual(row?.caffeineDose, 200)          // two moka pots
        // Last *sip* is the end of the later window.
        XCTAssertEqual(row?.lastCaffeineHourOfDay ?? 0, 16, accuracy: 0.01)
    }

    /// The restaurant field is the location signal: blank → home, named → out.
    func testRestaurantNameIsTheLocationSignal() {
        let key = "2026-07-10"
        let draft = CheckInDraft(dayKey: key, mode: .evening)
        draft.meals = [
            .init(label: "salad", placeName: ""),
            .init(label: "pad thai", placeName: "Noodle Bar"),
        ]
        CheckInCommitter(store: store, settings: settings).commit(draft)

        let row = build().first { $0.dayKey == key }
        XCTAssertEqual(row?.mealCount, 2)
        XCTAssertEqual(row?.mealsByLocation[.home], 1)
        XCTAssertEqual(row?.ateOutOrTakeout, 1)
        XCTAssertEqual(row?.places.first?.name, "Noodle Bar")
    }

    func testTakeoutCountsAsRestaurantFood() {
        let key = "2026-07-10"
        let draft = CheckInDraft(dayKey: key, mode: .evening)
        draft.meals = [.init(label: "pad thai",
                             location: .takeout, placeName: "Noodle Bar")]
        CheckInCommitter(store: store, settings: settings).commit(draft)

        let row = build().first { $0.dayKey == key }
        XCTAssertEqual(row?.ateOutOrTakeout, 1)
        XCTAssertEqual(row?.places.first?.name, "Noodle Bar")
    }

    // MARK: Answer states

    func testAnswerStatesDistinguishNoneFromSkipped() {
        let key = "2026-07-10"
        let draft = CheckInDraft(dayKey: key, mode: .evening)
        draft.moodEmotion = .calm
        draft.markNone(.caffeine)
        CheckInCommitter(store: store, settings: settings).commit(draft)

        let row = build().first { $0.dayKey == key }
        XCTAssertEqual(row?.answered[.mood], .answered)
        XCTAssertEqual(row?.answered[.caffeine], .explicitlyNone)
        XCTAssertEqual(row?.answered[.exercise], .skipped)
        // An explicit "none" counts toward completeness; a skip does not.
        // Core evening count is 6 after supplements moved to optional.
        XCTAssertEqual(row?.completeness ?? 0, 2.0 / 6.0, accuracy: 0.001)
    }

    // MARK: Derived, cross-day features

    func testMorningCaffeineProRatesOverlapWithWakeWindow() {
        let key = "2026-07-10"
        let dayStart = DayKey.date(from: key)!

        let sleep = CheckInDraft(dayKey: key, mode: .morning)
        sleep.bedTime = dayStart.addingTimeInterval(23 * 3600)
        sleep.wakeTime = dayStart.addingTimeInterval(7 * 3600) // 7am
        CheckInCommitter(store: store, settings: settings).commit(sleep)

        let draft = CheckInDraft(dayKey: key, mode: .evening)
        draft.caffeineEntries = [
            CheckInDraft.CaffeineDraft(start: 8, end: 8.5),   // fully inside → 100
            CheckInDraft.CaffeineDraft(start: 10, end: 10.5), // outside → 0
            CheckInDraft.CaffeineDraft(start: 15, end: 16),   // afternoon → 0
        ]
        draft.fatigueSpans = [
            HourSpan(start: 8, end: 11),   // inside the 5h post-wake window
            HourSpan(start: 14, end: 16),  // after it
        ]
        CheckInCommitter(store: store, settings: settings).commit(draft)

        let row = build().first { $0.dayKey == key }
        XCTAssertEqual(row?.morningCaffeineMg ?? -1, 100, accuracy: 0.1)
        XCTAssertEqual(row?.caffeineDose ?? 0, 300, accuracy: 0.1)
        XCTAssertEqual(row?.fatigueHoursAfterWake ?? -1, 3, accuracy: 0.1)
    }

    func testMorningCaffeineCreditsPartialOverlapBeforeWake() {
        let key = "2026-07-10"
        let dayStart = DayKey.date(from: key)!

        let sleep = CheckInDraft(dayKey: key, mode: .morning)
        sleep.bedTime = dayStart.addingTimeInterval(23 * 3600)
        sleep.wakeTime = dayStart.addingTimeInterval(7 * 3600) // 7am → window to 9am
        CheckInCommitter(store: store, settings: settings).commit(sleep)

        // Started before wake, half the drink overlaps [7, 9].
        let draft = CheckInDraft(dayKey: key, mode: .evening)
        draft.caffeineEntries = [
            CheckInDraft.CaffeineDraft(start: 6, end: 8), // 1h of 2h inside → 50mg
        ]
        CheckInCommitter(store: store, settings: settings).commit(draft)

        let row = build().first { $0.dayKey == key }
        XCTAssertEqual(row?.morningCaffeineMg ?? -1, 50, accuracy: 0.1)
        XCTAssertEqual(row?.caffeineDose ?? 0, 100, accuracy: 0.1)
    }

    // MARK: Caffeine window pro-rate (pure)

    func testCaffeineMgCreditedFullOverlap() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let wake = t0
        let windowEnd = t0.addingTimeInterval(2 * 3600)
        let credited = caffeineMgCredited(
            amount: 100,
            start: t0.addingTimeInterval(0.5 * 3600),
            end: t0.addingTimeInterval(1 * 3600),
            windowStart: wake,
            windowEnd: windowEnd
        )
        XCTAssertEqual(credited, 100, accuracy: 0.01)
    }

    func testCaffeineMgCreditedPartialOverlapCrossingWake() {
        let wake = Date(timeIntervalSince1970: 1_000_000)
        let windowEnd = wake.addingTimeInterval(2 * 3600)
        // Drink 1h before wake → 1h after: half inside.
        let credited = caffeineMgCredited(
            amount: 100,
            start: wake.addingTimeInterval(-1 * 3600),
            end: wake.addingTimeInterval(1 * 3600),
            windowStart: wake,
            windowEnd: windowEnd
        )
        XCTAssertEqual(credited, 50, accuracy: 0.01)
    }

    func testCaffeineMgCreditedPartialOverlapCrossingWindowEnd() {
        let wake = Date(timeIntervalSince1970: 1_000_000)
        let windowEnd = wake.addingTimeInterval(2 * 3600)
        // Drink from 1.5h to 2.5h after wake: half inside.
        let credited = caffeineMgCredited(
            amount: 80,
            start: wake.addingTimeInterval(1.5 * 3600),
            end: wake.addingTimeInterval(2.5 * 3600),
            windowStart: wake,
            windowEnd: windowEnd
        )
        XCTAssertEqual(credited, 40, accuracy: 0.01)
    }

    func testCaffeineMgCreditedInstantInsideAndOutside() {
        let wake = Date(timeIntervalSince1970: 1_000_000)
        let windowEnd = wake.addingTimeInterval(2 * 3600)
        XCTAssertEqual(
            caffeineMgCredited(
                amount: 100, start: wake.addingTimeInterval(3600), end: nil,
                windowStart: wake, windowEnd: windowEnd
            ),
            100, accuracy: 0.01
        )
        XCTAssertEqual(
            caffeineMgCredited(
                amount: 100, start: wake.addingTimeInterval(3 * 3600), end: nil,
                windowStart: wake, windowEnd: windowEnd
            ),
            0, accuracy: 0.01
        )
    }

    func testCaffeineMgCreditedNoOverlapIsZero() {
        let wake = Date(timeIntervalSince1970: 1_000_000)
        let windowEnd = wake.addingTimeInterval(2 * 3600)
        let credited = caffeineMgCredited(
            amount: 100,
            start: wake.addingTimeInterval(-3 * 3600),
            end: wake.addingTimeInterval(-1 * 3600),
            windowStart: wake,
            windowEnd: windowEnd
        )
        XCTAssertEqual(credited, 0, accuracy: 0.01)
    }

    func testRecentCaffeineSumsPriorThreeDays() {
        for (offset, mgCount) in [(0, 1), (1, 2), (2, 1)] {
            let key = DayKey.offset("2026-07-10", by: offset)!
            let draft = CheckInDraft(dayKey: key, mode: .evening)
            draft.caffeineEntries = (0..<mgCount).map { i in
                CheckInDraft.CaffeineDraft(start: 9 + Double(i), end: 9.5 + Double(i))
            }
            CheckInCommitter(store: store, settings: settings).commit(draft)
        }
        // Day 3 looks back at days 0–2: 100 + 200 + 100 = 400
        let today = CheckInDraft(dayKey: "2026-07-13", mode: .evening)
        today.markNone(.caffeine)
        CheckInCommitter(store: store, settings: settings).commit(today)

        let row = build().first { $0.dayKey == "2026-07-13" }
        XCTAssertEqual(row?.recentCaffeineMg ?? -1, 400, accuracy: 0.1)
    }

    func testSleepDebtEWMATracksShortNights() {
        // Three short nights in a row: 6h, 6h, 6h → debt 2 each day.
        // EWMA: 2, then 0.4*2+0.6*2=2, then 2. With a final 8h night debt=0:
        // ewma = 0.4*0 + 0.6*2 = 1.2
        for (offset, hours) in [(0, 6.0), (1, 6.0), (2, 6.0), (3, 8.0)] {
            let key = DayKey.offset("2026-07-10", by: offset)!
            let draft = CheckInDraft(dayKey: key, mode: .morning)
            let start = DayKey.date(from: key)!
            draft.bedTime = start.addingTimeInterval((24 - (hours - 0)) * 3600) // rough
            // 00:00 wake after `hours` of sleep ending this morning:
            draft.wakeTime = start.addingTimeInterval(8 * 3600)
            draft.bedTime = draft.wakeTime!.addingTimeInterval(-hours * 3600)
            CheckInCommitter(store: store, settings: settings).commit(draft)
        }

        let rows = build()
        let last = rows.first { $0.dayKey == "2026-07-13" }
        XCTAssertEqual(last?.sleepDebtEWMA ?? -1, 1.2, accuracy: 0.05)
    }

    /// The off-by-one this guards against is invisible in a single row: sleep is
    /// filed on the day you *woke*, so day D's bedtime lives on D+1.
    func testCaffeineToSleepGapUsesTheFollowingNight() {
        let dayOne = "2026-07-10"
        let dayTwo = "2026-07-11"

        // Caffeine at 16:00 on day one.
        let caffeine = CheckInDraft(dayKey: dayOne, mode: .evening)
        caffeine.caffeineEntries = [CheckInDraft.CaffeineDraft(start: 15.5, end: 16)]
        CheckInCommitter(store: store, settings: settings).commit(caffeine)

        // Slept 23:00 → 07:00, recorded on day two (the wake day).
        let sleep = CheckInDraft(dayKey: dayTwo, mode: .morning)
        let dayTwoStart = DayKey.date(from: dayTwo)!
        sleep.bedTime = dayTwoStart.addingTimeInterval(23 * 3600)
        sleep.wakeTime = dayTwoStart.addingTimeInterval(7 * 3600)
        CheckInCommitter(store: store, settings: settings).commit(sleep)

        let rows = build()
        let row = rows.first { $0.dayKey == dayOne }
        // 16:00 → 23:00 is 7 hours.
        XCTAssertEqual(row?.caffeineToSleepGapHours ?? 0, 7, accuracy: 0.1)
    }

    /// A gap in the record must not be treated as an adjacent day.
    func testGapDaysDoNotBecomeNeighbours() {
        let early = "2026-07-10"
        let late = "2026-07-20"

        let caffeine = CheckInDraft(dayKey: early, mode: .evening)
        caffeine.caffeineEntries = [CheckInDraft.CaffeineDraft(start: 15.5, end: 16)]
        CheckInCommitter(store: store, settings: settings).commit(caffeine)

        let sleep = CheckInDraft(dayKey: late, mode: .morning)
        let lateStart = DayKey.date(from: late)!
        sleep.bedTime = lateStart.addingTimeInterval(23 * 3600)
        sleep.wakeTime = lateStart.addingTimeInterval(7 * 3600)
        CheckInCommitter(store: store, settings: settings).commit(sleep)

        let row = build().first { $0.dayKey == early }
        XCTAssertNil(row?.caffeineToSleepGapHours,
                     "a night ten days later is not 'the following night'")
    }

    func testSupplementAdherenceIsAWindowNotADay() {
        // Six days: iron taken on four of them.
        let taken = [true, true, false, true, false, true]
        for (offset, didTake) in taken.enumerated() {
            let key = DayKey.offset("2026-07-10", by: offset)!
            let draft = CheckInDraft(dayKey: key, mode: .evening)
            draft.ironTaken = didTake
            CheckInCommitter(store: store, settings: settings).commit(draft)
        }

        let rows = build()
        let last = rows.last
        XCTAssertEqual(last?.ironAdherence14d ?? 0, 4.0 / 6.0, accuracy: 0.001)
    }

    /// One logged day must not read as "100% adherence".
    func testAdherenceNeedsEnoughAnswers() {
        let draft = CheckInDraft(dayKey: "2026-07-10", mode: .evening)
        draft.ironTaken = true
        CheckInCommitter(store: store, settings: settings).commit(draft)

        XCTAssertNil(build().first?.ironAdherence14d)
    }

    // MARK: DayWindow

    func testDayWindowResolvesLagsAndRefusesGaps() {
        for offset in 0..<3 {
            let key = DayKey.offset("2026-07-10", by: offset)!
            let draft = CheckInDraft(dayKey: key, mode: .evening)
            // Evening span of (offset+1) hours: day0 = 1h, day1 = 2h, day2 = 3h.
            draft.fatigueSpans = [HourSpan(start: 18, end: 18 + Double(offset + 1))]
            CheckInCommitter(store: store, settings: settings).commit(draft)
        }

        let rows = build()
        let window = DayWindow(days: rows, anchorIndex: 2)

        XCTAssertEqual(window.day(0)?.dayKey, "2026-07-12")
        XCTAssertEqual(window.day(-1)?.dayKey, "2026-07-11")
        // Day0 (two days before the anchor) had 1 hour of evening tiredness.
        XCTAssertEqual(window.fatigue(on: -2, part: .evening) ?? 0, 1, accuracy: 0.01)
        XCTAssertNil(window.day(-5), "out of range must be nil, not a wrap-around")
    }

    // MARK: Awake time, sunlight, sleep spread, meals

    private func addSleep(wakeDay key: String, bedHour: Double, wakeHour: Double) {
        let dayStart = DayKey.date(from: key)!
        store.add(
            kind: .sleep,
            startAt: dayStart.addingTimeInterval(bedHour * 3600),
            dayKey: key,
            endAt: dayStart.addingTimeInterval(wakeHour * 3600),
            source: .manual
        )
    }

    private func addFatigue(on key: String, from start: Double, to end: Double) {
        let dayStart = DayKey.date(from: key)!
        store.add(
            kind: .fatigue,
            startAt: dayStart.addingTimeInterval(start * 3600),
            dayKey: key,
            endAt: dayStart.addingTimeInterval(end * 3600),
            source: .manual
        )
    }

    /// Wake 07:00, bed 23:00 that night (filed on the next row) → 16h awake;
    /// 4h tired is 25% of awake time.
    func testFatigueIsAShareOfAwakeTime() {
        addSleep(wakeDay: "2026-07-10", bedHour: -1, wakeHour: 7)
        addSleep(wakeDay: "2026-07-11", bedHour: -1, wakeHour: 7)
        addFatigue(on: "2026-07-10", from: 13, to: 17)

        let row = build().first { $0.dayKey == "2026-07-10" }
        XCTAssertEqual(row?.awakeHours ?? 0, 16, accuracy: 0.01)
        XCTAssertEqual(row?.awakeHoursEstimated, false)
        XCTAssertEqual(row?.fatiguePercentAwake ?? -1, 25, accuracy: 0.01)
    }

    func testFatiguePercentUsesTypicalBedtimeWhenTonightIsMissing() {
        addSleep(wakeDay: "2026-07-09", bedHour: -2, wakeHour: 6)   // bed 22:00
        addSleep(wakeDay: "2026-07-10", bedHour: -2, wakeHour: 8)   // bed 22:00
        addFatigue(on: "2026-07-10", from: 13, to: 16)

        let row = build().first { $0.dayKey == "2026-07-10" }
        XCTAssertEqual(row?.awakeHoursEstimated, true)
        XCTAssertEqual(row?.awakeHours ?? 0, 14, accuracy: 0.01)          // 08 → 22
        XCTAssertEqual(row?.fatiguePercentAwake ?? -1, 3.0 / 14 * 100, accuracy: 0.01)
    }

    func testUnansweredFatigueHasNoPercent() {
        addSleep(wakeDay: "2026-07-10", bedHour: -1, wakeHour: 7)
        XCTAssertNil(build().first?.fatiguePercentAwake)
    }

    private func addNap(on key: String, from start: Double, to end: Double) {
        let dayStart = DayKey.date(from: key)!
        store.add(
            kind: .nap,
            startAt: dayStart.addingTimeInterval(start * 3600),
            dayKey: key,
            endAt: dayStart.addingTimeInterval(end * 3600),
            amount: (end - start) * 60,
            source: .manual
        )
    }

    /// Tired 13–16, nap 15–16:30 → union 13–16:30 = 3.5h, not 3 + 1.5.
    /// 16h awake → alert = 100 × (1 − 3.5/16).
    func testFatiguedHoursIsTheUnionOfTiredAndNap() {
        addSleep(wakeDay: "2026-07-10", bedHour: -1, wakeHour: 7)
        addSleep(wakeDay: "2026-07-11", bedHour: -1, wakeHour: 7)
        addFatigue(on: "2026-07-10", from: 13, to: 16)
        addNap(on: "2026-07-10", from: 15, to: 16.5)

        let row = build().first { $0.dayKey == "2026-07-10" }
        XCTAssertEqual(row?.fatiguedHours ?? -1, 3.5, accuracy: 0.01)
        XCTAssertEqual(row?.alertPercent ?? -1, 100 * (1 - 3.5 / 16), accuracy: 0.01)
    }

    func testFatiguedHoursIsNilWhenFatigueSkippedEvenWithANap() {
        addSleep(wakeDay: "2026-07-10", bedHour: -1, wakeHour: 7)
        addNap(on: "2026-07-10", from: 14, to: 15)
        let row = build().first { $0.dayKey == "2026-07-10" }
        XCTAssertNil(row?.fatiguedHours)
        XCTAssertNil(row?.alertPercent)
    }

    func testWasntTiredWithANapCountsTheNap() {
        let key = "2026-07-10"
        let draft = CheckInDraft(dayKey: key, mode: .evening)
        draft.markNone(.fatigue)
        draft.napSpans = [HourSpan(start: 14, end: 15)]
        CheckInCommitter(store: store, settings: settings).commit(draft)

        let row = build().first { $0.dayKey == key }
        XCTAssertEqual(row?.fatiguedHours ?? -1, 1, accuracy: 0.01)
    }

    /// Four answered days: Y = 1, 2, 4, 5 → split at 3 h: 50% tired days,
    /// 4.5 h on them, 1.5 h on the others. Awake 16, 16, 16, 12 → mean Y 3 ÷
    /// mean awake 15 → alert 80%. A fifth, skipped day must not count anywhere.
    func testFatigueSummaryDecomposition() {
        let ys: [Double?] = [1, 2, 4, 5, nil]
        let awake: [Double] = [16, 16, 16, 12, 16]
        let rows: [DayFeatures] = ys.indices.map { i in
            var row = DayFeatures(date: Date(timeIntervalSince1970: Double(i) * 86_400), dayKey: "d\(i)")
            row.fatiguedHours = ys[i]
            row.awakeHours = awake[i]
            row.awakeHoursEstimated = i == 1
            return row
        }

        let summary = FatigueSummary.compute(rows)!
        XCTAssertEqual(summary.observedDays, 4)
        XCTAssertEqual(summary.tiredDays, 2)
        XCTAssertEqual(summary.shareTired, 0.5, accuracy: 1e-9)
        XCTAssertEqual(summary.hoursWhenTired?.mean ?? -1, 4.5, accuracy: 1e-9)
        XCTAssertEqual(summary.hoursWhenNot?.mean ?? -1, 1.5, accuracy: 1e-9)
        XCTAssertEqual(summary.pairedDays, 4)
        XCTAssertEqual(summary.estimatedAwakeDays, 1)
        XCTAssertEqual(summary.alertPercent ?? -1, 80, accuracy: 1e-9)
        // P(tired)·mean(Y|tired) + P(not)·mean(Y|not) = mean(Y)
        let p = summary.shareTired
        XCTAssertEqual(p * summary.hoursWhenTired!.mean + (1 - p) * summary.hoursWhenNot!.mean,
                       summary.meanFatiguedHours!, accuracy: 1e-9)

        let interval = summary.shareTiredInterval!
        XCTAssertLessThan(interval.low, 0.5)
        XCTAssertGreaterThan(interval.high, 0.5)
    }

    /// Exactly 3 h is a tired day; just under is not.
    func testTiredDayThresholdIsInclusive() {
        XCTAssertTrue(TiredDay.isTired(3))
        XCTAssertFalse(TiredDay.isTired(2.75))
    }

    func testFatigueSummaryIsNilWithNoAnsweredDays() {
        XCTAssertNil(FatigueSummary.compute([DayFeatures(date: Date(), dayKey: "d0")]))
    }

    func testSunlightFeaturesFromHourlyWeather() {
        let key = "2026-07-10"
        let noon = DayKey.date(from: key)!.addingTimeInterval(12 * 3600)
        store.add(
            kind: .weather,
            startAt: noon,
            dayKey: key,
            label: WeatherCondition.clear.rawValue,
            source: .healthKit,
            detailsJSON: EventDetails.encode(SunlightTests.sampleDay)
        )
        addSleep(wakeDay: key, bedHour: -1, wakeHour: 8)

        let row = build().first { $0.dayKey == key }
        XCTAssertEqual(row?.sunlightHours ?? 0, 10.75, accuracy: 1e-9)
        XCTAssertEqual(row?.sunlightIsEstimated, false)
        XCTAssertEqual(row?.sunlightFraction ?? 0, 10.75 / 12.75, accuracy: 1e-9)
        // Awake from 08:00: hours 8–18 minus the rainy and cloudy ones, plus 19:00–19:15.
        XCTAssertEqual(row?.awakeSunlightHours ?? 0, 9.25, accuracy: 1e-9)
    }

    func testLegacyWeatherRowsFallBackToSunshineDuration() {
        let key = "2026-07-10"
        store.add(
            kind: .weather,
            startAt: DayKey.date(from: key)!.addingTimeInterval(12 * 3600),
            dayKey: key,
            label: WeatherCondition.cloudy.rawValue,
            source: .healthKit,
            detailsJSON: #"{"sunshineHours":5,"daylightHours":12}"#
        )
        let row = build().first { $0.dayKey == key }
        XCTAssertEqual(row?.sunlightHours ?? 0, 5, accuracy: 1e-9)
        XCTAssertEqual(row?.sunlightIsEstimated, true)
        XCTAssertNil(row?.sunlightByHour)
    }

    /// Five 7h nights then an 8h night: the sixth morning sits 1h from every
    /// prior night, so its EWMA deviation is exactly 1; wake time never moves.
    func testSleepVariabilityIsAnEWMADeviation() {
        let hours = [7.0, 7, 7, 7, 7, 8, 7]
        for (offset, h) in hours.enumerated() {
            addSleep(wakeDay: DayKey.offset("2026-07-10", by: offset)!, bedHour: 7 - h, wakeHour: 7)
        }
        let rows = build()
        XCTAssertNil(rows[4].sleepHoursEWMADev, "four prior nights are not enough history")
        XCTAssertEqual(rows[5].sleepHoursEWMADev ?? -1, 1, accuracy: 1e-9)
        XCTAssertEqual(rows[5].bedTimeEWMADev ?? -1, 1, accuracy: 1e-9)
        XCTAssertEqual(rows[5].wakeTimeEWMADev ?? -1, 0, accuracy: 1e-9)
        let weights: [Double] = (0..<6).map { pow(0.85, Double($0)) }
        let expected = (1 / weights.reduce(0, +)).squareRoot()
        XCTAssertEqual(rows[6].sleepHoursEWMADev ?? -1, expected, accuracy: 1e-9)
    }

    func testMoodBeforeThreeAveragesEarlyMoments() {
        let key = "2026-07-10"
        let day = DayKey.date(from: key)!
        for (hour, valence) in [(9.0, 2), (13.5, 4), (20.0, 5)] {
            store.add(kind: .mood, startAt: day.addingTimeInterval(hour * 3600), dayKey: key, intensity: valence)
        }
        let row = build().first { $0.dayKey == key }
        XCTAssertEqual(row?.moodBefore3pm ?? 0, 3, accuracy: 1e-9)
    }

    func testSeederFeedsEveryHypothesisAndPlantsTheCulprit() {
        Seeder(store: store, settings: settings).seed()
        let snapshots = store.allEvents().map(\.snapshot)
        let rows = FeatureBuilder.build(from: snapshots, homeZone: settings.homeZone)
        for result in HypothesisEngine.run(rows) {
            if case .insufficient(let have, let need) = result.verdict {
                XCTFail("\(result.hypothesis.code) \(result.id): \(have)/\(need)")
            }
        }
        let slump = RestaurantFatigueEngine.run(snapshots, zones: settings.zoneTimeline)
        XCTAssertEqual(slump.map(\.name), ["Noodle Bar"])
    }

    func testMealTimingFeaturesAgainstPersonalAverages() {
        let days: [[Double]] = [
            [8, 13, 19],
            [8, 13, 19],
            [8, 13, 19],
            [10, 12, 21.5],
        ]
        for (offset, hours) in days.enumerated() {
            let key = DayKey.offset("2026-07-10", by: offset)!
            let dayStart = DayKey.date(from: key)!
            for hour in hours {
                store.add(kind: .food, startAt: dayStart.addingTimeInterval(hour * 3600), dayKey: key,
                          label: "meal", source: .manual)
            }
        }
        let rows = build()
        // Averages: breakfast 8.5, lunch 12.75, dinner 19.625.
        XCTAssertEqual(rows[3].mealTimingDeviationHours ?? 0, (1.5 + 0.75 + 1.875) / 3, accuracy: 1e-9)
        XCTAssertEqual(rows[0].mealTimingDeviationHours ?? 0, (0.5 + 0.25 + 0.625) / 3, accuracy: 1e-9)
        XCTAssertEqual(rows[3].longestMealGapHours ?? 0, 9.5, accuracy: 1e-9)
        XCTAssertEqual(rows[0].longestMealGapHours ?? 0, 6, accuracy: 1e-9)
    }
}

// MARK: - Sunlight

final class SunlightTests: XCTestCase {

    /// Sunrise 06:30, sunset 19:15. Clear all day except rain at noon and 80%
    /// cloud at 13:00: 0.5 + 12 − 2 + 0.25 = 10.75 sunlight hours.
    static let sampleDay: WeatherDetails = {
        let hourly = (0..<24).map { hour -> WeatherDetails.HourlyWeather in
            switch hour {
            case 12: return .init(hour: hour, weatherCode: 61, cloudCoverPercent: 90, precipitationMM: 1.2, isDay: true)
            case 13: return .init(hour: hour, weatherCode: 3, cloudCoverPercent: 80, precipitationMM: 0, isDay: true)
            default: return .init(hour: hour, weatherCode: 0, cloudCoverPercent: 10, precipitationMM: 0,
                                  isDay: hour >= 6 && hour <= 19)
            }
        }
        return WeatherDetails(
            sunshineHours: 9, daylightHours: 12.75,
            sunriseHour: 6.5, sunsetHour: 19.25, hourly: hourly
        )
    }()

    func testSunlightCountsOnlySunnyDaylight() {
        XCTAssertEqual(Self.sampleDay.sunlightHours ?? 0, 10.75, accuracy: 1e-9)
        let byHour = Self.sampleDay.sunlightByHour!
        XCTAssertEqual(byHour[6], 0.5, accuracy: 1e-9)
        XCTAssertEqual(byHour[12], 0)
        XCTAssertEqual(byHour[13], 0)
        XCTAssertEqual(byHour[19], 0.25, accuracy: 1e-9)
        XCTAssertEqual(byHour[22], 0)
    }

    func testSunnyHourThresholds() {
        typealias H = WeatherDetails.HourlyWeather
        XCTAssertTrue(H(hour: 10, weatherCode: 2, cloudCoverPercent: 49, precipitationMM: 0).isSunny)
        XCTAssertFalse(H(hour: 10, weatherCode: 2, cloudCoverPercent: 50, precipitationMM: 0).isSunny)
        XCTAssertFalse(H(hour: 10, weatherCode: 1, cloudCoverPercent: 10, precipitationMM: 0.1).isSunny)
        XCTAssertFalse(H(hour: 10, weatherCode: 45, cloudCoverPercent: 10, precipitationMM: 0).isSunny)
        XCTAssertTrue(H(hour: 10, weatherCode: 2).isSunny)
        XCTAssertFalse(H(hour: 10, weatherCode: 3).isSunny)
        XCTAssertFalse(H(hour: 10).isSunny)
    }

    func testDaylightFallsBackToIsDayWithoutSunriseSunset() {
        var details = Self.sampleDay
        details.sunriseHour = nil
        details.sunsetHour = nil
        // Hours 6–19 flagged day, minus 12 and 13.
        XCTAssertEqual(details.sunlightHours ?? 0, 12, accuracy: 1e-9)
    }

    func testOldStoredDetailsStillDecode() {
        let old = EventDetails.decode(WeatherDetails.self, from: #"{"sunshineHours":5,"daylightHours":12}"#)
        XCTAssertNotNil(old)
        XCTAssertFalse(old!.hasHourly)
        XCTAssertNil(old!.sunlightHours)
        XCTAssertEqual(old!.sunlightHoursOrEstimate ?? 0, 5, accuracy: 1e-9)
    }

    func testRoundTripKeepsHourly() {
        let json = EventDetails.encode(Self.sampleDay)
        let decoded = EventDetails.decode(WeatherDetails.self, from: json)
        XCTAssertEqual(decoded, Self.sampleDay)
    }
}

// MARK: - Meal timing (pure)

final class MealTimingTests: XCTestCase {

    func testSlotsTakeTheFirstMealInEachWindow() {
        let slots = MealTiming.slotHours([8, 12.5, 14, 16.5, 19, 0.5])
        XCTAssertEqual(slots[.breakfast], 8)
        XCTAssertEqual(slots[.lunch], 12.5)
        XCTAssertEqual(slots[.dinner], 19, "16:30 is a snack, not dinner")
        XCTAssertNil(slots[.snack])
    }

    func testDeviationNeedsTwoSlots() {
        let averages: [MealSlot: Double] = [.breakfast: 8, .lunch: 13, .dinner: 19]
        XCTAssertEqual(
            MealTiming.deviation([.breakfast: 9, .lunch: 12, .dinner: 21], averages: averages)!,
            4.0 / 3, accuracy: 1e-9
        )
        XCTAssertNil(MealTiming.deviation([.dinner: 23], averages: averages))
    }

    func testAveragesNeedThreeDays() {
        let days: [[MealSlot: Double]] = [[.breakfast: 8, .lunch: 12], [.breakfast: 9, .lunch: 13], [.breakfast: 10]]
        let averages = MealTiming.averages(days)
        XCTAssertEqual(averages[.breakfast], 9)
        XCTAssertNil(averages[.lunch])
    }

    func testLongestGapTreatsAfterMidnightAsLate() {
        XCTAssertEqual(MealTiming.longestGap([8, 13, 19.5])!, 6.5, accuracy: 1e-9)
        XCTAssertEqual(MealTiming.longestGap([13, 0.5])!, 11.5, accuracy: 1e-9)
        XCTAssertNil(MealTiming.longestGap([12]))
    }
}

// MARK: - Hypothesis scoring with betas

final class HypothesisRegressionTests: XCTestCase {

    private func row(_ index: Int) -> DayFeatures {
        DayFeatures(
            date: Date(timeIntervalSince1970: Double(index) * 86_400),
            dayKey: DayKey.offset("2026-01-01", by: index)!
        )
    }

    /// Fatigue falls 8 points per hour up to 7h, then rises 3 per hour after.
    func testSleepSweetSpotFitsTwoSlopes() {
        let sleeps = stride(from: 5.0, through: 9.5, by: 0.25).map { $0 }
        var rows: [DayFeatures] = []
        for (i, sleep) in (sleeps + sleeps).enumerated() {
            var r = row(i)
            r.sleepHours = sleep
            let noise = Double((i * 7) % 5 - 2) * 0.3
            r.fatiguePercentAwake = 20 + (sleep < 7 ? -8 * (sleep - 7) : 3 * (sleep - 7)) + noise
            rows.append(r)
        }
        let hypothesis = Hypothesis.all.first { $0.id == "fatigue.sleepOptimal" }!
        let result = HypothesisEngine.evaluate(hypothesis, on: rows)
        let hinge = try! XCTUnwrap(result.hinge)
        XCTAssertLessThan(hinge.betaBelow, -5)
        XCTAssertGreaterThan(hinge.betaAbove, 1.5)
        XCTAssertGreaterThan(hinge.rSquared, 0.8)
        guard case .supported = result.verdict else { return XCTFail("expected supported") }
        let text = try! XCTUnwrap(result.resultText)
        XCTAssertTrue(text.contains("Each extra hour below"), text)
        XCTAssertTrue(text.contains("% of awake time per hour (95% CI"), text)
        XCTAssertTrue(text.contains("clipped ±3σ"), text)
        XCTAssertTrue(result.headline.contains("R²"))
    }

    func testCorrelationResultsCarryBetaAndRSquared() {
        var rows: [DayFeatures] = []
        for i in 0..<30 {
            var r = row(i)
            let sd = Double(i % 10) * 0.2
            r.sleepHoursEWMADev = sd
            r.moodMean = 4.5 - sd + Double((i * 3) % 5 - 2) * 0.05
            rows.append(r)
        }
        let hypothesis = Hypothesis.all.first { $0.id == "mood.sleepVariability" }!
        let result = HypothesisEngine.evaluate(hypothesis, on: rows)
        let regression = try! XCTUnwrap(result.regression)
        XCTAssertEqual(regression.slope, -1, accuracy: 0.1)
        XCTAssertGreaterThan(regression.rSquared, 0.9)
        XCTAssertTrue(result.statisticLine?.contains("R²") == true)
    }

    func testMealCountSplitsIntoThreeCategories() {
        XCTAssertEqual([0, 1, 2, 3, 4, 6].map(Hypothesis.mealCountBucket),
                       ["<3 meals", "<3 meals", "<3 meals", "3 meals", "4+ meals", "4+ meals"])
        var rows: [DayFeatures] = []
        for i in 0..<36 {
            var r = row(i)
            r.answered[.food] = .answered
            r.mealCount = 2 + i % 3
            r.fatiguePercentAwake = [30.0, 20, 10][i % 3] + Double(i % 5)
            rows.append(r)
        }
        let hypothesis = Hypothesis.all.first { $0.id == "fatigue.mealCount" }!
        let result = HypothesisEngine.evaluate(hypothesis, on: rows)
        XCTAssertEqual(result.groupSummaries.map(\.label), ["<3 meals", "3 meals", "4+ meals"])
        XCTAssertEqual(result.groupSummaries.map(\.n), [12, 12, 12])
        XCTAssertEqual(result.difference?.labelA, "<3 meals")
        XCTAssertEqual(result.difference?.labelB, "4+ meals")
        XCTAssertTrue(result.resultText?.contains("% of awake time") == true)
    }

    func testTwoFactorReportsNaturalUnitsWithIntervals() {
        var rows: [DayFeatures] = []
        for i in 0..<40 {
            var r = row(i)
            let steps = 4000 + Double((i * 37) % 9) * 1000
            let screen = 120 + Double((i * 11) % 7) * 40
            r.steps = steps
            r.screenTimeMinutes = screen
            r.moodMean = 3 + 0.2 * (steps / 1000 - 8) - 0.3 * (screen / 60 - 4) + Double(i % 3 - 1) * 0.1
            rows.append(r)
        }
        let hypothesis = Hypothesis.all.first { $0.id == "mood.screenStepsTogether" }!
        let result = HypothesisEngine.evaluate(hypothesis, on: rows)
        let fit = try! XCTUnwrap(result.twoFactor)
        XCTAssertEqual(fit.beta1, 0.2, accuracy: 0.03)
        XCTAssertEqual(fit.beta2, -0.3, accuracy: 0.03)
        XCTAssertLessThan(fit.ci1.low, fit.beta1)
        XCTAssertGreaterThan(fit.ci1.high, fit.beta1)
        let text = try! XCTUnwrap(result.resultText)
        XCTAssertTrue(text.contains("mood (1–5) per 1k steps (95% CI"), text)
        XCTAssertTrue(text.contains("mood (1–5) per hour (95% CI"), text)
    }
}

// MARK: - Restaurant → next-day slump

final class RestaurantFatigueTests: XCTestCase {

    private let utc = TimeZone(secondsFromGMT: 0)!
    private let noodle = UUID()
    private let chipotle = UUID()

    private func at(_ key: String, _ hour: Double) -> Date {
        DayKey.date(from: key, hour: 0, minute: 0, zone: utc)!.addingTimeInterval(hour * 3600)
    }

    private func key(_ offset: Int) -> String { DayKey.offset("2026-07-01", by: offset)! }

    private func span(_ kind: EventKind, _ key: String, _ from: Double, _ to: Double) -> EventSnapshot {
        EventSnapshot(
            id: UUID(), kind: kind, startAt: at(key, from), endAt: at(key, to), intensity: nil,
            label: nil, amount: nil, placeID: nil, placeName: nil, placeCategory: nil,
            locationMode: nil, dayPart: nil, source: .manual, tags: [], note: nil, dayKey: key
        )
    }

    private func meal(_ key: String, place: UUID, name: String) -> EventSnapshot {
        EventSnapshot(
            id: UUID(), kind: .food, startAt: at(key, 19), endAt: nil, intensity: nil,
            label: "dinner", amount: nil, placeID: place, placeName: name, placeCategory: nil,
            locationMode: .out, dayPart: .evening, source: .manual, tags: [], note: nil, dayKey: key
        )
    }

    private let noodleDays = [1, 4, 7, 10]
    private let chipotleDays = [2, 5, 8]

    /// Sixteen days of 1–1.5h tiredness; the day after each Noodle Bar dinner
    /// has 5–5.5h tired with a 1h nap inside it (union ≈ 5–5.5h, not 6–6.5h).
    /// Chipotle's next days are ordinary.
    private func fixture() -> [EventSnapshot] {
        var events: [EventSnapshot] = []
        for day in 0..<16 {
            let k = key(day)
            let wobble = Double(day % 2) * 0.5
            events.append(span(.sleep, k, -1, 7))
            if noodleDays.contains(day - 1) {
                events.append(span(.fatigue, k, 10, 15 + wobble))
                events.append(span(.nap, k, 13, 14))
            } else {
                events.append(span(.fatigue, k, 14, 15 + wobble))
            }
            if noodleDays.contains(day) { events.append(meal(k, place: noodle, name: "Noodle Bar")) }
            if chipotleDays.contains(day) { events.append(meal(k, place: chipotle, name: "Chipotle")) }
        }
        return events
    }

    func testFlagsOnlyTheRestaurantFollowedBySignificantlyMoreSlump() {
        let report = RestaurantFatigueEngine.report(fixture(), zones: ZoneTimeline(homeZone: utc))
        XCTAssertEqual(report.suspects.map(\.name), ["Noodle Bar"])
        XCTAssertEqual(Set(report.tested.map(\.name)), ["Noodle Bar", "Chipotle"])
        let suspect = report.suspects[0]
        XCTAssertEqual(suspect.visits, 4)
        XCTAssertEqual(suspect.after.mean, 5.25, accuracy: 1e-9)
        XCTAssertLessThan(suspect.pOneSided, 0.05)
        XCTAssertGreaterThanOrEqual(suspect.pAdjusted, suspect.pOneSided)
        XCTAssertLessThan(suspect.pAdjusted, RestaurantFatigueEngine.falseDiscoveryRate)
        let chipotle = report.tested.first { $0.name == "Chipotle" }!
        XCTAssertFalse(chipotle.isSignificant)
        XCTAssertEqual(report.days.count, 16)
    }

    /// Leftovers the next day carry the restaurant, so the day after *them* is an
    /// exposure outcome too, and the original visit day is not in the baseline.
    func testLeftoversExtendTheExposureWindow() {
        var events = fixture()
        var leftover = meal(key(11), place: noodle, name: "Noodle Bar")
        leftover = EventSnapshot(
            id: leftover.id, kind: .food, startAt: at(key(11), 12.5), endAt: nil, intensity: nil,
            label: "dinner", amount: 0.5, placeID: noodle, placeName: "Noodle Bar",
            placeCategory: nil, locationMode: .out, dayPart: .afternoon, source: .manual,
            tags: [EventTag.leftovers], note: nil, dayKey: key(11)
        )
        events.append(leftover)

        let report = RestaurantFatigueEngine.report(events, zones: ZoneTimeline(homeZone: utc))
        let noodleBar = report.tested.first { $0.name == "Noodle Bar" }!
        XCTAssertEqual(noodleBar.outcomes.map(\.dayKey), [2, 5, 8, 11, 12].map(key))
    }

    func testAdjustedPIsBenjaminiHochbergAcrossTestedPlaces() {
        let report = RestaurantFatigueEngine.report(fixture(), zones: ZoneTimeline(homeZone: utc))
        let raw = report.tested.map(\.pOneSided)
        XCTAssertEqual(report.tested.map(\.pAdjusted), Stats.benjaminiHochberg(raw))
    }

    func testFewerThanThreeVisitsAreNotTested() {
        let events = fixture().filter { !($0.kind == .food && [key(7), key(10)].contains($0.dayKey)) }
        let report = RestaurantFatigueEngine.report(events, zones: ZoneTimeline(homeZone: utc))
        XCTAssertFalse(report.tested.contains { $0.name == "Noodle Bar" })
        XCTAssertTrue(report.suspects.isEmpty)
    }

    func testLowerThanUsualIsNeverListed() {
        var events = fixture().filter { $0.kind != .food }
        for day in [3, 6, 9, 12] {
            events.append(meal(key(day - 1), place: noodle, name: "Noodle Bar"))
        }
        let report = RestaurantFatigueEngine.report(events, zones: ZoneTimeline(homeZone: utc))
        XCTAssertTrue(report.suspects.isEmpty)
    }

    func testSlumpHoursCountOverlapsOnce() {
        let k = key(0)
        let window = RestaurantFatigueEngine.window(on: k, zones: ZoneTimeline(homeZone: utc))!
        let outcome = RestaurantFatigueEngine.outcome(
            dayKey: k,
            window: window,
            tired: [(at(k, 10), at(k, 13)), (at(k, 12), at(k, 16))],
            asleep: [(at(k, -1), at(k, 11)), (at(k, 14), at(k, 15)), (at(k, 14.5), at(k, 15.5))]
        )
        XCTAssertEqual(outcome.asleepHours, 3.5, accuracy: 1e-9)
        XCTAssertEqual(outcome.tiredHours, 3.5, accuracy: 1e-9, "tired while asleep is not counted")
        XCTAssertEqual(outcome.slumpHours, 7, accuracy: 1e-9, "9–16 covered once")
    }

    func testDaysWithoutAFatigueAnswerAreSkipped() {
        let events = fixture().filter { !($0.kind == .fatigue && $0.dayKey == key(3)) }
        let days = RestaurantFatigueEngine.dayOutcomes(events, zones: ZoneTimeline(homeZone: utc))
        XCTAssertFalse(days.contains { $0.dayKey == key(3) })
    }
}

/// Backup round-trip. The one flow where a silent bug loses everything.
final class ExportImportTests: XCTestCase {

    private func makeStore(suffix: String) -> (ModelContainer, LogStore, AppSettings) {
        let container = ModelContainerFactory.make(inMemory: true)
        let defaults = UserDefaults(suiteName: "WellPingIO-\(suffix)-\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        return (container, LogStore(context: ModelContext(container), settings: settings), settings)
    }

    func testExportWipeImportRestoresEverything() throws {
        let (_, store, settings) = makeStore(suffix: "a")
        Seeder(store: store, settings: settings).seed(days: 20)

        let originalEvents = store.allEvents().count
        let originalPlaces = store.allPlaces().count
        XCTAssertGreaterThan(originalEvents, 0)
        XCTAssertGreaterThan(originalPlaces, 0)

        let data = try Exporter.exportJSON(from: store)
        store.wipe()
        XCTAssertEqual(store.allEvents().count, 0)

        try Importer.merge(data: data, into: store)
        XCTAssertEqual(store.allEvents().count, originalEvents)
        XCTAssertEqual(store.allPlaces().count, originalPlaces)
    }

    /// Re-importing the same file must change nothing — otherwise every restore
    /// attempt silently doubles the data.
    func testImportIsIdempotent() throws {
        let (_, store, settings) = makeStore(suffix: "b")
        Seeder(store: store, settings: settings).seed(days: 10)

        let data = try Exporter.exportJSON(from: store)
        let before = store.allEvents().count

        try Importer.merge(data: data, into: store)
        XCTAssertEqual(store.allEvents().count, before, "first re-import duplicated data")

        let outcome = try Importer.merge(data: data, into: store)
        XCTAssertEqual(store.allEvents().count, before, "second re-import duplicated data")
        XCTAssertEqual(outcome.eventsAdded, 0)
        XCTAssertEqual(outcome.eventsSkipped, before)
    }

    /// Places must resolve rather than duplicate on a merge into a store that
    /// already has them — the failure mode a plain round-trip test would miss.
    func testMergingIntoAPopulatedStoreDoesNotDuplicatePlaces() throws {
        let (_, source, sourceSettings) = makeStore(suffix: "c")
        // Guarantee the name under test exists; a short random seed may never
        // eat at Noodle Bar, which made this assertion flake.
        _ = source.place(named: "Noodle Bar", category: "thai")
        Seeder(store: source, settings: sourceSettings).seed(days: 10)
        let data = try Exporter.exportJSON(from: source)
        let placeCount = source.allPlaces().count

        // Import into a store that already holds a place with the same name.
        let (_, target, _) = makeStore(suffix: "d")
        _ = target.place(named: "Noodle Bar")

        try Importer.merge(data: data, into: target)
        XCTAssertEqual(
            target.allPlaces().filter { $0.name == "Noodle Bar" }.count, 1,
            "an existing place should be reused, not duplicated"
        )
        XCTAssertEqual(target.allPlaces().count, placeCount,
                       "merge should only add places the target did not already have")
    }

    func testFeaturesSurviveARoundTrip() throws {
        let (_, store, settings) = makeStore(suffix: "e")
        Seeder(store: store, settings: settings).seed(days: 20)

        let before = FeatureBuilder.build(from: store.allEvents().map(\.snapshot))
        let data = try Exporter.exportJSON(from: store)
        store.wipe()
        try Importer.merge(data: data, into: store)
        let after = FeatureBuilder.build(from: store.allEvents().map(\.snapshot))

        XCTAssertEqual(before.count, after.count)
        XCTAssertEqual(before.map(\.fatigueLoad), after.map(\.fatigueLoad))
        XCTAssertEqual(before.map(\.caffeineDose), after.map(\.caffeineDose))
    }
}

// MARK: - Restaurant suspicion

/// Inferred from stomachache timing, not from the meal's own "suspect" flag.
final class RestaurantSuspicionTests: XCTestCase {

    private let noodle = UUID()
    private let chipotle = UUID()

    func testStomachacheLabelsMatchVariantsAndIgnoreHeadache() {
        XCTAssertTrue(RestaurantSuspicionEngine.isStomachache("stomachache"))
        XCTAssertTrue(RestaurantSuspicionEngine.isStomachache("Stomach ache"))
        XCTAssertTrue(RestaurantSuspicionEngine.isStomachache("tummy ache"))
        XCTAssertTrue(RestaurantSuspicionEngine.isStomachache("abdominal pain"))
        XCTAssertFalse(RestaurantSuspicionEngine.isStomachache("headache"))
        XCTAssertFalse(RestaurantSuspicionEngine.isStomachache(nil))
    }

    func testOneHitIsNotListed() {
        let t0 = Date(timeIntervalSince1970: 1_784_000_000) // a fixed afternoon
        let events = [
            meal(at: t0, place: noodle, name: "Noodle Bar"),
            stomachache(at: t0.addingTimeInterval(2 * 3600)),
        ]
        XCTAssertTrue(RestaurantSuspicionEngine.run(events).isEmpty)
    }

    func testTwoSeparateEpisodesListTheRestaurant() {
        let t0 = Date(timeIntervalSince1970: 1_784_000_000)
        let weekLater = t0.addingTimeInterval(7 * 24 * 3600)
        let events = [
            meal(at: t0, place: noodle, name: "Noodle Bar"),
            stomachache(at: t0.addingTimeInterval(2 * 3600)),
            meal(at: weekLater, place: noodle, name: "Noodle Bar"),
            stomachache(at: weekLater.addingTimeInterval(3 * 3600)),
        ]
        let suspects = RestaurantSuspicionEngine.run(events)
        XCTAssertEqual(suspects.map(\.name), ["Noodle Bar"])
        XCTAssertEqual(suspects.first?.hits, 2)
    }

    func testRepeatLogsInTheSameBoutCountOnce() {
        let t0 = Date(timeIntervalSince1970: 1_784_000_000)
        let events = [
            meal(at: t0, place: noodle, name: "Noodle Bar"),
            stomachache(at: t0.addingTimeInterval(2 * 3600)),
            stomachache(at: t0.addingTimeInterval(8 * 3600)),
        ]
        XCTAssertTrue(RestaurantSuspicionEngine.run(events).isEmpty)
    }

    func testHomeMealsAreIgnored() {
        let t0 = Date(timeIntervalSince1970: 1_784_000_000)
        let weekLater = t0.addingTimeInterval(7 * 24 * 3600)
        let home = EventSnapshot(
            id: UUID(), kind: .food, startAt: t0, endAt: nil, intensity: nil,
            label: "leftovers", amount: nil, placeID: nil, placeName: nil,
            placeCategory: nil, locationMode: .home, dayPart: .evening,
            source: .manual, tags: [], note: nil, dayKey: "2026-07-10"
        )
        let events = [
            home,
            stomachache(at: t0.addingTimeInterval(2 * 3600)),
            meal(at: weekLater, place: noodle, name: "Noodle Bar"),
            stomachache(at: weekLater.addingTimeInterval(2 * 3600)),
        ]
        XCTAssertTrue(RestaurantSuspicionEngine.run(events).isEmpty)
    }

    func testMealOutsideTheWindowDoesNotCount() {
        let t0 = Date(timeIntervalSince1970: 1_784_000_000)
        let weekLater = t0.addingTimeInterval(7 * 24 * 3600)
        let events = [
            meal(at: t0.addingTimeInterval(-3 * 24 * 3600), place: noodle, name: "Noodle Bar"),
            stomachache(at: t0),
            meal(at: weekLater, place: noodle, name: "Noodle Bar"),
            stomachache(at: weekLater.addingTimeInterval(2 * 3600)),
        ]
        XCTAssertTrue(RestaurantSuspicionEngine.run(events).isEmpty)
    }

    /// Evening-bucket stomachache at 7pm, dinner logged at 9pm — still in slack.
    func testForwardSlackCatchesALaterDinnerTheSameEvening() {
        let t0 = Date(timeIntervalSince1970: 1_784_000_000)
        let weekLater = t0.addingTimeInterval(7 * 24 * 3600)
        let events = [
            stomachache(at: t0),
            meal(at: t0.addingTimeInterval(2 * 3600), place: noodle, name: "Noodle Bar"),
            stomachache(at: weekLater),
            meal(at: weekLater.addingTimeInterval(2 * 3600), place: noodle, name: "Noodle Bar"),
        ]
        XCTAssertEqual(RestaurantSuspicionEngine.run(events).first?.hits, 2)
    }

    func testTwoRestaurantsInTheSameWindowBothGetAHit() {
        let t0 = Date(timeIntervalSince1970: 1_784_000_000)
        let weekLater = t0.addingTimeInterval(7 * 24 * 3600)
        let events = [
            meal(at: t0, place: noodle, name: "Noodle Bar"),
            meal(at: t0.addingTimeInterval(3600), place: chipotle, name: "Chipotle"),
            stomachache(at: t0.addingTimeInterval(3 * 3600)),
            meal(at: weekLater, place: noodle, name: "Noodle Bar"),
            meal(at: weekLater.addingTimeInterval(3600), place: chipotle, name: "Chipotle"),
            stomachache(at: weekLater.addingTimeInterval(3 * 3600)),
        ]
        let names = Set(RestaurantSuspicionEngine.run(events).map(\.name))
        XCTAssertEqual(names, ["Noodle Bar", "Chipotle"])
    }

    // MARK: - Fixtures

    private func meal(at date: Date, place: UUID, name: String) -> EventSnapshot {
        EventSnapshot(
            id: UUID(), kind: .food, startAt: date, endAt: nil, intensity: nil,
            label: "something", amount: nil, placeID: place, placeName: name,
            placeCategory: nil, locationMode: .out, dayPart: .evening,
            source: .manual, tags: [], note: nil, dayKey: "2026-07-10"
        )
    }

    private func stomachache(at date: Date) -> EventSnapshot {
        EventSnapshot(
            id: UUID(), kind: .symptom, startAt: date, endAt: nil, intensity: 1,
            label: "stomachache", amount: nil, placeID: nil, placeName: nil,
            placeCategory: nil, locationMode: nil, dayPart: .evening,
            source: .manual, tags: [], note: nil, dayKey: "2026-07-10"
        )
    }
}

