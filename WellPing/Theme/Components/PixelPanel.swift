import SwiftUI

/// A card with the chunky 8-bit bevel: thick border plus a one-pixel inner
/// highlight along the top edge.
///
/// The bevel is doing real work in dark mode, where `shallow` and `foam` sit
/// only a small luminance step apart — without the border, stacked cards read
/// as one flat surface.
struct PixelPanel<Content: View>: View {
    @Environment(\.palette) private var palette

    var accent: Color? = nil
    var padding: CGFloat = WPMetrics.cardPadding
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: WPMetrics.cornerRadius)
                        .fill(palette.foam)

                    RoundedRectangle(cornerRadius: WPMetrics.cornerRadius)
                        .strokeBorder(
                            (accent ?? palette.deepWater).opacity(palette.isDark ? 0.9 : 0.35),
                            lineWidth: WPMetrics.borderWidth
                        )

                    // Inner top highlight — the "lit from above" bevel.
                    RoundedRectangle(cornerRadius: WPMetrics.cornerRadius - 2)
                        .inset(by: WPMetrics.borderWidth)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    .white.opacity(palette.isDark ? 0.10 : 0.9),
                                    .clear,
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                }
            }
    }
}

/// A pixel-styled button. Pressing drops it 2pt into its own shadow.
struct PixelButton: View {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    enum Style { case primary, secondary, ghost }

    let title: String
    var style: Style = .primary
    var accent: Color? = nil
    var icon: PixelSprite? = nil
    let action: () -> Void

    @State private var isPressed = false

    private var fill: Color {
        switch style {
        case .primary:   return accent ?? palette.water
        case .secondary: return palette.foam
        case .ghost:     return .clear
        }
    }

    private var titleColor: Color {
        switch style {
        case .primary:   return palette.foreground(on: fill)
        case .secondary: return palette.ink
        case .ghost:     return palette.inkSoft
        }
    }

    /// The chunky offset that makes a pixel button look like a physical key.
    private let depth: CGFloat = 4

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon {
                    PixelSpriteView(sprite: icon, primary: titleColor)
                        .frame(width: 16, height: 16)
                }
                Text(title)
                    .font(WPFont.bodyBold)
            }
            .foregroundStyle(titleColor)
            .frame(maxWidth: .infinity)
            .frame(minHeight: WPMetrics.minTapTarget)
            .padding(.horizontal, 16)
            .background {
                // Sharp-cornered button sitting on a solid "shadow" block below
                // it. Pressing sinks the face onto the block — the classic 8-bit
                // key press, no blur anywhere.
                ZStack {
                    if style != .ghost {
                        Rectangle()
                            .fill(palette.deepWater.opacity(0.5))
                            .offset(y: depth)
                    }
                    Rectangle()
                        .fill(fill)
                        .overlay {
                            if style != .ghost {
                                Rectangle().strokeBorder(palette.deepWater.opacity(0.6),
                                                         lineWidth: 2)
                            }
                        }
                }
            }
            .offset(y: isPressed ? depth : 0)
            .opacity(isEnabled ? 1 : 0.4)
            .padding(.bottom, depth)
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in isPressed = true }
                .onEnded { _ in isPressed = false }
        )
    }
}
