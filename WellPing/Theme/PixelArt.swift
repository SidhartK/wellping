import SwiftUI

/// A pixel sprite, defined as rows of characters.
///
/// Sprites are **code, not image assets**, so editing a fish means editing a few
/// strings rather than re-exporting a PNG at three scales. The character format
/// is chosen so the art is legible in the source:
///
/// ```
/// "." transparent   "1" primary (the signal's accent)
/// "2" outline/dark  "3" highlight
/// ```
struct PixelSprite: Hashable, Sendable {
    let rows: [String]

    var height: Int { rows.count }
    var width: Int { rows.first?.count ?? 0 }

    init(_ rows: [String]) {
        self.rows = rows
        #if DEBUG
        // Catch a mis-typed row immediately rather than rendering a torn sprite.
        let widths = Set(rows.map(\.count))
        assert(widths.count <= 1, "PixelSprite rows must all be the same width, got \(widths)")
        #endif
    }
}

/// Draws a `PixelSprite`.
///
/// **Integer scaling only.** `pixelUnit` is floored so a sprite never lands on a
/// fractional device pixel — non-integer scaling on a 3× display gives uneven
/// pixel edges, which reads as sloppy rather than retro. The rendered sprite is
/// centered in whatever space it is given.
struct PixelSpriteView: View {
    let sprite: PixelSprite
    var primary: Color
    var outline: Color? = nil
    var highlight: Color? = nil

    var body: some View {
        Canvas { context, size in
            guard sprite.width > 0, sprite.height > 0 else { return }

            let rawUnit = min(size.width / CGFloat(sprite.width),
                              size.height / CGFloat(sprite.height))
            let unit = max(1, floor(rawUnit))

            let drawn = CGSize(width: unit * CGFloat(sprite.width),
                               height: unit * CGFloat(sprite.height))
            let originX = ((size.width - drawn.width) / 2).rounded(.down)
            let originY = ((size.height - drawn.height) / 2).rounded(.down)

            for (y, row) in sprite.rows.enumerated() {
                for (x, char) in row.enumerated() {
                    guard let color = color(for: char) else { continue }
                    let rect = CGRect(
                        x: originX + CGFloat(x) * unit,
                        y: originY + CGFloat(y) * unit,
                        width: unit,
                        height: unit
                    )
                    context.fill(Path(rect), with: .color(color))
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func color(for char: Character) -> Color? {
        switch char {
        case "1": return primary
        case "2": return outline ?? primary.opacity(0.45)
        case "3": return highlight ?? .white.opacity(0.6)
        default:  return nil
        }
    }
}

// MARK: - The sprite library

enum Sprites {

    // MARK: Fish

    /// Facing right. The app's mascot.
    static let fish = PixelSprite([
        "....111.....",
        "...11211...1",
        "..111111..11",
        "111111111111",
        "111111111111",
        "..111111..11",
        "...11111...1",
        "....111.....",
    ])

    static let fishSmall = PixelSprite([
        "..11....",
        ".1211..1",
        "11111111",
        "11111111",
        ".1111..1",
        "..11....",
    ])

    static let bubble = PixelSprite([
        ".111.",
        "13111",
        "11111",
        "11111",
        ".111.",
    ])

    // MARK: Mood faces, 1...5
    //
    // Five front-facing fish whose **expression is unmistakable at a glance** —
    // mood is the app's main outcome variable, so the scale has to read without
    // relying on hue or on spotting a one-pixel difference. Each face is 12×12,
    // front-on (so it can actually smile or frown), and changes three things
    // across the scale: the mouth (deep frown → wide grin), the eyes (droop →
    // wide), and side fins that sag when low and lift when high.
    //
    // Legend: 1 = body, 2 = outline/features (eyes, mouth), 3 = cheek highlight.

    static let moodFaces: [PixelSprite] = [
        // 1 — awful: deep downturned mouth, heavy half-closed eyes
        PixelSprite([
            "....2222....",
            "..11111111..",
            ".1111111111.",
            "111221122111",   // heavy lids
            "111111111111",
            "111111111111",
            "111122221111",   // frown: corners up, middle down
            "111211112111",
            ".1112222111.",
            "..11111111..",
            "...2....2...",   // drooping fins
            "..2......2..",
        ]),
        // 2 — low: small frown, flat eyes
        PixelSprite([
            "....2222....",
            "..11111111..",
            ".1111111111.",
            "111221122111",
            "111221122111",
            "111111111111",
            "111112211111",
            "111122221111",
            ".1111111111.",
            "..11111111..",
            "...2....2...",
            "...2....2...",
        ]),
        // 3 — ok: flat mouth, round open eyes
        PixelSprite([
            "....2222....",
            "..11111111..",
            ".1111111111.",
            "111221122111",
            "111221122111",
            "111111111111",
            "111111111111",
            "111222222111",   // flat line
            ".1111111111.",
            "..11111111..",
            "...1....1...",
            "............",
        ]),
        // 4 — good: upturned smile, bright eyes
        PixelSprite([
            "....2222....",
            "..11311311..",   // cheek highlights
            ".1111111111.",
            "111221122111",
            "111221122111",
            "111111111111",
            "111211112111",   // smile: corners down, middle up
            "111122221111",
            ".1111111111.",
            "..11111111..",
            "..2......2..",   // lifted fins
            "...2....2...",
        ]),
        // 5 — great: wide open grin, sparkly eyes, lifted fins
        PixelSprite([
            "....2222....",
            "..11311311..",
            ".1131111311.",   // sparkles
            "112211112211",   // wide eyes
            "112211112211",
            "111111111111",
            "111211112111",   // big open mouth
            "111222222111",
            ".1122222211.",
            "..11111111..",
            "2..........2",
            ".2........2.",
        ]),
    ]

    // MARK: Per-signal icons, 8×8
    //
    // Every signal owns a distinct silhouette so color is never the only channel
    // distinguishing one kind from another.

    static let heart = PixelSprite([
        ".11..11.",
        "11111111",
        "11111111",
        "11111111",
        ".111111.",
        "..1111..",
        "...11...",
        "........",
    ])

    static let zzz = PixelSprite([
        "1111....",
        "..11....",
        ".11.....",
        "1111....",
        "....1111",
        "......11",
        ".....11.",
        "....1111",
    ])

    static let cup = PixelSprite([
        "........",
        ".1111.11",
        ".1111..1",
        ".1111.11",
        ".1111...",
        "..111...",
        "........",
        "11111111",
    ])

    static let bowl = PixelSprite([
        "........",
        "..1..1..",
        ".1..1...",
        "........",
        "11111111",
        ".111111.",
        "..1111..",
        "........",
    ])

    static let pill = PixelSprite([
        "...1111.",
        "..11111.",
        ".111111.",
        "1111111.",
        "111111..",
        "11111...",
        "1111....",
        "........",
    ])

    static let cross = PixelSprite([
        "...11...",
        "...11...",
        "...11...",
        "11111111",
        "11111111",
        "...11...",
        "...11...",
        "...11...",
    ])

    static let dumbbell = PixelSprite([
        "........",
        "11....11",
        "11.11.11",
        "11111111",
        "11111111",
        "11.11.11",
        "11....11",
        "........",
    ])

    static let footprint = PixelSprite([
        ".1111...",
        "11111...",
        "11111...",
        ".1111...",
        "........",
        "...1111.",
        "...11111",
        "...1111.",
    ])

    static let moon = PixelSprite([
        "...111..",
        "..1111..",
        ".1111...",
        ".1111...",
        ".1111...",
        "..1111..",
        "...111..",
        "........",
    ])

    static let question = PixelSprite([
        "..1111..",
        ".11..11.",
        ".....11.",
        "....11..",
        "...11...",
        "...11...",
        "........",
        "...11...",
    ])
}
