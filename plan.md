# Well Ping — Improvement Plan

*Companion to `docs/DESIGN.md`. That document describes the product; this one
tracks twelve concrete changes, the refactors they justify, and what is still
open.*

---

## Architecture we are building on

WellPing is a native SwiftUI + SwiftData iOS app. The important seams:

```
UI (Features/)
  → CheckInDraft + DraftAutosaver
  → CheckInCommitter → SignalPersistence → LogStore → LogEvent
  → @Query for reads

Analysis/ (pure; no SwiftData / SwiftUI)
  EventSnapshot → FeatureBuilder → DayFeatures
  → TrendEngine / HypothesisEngine / Stats
```

**Adding a signal should mean three edits:** `EventKind` + one
`SignalPersistence` + one `SignalUI` entry + one `FeatureContributor`. Anything
that forces a sixth switch is a smell — prefer extending those tables over
special-casing one more call site.

Signals already in that shape: mood, fatigue, caffeine, food, supplements,
symptoms, exercise, nap, sleep, screen time, travel, steps, weather.

---

## The twelve requests

| # | Request | Approach | Status |
|---|---|---|---|
| 1 | Read screen time | **Blocked by Apple.** Manual card + `ScreenTimeSource` seam. | Done |
| 2 | Flights, time zones, jet lag | Zone-aware `DayKey`, `ZoneTimeline`, `.travel` events, circadian decay. | Done |
| 3 | Fill Insights with hypotheses + charts | `Stats` + `HypothesisEngine` + `TrendEngine` + `InsightsView`. | Done |
| 4 | Save partial data as entered | `DraftAutosaver` digests → per-kind commit; evening prefill free. | Done |
| 5 | Real step count + manual exercise | HealthKit/Google steps; `ExerciseCard` for gym/run + manual steps. | Done |
| 6 | Hide optional cards behind pinned "+" | `SignalUI.placement` + `safeAreaInset` add bar. | Done |
| 7 | "No symptoms" looks/acts like a button; blank = none | `NoneButton` + `blankMeansNone` finalize rule. | Done |
| 8 | Nap uses the drag UI | `napSpans: [HourSpan]` + `SpanEditor`. | Done |
| 9 | Drag UI: zoom, manual edit, gridlines | `SpanEditor` (1×/2×/4×, edge handles, ±15 / picker). | Done |
| 10 | Morning notification text is a lie | Conditional body based on Health connection. | Done |
| 11 | History: back, sleep hours, timeline vs facts | `DayDetailView` rewrite. | Done |
| 12 | Weather + "happier when sunny" | Open-Meteo + CoreLocation; sunshine hypotheses. | Done |

---

## 1. Screen time — what is and is not possible

**You cannot read Screen Time data from an iOS app.** `DeviceActivityReport` can
only *render* usage inside a sandboxed extension whose every output channel is
silently blocked. Apple has confirmed this is intentional.

So screen time is **manual**:

- `EventKind.screenTime`, `amount` = minutes
- Quick chips + hours/minutes stepper (`ScreenTimeCard`)
- `ScreenTimeSource.manual` only — a second conformer is the future seam
- Placement: **core** evening (a signal behind "+" will not get logged)

---

## 2. Time zones — the largest refactor (done)

Flights are `LogEvent`s (`EventKind.travel`) with `detailsJSON: TravelDetails`.
`ZoneTimeline` answers "which zone was I in at *t*" and models jet lag as a
signed body-clock offset that decays (1.0 h/day east, 1.5 west). Zone switches
at **arrival**, so travel time stays part of the departure day.

`AppSettings` owns `homeZone` / `zoneTimeline` / `todayKey`. Stored `dayKey`s are
never recomputed — that is the data-safety rule.

---

## 3. Signal registry as the composition source of truth (done)

`SignalUI` carries `symbol`, `placement` (core / optional / automatic), and
`blankMeansNone`. `SignalPersistence` mirrors `FeatureContributor` on the write
side. Adding weather, travel, and screen time without this would have meant six
parallel switches per signal.

---

## 4. Autosave (done)

`DraftAutosaver` uses `withObservationTracking`, diffs per-signal digests, and
commits only changed kinds (~400 ms debounce). Finalize still runs
blank→none. Mood stays additive and is not preloaded.

---

## 5. Nothing-to-report (done)

`NoneButton` is a real control (tint, press, haptic). On finalize, visible
`blankMeansNone` cards become `explicitlyNone`; never-shown optionals stay
`skipped`.

---

## 6. SpanEditor (done)

Replaces `MultiSpanTimeline`: hourly gridlines, 1×/2×/4× zoom, 15-min snap,
edge handles, numeric ±15 / `.hourAndMinute` picker. Fatigue, caffeine, and nap
all bind `[HourSpan]`.

---

## 7. History (done)

Custom back control (system back sits under the floating `TopTabBar`). Day
detail is **summary** (incl. hours slept) + **timeline** (real-time events only)
+ **facts** (day-part / daily signals).

---

## 8. Insights (done, with follow-ups below)

Trends (sleep, mood, fatigue, steps, caffeine, screen, sunshine) + scored
hypotheses + "not yet" coverage. Engines are pure over `[DayFeatures]`.

Registered questions include sleep↔fatigue, caffeine timing/dose/gap, sunshine
↔mood, steps↔mood, screen↔sleep/mood, jet lag↔fatigue, eating out→next-day
fatigue.

---

## 9. Weather (done)

Open-Meteo (no key), coarse when-in-use location, one `.weather` event/day,
`sunshineFraction` as the comparable predictor, 92-day backfill on first enable,
off by default in Settings.

---

## Follow-up pass (Phase R)

Gaps closed after the main implementation:

| Step | Work | Status |
|---|---|---|
| R1 | Sleep quality `IntensityScaleRow` on `SleepCard` | Done |
| R2 | `StepsPersistence` + manual entry on `ExerciseCard` | Done |
| R3 | `Stats.partialCorrelate` + `laggedPartial` eating-out hypothesis | Done |
| R4 | Fatigue trend axis uses hours, not 1–5 | Done |
| R5 | `DESIGN.md` sync (network, Insights, travel, new signals) | Done |
| R6 | Sleep quality on day-detail summary | Done |

### Still optional later

- Hypothesis for sleep quality ↔ next-day fatigue once quality has *n*
- Stratified tercile compare as an alternative presentation to partial *r*
- Seeder: plant sunshine→mood and caffeine-gap effects for demos

Do not invent parallel write paths — extend `SignalPersistence` / `Stats` /
`Hypothesis` shapes.

---

## Risks (still relevant)

- **Zone-aware `DayKey`** can corrupt history if stored keys are recomputed.
  Never recompute; default `zone:` to `.current` when no flights exist.
- **Autosave write volume** — debounced, changed-kinds only.
- **Weather / location** — opt-in; failure = missing features, never a blocked check-in.
- **Engines find noise** — pre-registered hypotheses, minimum *n*, bootstrap CIs,
  no ranking by significance.
- **Partial correlation with n ≈ 30** is fragile; prefer stratification and
  refuse to report when a stratum is empty.
