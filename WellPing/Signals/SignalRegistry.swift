import SwiftUI

/// Where a signal appears in a given check-in.
enum SignalPlacement {
    /// Always shown.
    case core
    /// Hidden until added from the "+" bar, pinned in settings, or already
    /// holding data for that day.
    case optional
    /// Never a card. Real signal with a timeline row and features, but nothing
    /// is asked of the user — steps and weather arrive on their own.
    case automatic
}

/// Whether a signal's timestamp means anything.
///
/// Exists because the day view used to render every event as a timeline row, and
/// most of them have no honest position on a clock: fatigue is stored at a
/// representative hour for its day-part and steps at noon, so a strict timeline
/// showed "12:00 — 8,432 steps", which is not a fact about noon. Splitting the
/// day into a real timeline plus a facts list is the difference between a chart
/// that means something and one that invents times.
enum EventTimePlacement {
    /// A moment on the clock. Plotted as a point.
    case instant
    /// A real interval. Plotted as a band.
    case span
    /// One value for the whole day, stored at a placeholder hour.
    case daily
    /// Bucketed to a part of the day. Listed as a fact, named by its bucket.
    case dayPart
}

/// Everything the UI needs to know about one tracked signal.
///
/// This is the registry that makes the modularity claim true. Without it,
/// adding a signal means editing a `switch` in the card sequencer, another in
/// the timeline renderer, another in the calendar, another for the icon, and
/// the accent map — roughly eight places, several of which are easy to forget.
///
/// Note this deliberately holds **no analysis logic** and **no persistence
/// logic**. Feature extraction lives in `Analysis/Contributors/`, operating on
/// `EventSnapshot`, so the analysis layer never imports SwiftUI or SwiftData;
/// reading and writing lives in `Signals/SignalPersistence.swift`. Adding a
/// signal is therefore three small pieces, not one. That is the honest number.
struct SignalUI {
    let kind: EventKind
    let accent: KeyPath<WPPalette, Color>
    let sprite: PixelSprite
    let title: String

    /// SF Symbol, for the compact chip rows that have no room for a sprite.
    let symbol: String

    /// Where this signal's card sits in each mode. A mode with no entry means
    /// the signal has no card there at all.
    let placement: [CheckInDraft.Mode: SignalPlacement]

    /// Whether leaving a *visible* card blank at the end of a check-in should
    /// be recorded as an affirmative "none".
    ///
    /// False for mood and sleep: not picking a feeling means you did not
    /// answer, and writing "no mood today" would be inventing data. True for
    /// everything you can genuinely have none of.
    let blankMeansNone: Bool

    /// How this signal's time should be read. Drives the day view's split
    /// between the timeline and the facts list.
    let timePlacement: EventTimePlacement

    /// The check-in card. `AnyView` is fine here: `@Query` is a `DynamicProperty`
    /// inside the concrete card struct, so type-erasing the wrapper does not
    /// break its reactivity, and each descriptor returns the same concrete type
    /// at the same position, so view identity stays stable.
    let checkInCard: (CheckInDraft) -> AnyView

    /// One row in the day-detail facts list.
    let timelineRow: (EventSnapshot) -> AnyView

    func placement(in mode: CheckInDraft.Mode) -> SignalPlacement? { placement[mode] }
}

/// The signal table, in check-in order.
///
/// **Adding a tracked signal:** a case in `EventKind`, an entry here, a
/// `SignalPersistence` conformer, and a `FeatureContributor`.
enum SignalRegistry {

    static let all: [SignalUI] = [
        SignalUI(
            kind: .mood,
            accent: \.mood,
            sprite: Sprites.heart,
            title: "Mood",
            symbol: "face.smiling",
            placement: [.evening: .core, .morning: .core],
            blankMeansNone: false,
            timePlacement: .instant,
            checkInCard: { AnyView(MoodCard(draft: $0)) },
            timelineRow: { AnyView(GenericTimelineRow(snapshot: $0)) }
        ),
        SignalUI(
            kind: .sleep,
            accent: \.sleep,
            sprite: Sprites.moon,
            title: "Sleep",
            symbol: "bed.double",
            placement: [.morning: .core, .evening: .optional],
            blankMeansNone: false,
            timePlacement: .span,
            checkInCard: { AnyView(SleepCard(draft: $0)) },
            timelineRow: { AnyView(GenericTimelineRow(snapshot: $0)) }
        ),
        SignalUI(
            kind: .fatigue,
            accent: \.fatigue,
            sprite: Sprites.zzz,
            title: "Fatigue",
            symbol: "moon.zzz",
            placement: [.evening: .core],
            blankMeansNone: true,
            timePlacement: .dayPart,
            checkInCard: { AnyView(FatigueCard(draft: $0)) },
            timelineRow: { AnyView(GenericTimelineRow(snapshot: $0)) }
        ),
        SignalUI(
            kind: .supplement,
            accent: \.supplement,
            sprite: Sprites.pill,
            title: "Supplements",
            symbol: "pills",
            placement: [.evening: .optional],
            blankMeansNone: false,
            timePlacement: .dayPart,
            checkInCard: { AnyView(SupplementCard(draft: $0)) },
            timelineRow: { AnyView(GenericTimelineRow(snapshot: $0)) }
        ),
        SignalUI(
            kind: .caffeine,
            accent: \.caffeine,
            sprite: Sprites.cup,
            title: "Caffeine",
            symbol: "cup.and.saucer",
            placement: [.evening: .core],
            blankMeansNone: true,
            timePlacement: .instant,
            checkInCard: { AnyView(CaffeineCard(draft: $0)) },
            timelineRow: { AnyView(GenericTimelineRow(snapshot: $0)) }
        ),
        SignalUI(
            kind: .screenTime,
            accent: \.steps,
            sprite: Sprites.question,
            title: "Screen time",
            symbol: "iphone",
            placement: [.evening: .core],
            blankMeansNone: false,
            timePlacement: .daily,
            checkInCard: { AnyView(ScreenTimeCard(draft: $0)) },
            timelineRow: { AnyView(GenericTimelineRow(snapshot: $0)) }
        ),
        SignalUI(
            kind: .food,
            accent: \.food,
            sprite: Sprites.bowl,
            title: "Food",
            symbol: "fork.knife",
            placement: [.evening: .core],
            blankMeansNone: false,
            timePlacement: .instant,
            checkInCard: { AnyView(FoodCard(draft: $0)) },
            timelineRow: { AnyView(GenericTimelineRow(snapshot: $0)) }
        ),
        SignalUI(
            kind: .symptom,
            accent: \.symptom,
            sprite: Sprites.cross,
            title: "Symptoms",
            symbol: "cross.case",
            placement: [.evening: .core, .morning: .core],
            blankMeansNone: true,
            timePlacement: .dayPart,
            checkInCard: { AnyView(SymptomCard(draft: $0)) },
            timelineRow: { AnyView(GenericTimelineRow(snapshot: $0)) }
        ),
        SignalUI(
            kind: .exercise,
            accent: \.exercise,
            sprite: Sprites.dumbbell,
            title: "Exercise",
            symbol: "figure.run",
            placement: [.evening: .optional],
            blankMeansNone: true,
            timePlacement: .span,
            checkInCard: { AnyView(ExerciseCard(draft: $0)) },
            timelineRow: { AnyView(GenericTimelineRow(snapshot: $0)) }
        ),
        SignalUI(
            kind: .nap,
            accent: \.sleep,
            sprite: Sprites.zzz,
            title: "Naps",
            symbol: "zzz",
            placement: [.evening: .optional],
            blankMeansNone: true,
            timePlacement: .span,
            checkInCard: { AnyView(NapCard(draft: $0)) },
            timelineRow: { AnyView(GenericTimelineRow(snapshot: $0)) }
        ),
        SignalUI(
            kind: .travel,
            accent: \.unknown,
            sprite: Sprites.question,
            title: "Travel",
            symbol: "airplane",
            placement: [.evening: .optional, .morning: .optional],
            blankMeansNone: false,
            timePlacement: .span,
            checkInCard: { AnyView(TravelCard(draft: $0)) },
            timelineRow: { AnyView(GenericTimelineRow(snapshot: $0)) }
        ),
        SignalUI(
            kind: .steps,
            accent: \.steps,
            sprite: Sprites.footprint,
            title: "Steps",
            symbol: "shoeprints.fill",
            placement: [.evening: .automatic],
            blankMeansNone: false,
            timePlacement: .daily,
            checkInCard: { _ in AnyView(EmptyView()) },
            timelineRow: { AnyView(GenericTimelineRow(snapshot: $0)) }
        ),
        SignalUI(
            kind: .weather,
            accent: \.water,
            sprite: Sprites.question,
            title: "Weather",
            symbol: "cloud.sun",
            placement: [.evening: .automatic],
            blankMeansNone: false,
            timePlacement: .daily,
            checkInCard: { _ in AnyView(EmptyView()) },
            timelineRow: { AnyView(GenericTimelineRow(snapshot: $0)) }
        ),
    ]

    private static let byKind: [EventKind: SignalUI] = {
        Dictionary(uniqueKeysWithValues: all.map { ($0.kind, $0) })
    }()

    /// Never returns nil. A kind written by a newer build, or arriving through
    /// an import, renders through a neutral fallback rather than crashing or
    /// silently vanishing from the timeline.
    static func ui(for kind: EventKind) -> SignalUI {
        byKind[kind] ?? fallback(for: kind)
    }

    private static func fallback(for kind: EventKind) -> SignalUI {
        SignalUI(
            kind: kind,
            accent: \.unknown,
            sprite: Sprites.question,
            title: kind.rawValue.capitalized,
            symbol: "circle",
            placement: [:],
            blankMeansNone: false,
            timePlacement: .instant,
            checkInCard: { _ in AnyView(EmptyView()) },
            timelineRow: { AnyView(GenericTimelineRow(snapshot: $0)) }
        )
    }

    static func accent(for kind: EventKind, in palette: WPPalette) -> Color {
        palette[keyPath: ui(for: kind).accent]
    }

    static func sprite(for kind: EventKind) -> PixelSprite {
        ui(for: kind).sprite
    }

    static func symbol(for kind: EventKind) -> String {
        ui(for: kind).symbol
    }

    static func title(for kind: EventKind) -> String {
        ui(for: kind).title
    }

    static func timePlacement(for kind: EventKind) -> EventTimePlacement {
        ui(for: kind).timePlacement
    }
}
