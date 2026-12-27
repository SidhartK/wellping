# Well Ping — Design Doc & Implementation Plan

*A cutesy 8-bit aquarium for your health data. Lives entirely on your phone.*

> **v3 — build-ready.** Changes from v2: **fatigue is now the primary outcome variable**
> (you're asymptomatic, so allergen reactions surface as tiredness, not acute symptoms);
> **supplements** added as a tracked signal; **HealthKit** import added for steps, workouts,
> and sleep. Plus review fixes: `EventSnapshot` pure type to keep `Analysis/` clean,
> explicit `.explicitlyNone` vs `.skipped`, recall-matched capture for food and exercise,
> `EventKind` as a struct, and a fully specified `DayWindow`.
>
> **v3.1:** symptom types are now user-defined and ship empty (§4.4a); caffeine table
> populated for lattes and boba with explicit uncertainty handling (§8.6); HealthKit
> confirmed available on free-tier signing (§2.3); Sleep Focus risk retired (§7.1).
>
> **v3.2 — corrections found while building.** Three things the design got wrong:
> 1. **`DataStore` → `LogStore`.** `DataStore` is a SwiftData protocol name (iOS 18
>    custom stores). It resolves inside the module but breaks any `@testable import`.
> 2. **HealthKit authorization is opt-in, not automatic.**
>    `HKHealthStore.requestAuthorization` raises an Objective-C `NSException` —
>    uncatchable from Swift — when the entitlement is missing from the signed build.
>    Called on launch, that is an unrecoverable crash loop, and free-team signing
>    makes a missing entitlement a live possibility. It is now behind an explicit
>    "Connect Apple Health" tap and wrapped in an ObjC exception guard.
> 3. **Mood needs a scoped clear.** Mood is the one signal logged twice a day, so
>    the commit path's blanket "clear the kind, then rewrite" deleted the evening
>    rating whenever the morning check-in was submitted. Caught by a unit test.

---

## 1. Goals

Capture daily health signals with near-zero friction, so the data is complete enough to analyze later.

| Signal | Source | When | Shape |
|---|---|---|---|
| Mood | manual | evening + morning | 1–5 |
| **Fatigue** | manual | evening | 4 day-parts × 1–5 |
| Caffeine | manual | evening | hourly + source/size → mg |
| Food | manual | evening | meal slot + what + **home / out / takeout + `Place`** |
| **Supplements** | manual | evening | iron ✓/✗, vitamin D ✓/✗ |
| Symptoms | manual | evening + morning | **user-defined types**, empty by default (§4.4a) |
| Exercise | **HealthKit** / Google Fit + manual | evening (optional card) | duration + type + effort |
| Steps | **HealthKit** / Google Fit + manual fallback | automatic (surfaced on exercise card) | daily total |
| Sleep | **HealthKit** + manual | morning | bed/wake + quality |
| Screen time | **manual only** (Apple blocks programmatic read) | evening | minutes |
| Travel | manual flights | optional | zones + duration → jet lag |
| Weather | Open-Meteo (opt-in) | automatic | condition + sunshine fraction |

### 1.1 Fatigue is the outcome, not just a predictor

You're **asymptomatic** for your allergens — reactions show up as **fatigue**, not as acute symptoms. This inverts a v2 decision (v2 added symptom logging specifically to give the restaurant question an outcome variable, assuming acute reactions).

Consequences that shape the whole design:

- **Fatigue is promoted** from a casually-logged predictor to a primary outcome, alongside mood. It gets the most careful capture design of any signal.
- **Fatigue is heavily confounded.** Sleep, caffeine, exercise, and iron/vitamin D status all move it. A naive "restaurants → fatigue" correlation would mostly rediscover that you slept badly. **Every fatigue-outcome engine must control for sleep, caffeine, and supplement adherence** (§7.4). This is now a stated requirement of the analysis layer, not a footnote.
- **Symptoms stay, but start empty.** You don't currently have low-grade symptoms to report, and inventing a fixed list would just add a card you always answer "none" to. So the symptom list is **user-defined and initially empty** (§4.4a) — the card stays out of the way until you think of something worth tracking, then it costs one tap to add. Catching nothing here is an acceptable outcome; not being *able* to log something you notice in month three is not.

### 1.2 Design priorities
1. **Pretty**, and pleasant to open at 11pm.
2. **Modular and legible.** You will extend this. Boring beats clever.
3. **Low friction.** Everything skippable; backfill is first-class.
4. Efficiency and exotic edge cases last.

**Non-goals:** multi-user, cloud sync, Apple Watch app, App Store distribution.

---

## 2. Privacy, distribution, backup

### 2.1 Local storage does not require the App Store

The original premise was inverted. iOS app data lives in a per-app sandbox; nothing leaves the phone unless code sends it. Well Ping has **no analytics server and no crash reporter**. The App Store is about distributing to *other people*.

Two **opt-in** network paths exist and are off until the user enables them in Settings: **Open-Meteo** for daily weather (no API key), and **Google Fit OAuth** for Fitbit-sourced steps/exercise. Neither sends check-in answers off-device. Everything else stays local.

Installing on your own phone = **sideloading**: Xcode signs with your Apple ID and installs over USB/Wi-Fi.

### 2.2 Fitbit: via Apple Health, not the Fitbit API

The Fitbit Web API is a **cloud service** — OAuth, tokens, your data on Fitbit's servers. That breaks the local-only constraint outright.

The supported path is **Fitbit app → Apple Health → Well Ping**. The Fitbit iOS app writes steps, workouts, and sleep to Apple Health; Well Ping reads from Health on-device under an explicit permission grant. Nothing traverses a network we control.

Well Ping requests **read-only** HealthKit access and never writes. (`INSTALL.md` covers enabling the Fitbit→Health sync toggle inside the Fitbit app, which is off by default.)

### 2.3 Free vs. paid signing — not purely cosmetic

| | Free Apple ID | Paid ($99/yr) |
|---|---|---|
| Re-sign cadence | **every 7 days** | 12 months |
| Sideloaded apps/device | 3 | unlimited |
| Time Sensitive notifications | likely unavailable | available |
| **HealthKit** | **available** ✅ | available |

**HealthKit is confirmed available on the free tier.** Apple's [supported-capabilities matrix](https://developer.apple.com/support/app-capabilities/) lists HealthKit as ✓ for "Apple Developer" (free Apple Account), alongside ADP and ADEP. Developer-forum threads suggesting otherwise describe *configuration* friction, not a membership restriction — HealthKit requires an **explicit App ID** (not wildcard), which free personal teams can create, subject to the 10-App-ID-per-7-days limit. If automatic signing misbehaves, the fix is an explicit bundle ID and possibly manual signing, not $99.

So the only genuinely behavioral gap on the free tier is Time Sensitive notifications — and per §7.1 that no longer matters either.

Data survives over-the-top reinstalls with the same bundle ID; it does **not** survive deleting the app, and a free cert can be invalidated by other Xcode activity. Hence §2.4 is mandatory.

### 2.4 Backup: export **and** import

An export with no reader isn't a backup. Both ship together:

- **`Exporter`** — full JSON dump of `EventSnapshot` + `Place` records to the share sheet.
- **`Importer`** — merges by event `id` (idempotent; requires `@Attribute(.unique) var id: UUID`, which SwiftData does not enforce on a plain `UUID`).

**Place resolution on import** (otherwise a merge-import silently duplicates every restaurant): resolve by place `id` → then by unique `name` → only then create. `Place.name` is `@Attribute(.unique)`, so a rename-into-collision throws; that error routes the user to the merge-duplicates flow in Settings.

JSON is the only supported extraction path. (v1 claimed Python could read the SwiftData SQLite directly — misleading: Core Data format, `Z_`-prefixed tables, mangled names, and it needs Xcode's Download Container to extract.)

Device backups also cover the store *if* iCloud Backup is on and Well Ping isn't excluded in Settings → iCloud → Manage Storage → Backups. `INSTALL.md` includes a verification step.

---

## 3. Technology

| Choice | Why |
|---|---|
| **SwiftUI** | Least code per screen; `Canvas` makes the pixel theme easy |
| **SwiftData** (iOS 17+) | Native persistence, `@Query` drives views |
| **HealthKit** | On-device, permission-gated; the Fitbit bridge (§2.2) |
| **UserNotifications** | Local scheduling, no server |
| **No third-party packages** | Except one pixel font TTF (§5.6) |

Sprites are drawn in code as integer grids rendered through `Canvas`.

---

## 4. Data model

### 4.1 One event log

```swift
@Model
final class LogEvent {
    @Attribute(.unique) var id: UUID
    var kindRaw: String
    var startAt: Date
    var endAt: Date?
    var intensity: Int?          // 1...5 — mood, fatigue, effort, quality, severity
    var label: String?           // "cold brew", "pad thai", "running", "gi", "iron"
    var amount: Double?          // unit owned by the signal — see §4.7
    var place: Place?            // relationship, not free text
    var placeNameSnapshot: String?
    var locationModeRaw: String? // home | out | takeout  (food only, §4.5)
    var dayPartRaw: String?      // fatigue/symptom onset
    var sourceRaw: String        // manual | healthKit
    var externalID: String?      // HKSample UUID — dedupes re-imports
    var tagsRaw: String
    var note: String?
    var createdAt: Date          // differs from startAt on backfill
    var dayKey: String           // §4.6
}
```

**Why one model instead of nine?** Adding a signal = one `EventKind` + one `Signals/` file + one `Analysis/Contributors/` file. Calendar and stats both want "all events on day D" — one query. Correlation analysis wants a flat event stream; nine tables would need nine joins to rebuild it.

### 4.2 `EventSnapshot` — the pure boundary type

`LogEvent` is a `@Model`, so anything touching it imports SwiftData. §8.3 requires `Analysis/` to import neither SwiftData nor SwiftUI — so analysis and export operate on a plain value type instead:

```swift
struct EventSnapshot: Codable, Hashable, Identifiable {
    let id: UUID
    let kind: EventKind
    let startAt: Date, endAt: Date?
    let intensity: Int?
    let label: String?
    let amount: Double?
    let placeID: UUID?, placeName: String?, placeCategory: String?
    let locationMode: LocationMode?
    let dayPart: DayPart?
    let source: EventSource
    let tags: [String]
    let note: String?
    let dayKey: String
}
```

This is also exactly what `Exporter`/`Importer` serialize, so the JSON schema comes free and stays in sync with analysis by construction.

*(v2 had `contributeFeatures: ([LogEvent], inout DayFeatures) -> Void` in the descriptor, which forced `Analysis/` to import SwiftData and quietly falsified the layering rule two sections below it. `EventSnapshot` is the fix.)*

### 4.3 `EventKind` is a struct, not an enum

```swift
struct EventKind: RawRepresentable, Hashable, Codable {
    let rawValue: String
    static let mood        = EventKind(rawValue: "mood")
    static let fatigue     = EventKind(rawValue: "fatigue")
    static let caffeine    = EventKind(rawValue: "caffeine")
    static let food        = EventKind(rawValue: "food")
    static let supplement  = EventKind(rawValue: "supplement")
    static let symptom     = EventKind(rawValue: "symptom")
    static let exercise    = EventKind(rawValue: "exercise")
    static let steps       = EventKind(rawValue: "steps")
    static let sleep       = EventKind(rawValue: "sleep")
    static let allKnown: [EventKind] = [.mood, .fatigue, .caffeine, .food,
                                        .supplement, .symptom, .exercise, .steps, .sleep]
}
```

An enum with an `.unknown(String)` case can't be `CaseIterable` and is awkward as a dictionary key. This shape gets unknown-value tolerance, `Hashable`, `Codable`, and dictionary lookup for free, and `allKnown` replaces `CaseIterable`.

**A kind with no registry entry renders via a fallback descriptor** — grey accent, generic sprite, plain timeline row. Never a crash, never a blank.

### 4.4 Supplements

```swift
enum SupplementType: String { case iron, vitaminD }   // label on the event
```


One card, two toggles. Deliberately binary — dose doesn't vary day to day, and asking for mg would cost taps for no variance.

**Analytically these are not same-day effects.** Iron and vitamin D correct deficiency over *weeks*; whether you took iron this morning says little about today's fatigue. So the feature that matters is **rolling adherence** (`ironAdherence14d`, `vitaminDAdherence14d`), not the daily boolean — see §7.3. The daily boolean is what gets stored; the window is derived.

### 4.4a Symptom types are user-defined and start empty

You're asymptomatic and don't currently have low-grade symptoms to report. A hardcoded enum would therefore be a card you answer "none" to every night forever — pure friction. But the list has to be *extensible*, because the thing you notice in month three is exactly the thing worth catching.

So symptom types are **data, not code**:

```swift
@Model final class SymptomType {
    @Attribute(.unique) var id: UUID
    var name: String          // "brain fog", "GI", whatever you actually notice
    var isArchived: Bool      // stop offering it without orphaning past events
    var createdAt: Date
}
```

**Ships with zero types defined.** The symptom card renders as a single *"+ track a new symptom"* affordance until you add one; after that it shows your types as chips. Adding one takes a name and nothing else.

`isArchived` rather than delete: a type you stop tracking must not orphan the events already logged against it.

**Analysis keys symptoms by `String` name, not by the model** — `Analysis/` can't import SwiftData (§9.2), so `symptomsByType: [String: [DayPart: Double]]`.

The cost of starting empty is that the symptom column is null for the first stretch of data. That's fine: `AnswerState.explicitlyNone` vs `.skipped` (§6.2) already distinguishes "nothing to report" from "didn't ask," so the gap is legible to the analysis layer rather than silently zero.

### 4.5 Food location is three-state

```swift
enum LocationMode: String { case home, out, takeout }
```

Takeout is restaurant food eaten at home and carries the same cross-contamination risk, so a home/restaurant binary can't express it. `out` and `takeout` both attach a `Place`.

**`place == nil` means *unknown*, never home.** Unknown-location meals are **excluded** from the restaurant ladder rather than defaulted — silently bucketing unknown as home would bias rung 1 in exactly the direction that hides the effect being looked for.

```swift
@Model final class Place {
    @Attribute(.unique) var name: String
    var category: String?      // "thai", "cafe" — rung 2 of the ladder (§7.5)
    var lastVisited: Date?
    // visitCount is DERIVED — a stored count goes stale on delete
}
```

*(v2 kept both a free-text `place` string and a `Place` model, which gave string drift plus a redundant model. `Place.suspicionScore` was removed: analysis can't write to a `@Model`. Engines emit `Insight`s; `LogStore` caches scores if needed.)*

### 4.6 `DayKey` and `DayPart` — defined once

```swift
enum DayKey {
    /// The ONLY place a dayKey is ever produced.
    static func of(_ date: Date, dayStartHour: Int) -> String
    // subtract dayStartHour, then format with a fixed en_US_POSIX + Gregorian
    // formatter as "yyyy-MM-dd"
}

enum DayPart: String, CaseIterable, Codable {
    case morning, afternoon, evening, night
    /// Boundaries derive from dayStartHour so a 6am riser's "morning"
    /// and the chip grid never disagree.
    static func of(_ date: Date, dayStartHour: Int) -> DayPart
}
```

**Written rules:**
- A **sleep** event carries the dayKey of the **wake** day. `DayFeatures(D).sleepHours` = *the night that ended on D*.
- `dayKey` is **frozen at write time**, never recomputed. Zone at write time comes from `ZoneTimeline` (home zone + `.travel` flights); the zone switches at **arrival**, so flight time stays on the departure day. Jet lag is modeled as a decaying body-clock offset — see `plan.md` §2.
- Any flow entered after midnight shows a visible **"logging Wed Jul 22"** label whenever logical day ≠ calendar day.

### 4.7 `amount` units are owned by the signal

`amount: Double?` is deliberately untyped and kind-dependent (a mild EAV smell, acceptable at this scale). The unit is documented in exactly one place — the signal's descriptor:

| Kind | `amount` |
|---|---|
| caffeine | mg (estimated, §7.6) |
| exercise | minutes |
| steps | step count |
| sleep | — (use `startAt`/`endAt`) |

Exercise stores **minutes in `amount`** and derives `endAt`; there is one source of truth.

### 4.8 Settings and schema

`AppSettings` is a plain struct over `@AppStorage` (`eveningHour`, `morningHour`, enables, `dayStartHour`, `healthKitEnabled`). A single-row SwiftData model would buy a fetch-or-create dance on every launch for nothing — and `Settings` shadows SwiftUI's `Settings` scene.

`SchemaV1` + `MigrationPlan` are wired into the `ModelContainer` in Phase 2, **not later**. SwiftData's lightweight migration handles *additive optional* properties only — not a new non-optional without a default, not a rename, not a changed relationship. **Rule: every new property is optional or has a default.**

---

## 5. HealthKit integration

### 5.1 What is read

Read-only, never written:

| HK type | Becomes | Use |
|---|---|---|
| `stepCount` | `.steps` event, daily total | predictor |
| `workoutType` | `.exercise` events | pre-fills exercise card |
| `sleepAnalysis` | `.sleep` event | pre-fills morning card |
| `activeEnergyBurned` | on the `.steps` event's `amount` sibling | optional predictor |

### 5.2 Import rules

- **Dedupe by `externalID`** (the `HKSample` UUID). Re-importing is idempotent.
- **Manual always wins.** If you hand-edit an imported event, `source` flips to `.manual` and later imports skip it. Never overwrite a human answer with a machine one.
- Import runs on foreground and immediately before opening a check-in, so cards are pre-filled by the time you see them.
- If HealthKit is unavailable or denied, every affected card **degrades to full manual entry**. No card exists only in the HealthKit path.

### 5.3 The friction payoff

This is the biggest usability win in v3:

- **Exercise card** becomes confirmation, not entry: *"Health says 8,412 steps and a 32-min run. Right?"* → one tap, plus effort 1–5 (the one thing Health can't know).
- **Morning sleep card** pre-fills bed/wake from Health (Fitbit or Watch), leaving only quality 1–5 — reducing the morning ping to roughly two taps.

---

## 6. Visual design

### 6.1 Screens

**A. Home / Tank** — the aquarium shows **completeness**: what's logged today, what's missing. Mood fill appears only *after* check-in (for 23 hours a day there is no mood to show). Buttons: *Evening Check-In* / *Log Sleep*, plus a backfill nudge that navigates to (C).

**B. Evening check-in** — full-screen cards, one question each, progress as bubbles. Cheapest and most valuable first, so a bailout still leaves usable data:

1. **Mood** — five fish, one tap. *(auto-advances)*
2. **Fatigue** — 4 day-part chips × 1–5.
3. **Supplements** — iron ✓/✗, vitamin D ✓/✗. Two taps.
4. **Symptoms** — *skipped entirely until you define a type* (§4.4a). Once defined: chips, tap to expand severity + onset day-part.
5. **Caffeine** — hourly chips + latte/milk-tea and size chips (§8.6).
6. **Food** — meal-slot chips (§6.3).
7. **Exercise** — HealthKit-prefilled confirmation + effort.
8. **Done** — fish swims past; optional one-line free-text note for the day.

**B2. Morning check-in** — three cards, all writing to the **wake day**:
1. **Sleep** — HealthKit-prefilled bed/wake + quality 1–5.
2. **Mood** — same five fish, tagged morning.
3. **Symptoms** — onset `.night` or `.morning` (delayed food reactions surface here).

**C. Backfill list** — low-`completeness` days, newest first, tapping into the same flow scoped to that day.

**D. Calendar** — month grid, **one channel**: mood as water fill + a ring for "logged at all". Six pip colors in a 44pt cell is mush; per-kind detail lives one tap deeper. Tap → **Day Detail**: 24-hour timeline, events at real times, edit *and* delete (swipe, with undo). Long-press a past day → backfill.

**E. Insights** — live. Trends (sleep, mood, fatigue, steps, caffeine, screen, sunshine) via `TrendEngine`, pre-registered hypotheses via `HypothesisEngine` + `Stats` (effect size, *n*, CI; nothing below `minimumSample`), and a coverage section for questions still short of data. See `plan.md` §8.

**F. Settings** — notification times, day-start hour, HealthKit toggle, export/import, place manager (incl. merge duplicates).

**G. Onboarding** — explains why notifications and HealthKit matter, *then* prompts. Never a cold system prompt.

**H. DevTools** (debug builds) — component gallery, seed N days, fire a notification in 10s, wipe store. You cannot test an 11pm notification by waiting until 11pm.

### 6.2 "Skipped" ≠ "none"

On the caffeine card, Skip means both "I had none" and "I'm too tired to answer." Downstream both give `caffeineDose = 0` — which is exactly the "quietly treating not-asked as zero" failure `completeness` was introduced to prevent, and a single day-level scalar can't distinguish *which* signal was unanswered.

So: **every card gets a kind-specific affirmative-none control** alongside Skip — *"No caffeine today"*, *"No symptoms"*, *"Didn't exercise"*, *"Ate at home"*. One tap, a positive assertion. On most cards this becomes the *fastest* path, which helps the time budget.

```swift
enum AnswerState { case answered, explicitlyNone, skipped }
```

`DayFeatures.answered: [EventKind: AnswerState]`, with the `completeness` scalar derived from it. Engines filter on the signal they care about rather than a whole-day average — a real gain in usable n, since most thin days are thin in only one or two signals.

### 6.3 Resolution matched to recall

The governing rule: **fine resolution only for things you can actually recall.** Applied consistently:

| Signal | Resolution | Why |
|---|---|---|
| Caffeine | **hourly** | discrete, few, memorable |
| Fatigue | **4 day-parts** | reconstructing 17 hourly values at 11pm invents data |
| Symptoms | day-part onset | same |
| Food | **meal slots** (breakfast / lunch / dinner / snack) | how you actually remember meals; 0–48h lag analysis needs no better |
| Exercise | **duration chips** (15/30/45/60/90+) + day-part | a time picker is the slowest widget in the flow, on the least-used card |

*(v2 stated this rule and then didn't apply it to food or exercise — the two cards that needed it most.)*

**Chip intensity uses two channels** — fill depth *plus* a pip row/numeral — because four levels of pastel fill are indistinguishable on a small chip in a dark room. Tap cycles up; **long-press clears to zero**. Every chip carries `accessibilityLabel` (the slot) and `accessibilityValue` (the level).

**Food card is chip-first:** your 12 most-recent foods and 8 most-recent places as chips; keyboard only behind `+ new`. You eat the same things constantly.

**Advance gestures:** single-answer cards (mood) auto-advance with a brief undo affordance; multi-answer cards need explicit Next.

**No streak counter.** A streak rewards logging *something* over logging *honestly*, which directly attacks `completeness`. Show "12 of the last 14 days logged," no penalty framing.

**Empty ≠ bad.** Unlogged renders as a dashed muted outline with no water; mood 1 renders as real, full-color, shallow water. Never confusable.

### 6.4 Palette — light and dark

Primary use is in bed with the lights off, so dark isn't an afterthought.

`WPPalette` is a **struct with two instances** (`.light`, `.dark`) and *instance* properties — not `static let`s on a caseless enum, which is the natural first instinct and won't type-check against the `KeyPath<WPPalette, Color>` in §8.2.

| Token | Light | Dark |
|---|---|---|
| `deepWater` | `#5B7DB1` | `#0E1826` |
| `water` | `#8FBCE6` | `#1B3050` |
| `shallow` | `#C4E3F5` | `#16243A` |
| `foam` | `#EEF7FC` | `#22344F` |
| `ink` | `#3A4A63` | `#E8F0F8` |

Accents, respaced so no two read alike at 8pt:

| Kind | Light | Dark |
|---|---|---|
| mood | `#F5B7C4` | `#C97F92` |
| fatigue | `#C9BEE8` | `#8E82B8` |
| caffeine | `#E8B87A` | `#B8894A` |
| food | `#C9D49B` | `#8E9B66` |
| supplement | `#F0D48A` | `#B89F55` |
| symptom | `#E8A0A0` | `#B87070` |
| exercise | `#A8D8B9` | `#6FA383` |
| steps | `#9FD8D2` | `#5F9A94` |
| sleep | `#A8B8E8` | `#6E7FB8` |

**Accents are decorative-contrast only** — never text on a light surface. Text is always `ink`.

**One exception needing its own rule:** the intensity pip/numeral sits directly *on* an accent fill. Each accent declares a paired foreground (white or `ink`) chosen by luminance and verified ≥4.5:1 — otherwise the element added to *fix* legibility becomes the least legible thing on screen.

**Color is never the sole channel** — each kind also owns a distinct 8×8 sprite.

**Dark is driven by time of day**, not by which flow you're in: an 11:40pm backfill is dark, a 2pm backfill isn't. Note that a palette read from `@Environment(\.colorScheme)` *above* the forcing modifier won't see the override — read it below.

Verify in Phase 1 that `shallow #16243A` vs `foam #22344F` separate adequately in dark; it's a small luminance step and `PixelPanel`'s bevel may be carrying the whole job.

### 6.5 Motion

Rising bubbles (`TimelineView`), a fish on completion, spring on chip taps. **Bubbles pause during check-in** — nothing animates in competition with the thing you're tapping. Both honor `.accessibilityReduceMotion`.

### 6.6 Typography and pixel scaling

There is no pixel font on iOS, so one must be shipped: **Press Start 2P** (SIL OFL, redistributable) — the app's only bundled asset. Restricted to **headers and large numerals**; body text and anything you typed uses the system font with Dynamic Type. Pixel fonts are charming in 8pt doses and hostile in paragraphs.

Sprites scale by **integer factors only**: `pixelUnit = floor(availableWidth / spriteWidth)`. Non-integer scaling on a 3× display gives uneven edges that read as sloppy rather than retro.

### 6.7 Friction budget

Evening check-in under **45 seconds, taps only**, on a typical day. Morning under **10 seconds** given HealthKit pre-fill.

---

## 7. Notifications

Two repeating `UNCalendarNotificationTrigger`s, rescheduled on settings change: **evening 11:00pm** (*"🐠 How was today?"*) and **morning 8:00am** (*"🌊 How'd you sleep?"*). Deep links open the right flow scoped to the right day.

### 7.1 Sleep Focus — downgraded to a non-issue

v2 flagged this as the top risk: 11pm is when Sleep/Wind Down Focus typically activates, Focus suppresses alerts, and piercing it needs a `.timeSensitive` entitlement that a free personal team likely can't get.

**Your Focus doesn't start until midnight**, so the 11:00pm ping lands in the clear and none of that applies.

Two guardrails remain, both cheap:
- The evening hour is user-configurable (§4.8). If you ever move Focus earlier — or move the ping later — the collision comes back.
- `INSTALL.md` notes the fix if it does: add Well Ping to Settings → Focus → Sleep → Allowed Apps. This works regardless of entitlement.

Phase 0.5 still smoke-tests notification delivery, but it's no longer a gate on the design.

### 7.2 Actions

iPhone shows at most **4 actions** expanded (2 compact), so a 1–5 scale doesn't fit: three coarse actions — **bad / ok / good** → 2/3/4.

Use **two `UNNotificationCategory` identifiers** (evening, morning) so the handler knows which mood it's writing rather than inferring from the request id.

These are non-`.foreground` actions handled in `didReceive:withCompletionHandler:`, which background-launches the app — so `LogStore` must be able to build a `ModelContainer` **outside the SwiftUI scene**.

---

## 8. Designing for Phase 2 statistics

### 8.1 `DayFeatures` — the contract between logging and analysis

```swift
struct DayFeatures {
    let date: Date
    let dayOfWeek: Int
    let isWeekend: Bool

    // ---- outcomes ----
    var moodEvening: Double?
    var moodMorning: Double?
    var fatigueByPart: [DayPart: Double]         // PRIMARY outcome (§1.1)
    var fatigueLoad: Double                      // Σ, convenience
    var symptomsByType: [String: [DayPart: Double]]   // keyed by name, §4.4a
    var symptomLoad: Double

    // ---- predictors ----
    var sleepHours: Double?                      // night that ENDED on this date
    var sleepQuality: Double?
    var caffeineDose: Double                     // estimated mg
    var caffeineCount: Int
    var lastCaffeineHourOfDay: Double?           // always available
    var caffeineToSleepGapHours: Double?         // nil when sleep unlogged
    var ironTaken: Bool?
    var vitaminDTaken: Bool?
    var ironAdherence14d: Double?                // derived, §8.3 — the one that matters
    var vitaminDAdherence14d: Double?
    var steps: Double?                           // HealthKit
    var exerciseMinutes: Double
    var exerciseEffort: Double?
    var mealCount: Int
    var mealsByLocation: [LocationMode: Int]
    var places: [PlaceRef]                       // id + name + category
    var suspectFlags: Int

    var answered: [EventKind: AnswerState]
    var completeness: Double                     // derived from `answered`
}
```

Needs a **memberwise init with defaults for every field** so the builder has something to start mutating.

`symptomsByType` is keyed by day-part, not collapsed to a sum: a GI symptom at 7am is evidence about *yesterday's dinner*; the same symptom at 8pm is evidence about *today's lunch*. Collapsing them would make the lag machinery unable to distinguish the two hypotheses it exists to test.

Two mood readings, not one — the morning rating is one extra tap, doubles the resolution of the dependent variable, separates "bad day" from "bad evening," and allows testing sleep → morning mood without a day of confounds between.

### 8.2 `FeatureBuilder` runs in two passes

Per-signal contributors **cannot** compute cross-signal features (`caffeineToSleepGapHours` needs caffeine *and* sleep; `completeness` needs all nine). If the caffeine file reaches into sleep events, the modularity claim dies on the first derived feature. So:

1. **Pass 1 — contributors.** Each writes *only its own fields*. Contributors are **order-independent and must never read a field another wrote.**
2. **Pass 2 — `DerivedFeatures.apply(&f, allEvents:)`.** One place in `Analysis/` computes every cross-signal and cross-day feature, including the supplement adherence windows.

This rule is written down because the silent-ordering-bug version is very hard to debug later.

### 8.3 Supplement adherence is a window, not a day

Iron and vitamin D correct deficiency over weeks. `ironTaken` today barely predicts fatigue today; `ironAdherence14d` — the fraction of the last 14 days taken — plausibly does. Computed in pass 2, since it spans days.

This also means supplements are a **confounder to control for** in the restaurant analysis, not just a predictor of interest: a bad iron fortnight and a bad restaurant week would otherwise be indistinguishable.

### 8.4 The restaurant question, restated for an asymptomatic user

The hypothesis is: *some restaurants serve food cross-contaminated with my allergens, and I experience that as fatigue.*

The engine must therefore compare **fatigue following restaurant meals vs. fatigue following home-cooked meals, holding sleep, caffeine, and supplement adherence fixed.** Without those controls it will mostly rediscover that you sleep badly some weeks.

Given n ≈ tens of days, "holding fixed" means **stratification or a simple partial correlation**, not a many-parameter regression — with this much data, a model with six predictors will fit noise confidently. Concretely: bucket days by sleep tercile, compare restaurant vs. home fatigue within each bucket, and require the direction to hold across buckets before reporting anything.

`suspectFlags` survives as a **covariate**, never as the signal — "I flagged this as suspect" is a hypothesis, not an observation, and regressing it against anything mostly measures your own priors.

### 8.5 The ladder — coarse first

Per-place n stays small for a long time (you visit a given restaurant maybe monthly), so a per-place engine would be silent essentially forever:

1. **Ate out/takeout vs. home-cooked** — usable in ~6 weeks.
2. **By `Place.category`** — months.
3. **By individual place** — gated at n ≥ 5 visits; may never fire, and that's fine.

### 8.6 Caffeine dose, not count

A latte and a green milk tea aren't the same predictor. `caffeineDose` is an mg estimate from source + size, with the table in one editable file (`Analysis/CaffeineTable.swift`).

Your two drinks, with published figures:

| Drink | Size | Est. mg | Basis |
|---|---|---|---|
| Latte | small / 1 shot | **75** | ~63–75 mg per espresso shot; Starbucks uses 75 |
| Latte | medium / 2 shots | **150** | Grande latte = 2 shots = 150 mg |
| Latte | large / 3 shots | **225** | venti *iced* = 3 shots; venti *hot* is still 2 |
| Milk tea (black) | 16 oz | **60** | reported 50–70 mg |
| Milk tea (green/jasmine) | 16 oz | **40** | reported 30–50 mg |
| Milk tea (oolong) | 16 oz | **45** | between black and green |

**These numbers are soft, and the design assumes it.** Boba caffeine varies with steep time and whether the shop brews fresh or uses powdered concentrate — the honest range across all boba is 40–100 mg for a 16 oz cup. Two consequences:

- The table is a **starting point you can edit**, not a constant. One file, one dictionary.
- **Analysis should not lean on absolute mg.** Engines rank days by caffeine *tercile* rather than treating 150 mg as a precise quantity, and `caffeineCount` is retained alongside `caffeineDose` so a dose-free fallback exists. Dose is there to separate "one small latte" from "three lattes and a boba" — a distinction the numbers easily support — not to detect a 20 mg difference, which they don't.

Card design follows: pick **latte** or **milk tea**, then size (S/M/L) or tea base. Two taps, no mg ever shown unless you go looking.

*Sources: [Starbucks latte caffeine by size](https://www.groundstobrew.com/caffeine-in-starbucks-lattes/), [espresso shot caffeine](https://myhomebarista.com/guides/espresso-caffeine-guide/), [boba tea caffeine](https://www.onezo.us/post/does-bubble-tea-have-caffeine).*

### 8.7 `DayWindow` — lag machinery, specified

Every question worth asking is lagged (cross-contamination surfaces 0–48h later). Without a shared helper, each engine re-derives lag logic differently and wrongly.

```swift
struct DayWindow {
    init(days: [DayFeatures], anchorIndex: Int)
    func day(_ offset: Int) -> DayFeatures?              // 0 = anchor, -1 = yesterday
    func ateAtPlace(_ id: UUID, withinDays: Int) -> Bool
    func ateAtCategory(_ category: String, withinDays: Int) -> Bool
    func ateOut(withinDays: Int) -> Int
    func fatigue(on offset: Int, part: DayPart?) -> Double?
    func symptomLoad(_ type: String?, on offset: Int, part: DayPart?) -> Double
}
```

### 8.8 The engine seam

```swift
protocol AnalysisEngine {
    var id: String { get }
    var title: String { get }
    var minimumSampleSize: Int { get }
    func analyze(_ days: [DayFeatures]) -> [Insight]
}

struct Insight: Identifiable {
    let id: String
    let headline: String
    let detail: String
    let effect: EffectSize        // point estimate + bootstrap CI
    let sampleSize: Int
    let supporting: ChartSpec?
}

enum ChartSpec {                  // declarative — engines never touch SwiftUI
    case scatterWithFit(x: FeaturePath, y: FeaturePath)
    case groupedBars(groups: [String], values: [Double], ci: [ClosedRange<Double>])
    case beforeAfter(label: String, before: Double, after: Double)
}
```

Three concrete `ChartSpec` cases are sketched now so the "engines never import SwiftUI" constraint is real rather than aspirational — it determines whether Phase 2 is *filling in a view* or *retrofitting the boundary*.

Engines are **pure functions over `[DayFeatures]`** — unit-testable with no `ModelContainer`, and portable to a notebook via the JSON export.

**Statistical hygiene, made operational:**
- **Pre-registered hypotheses** (below), written before looking. With n≈30 and many predictors, unrestricted search finds noise every time.
- Each engine declares `minimumSampleSize` and **returns nothing below it**.
- Report **effect size + bootstrap CI**, never a bare p-value.
- **Never rank insights by significance** — that's the garden of forking paths with a UI.

### 8.9 The five pre-registered hypotheses

1. Shorter sleep → higher next-day fatigue.
2. Caffeine within 6h of bedtime → shorter/worse sleep.
3. Eating out/takeout → higher fatigue within 48h, controlling for sleep, caffeine, and supplement adherence. *(the allergen hypothesis)*
4. Higher 14-day iron adherence → lower baseline fatigue.
5. Exercise minutes → better evening mood, controlling for sleep.

Anything not on this list is exploratory and gets labeled as such in the UI.

---

## 9. Code structure

```
WellPing/
├── App/                     WellPingApp, RootView, DeepLink
├── Theme/
│   ├── WPPalette.swift      struct with .light / .dark instances
│   ├── WPFont.swift
│   ├── PixelArt.swift       sprite grids, Canvas renderer, pixelUnit
│   └── Components/          PixelPanel, PixelButton, IntensityChipRow,
│                            FishSprite, BubbleField, MoodFish, WaterFillBar
├── Signals/                 SignalUI + SignalRegistry + one file per signal
├── Models/                  LogEvent, EventSnapshot, EventKind, DayKey, DayPart,
│                            LocationMode, EventSource, Place, SymptomType, SchemaV1
├── Persistence/             LogStore, Exporter, Importer
├── Health/                  HealthKitReader, HealthImportService
├── Features/                Tank, CheckIn, Backfill, Calendar, Insights,
│                            Settings, Onboarding, DevTools
├── Analysis/                DayFeatures, FeatureBuilder, DerivedFeatures,
│                            DayWindow, AnalysisEngine, ChartSpec,
│                            CaffeineTable, Contributors/, Engines/ (empty)
└── Notifications/           NotificationScheduler
```

### 9.1 The registry, split in two

```swift
// Signals/ — SwiftUI-aware
struct SignalUI {
    let kind: EventKind
    let accent: KeyPath<WPPalette, Color>
    let sprite: PixelSprite
    let checkInCard: (CheckInDraft) -> AnyView
    let isAnswered: (CheckInDraft) -> AnswerState
    let timelineRow: (EventSnapshot) -> AnyView
}

// Analysis/Contributors/ — pure
protocol FeatureContributor {
    static var kind: EventKind { get }
    static func contribute(_ events: [EventSnapshot], into f: inout DayFeatures)
}
```

**Adding a tracked signal = two files + two registry lines.** (v2 claimed one + one, but only by breaking the layering rule; this is the honest number, and it buys an `Analysis/` layer that's genuinely testable without a simulator.)

`AnyView` here is fine and does **not** break `@Query` — `@Query` is a `DynamicProperty` inside the concrete card struct, and type-erasing the wrapper doesn't touch it. Each descriptor returns the same concrete type at the same position, so structural identity is stable and card state won't get dropped.

### 9.2 Layering rules

- **Reads may use `@Query` directly in views. All writes go through `LogStore`.** (`@Query` *is* a view-level SwiftData dependency and the only thing giving free auto-refresh; routing reads through `LogStore` would mean hand-rolling observation. This keeps `LogStore` small and testable rather than a god object.)
- `LogStore` is injected via `@Environment`, not a singleton.
- **`Analysis/` imports neither SwiftUI nor SwiftData** — it sees only `EventSnapshot` and `DayFeatures`.
- `Theme/` never imports `Features/`.
- `Health/` writes only through `LogStore`.

---

## 10. Implementation plan

| Phase | Deliverable | Verification |
|---|---|---|
| **0** | Xcode project builds and launches | `xcodebuild` clean; simulator launch |
| **0.5** | Device spike: notifications + HealthKit | smoke test, see §10.1 |
| **1** | Theme layer + component gallery | Visual check, light **and** dark |
| **2** | Models, `SchemaV1`, `LogStore`, seeder | Unit tests: round-trips, `DayKey`/`DayPart` boundaries |
| **3** | `SignalRegistry` + evening flow, 8 cards | End-to-end check-in; events persisted at correct times |
| **4** | Calendar, day detail, edit/delete, backfill | Seed 30 days, scrub, edit and delete a past event |
| **5** | Morning flow + HealthKit import | Sleep attaches to correct night; re-import doesn't duplicate |
| **6** | Notifications, actions, settings | Fire via DevTools; verify pending requests |
| **7** | Export + import | **Export → wipe → import round-trip, places not duplicated** |
| **8** | `FeatureBuilder`, `DerivedFeatures`, `DayWindow`, Insights stub | Unit-test features on seeded data |
| **9** | Polish, `INSTALL.md` | A full week of real use |

### 10.1 Phase 0.5 is a throwaway spike, and it's specific

~20 disposable lines: request notification authorization, schedule a `UNCalendarNotificationTrigger` 5 minutes out, and request HealthKit read authorization for `stepCount`.

Both original risks have since been retired — HealthKit is confirmed available free (§2.3), and Focus doesn't start until midnight (§7.1) — so this is now a **smoke test, not a gate**. It still earns its place, because three things remain device-only and cheap to check now versus expensive to discover in Phase 8:

1. **HealthKit signing actually works** — explicit App ID, permission sheet appears, a step query returns data. The documented capability being available doesn't guarantee automatic signing configures it without a fight.
2. **Fitbit is actually writing to Apple Health.** That sync is **off by default** in the Fitbit app. If it's off, there's nothing to read and every HealthKit pre-fill silently returns empty.
3. **The pastel palette on a real OLED screen in a dark room.** Simulator screenshots will not tell you this.

Phases 5 and 6 rewrite the spike properly.

Testing throughout: unit tests for the pure layers (`FeatureBuilder`, `DayKey`, `LogStore`, schedule math) plus driven simulator runs for the flows.

**Phase 2 (future):** the five engines, charts.

---

## 11. Open decisions

All three v2 open decisions are now closed:

1. ~~Free vs. paid Apple ID~~ → **free is sufficient.** HealthKit is available on the free tier (§2.3) and the Focus collision doesn't apply (§7.1). The only remaining cost is re-installing from Xcode every 7 days. Nothing in the design needs the $99.
2. ~~Symptom types~~ → **user-defined, ships empty** (§4.4a).
3. ~~Caffeine mg table~~ → **populated for lattes and boba** (§8.6), editable, and the analysis is designed not to over-trust the numbers.

Remaining, and not blocking:

- **Latte size mapping.** §8.6 assumes small/medium/large = 1/2/3 shots. If your usual order is a specific size at a specific shop, worth pinning down once — it shifts every caffeine number by up to 2×.
- **Whether the morning ping is worth keeping** once HealthKit auto-fills sleep. It may reduce to "rate last night 1–5," which is arguably not worth a notification. Decide after a week of real use (Phase 9).
