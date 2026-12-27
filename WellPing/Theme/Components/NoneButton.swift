import SwiftUI

/// The "nothing to report" control.
///
/// **Why this is its own component and not a styled `Button`.** The first
/// version was a dashed grey outline with `inkSoft` text and `.buttonStyle(.plain)`.
/// That has three problems at once: it does not read as a button (dashed borders
/// read as placeholders everywhere else in iOS), it gives no feedback on touch
/// because `.plain` suppresses the default highlight and nothing replaced it, and
/// grey-on-translucent is the lowest-contrast thing on the card. On the card
/// where it is the *most common* answer, that is backwards.
///
/// So: a filled tint, a real border, the same press-and-sink motion as
/// `PixelButton`, a checkmark, and a selection haptic. It now looks like the
/// affordance it is.
struct NoneButton: View {
    @Environment(\.palette) private var palette

    let title: String
    let accent: Color
    let action: () -> Void

    @State private var isPressed = false

    private let depth: CGFloat = 3

    var body: some View {
        Button {
            #if canImport(UIKit)
            UISelectionFeedbackGenerator().selectionChanged()
            #endif
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 14, weight: .semibold))
                Text(title)
                    .font(WPFont.bodyBold)
            }
            .foregroundStyle(palette.ink)
            .frame(maxWidth: .infinity)
            .frame(minHeight: WPMetrics.minTapTarget)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: WPMetrics.cornerRadius)
                        .fill(palette.deepWater.opacity(0.35))
                        .offset(y: depth)
                    RoundedRectangle(cornerRadius: WPMetrics.cornerRadius)
                        .fill(accent.opacity(palette.isDark ? 0.28 : 0.34))
                        .overlay {
                            RoundedRectangle(cornerRadius: WPMetrics.cornerRadius)
                                .strokeBorder(accent.opacity(0.9), lineWidth: 2)
                        }
                }
            }
            .offset(y: isPressed ? depth : 0)
            .padding(.bottom, depth)
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !isPressed else { return }
                    withAnimation(.easeOut(duration: 0.08)) { isPressed = true }
                }
                .onEnded { _ in
                    withAnimation(.easeOut(duration: 0.12)) { isPressed = false }
                }
        )
        .accessibilityHint("Records that you had none today.")
    }
}
