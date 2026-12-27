import SwiftUI

/// A labelled 1–5 scale: one row, five taps' worth of options, **one tap to answer**.
///
/// This replaced an earlier tap-to-cycle chip. Cycling looks cute and costs up
/// to five taps per chip — with four day-parts that is twenty taps for one card,
/// which blows the whole check-in's time budget. Direct selection is four taps
/// for the same card.
///
/// **Two visual channels, not one.** Level is shown by fill depth *and* by an
/// explicit numeral, because four or five steps of a pastel fill are not
/// distinguishable on a small control in a dark room — which is the exact
/// condition this app is used in.
struct IntensityScaleRow: View {
    @Environment(\.palette) private var palette

    let label: String
    let accent: Color
    @Binding var level: Int?

    /// Shown under the numerals, e.g. "wired" / "exhausted".
    var lowLabel: String? = nil
    var highLabel: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label)
                    .font(WPFont.bodyBold)
                    .foregroundStyle(palette.ink)
                Spacer()
                if level != nil {
                    Button {
                        level = nil
                    } label: {
                        Text("clear")
                            .font(WPFont.caption)
                            .foregroundStyle(palette.inkSoft)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear \(label)")
                }
            }

            HStack(spacing: WPMetrics.chipSpacing) {
                ForEach(1...5, id: \.self) { value in
                    levelButton(value)
                }
            }

            if let lowLabel, let highLabel {
                HStack {
                    Text(lowLabel)
                    Spacer()
                    Text(highLabel)
                }
                .font(WPFont.caption)
                .foregroundStyle(palette.inkSoft)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(level.map { "\($0) of 5" } ?? "not set")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: level = min(5, (level ?? 0) + 1)
            case .decrement:
                let next = (level ?? 0) - 1
                level = next < 1 ? nil : next
            @unknown default: break
            }
        }
    }

    @ViewBuilder
    private func levelButton(_ value: Int) -> some View {
        let isSelected = level == value
        // Fill deepens with level so the row reads as a gradient at a glance,
        // while the numeral keeps it unambiguous.
        let depth = 0.25 + (Double(value) / 5.0) * 0.75

        Button {
            level = isSelected ? nil : value
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(accent.opacity(isSelected ? depth : (palette.isDark ? 0.12 : 0.16)))

                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(
                        isSelected ? accent : palette.inkSoft.opacity(0.3),
                        lineWidth: isSelected ? 3 : 1
                    )

                Text("\(value)")
                    .font(WPFont.chipNumeral)
                    .foregroundStyle(
                        isSelected
                            ? palette.foreground(on: accent.opacity(depth))
                            : palette.inkSoft
                    )
            }
            .frame(maxWidth: .infinity)
            .frame(height: WPMetrics.minTapTarget)
        }
        .buttonStyle(.plain)
    }
}

/// A toggleable chip. Used for anything multi-select and unweighted:
/// caffeine hours, food items, exercise types, symptom types.
struct PixelChip: View {
    @Environment(\.palette) private var palette

    let title: String
    let accent: Color
    var isOn: Bool
    var sprite: PixelSprite? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let sprite {
                    PixelSpriteView(
                        sprite: sprite,
                        primary: isOn ? palette.foreground(on: accent) : accent
                    )
                    .frame(width: 14, height: 14)
                }
                Text(title)
                    .font(WPFont.body)
                    .lineLimit(1)
            }
            .foregroundStyle(isOn ? palette.foreground(on: accent) : palette.ink)
            .padding(.horizontal, 14)
            .frame(minHeight: WPMetrics.minTapTarget)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(isOn ? accent : accent.opacity(palette.isDark ? 0.12 : 0.16))
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(
                            isOn ? accent : palette.inkSoft.opacity(0.3),
                            lineWidth: isOn ? 3 : 1
                        )
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
    }
}

/// A count chip that cycles 0 → 1 → 2 → 3 → 0 on tap, with a long-press to clear.
///
/// Used for caffeine hours, where the question is "how many drinks in this hour"
/// and the answer is almost always 0 or 1 — so cycling costs one tap in the
/// common case, unlike on a 1–5 scale.
struct CountChip: View {
    @Environment(\.palette) private var palette

    let title: String
    let accent: Color
    @Binding var count: Int
    var maxCount: Int = 3

    var body: some View {
        Button {
            count = count >= maxCount ? 0 : count + 1
        } label: {
            VStack(spacing: 2) {
                Text(title)
                    .font(WPFont.caption)
                if count > 0 {
                    Text("\(count)")
                        .font(WPFont.chipNumeral)
                }
            }
            .foregroundStyle(count > 0 ? palette.foreground(on: accent) : palette.inkSoft)
            .frame(maxWidth: .infinity)
            .frame(height: WPMetrics.minTapTarget)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(count > 0
                              ? accent.opacity(0.35 + Double(count) / Double(maxCount) * 0.65)
                              : accent.opacity(palette.isDark ? 0.10 : 0.14))
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(count > 0 ? accent : palette.inkSoft.opacity(0.25),
                                      lineWidth: count > 0 ? 3 : 1)
                }
            }
        }
        .buttonStyle(.plain)
        .onLongPressGesture { count = 0 }
        .accessibilityLabel(title)
        .accessibilityValue(count == 0 ? "none" : "\(count)")
    }
}
