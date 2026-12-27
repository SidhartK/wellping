# WellPing code review

Reviewed: August 2026. Scope: app source under `WellPing/`, `ScreenTimeReport/`, and `WellPingTests/` (not `build/`). Focus: **style** and **correctness**.

## Verdict

This is an unusually careful personal-logging codebase. The hard problems — logical days, travel zones, skipped-vs-none, HealthKit never overwriting a human answer, analysis that refuses to overclaim — are named, isolated, and often unit-tested. Comments explain *why*, not what the next line does.

The main risks are not sloppy naming. They are a handful of write-path bugs that can silently duplicate or wipe imported health data, plus a few places where the live product has drifted from the design it still documents.

---

## What is working well

**Layering is real, not aspirational.** Writes go through `LogStore`. Analysis consumes `EventSnapshot` / `DayFeatures`. Adding a signal is a registry row plus a `SignalPersistence` plus a `FeatureContributor`. That claim holds for mood, fatigue, caffeine, food, sleep, travel, weather, and the rest.

**The two-pass feature builder is the right shape.** Contributors do not read each other’s fields. Cross-signal work (`caffeineToSleepGapHours`, 14-day adherence, jet lag, morning-caffeine window) lives in `DerivedFeatures`. The caffeine→sleep gap correctly pairs day D’s last sip with day D+1’s bedtime, and `DayWindow` / `Paired.lagged` refuse to treat a logging gap as “the next day”.

**Time zones are treated as data, not as `TimeZone.current`.** `DayKey`, `WallClock`, and `ZoneTimeline` take an explicit zone. Zone switches at arrival. Sleep after a red-eye uses origin bedtime and destination wake. Tests in `TravelTests.swift` and `CheckInTests.testRedEyeMealStaysOnOriginDayAndSleepUsesBothClocks` actually lock this down.

**“Skipped ≠ none” is load-bearing and tested.** Sentinel events with `EventTag.noneReported`, `AnswerState`, and `DraftAutosaver`’s `touchedKinds` (so emptying a card deletes, scrolling past one does not) are the difference between a usable log and a pile of silent zeros.

**Statistical hygiene is structural.** `Stats` reports *n*, CIs, Spearman for ordinal data, Welch for unequal groups, and a real *t* tail via the incomplete beta. `HypothesisEngine` has `.insufficient` as a first-class verdict and will not promote a trivial *r* just because *p* crossed 0.05. `StatsTests` checks numbers against independent values, not against the implementation’s first output.

**Comments and tests document regressions.** Midnight-ending spans, mood clear wiping the evening reading, place merge on import, HealthKit entitlement crash loops — each has a comment or a test that says what broke last time.

---

## Correctness

Severity: **P0** = can lose or duplicate real data, or crash. **P1** = wrong answers in analysis or a user-visible lie. **P2** = edge case, drift, or future pain.

### P0 — HealthKit steps wipe every other steps row

`HealthImportService.importSteps` does `store.clear(kind: .steps, on: key)` then writes a HealthKit row. `clear` deletes **all** steps for that day: Google Fit, a typed total, everything.

`WellPingApp.refreshHealth` imports Google Fit *first*, then HealthKit. The comment says the better source wins via `StepsContributor` taking `max`. That is true only if both rows survive. After this clear, only HealthKit remains.

Sleep import correctly skips a day that already has a manual row. Steps import does not.

```148:156:WellPing/Health/HealthImportService.swift
                    store.clear(kind: .steps, on: key)
                    store.add(
                        kind: .steps,
                        startAt: statistics.startDate,
                        dayKey: key,
                        amount: steps,
                        source: .healthKit,
                        externalID: "steps-\(key)"
                    )
```

**Fix:** clear only HealthKit steps for that day (or upsert by `externalID`), and never delete `source == .manual`. Then let the contributor keep taking `max`.

### P0 — SwiftData writes from HealthKit callback queues

`HKStatisticsCollectionQuery` / `HKSampleQuery` handlers run on HealthKit’s background queue. `importSteps`, `importWorkouts`, and `importSleep` call `LogStore` (and therefore `ModelContext`) from those handlers.

`ModelContext` is not thread-safe. The store’s context is created on the main actor in `WellPingApp.init`. This can crash or corrupt the store under a real Health import.

Google Fit and weather writes happen on `URLSession`’s cooperative pool for the same reason, though those paths are slightly less hot.

**Fix:** hop to the main actor (or a `ModelActor`) before any `store.add` / `store.clear` / `store.save`.

### P0 — Export/import drops `externalID`

`EventSnapshot` has no `externalID`. `LogStore.insert(snapshot:place:)` always writes `externalID: nil`.

After export → wipe → import:

- HealthKit **workouts** re-import as duplicates (`hasEvent(withExternalID:)` never matches).
- Google Fit **steps** and **exercise** do the same (`gfit-steps-…` / `gfit-exercise-…`).
- HealthKit sleep/steps happen to replace by day key, so they look fine and hide the hole.

The backup path is the one flow the comments say cannot be allowed to fail silently. Provenance is part of that contract.

**Fix:** put `externalID` on `EventSnapshot` (optional, so old files still decode), round-trip it in `snapshot` / `insert`, and add a test that a HealthKit workout is not duplicated after restore + re-import.

### P0 — Google sign-in session is not retained

`ASWebAuthenticationSession` must be kept alive for the life of the sheet. `GoogleHealthService.presentAuthSession` creates it as a local inside the continuation closure, calls `start()`, and returns. The session can deallocate immediately; the user sees a cancelled sign-in.

```317:328:WellPing/Health/GoogleHealthService.swift
    private func presentAuthSession(url: URL) async -> URL? {
        await withCheckedContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: Endpoint.redirectScheme
            ) { url, _ in
                continuation.resume(returning: url)
            }
            session.prefersEphemeralWebBrowserSession = true
            session.presentationContextProvider = AuthAnchorProvider.shared
            session.start()
        }
    }
```

**Fix:** store the session on `GoogleHealthService` until the callback fires.

---

### P1 — Google Fit imports never update

`importRecent` skips a day once `gfit-steps-{dayKey}` exists. A first sync of a partial day (or a 1,000-step glitch) is sticky forever. HealthKit steps, by contrast, replace.

**Fix:** upsert by `externalID` (replace amount) instead of insert-or-skip.

### P1 — Food location is inferred, takeout is dead, “unknown” is gone

`FoodPersistence.write` ignores `MealDraft.location`:

```swift
let location: LocationMode = trimmed.isEmpty ? .home : .out
```

Consequences:

- `LocationMode.takeout` is never written from the check-in. `testTakeoutCountsAsRestaurantFood` still passes because it asserts `ateOutOrTakeout`, which counts `.out` as well.
- A blank restaurant field becomes **home**, not unknown. `MealDraft`’s own comment, `DESIGN.md` §4.5, and `EventSnapshot.hasKnownLocation` all say the opposite: unknown must not be bucketed as home, because that hides the restaurant effect.
- Takeaway eaten at home with no restaurant name is stored as home-cooked.

The food card copy (“naming a restaurant means you ate out”) is a defensible UX shortcut. The analysis comments still describe a three-state model the write path no longer implements. Pick one and make draft, persistence, tests, and `DESIGN.md` agree.

### P1 — Sleep quality is not captured

`LogEvent.intensity` is documented as sleep quality. `plan.md` marks “Sleep quality `IntensityScaleRow` on `SleepCard`” as done. `SleepPersistence` does not read or write intensity. `SleepCard` has bed/wake only. `IntensityScaleRow` is unused. `DayFeatures` has no `sleepQuality`.

Morning check-in is therefore times only. Any hypothesis about quality is impossible with the current store.

### P1 — Symptom severity is hardcoded to 1

Check-in symptoms store `intensity: 1`. `SymptomContributor` still treats intensity as severity and sums it into `symptomLoad`. Quick-log uses a default of 3. Two entry paths, two fake severities, and the check-in never asks.

Either collect a 1–5 (as the design says) or stop pretending the number is severity.

### P1 — Registered hypotheses do not match the docs or the machinery

`Hypothesis.all` currently tests:

1. Sleep hours → fatigue
2. Sleep-debt EWMA → fatigue
3. Morning caffeine → early fatigue
4. Recent caffeine → fatigue
5. Sunshine → mood
6. Screen time → evening mood

`lagged`, `laggedPartial`, and `split` exist on `Hypothesis.Shape` and are unused. There is no eating-out → next-day fatigue (the original allergen question), no caffeine-to-sleep gap, no iron adherence, no jet lag, no steps → mood. `plan.md` and Insights copy still talk as if those questions are live.

`RestaurantSuspicionEngine` is a coeliac-style stomachache lookback, which is a different product from “fatigue after restaurants, controlling for sleep”. Fine if that is the real question now — but then `DESIGN.md` §8.4–8.9 is stale, and the unused `laggedPartial` path is dead weight.

### P1 — Completeness always uses evening core cards

`DayFeatures.completeness` calls `CheckInDraft.coreKinds(for: .evening)`. Morning-only days look incomplete. Adding a new evening core signal will drop every historical score — the exact problem the comments say they avoided for *optional* cards.

This also couples `Analysis/` to `CheckInDraft` → `SignalRegistry` → SwiftUI, which breaks the “analysis imports neither SwiftUI nor SwiftData” rule.

**Fix:** store the core-kind list (or a snapshot of answered weights) in a pure type inside `Analysis/`, or compute completeness only from `answered` with an explicit kind set passed in.

### P1 — Dark palette is implemented and never used

`WPPalette.dark` exists. `RootView` forces `.wpPalette(.light)`. `DESIGN.md` §6.4 says dark is driven by time of day because the app is used in bed. Tank already knows `TimeOfDay` and `onDark` for the sky; the chrome stays light.

### P1 — Notification permission on first launch

`WellPingApp` requests notification authorization in `.task` if status is `.notDetermined`. `DESIGN.md` §6.1 G: onboarding explains *then* prompts; never a cold system dialog. The code even comments that the explainer is “still owed”.

---

### P2 — Smaller correctness nits

| Issue | Where | Why it matters |
|---|---|---|
| Adherence window is 14 *logged rows*, not 14 calendar days | `DerivedFeatures.applyAdherenceWindows` | A sparse log reports “14-day” iron adherence over a much longer span. |
| Fatigue day-part bounds are fixed 6–12 / 12–17 / … | `FatigueContributor.partBounds` | Independent of `dayStartHour`. An 8am riser’s “morning” disagree with the chip grid. |
| `FeatureBuilder` parses day keys with `DayKey.date(from:)` (device zone) | `FeatureBuilder.build` | `dayOfWeek` / `isWeekend` can be wrong for a day lived in another zone. |
| `DayPart.representativeDate` uses `addingTimeInterval` from midnight | `DayKey.swift` | DST spring-forward can put “9am” on the wrong side of the skipped hour. `DayKey.date(from:hour:minute:zone:)` already exists to avoid this. |
| Weather rows are `source: .healthKit` | `LogStore.storeWeather` | Provenance is a lie. Same for Google Fit. `EventSource` needs more cases (`imported`, `weather`, `googleFit`) or a generic `.automatic`. |
| Google Fit exercise is “non-sedentary minutes”, not workouts | `GoogleHealthService.fetchExerciseMinutes` | Will double-count with HealthKit workouts on the same day; `ExerciseContributor` *sums*. |
| `LogStore.save` uses `assertionFailure` | `LogStore.save` | In a Release build a failed save is silent. The comment says that is unacceptable. |
| Fetch failures return `[]` | `LogStore.events`, `allEvents`, … | A broken store looks like “you logged nothing”. |
| `EventDetails.encode` / `decode` use `try?` | `LogEvent.swift` | A travel or weather payload that fails to encode is stored as `nil` with no signal. |
| `ASWebAuthenticationSession` uses ephemeral session | `GoogleHealthService` | Fine for privacy; combined with the retention bug, sign-in is fragile. |
| Weather `CLLocationManager` continuations | `WeatherService` | Not isolated; overlapping `requestLocation` calls share an unsynchronized array. Unlikely on the main actor, unsafe if import moves off it. |
| `InsightsView` rebuilds features from every event in `body` | `InsightsView` | `@Query` of the full log + `FeatureBuilder.build` on every render. Fine at tens of days; will hitch at a year. |
| Screen Time report extension cannot feed the log | `ScreenTimeReport/` + comments | Known Apple limitation. The host card is manual; do not later “wire up” the extension as if it could write. |

---

## Style and architecture

### The house style is strong — keep it

- Types are small and named for the rule they enforce (`AnswerState`, `CommitContext`, `TravelDayContext`, `Paired`).
- Registries (`SignalRegistry`, `SignalPersistenceTable`, `Hypothesis.all`, `TrendEngine.definitions`) beat parallel `switch`es.
- Comments record decisions and failure modes. That is the right density for a one-person health log you will reopen in six months.
- No third-party packages in the app target. Networking is two opt-in clients with the privacy trade-off written down.

Do not “clean up” the long comments. They are the design doc that actually matches the code — more than `DESIGN.md` in a few places.

### Where style has slipped

**Singletons vs environment.** `WellPingApp` injects `AppSettings` with `.environment(settings)`. Almost every view then does `private let settings = AppSettings.shared` (or `@State private var settings = AppSettings.shared`). `FoodPersistence.load` and `CheckInDraft.init` hit the singleton directly, so tests that pass an isolated `AppSettings` can still see New York / production defaults on load. Prefer `@Environment(AppSettings.self)` in views and thread `settings` into persistence load.

**File boundaries.** `SleepCard` lives at the bottom of `FoodCard.swift`. `SupplementType` lives in `CheckInCommitter.swift`. `CaffeineDrink` lives in `MealSlot.swift` next to an unused `MealSlot` enum (food is clock times now). `LogStore`’s SwiftUI `EnvironmentKey` is in the persistence file. Split when a type has its own tests or its own UI.

**Dead types.** `MealSlot` is unused. `Hypothesis.Shape.lagged` / `.laggedPartial` / `.split` have no entries. `EventTimePlacement` for fatigue is `.dayPart` even though fatigue is stored as real spans — day detail will park tiredness in “facts” instead of on the timeline.

**Registry inconsistency.** Screen time uses the steps accent (`\.steps`) and the generic question sprite. Travel and weather also use `Sprites.question`. The “color is never the sole channel; each kind owns a sprite” rule is only half-applied for newer signals.

**Typography.** `WPFont` still falls back to system monospaced; Press Start 2P is described but not bundled. Body text is forced monospaced for a retro look, which fights Dynamic Type more than the comments admit. Fine for a personal 8-bit toy; hostile if anyone else has to read it in bed.

**`@State` on a singleton.** `SettingsView`’s `@State private var settings = AppSettings.shared` works because `AppSettings` is a class, but it is the wrong ownership model. `@Bindable` / `@Environment(AppSettings.self)` is the Observation-native version.

**Two `ModelContext`s.** The SwiftUI `.modelContainer` context (`@Query`) and `LogStore`’s `ModelContext(container)` are different contexts on the same store. Saves make this mostly work. It is still why a view that reads through `LogStore.events(on:)` (exercise card’s imported workouts) can disagree with `@Query` for a frame, and why notification / App Intent paths must not share that context across threads.

**Google client ID in source.** An empty `static let clientID = ""` with a paste-here comment is honest for a sideloaded personal app. Do not ship a real client ID in the repo if this ever leaves the phone.

**Onboarding / DevTools.** Design still lists onboarding and a debug gallery. There is a seeder and launch arguments (`-wipeOnLaunch`, `-seedOnLaunch`). There is no first-run explainer. That matches the notification-prompt issue above.

### Style that should not change

- `EventKind` as a `RawRepresentable` struct, not an enum with `.unknown`.
- Frozen `dayKey` at write time. Never recompute stored keys from a new zone timeline.
- `blankMeansNone` only on finalize, never on autosave / close.
- Manual always wins over import, once the steps path is fixed to actually honor that.
- Engines that return nothing below `minimumSample`.

---

## Tests

Coverage of the *dangerous* pure logic is good: `DayKey`, zone timeline, caffeine–sleep off-by-one, span-at-midnight round-trip, export idempotence, place merge, stats against R/SciPy values, seeder determinism.

Gaps that match the bugs above:

- No test that HealthKit steps leave Google / manual rows alone.
- No test that `externalID` survives export/import.
- No test that `MealDraft.location == .takeout` is stored as takeout (the existing test would not fail).
- No test that `Hypothesis.all` includes the questions `plan.md` claims.
- `CheckInCommitter` tests go through the real store (good) but several drafts call `commit` with `finalizing` defaulting to `true`, so they also exercise blank→none. That is easy to misread when adding a new card.

The analysis tests are the ones that will save you months from now. Keep adding regression tests in that voice (“the off-by-one this guards against is invisible in a single row”).

---

## Docs vs code

| Document | Drift |
|---|---|
| `DESIGN.md` | Still describes meal slots, sleep quality, takeout chips, onboarding, dark-by-time-of-day, five pre-registered hypotheses including restaurants→fatigue, and `CaffeineTable.swift`. The app has clock-time meals, no sleep quality, inferred home/out, light-only chrome, and a different hypothesis list. |
| `plan.md` | Marks sleep quality and several hypotheses as done; code does not. |
| Inline comments | Generally the source of truth. Prefer updating `DESIGN.md` from the comments rather than the other way around. |

For a personal app this is not a process failure. It *is* how the next session will implement the wrong food model or the wrong insight.

---

## Suggested order of work

1. Stop HealthKit steps from `clear`ing the whole kind; preserve manual; hop Health/Fit/weather writes onto the main actor (or a `ModelActor`).
2. Round-trip `externalID` through snapshot / export / import; add a duplicate-import test.
3. Retain `ASWebAuthenticationSession`; upsert Google Fit days instead of skip-forever.
4. Decide food location (three-state vs name-implies-out) and sleep quality (ship the row or delete the docs). Align `Hypothesis.all` with what Insights claims to answer.
5. Inject `AppSettings` instead of `.shared` in persistence load; move `SleepCard` out of `FoodCard.swift`; give analysis its own completeness kind list.

None of that requires a rewrite. The architecture is already the one you would choose after the rewrite.
