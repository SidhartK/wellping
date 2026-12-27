import Foundation
import Observation

/// The in-progress state of one check-in.
///
/// Cards read and write this. It is **no longer a write-once buffer**: a
/// `DraftAutosaver` watches it and persists each signal as you enter it, so
/// filling in caffeine at lunch means the evening check-in opens pre-filled.
/// The draft still exists as a distinct layer because commits are per-signal
/// and idempotent, and because backfilling a past day needs somewhere to
/// assemble an answer before it replaces what is stored.
@Observable
final class CheckInDraft {

    enum Mode: Hashable, CaseIterable {
        case evening
        case morning
    }

    let dayKey: String
    let mode: Mode
    /// The zone this day was lived in. Span hours are offsets from midnight here.
    let zone: TimeZone

    init(dayKey: String, mode: Mode, zone: TimeZone? = nil) {
        self.dayKey = dayKey
        self.mode = mode
        self.zone = zone ?? AppSettings.shared.zoneForDay(dayKey)
    }

    // MARK: - Answers

    /// Mood, logged as a feeling. Carries a valence for the analysis.
    /// A check-in holds one reading per mode (changing your mind replaces it);
    /// quick "how are you?" taps stay additive and live outside this field.
    var moodEmotion: Emotion?
    var moodNote: String = ""

    /// Valence of the chosen emotion, for code that still wants a number.
    var mood: Int? { moodEmotion?.valence }

    /// When you felt tired, as spans across the day. **The primary outcome
    /// variable** — the user is asymptomatic, so allergen exposure surfaces here
    /// rather than as symptoms. Painted as time ranges because tiredness comes in
    /// stretches you can point to, not hour-by-hour reconstruction.
    var fatigueSpans: [HourSpan] = []

    var ironTaken: Bool?
    var vitaminDTaken: Bool?

    var symptoms: [SymptomDraft] = []

    /// Caffeine windows — when you sipped, what it was, and how much of a cup.
    /// Defaults to a full coffee; tap the chip under a span to cycle coffee/tea
    /// and full/half.
    var caffeineEntries: [CaffeineDraft] = []

    var meals: [MealDraft] = []

    /// Manual exercise only. HealthKit-imported workouts are shown by the card
    /// but never enter the draft — otherwise committing would rewrite a machine
    /// record as a hand-entered one and later imports would stop skipping it.
    var exercises: [ExerciseDraft] = []

    /// Hand-entered step count for a day with no Health import.
    ///
    /// Steps stay an automatic signal in the registry — there is no dedicated
    /// card — but the exercise card is the surface for typing one when the phone
    /// has not supplied a number. Imported rows never enter this field.
    var manualSteps: Int?

    /// Minutes of phone use. Typed in, because iOS will not tell us. §2 of plan.md.
    var screenTimeMinutes: Int?

    /// Naps, painted on the same timeline as fatigue and caffeine.
    var napSpans: [HourSpan] = []

    var flights: [FlightDraft] = []

    // Morning-only
    var bedTime: Date?
    var wakeTime: Date?

    /// Signals the user affirmatively marked as "nothing to report".
    ///
    /// Tracked separately from emptiness because the two are not the same thing:
    /// an empty caffeine list means "didn't answer", this set means "had none".
    /// At finalize time a *visible* blank card is converted into one of these —
    /// see `CheckInCommitter.commit(_:finalizing:)`.
    var explicitlyNone: Set<EventKind> = []

    /// Optional cards the user pulled in for this session, on top of whatever
    /// is persistently visible.
    var addedKinds: Set<EventKind> = []

    /// When set, only these cards appear — used for the short morning check-in
    /// and for sleep-only edits, so neither drags the whole flow along.
    var focusKinds: Set<EventKind>? = nil

    /// The morning check-in: how you are starting the day, and how you slept.
    static let morningFocus: Set<EventKind> = [.mood, .sleep]

    /// Signals the user actually changed during this session.
    ///
    /// Load-bearing for one case that is otherwise unfixable: emptying a card
    /// must delete what was stored, while *not touching* a card must leave it
    /// alone. Both look like `.skipped` from the draft, so the committer needs
    /// to be told which one it is. Maintained by `DraftAutosaver`, which knows
    /// because it diffs digests.
    var touchedKinds: Set<EventKind> = []

    // MARK: - Nested drafts

    /// One caffeine drink: a time window plus what/how much.
    struct CaffeineDraft: Identifiable, Hashable {
        var id: UUID = UUID()
        var start: Double
        var end: Double
        var drink: CaffeineDrink = .mokaPot
        /// 1 = full cup, 0.5 = half. Anything else is coerced on write.
        var servings: Double = 1

        var lo: Double { min(start, end) }
        var hi: Double { max(start, end) }
        var hours: Double { hi - lo }
        var mg: Double { drink.estimatedMg * servings }

        var asSpan: HourSpan { HourSpan(id: id, start: start, end: end) }

        var chipLabel: String {
            let amount = abs(servings - 0.5) < 0.01 ? "½" : "1"
            return "\(amount) \(drink.shortLabel)"
        }

        init(
            id: UUID = UUID(),
            start: Double,
            end: Double,
            drink: CaffeineDrink = .mokaPot,
            servings: Double = 1
        ) {
            self.id = id
            self.start = start
            self.end = end
            self.drink = drink
            self.servings = servings
        }

        init(span: HourSpan, drink: CaffeineDrink = .mokaPot, servings: Double = 1) {
            self.init(id: span.id, start: span.start, end: span.end, drink: drink, servings: servings)
        }

        /// Coffee 1 → Coffee ½ → Tea 1 → Tea ½ → Coffee 1.
        mutating func cycleDrink() {
            switch (drink, servings < 0.75) {
            case (.mokaPot, false): servings = 0.5
            case (.mokaPot, true):  drink = .blackTea; servings = 1
            case (.blackTea, false): servings = 0.5
            default: drink = .mokaPot; servings = 1
            }
        }
    }

    struct SymptomDraft: Identifiable, Hashable {
        var id = UUID()
        var typeName: String
        var onset: DayPart = .evening
    }

    struct MealDraft: Identifiable, Hashable {
        var id = UUID()
        /// Fractional hour-of-day when eaten (e.g. 14.5 = 2:30pm). Painted as a
        /// point on the shared day track — no fixed meal slots.
        var hour: Double = 12
        var label: String = ""
        /// Where it was eaten.
        ///
        /// **Optional, and `nil` means unknown rather than home.** Inferring it
        /// from whether a restaurant was named is not good enough: skipping the
        /// place field is the normal way to log a takeaway in a hurry, and
        /// reading that as "cooked at home" biases the restaurant comparison in
        /// exactly the direction that hides the effect being looked for.
        var location: LocationMode?
        /// Restaurant name, if any.
        var placeName: String = ""
        /// User's own suspicion about this meal. A covariate, never the signal —
        /// see `EventTag.suspectedAllergen`.
        var suspect: Bool = false
        /// Share of the meal actually eaten: 1 (all) or 0.5 (half). Coarse on
        /// purpose — at 11pm you remember "half", not "three quarters".
        var portion: Double = 1
        /// The rest of an earlier restaurant meal, eaten later. Keeps that
        /// restaurant's name so the exposure is not lost to "home".
        var isLeftovers: Bool = false

        static let portions: [(value: Double, title: String)] = [(0.5, "½"), (1, "all")]

        var asPoint: HourPoint { HourPoint(id: id, hour: hour) }
    }

    struct ExerciseDraft: Identifiable, Hashable {
        var id = UUID()
        var type: String = "gym"
        var minutes: Int = 30
        var dayPart: DayPart = .evening

        static let builtInTypes = ["gym", "climbing", "yoga", "other"]

        /// Built-in types plus any the user has added in settings / the card.
        static var types: [String] {
            let custom = AppSettings.shared.customExerciseTypes
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty && !builtInTypes.contains($0) }
            // Keep "other" last so custom chips sit with named sports.
            var ordered = builtInTypes.filter { $0 != "other" }
            ordered.append(contentsOf: custom.sorted())
            ordered.append("other")
            return ordered
        }

        /// Maps legacy / Health labels onto the current type list.
        static func normalizeType(_ label: String) -> String {
            let lower = label.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            if types.contains(lower) { return lower }
            if builtInTypes.contains(lower) { return lower }
            if AppSettings.shared.customExerciseTypes
                .map({ $0.lowercased() })
                .contains(lower) {
                return lower
            }
            switch lower {
            case "run", "walk", "cycle", "swim":
                return "other"
            default:
                return "other"
            }
        }
    }

    struct FlightDraft: Identifiable, Hashable {
        var id = UUID()
        var departAt: Date = .now
        var arriveAt: Date = .now.addingTimeInterval(3 * 3600)
        var fromZoneID: String = TimeZone.current.identifier
        var toZoneID: String = TimeZone.current.identifier
        var fromLabel: String = ""
        var toLabel: String = ""
        /// Set when loaded from an existing event, so a re-commit replaces
        /// rather than duplicates.
        var existingID: UUID?

        var asLeg: TravelLeg {
            TravelLeg(
                id: existingID ?? id,
                departAt: departAt,
                arriveAt: arriveAt,
                fromZone: TimeZone(identifier: fromZoneID) ?? .current,
                toZone: TimeZone(identifier: toZoneID) ?? .current,
                fromLabel: fromLabel,
                toLabel: toLabel
            )
        }
    }

    // MARK: - Per-signal answer state

    func answerState(for kind: EventKind) -> AnswerState {
        if explicitlyNone.contains(kind) { return .explicitlyNone }
        return hasContent(for: kind) ? .answered : .skipped
    }

    /// Delegated to the per-signal persistence table, so "does this card have an
    /// answer" is defined next to the code that writes and reads that answer.
    func hasContent(for kind: EventKind) -> Bool {
        SignalPersistenceTable.of(kind)?.hasContent(self) ?? false
    }

    /// Marks a signal as affirmatively "none", clearing anything already entered.
    func markNone(_ kind: EventKind) {
        explicitlyNone.insert(kind)
        SignalPersistenceTable.of(kind)?.clearDraft(self)
    }

    /// Any edit to a signal clears its "none" marker — the two states are
    /// mutually exclusive and the user's most recent action wins.
    func clearNone(_ kind: EventKind) {
        explicitlyNone.remove(kind)
    }

    // MARK: - Progress

    /// Fraction of this mode's **core** signals that have an answer of any kind.
    ///
    /// Optional cards are excluded on purpose: a day with no nap is not an
    /// incomplete day, and counting nap against completeness would make the
    /// number mean "how many cards did you scroll past".
    var completeness: Double {
        let kinds = Self.coreKinds(for: mode)
        guard !kinds.isEmpty else { return 0 }
        let answered = kinds.reduce(0.0) { $0 + answerState(for: $1).completenessWeight }
        return answered / Double(kinds.count)
    }

    // MARK: - Which cards exist

    /// Every card that can appear in this mode, core first, in registry order.
    static func kinds(for mode: Mode) -> [EventKind] {
        SignalRegistry.all
            .filter { $0.placement(in: mode) == .core || $0.placement(in: mode) == .optional }
            .map(\.kind)
    }

    /// The cards shown without being asked for.
    static func coreKinds(for mode: Mode) -> [EventKind] {
        SignalRegistry.all
            .filter { $0.placement(in: mode) == .core }
            .map(\.kind)
    }

    static func optionalKinds(for mode: Mode) -> [EventKind] {
        SignalRegistry.all
            .filter { $0.placement(in: mode) == .optional }
            .map(\.kind)
    }

    /// The cards this check-in should actually render.
    ///
    /// Core, plus any optional card that the user has pinned, added this
    /// session, or already has data for — a card holding an answer must never
    /// hide, or editing a day would silently drop it.
    ///
    /// A non-nil `focusKinds` overrides that and shows only the focused cards
    /// (still restricted to kinds this mode knows about).
    func visibleKinds(pinned: Set<EventKind>) -> [EventKind] {
        if let focus = focusKinds {
            return Self.kinds(for: mode).filter { focus.contains($0) }
        }
        return Self.kinds(for: mode).filter { kind in
            guard let placement = SignalRegistry.ui(for: kind).placement(in: mode) else {
                return false
            }
            switch placement {
            case .core:
                return true
            case .optional:
                return pinned.contains(kind)
                    || addedKinds.contains(kind)
                    || hasContent(for: kind)
                    || explicitlyNone.contains(kind)
            case .automatic:
                return false
            }
        }
    }
}
