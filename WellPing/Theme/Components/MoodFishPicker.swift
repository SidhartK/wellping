import SwiftUI

/// The 1–5 mood picker: five fish, one tap.
///
/// Mood is the app's main outcome variable and the first card in the flow, so it
/// gets the cheapest possible interaction — a single tap that auto-advances.
/// The five fish differ in *silhouette*, not only in tint, so the scale is
/// readable without relying on hue.
struct MoodFishPicker: View {
    @Environment(\.palette) private var palette

    @Binding var mood: Int?
    var onSelect: ((Int) -> Void)? = nil

    private let labels = ["awful", "low", "ok", "good", "great"]

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 6) {
                ForEach(1...5, id: \.self) { value in
                    fishButton(value)
                }
            }

            if let mood {
                Text(labels[mood - 1])
                    .font(WPFont.bodyBold)
                    .foregroundStyle(palette.ink)
                    .transition(.opacity)
            } else {
                Text("tap a fish")
                    .font(WPFont.caption)
                    .foregroundStyle(palette.inkSoft)
            }
        }
        .animation(.snappy(duration: 0.2), value: mood)
    }

    @ViewBuilder
    private func fishButton(_ value: Int) -> some View {
        let isSelected = mood == value
        // Tint ramps across the scale so the row reads as a gradient, while the
        // face shapes carry the actual meaning.
        let tint = palette.mood.opacity(0.45 + Double(value) / 5 * 0.55)

        Button {
            mood = value
            onSelect?(value)
        } label: {
            VStack(spacing: 4) {
                // Unselected fish stay clearly visible — the expression is the
                // point, and greying the whole row out until a tap makes the
                // scale read as disabled. The selection ring and scale-up
                // distinguish the chosen one, not opacity.
                PixelSpriteView(
                    sprite: Sprites.moodFaces[value - 1],
                    primary: isSelected ? tint : palette.mood.opacity(0.7),
                    outline: isSelected ? palette.deepWater : palette.inkSoft.opacity(0.6)
                )
                .frame(height: 52)

                Text("\(value)")
                    .font(WPFont.chipNumeral)
                    .foregroundStyle(isSelected ? palette.ink : palette.inkSoft.opacity(0.6))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .fill(isSelected ? palette.mood.opacity(0.18) : .clear)
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(isSelected ? palette.mood : .clear, lineWidth: 3)
                    }
            }
            .scaleEffect(isSelected ? 1.06 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Mood \(value), \(labels[value - 1])")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

/// A fish that swims across the screen. Shown once on check-in completion.
struct SwimmingFish: View {
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var color: Color? = nil
    @State private var progress: CGFloat = -0.2

    var body: some View {
        GeometryReader { geo in
            PixelSpriteView(
                sprite: Sprites.fish,
                primary: color ?? palette.water,
                outline: palette.deepWater
            )
            .frame(width: 72, height: 48)
            .offset(
                x: progress * (geo.size.width + 100),
                y: sin(progress * .pi * 2) * 12
            )
        }
        .frame(height: 48)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            guard !reduceMotion else {
                progress = 0.4
                return
            }
            withAnimation(.linear(duration: 2.4)) { progress = 1.1 }
        }
    }
}
