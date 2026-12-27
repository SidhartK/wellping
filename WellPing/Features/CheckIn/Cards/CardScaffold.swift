import SwiftUI

/// Shared chrome for every check-in card: title, sprite, an affirmative
/// "nothing to report" control, and the content.
///
/// The **"none" control is the important part.** Without it, Skip has to mean
/// both "I had no caffeine" and "I'm too tired to answer", and both land in the
/// data as zero — the exact failure the `completeness` concept exists to
/// prevent. It is also usually the *fastest* path through a card, which is what
/// keeps the whole check-in inside its time budget.
///
/// It is now also the **default**: for a signal whose `blankMeansNone` is true,
/// finishing a check-in without touching a visible card records the same thing
/// as tapping the button (see `CheckInCommitter`). The button remains because
/// tapping it is a positive confirmation you can see on the card, and because it
/// makes that default legible instead of a hidden rule.
struct CheckInCardScaffold<Content: View>: View {
    @Environment(\.palette) private var palette

    let kind: EventKind
    var subtitle: String? = nil
    var noneLabel: String? = nil
    let draft: CheckInDraft
    @ViewBuilder var content: Content

    private var signal: SignalUI { SignalRegistry.ui(for: kind) }
    private var accent: Color { palette[keyPath: signal.accent] }
    private var isNone: Bool { draft.explicitlyNone.contains(kind) }

    var body: some View {
        VStack(alignment: .leading, spacing: WPMetrics.sectionSpacing) {
            header

            if isNone {
                noneConfirmation
            } else {
                content
            }

            if let noneLabel, !isNone {
                NoneButton(title: noneLabel, accent: accent) {
                    draft.markNone(kind)
                }
                if signal.blankMeansNone {
                    Text("leaving this blank means the same thing")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.inkSoft)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            PixelSpriteView(sprite: signal.sprite, primary: accent)
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(signal.title)
                    .font(WPFont.cardTitle)
                    .foregroundStyle(palette.ink)
                if let subtitle {
                    Text(subtitle)
                        .font(WPFont.caption)
                        .foregroundStyle(palette.inkSoft)
                }
            }
        }
    }

    private var noneConfirmation: some View {
        HStack(spacing: 10) {
            PixelSpriteView(sprite: Sprites.fishSmall, primary: accent)
                .frame(width: 24, height: 18)
            Text("Nothing to report — got it.")
                .font(WPFont.body)
                .foregroundStyle(palette.ink)
            Spacer()
            Button("undo") { draft.clearNone(kind) }
                .font(WPFont.caption)
                .foregroundStyle(palette.inkSoft)
        }
        .padding(.vertical, 12)
    }
}

/// A neutral timeline row, used by every signal until one needs something richer.
///
/// Starting generic keeps `SignalRegistry` honest: a new signal gets a working
/// timeline row for free, and only earns a custom one if it actually needs it.
struct GenericTimelineRow: View {
    @Environment(\.palette) private var palette
    let snapshot: EventSnapshot

    private var accent: Color { SignalRegistry.accent(for: snapshot.kind, in: palette) }

    var body: some View {
        HStack(spacing: 12) {
            Text(timeLabel)
                .font(WPFont.caption)
                .foregroundStyle(palette.inkSoft)
                .frame(width: 52, alignment: .trailing)

            PixelSpriteView(sprite: SignalRegistry.sprite(for: snapshot.kind), primary: accent)
                .frame(width: 20, height: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(primaryText)
                    .font(WPFont.body)
                    .foregroundStyle(palette.ink)
                if let secondary = secondaryText {
                    Text(secondary)
                        .font(WPFont.caption)
                        .foregroundStyle(palette.inkSoft)
                }
            }

            Spacer(minLength: 0)

            if snapshot.source == .healthKit {
                Text("Health")
                    .font(WPFont.caption)
                    .foregroundStyle(palette.inkSoft)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background {
                        Capsule().fill(palette.steps.opacity(0.25))
                    }
            }
        }
        .padding(.vertical, 4)
    }

    private var timeLabel: String {
        EventFormat.timeLabel(snapshot, zone: zone)
    }

    private var zone: TimeZone {
        AppSettings.shared.zone(at: snapshot.startAt)
    }

    private var primaryText: String { EventFormat.title(snapshot) }

    private var secondaryText: String? {
        var parts: [String] = []
        if let intensity = snapshot.intensity { parts.append("level \(intensity)") }
        if let place = snapshot.placeName { parts.append(place) }
        if let mode = snapshot.locationMode, mode != .home { parts.append(mode.label.lowercased()) }
        if snapshot.isSuspectFlagged { parts.append("⚠︎ suspect") }
        if let amount = EventFormat.amount(snapshot) { parts.append(amount) }
        if let leg = snapshot.travelLeg {
            parts.append(EventFormat.flightInterval(leg))
        }
        if snapshot.kind == .sleep, let end = snapshot.endAt {
            let timeline = AppSettings.shared.zoneTimeline
            if timeline.overlappingRedEye(from: snapshot.startAt, to: end) != nil {
                parts.append(EventFormat.sleepInterval(
                    start: snapshot.startAt,
                    end: end,
                    timeline: timeline,
                    dayZone: zone
                ))
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
