import Foundation

/// Generates plausible fake history.
///
/// Exists because most of this app cannot be exercised on an empty store: the
/// calendar, the backfill nudge, and every future analysis engine need weeks of
/// data before they show anything at all. Waiting six weeks to find out the
/// month grid is unreadable is not a testing strategy.
///
/// The data is **deliberately structured, not random**. It carries three planted
/// effects, so the insights screen has known-correct answers to be judged
/// against rather than being eyeballed:
///
/// 1. **Eating at the culprit restaurant raises the *next* day's fatigue.** Tests
///    the lagged machinery, and would be invisible to a same-day correlation.
///    Two extra tired hours: enough to clear a one-sided test after the
///    Benjamini–Hochberg correction across every restaurant, not much more.
/// 2. **Sunlight lifts mood.** The user's headline hypothesis, planted at a
///    deliberately modest strength — an effect so large that thirty days of noise
///    could not hide it would not tell us whether the gating works.
/// 3. **Trips abroad, and jet lag after them.** The only way to exercise the zone
///    machinery without waiting for a real flight.
///
/// Anything the engines report that is *not* one of these three is either a real
/// artefact of the generator or a bug in the engine, and both are worth knowing.
struct Seeder {

    let store: LogStore
    let settings: AppSettings

    init(store: LogStore, settings: AppSettings = .shared) {
        self.store = store
        self.settings = settings
    }

    /// A place whose meals are followed by elevated next-day fatigue.
    /// Phase 2's first real test: does the engine find this?
    private static let plantedCulprit = "Noodle Bar"

    private static let places = [
        (name: plantedCulprit, category: "thai"),
        (name: "Corner Cafe", category: "cafe"),
        (name: "Green Bowl", category: "fast-casual"),
    ]

    private static let foods = [
        "oatmeal", "pad thai", "burrito", "salad", "ramen",
        "toast and eggs", "leftovers", "rice bowl",
    ]

    /// 90 days rather than 45: several hypotheses ask for 30 usable pairs, and a
    /// signal logged on two days in three needs about ninety days to get there.
    /// Seeding less than the engines require makes the whole screen say "not yet".
    func seed(days: Int = 90) {
        var generator = SeededRandom(seed: 7)

        // Track which days had a culprit meal, so fatigue can be raised the
        // following day rather than the same one — the lag the design expects.
        var culpritDays = Set<String>()

        // Both trips sit well inside the window, so the outbound jet lag and
        // the recovery are both seeded.
        let trip = seedTrips(days: days)
        _ = store.addSymptomType(named: "headache")

        for offset in stride(from: days, through: 1, by: -1) {
            guard let key = DayKey.offset(settings.todayKey, by: -offset),
                  let dayStart = DayKey.date(from: key)
            else { continue }

            // Skip roughly one day in eight, so completeness varies and the
            // backfill flow has something real to point at.
            if generator.next(upTo: 8) == 0 { continue }

            let ateOutYesterday = DayKey.offset(key, by: -1).map { culpritDays.contains($0) } ?? false
            let sleepHours = 5.5 + Double(generator.next(upTo: 7)) * 0.5
            let jetLag = trip.jetLagHours(on: key)
            // Jet lag adds to tiredness, which is the effect the travel
            // hypothesis is meant to find.
            let fatigueBase = (ateOutYesterday ? 4 : 2) + (jetLag >= 3 ? 1 : 0)
            let sunshine = seedWeather(key: key, dayStart: dayStart, generator: &generator)

            seedSleep(key: key, dayStart: dayStart, hours: sleepHours, generator: &generator)
            seedMood(key: key, dayStart: dayStart, sleepHours: sleepHours,
                     sunshine: sunshine, penalty: ateOutYesterday, generator: &generator)
            seedFatigue(key: key, dayStart: dayStart, base: fatigueBase, generator: &generator)
            seedSupplements(key: key, dayStart: dayStart, generator: &generator)
            seedCaffeine(key: key, dayStart: dayStart, generator: &generator)
            seedExercise(key: key, dayStart: dayStart, generator: &generator)
            seedSteps(key: key, dayStart: dayStart, generator: &generator)
            let screenMinutes = seedScreenTime(key: key, dayStart: dayStart, sleepHours: sleepHours, generator: &generator)
            seedHeadache(key: key, dayStart: dayStart, screenMinutes: screenMinutes, generator: &generator)
            seedNap(key: key, dayStart: dayStart, tired: fatigueBase >= 3, generator: &generator)

            let food = seedFood(key: key, dayStart: dayStart, generator: &generator)
            if food.ateCulprit { culpritDays.insert(key) }
            seedMorningMood(key: key, dayStart: dayStart, sleepHours: sleepHours,
                            firstMealHour: food.firstMealHour, generator: &generator)
        }
        store.save()
        store.refreshZoneTimeline()
    }

    // MARK: Per-signal

    private func seedSleep(key: String, dayStart: Date, hours: Double, generator: inout SeededRandom) {
        let wakeHour = 6.5 + Double(generator.next(upTo: 5)) * 0.5
        let wake = dayStart.addingTimeInterval(wakeHour * 3600)
        store.add(
            kind: .sleep,
            startAt: wake.addingTimeInterval(-hours * 3600),
            dayKey: key,
            endAt: wake,
            intensity: max(1, min(5, Int(hours) - 3))
        )
    }

    /// Mood is built from sleep, sunshine and the restaurant penalty, plus noise.
    ///
    /// The sunshine term is worth one point at most, against two points of
    /// sleep-driven variation and one of noise. That is the interesting case:
    /// large enough to be real, small enough that the engine has to actually work
    /// for it and small enough that thirty days genuinely cannot settle it.
    private func seedMood(key: String, dayStart: Date, sleepHours: Double,
                          sunshine: Double, penalty: Bool, generator: inout SeededRandom) {
        var mood = Double(Int(sleepHours) - 3)
        mood += sunshine >= 0.5 ? 1 : 0
        mood += Double(generator.next(upTo: 2))
        if penalty { mood -= 1 }
        let clamped = max(1, min(5, Int(mood.rounded())))

        store.add(
            kind: .mood,
            startAt: dayStart.addingTimeInterval(21 * 3600),
            dayKey: key,
            intensity: clamped,
            label: Emotion.allCases.first { $0.valence == clamped }?.rawValue,
            dayPart: .evening
        )
    }

    /// A late-morning mood on two days in three, with a planted cost to eating
    /// late: a first meal after 10:00 takes a point off.
    private func seedMorningMood(key: String, dayStart: Date, sleepHours: Double,
                                 firstMealHour: Double?, generator: inout SeededRandom) {
        guard generator.next(upTo: 3) > 0 else { return }
        let hour = 9.5 + Double(generator.next(upTo: 5)) * 0.5
        var mood = Double(Int(sleepHours) - 3) + Double(generator.next(upTo: 2))
        if let firstMealHour, firstMealHour > 10 { mood -= 1 }
        let clamped = max(1, min(5, Int(mood.rounded())))
        store.add(
            kind: .mood,
            startAt: dayStart.addingTimeInterval(hour * 3600),
            dayKey: key,
            intensity: clamped,
            label: Emotion.allCases.first { $0.valence == clamped }?.rawValue,
            dayPart: DayPart.of(hour: Int(hour), dayStartHour: settings.dayStartHour)
        )
    }

    /// Headaches on heavy-phone days, an explicit none otherwise.
    private func seedHeadache(key: String, dayStart: Date, screenMinutes: Int, generator: inout SeededRandom) {
        let chance = screenMinutes > 360 ? 3 : 8
        guard generator.next(upTo: chance) == 0 else {
            store.recordNone(kind: .symptom, on: key)
            return
        }
        store.add(
            kind: .symptom,
            startAt: dayStart.addingTimeInterval(17 * 3600),
            dayKey: key,
            intensity: 1 + generator.next(upTo: 3),
            label: "headache",
            dayPart: .evening
        )
    }

    private func seedSteps(key: String, dayStart: Date, generator: inout SeededRandom) {
        let steps = 3000 + generator.next(upTo: 9000)
        store.add(
            kind: .steps,
            startAt: dayStart.addingTimeInterval(12 * 3600),
            dayKey: key,
            amount: Double(steps),
            source: .healthKit,
            externalID: "seed-steps-\(key)"
        )
    }

    /// Screen time, with a planted cost to sleep: heavier phone days are shorter
    /// nights. Derived from `sleepHours` rather than generated independently, so
    /// the relationship is actually there to be found.
    @discardableResult
    private func seedScreenTime(key: String, dayStart: Date, sleepHours: Double,
                                generator: inout SeededRandom) -> Int {
        let base = 420 - Int((sleepHours - 5.5) * 40)
        let minutes = max(90, base + generator.next(upTo: 90) - 45)
        store.add(
            kind: .screenTime,
            startAt: dayStart.addingTimeInterval(21 * 3600),
            dayKey: key,
            label: ScreenTimeSource.manual.rawValue,
            amount: Double(minutes)
        )
        return minutes
    }

    private func seedNap(key: String, dayStart: Date, tired: Bool, generator: inout SeededRandom) {
        // Naps are for tired days, which is both realistic and gives the nap
        // column something to correlate with.
        guard tired, generator.next(upTo: 2) == 0 else { return }
        let start = dayStart.addingTimeInterval(14.5 * 3600)
        let minutes = [20, 30, 45, 60][generator.next(upTo: 4)]
        store.add(
            kind: .nap,
            startAt: start,
            dayKey: key,
            endAt: start.addingTimeInterval(Double(minutes) * 60),
            amount: Double(minutes),
            dayPart: .afternoon
        )
    }

    /// Weather for the day. Returns the sunshine fraction, so mood can use it.
    ///
    /// Seasonality is deliberately absent — ninety days of fake data does not need
    /// a solar model, and a flat daylight length keeps the planted mood effect
    /// interpretable instead of confounded with the time of year.
    @discardableResult
    private func seedWeather(key: String, dayStart: Date, generator: inout SeededRandom) -> Double {
        let daylight = 14.0
        let roll = generator.next(upTo: 10)
        let sunshineHours: Double
        let condition: WeatherCondition
        switch roll {
        case 0...3:
            sunshineHours = daylight * (0.6 + Double(generator.next(upTo: 4)) * 0.1)
            condition = .clear
        case 4...6:
            sunshineHours = daylight * (0.2 + Double(generator.next(upTo: 3)) * 0.1)
            condition = .cloudy
        default:
            sunshineHours = daylight * Double(generator.next(upTo: 2)) * 0.1
            condition = .rain
        }

        // Hourly conditions consistent with the day's bucket, so sunlight hours
        // (sunny daylight hours) can be computed exactly as for real data.
        let hourly = (0..<24).map { hour -> WeatherDetails.HourlyWeather in
            let cloud: Double
            let rain: Double
            switch condition {
            case .clear:
                cloud = Double(generator.next(upTo: 60))
                rain = 0
            case .cloudy:
                cloud = Double(30 + generator.next(upTo: 70))
                rain = 0
            default:
                cloud = Double(70 + generator.next(upTo: 30))
                rain = generator.next(upTo: 3) == 0 ? 0 : 0.5
            }
            return WeatherDetails.HourlyWeather(
                hour: hour,
                weatherCode: rain > 0 ? 61 : (cloud < 50 ? 1 : 3),
                cloudCoverPercent: cloud,
                precipitationMM: rain,
                isDay: hour >= 5 && hour < 19
            )
        }

        let details = WeatherDetails(
            sunshineHours: sunshineHours,
            daylightHours: daylight,
            cloudCoverPercent: condition == .clear ? 15 : (condition == .cloudy ? 65 : 90),
            tempMaxC: 14 + Double(generator.next(upTo: 10)),
            tempMinC: 6 + Double(generator.next(upTo: 6)),
            precipitationMM: condition == .rain ? Double(2 + generator.next(upTo: 8)) : 0,
            weatherCode: condition == .clear ? 0 : (condition == .cloudy ? 3 : 63),
            sunriseHour: 5.5,
            sunsetHour: 19.5,
            hourly: hourly
        )

        store.add(
            kind: .weather,
            startAt: dayStart.addingTimeInterval(12 * 3600),
            dayKey: key,
            label: condition.rawValue,
            amount: sunshineHours,
            source: .healthKit,
            externalID: "seed-weather-\(key)",
            detailsJSON: EventDetails.encode(details)
        )
        return (details.sunlightHours ?? 0) / daylight
    }

    // MARK: Travel

    /// One round trip east and back, plus a decay model matching `ZoneTimeline`'s.
    ///
    /// The returned helper is what lets fatigue be raised on the lagged days:
    /// re-deriving it from the store mid-seed would mean reading back events that
    /// have not been saved yet.
    private struct Trip {
        var legs: [(arrival: String, shiftHours: Double, rate: Double)] = []

        /// Unsigned body-clock offset on a day, decaying a day at a time.
        func jetLagHours(on key: String) -> Double {
            legs.reduce(0) { lag, leg in
                guard let since = DayKey.daysBetween(leg.arrival, key), since >= 0 else { return lag }
                return max(lag, leg.shiftHours - Double(since) * leg.rate)
            }
        }
    }

    /// Two round trips — east to Tokyo two thirds of the way back, then Berlin
    /// — so the jet-lag hypothesis has three weeks of lagged days to work with.
    private func seedTrips(days: Int) -> Trip {
        var trip = Trip()
        seedTrip(into: &trip, outboundOffset: -(days * 2 / 3), length: 10,
                 destination: "Asia/Tokyo", labels: ("JFK", "HND"))
        seedTrip(into: &trip, outboundOffset: -(days / 4), length: 8,
                 destination: "Europe/Berlin", labels: ("JFK", "BER"))
        return trip
    }

    private func seedTrip(into trip: inout Trip, outboundOffset: Int, length: Int,
                          destination: String, labels: (home: String, away: String)) {
        guard let outboundKey = DayKey.offset(settings.todayKey, by: outboundOffset),
              let outboundDay = DayKey.date(from: outboundKey),
              let returnKey = DayKey.offset(settings.todayKey, by: outboundOffset + length),
              let returnDay = DayKey.date(from: returnKey),
              let home = TimeZone(identifier: settings.homeZoneID),
              let away = TimeZone(identifier: destination)
        else { return }

        let out = store.addFlight(
            departAt: outboundDay.addingTimeInterval(11 * 3600),
            arriveAt: outboundDay.addingTimeInterval(23 * 3600),
            from: home, to: away,
            fromLabel: labels.home, toLabel: labels.away
        )
        let back = store.addFlight(
            departAt: returnDay.addingTimeInterval(10 * 3600),
            arriveAt: returnDay.addingTimeInterval(22 * 3600),
            from: away, to: home,
            fromLabel: labels.away, toLabel: labels.home
        )

        let shift = abs(out.travelLeg?.zoneShiftHours ?? 0)
        let eastbound = (out.travelLeg?.zoneShiftHours ?? 0) > 0
        trip.legs.append((out.dayKey, shift, eastbound ? ZoneTimeline.eastwardRate : ZoneTimeline.westwardRate))
        trip.legs.append((back.dayKey, shift, eastbound ? ZoneTimeline.westwardRate : ZoneTimeline.eastwardRate))
    }

    /// Tired spans, painted as on the check-in card: an afternoon slump whose
    /// length tracks `base`, plus an occasional morning span.
    private func seedFatigue(key: String, dayStart: Date, base: Int, generator: inout SeededRandom) {
        let afternoonHours = Double(base - 1) + Double(generator.next(upTo: 3)) * 0.5
        let afternoonStart = dayStart.addingTimeInterval((13 + Double(generator.next(upTo: 3)) * 0.5) * 3600)
        store.add(
            kind: .fatigue,
            startAt: afternoonStart,
            dayKey: key,
            endAt: afternoonStart.addingTimeInterval(afternoonHours * 3600),
            dayPart: .afternoon
        )
        if generator.next(upTo: 3) == 0 {
            let morningStart = dayStart.addingTimeInterval(9 * 3600)
            store.add(
                kind: .fatigue,
                startAt: morningStart,
                dayKey: key,
                endAt: morningStart.addingTimeInterval(Double(1 + generator.next(upTo: 2)) * 3600),
                dayPart: .morning
            )
        }
    }

    private func seedSupplements(key: String, dayStart: Date, generator: inout SeededRandom) {
        for type in SupplementType.allCases {
            let taken = generator.next(upTo: 10) > 2      // ~70% adherence
            store.add(
                kind: .supplement,
                startAt: dayStart.addingTimeInterval(9 * 3600),
                dayKey: key,
                intensity: taken ? 1 : 0,
                label: type.rawValue
            )
        }
    }

    private func seedCaffeine(key: String, dayStart: Date, generator: inout SeededRandom) {
        let count = generator.next(upTo: 4)
        guard count > 0 else {
            store.recordNone(kind: .caffeine, on: key)
            return
        }
        for index in 0..<count {
            let drink: CaffeineDrink = index == 0 ? .latteMedium : .milkTeaBlack
            let hour = 9 + index * 4 + (index == 2 ? generator.next(upTo: 3) : 0)
            store.add(
                kind: .caffeine,
                startAt: dayStart.addingTimeInterval(Double(hour) * 3600),
                dayKey: key,
                label: drink.label,
                amount: drink.estimatedMg,
                dayPart: DayPart.of(hour: hour, dayStartHour: settings.dayStartHour)
            )
        }
    }

    private func seedExercise(key: String, dayStart: Date, generator: inout SeededRandom) {
        guard generator.next(upTo: 3) > 0 else {
            store.recordNone(kind: .exercise, on: key)
            return
        }
        let minutes = [15, 30, 45, 60][generator.next(upTo: 4)]
        let start = dayStart.addingTimeInterval(18 * 3600)
        store.add(
            kind: .exercise,
            startAt: start,
            dayKey: key,
            endAt: start.addingTimeInterval(Double(minutes) * 60),
            intensity: 2 + generator.next(upTo: 3),
            label: ["gym", "climbing", "other"][generator.next(upTo: 3)],
            amount: Double(minutes),
            dayPart: .evening
        )
    }

    /// Whether the planted culprit was eaten, and when the day's first meal was.
    private func seedFood(key: String, dayStart: Date, generator: inout SeededRandom)
        -> (ateCulprit: Bool, firstMealHour: Double?) {
        let mealCount = 2 + generator.next(upTo: 3)
        var ateCulprit = false
        var firstMealHour: Double?

        for index in 0..<mealCount {
            let slot = MealSlot.allCases[min(index, MealSlot.allCases.count - 1)]
            let eatsOut = generator.next(upTo: 4) == 0

            var place: Place?
            var mode: LocationMode = .home
            if eatsOut {
                let choice = Self.places[generator.next(upTo: Self.places.count)]
                place = store.place(named: choice.name, category: choice.category)
                mode = generator.next(upTo: 2) == 0 ? .out : .takeout
                if choice.name == Self.plantedCulprit { ateCulprit = true }
            }

            let jitter = Double(generator.next(upTo: 7) - 3) * 0.5
            // Breakfast spans 07:00–11:00 so a late first meal has something to show.
            let hour = index == 0
                ? 7 + Double(generator.next(upTo: 9)) * 0.5
                : Double(slot.representativeHour) + jitter
            if index == 0 { firstMealHour = hour }
            store.add(
                kind: .food,
                startAt: dayStart.addingTimeInterval(hour * 3600),
                dayKey: key,
                label: Self.foods[generator.next(upTo: Self.foods.count)],
                place: place,
                locationMode: mode,
                dayPart: slot.dayPart
            )
        }
        return (ateCulprit, firstMealHour)
    }
}

/// Deterministic RNG so a seeded store is reproducible — a bug found against
/// seed 7 can be reproduced against seed 7.
struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed &* 6364136223846793005 &+ 1442695040888963407
    }

    mutating func next(upTo bound: Int) -> Int {
        guard bound > 0 else { return 0 }
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Int(state % UInt64(bound))
    }
}
