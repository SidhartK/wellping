import SwiftUI

/// Slow-rising background bubbles.
///
/// Two rules this respects:
/// - **Pauses during check-in.** Nothing should animate in competition with the
///   control the user is trying to tap at 11pm. Callers pass `isActive: false`.
/// - **Honors Reduce Motion**, in which case the bubbles are drawn static rather
///   than removed, so the background does not visibly change character.
struct BubbleField: View {
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var isActive: Bool = true
    var bubbleCount: Int = 7

    private struct Bubble {
        let x: Double        // 0...1 across the width
        let size: Double     // points
        let speed: Double    // screens per second
        let phase: Double    // 0...1 starting offset
        let drift: Double
    }

    // Fixed seed: the bubble layout should be stable across redraws, not
    // reshuffling every time a parent view invalidates.
    private var bubbles: [Bubble] {
        var rng = SeededGenerator(seed: 42)
        return (0..<bubbleCount).map { _ in
            Bubble(
                x: Double.random(in: 0.05...0.95, using: &rng),
                size: Double.random(in: 6...16, using: &rng),
                speed: Double.random(in: 0.02...0.06, using: &rng),
                phase: Double.random(in: 0...1, using: &rng),
                drift: Double.random(in: -0.03...0.03, using: &rng)
            )
        }
    }

    var body: some View {
        GeometryReader { geo in
            if reduceMotion || !isActive {
                staticField(in: geo.size)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    canvas(in: geo.size, time: t)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func staticField(in size: CGSize) -> some View {
        canvas(in: size, time: 0)
    }

    private func canvas(in size: CGSize, time: Double) -> some View {
        Canvas { context, _ in
            for bubble in bubbles {
                let progress = (bubble.phase + time * bubble.speed)
                    .truncatingRemainder(dividingBy: 1)
                let y = size.height * (1 - progress)
                let x = size.width * (bubble.x + sin(progress * .pi * 2) * bubble.drift)

                // Fade in at the bottom and out at the top so bubbles do not pop.
                let alpha = min(progress * 4, (1 - progress) * 4, 1) * 0.35

                let rect = CGRect(x: x, y: y, width: bubble.size, height: bubble.size)
                context.fill(
                    Path(ellipseIn: rect),
                    with: .color(palette.foam.opacity(alpha))
                )
                context.stroke(
                    Path(ellipseIn: rect),
                    with: .color(palette.foam.opacity(alpha * 1.6)),
                    lineWidth: 1
                )
            }
        }
    }
}

/// Deterministic RNG, so decorative layouts stay put between redraws.
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

/// A tank filling with water, 0...1.
///
/// Used for mood. Deliberately **not** reused for sleep hours — two different
/// quantities sharing one metaphor invites misreading a calendar at a glance.
struct WaterFillBar: View {
    @Environment(\.palette) private var palette

    /// `nil` means *not logged*, which must never look like a low value.
    let value: Double?
    var accent: Color? = nil
    var showsWaveline: Bool = true

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(palette.shallow.opacity(palette.isDark ? 0.4 : 0.5))

                if let value {
                    let fill = max(0.08, min(1, value))
                    Rectangle()
                        .fill(accent ?? palette.water)
                        .frame(height: geo.size.height * fill)
                        .overlay(alignment: .top) {
                            if showsWaveline {
                                Rectangle()
                                    .fill(.white.opacity(0.4))
                                    .frame(height: 2)
                            }
                        }
                }

                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(
                        value == nil ? palette.inkSoft.opacity(0.35) : palette.deepWater.opacity(0.4),
                        style: value == nil
                            ? StrokeStyle(lineWidth: 2, dash: [4, 3])   // unlogged: dashed
                            : StrokeStyle(lineWidth: 2)
                    )
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}
