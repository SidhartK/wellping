import SwiftUI

/// The mood picker: eight feelings as chunky tiles, one tap.
///
/// Shared by the quick "how are you?" sheet and the check-in mood card, so mood
/// looks and behaves the same wherever it's logged.
struct EmotionPicker: View {
    @Environment(\.palette) private var palette
    var selected: Emotion?
    var onPick: (Emotion) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(Emotion.allCases, id: \.self) { emotion in
                tile(emotion)
            }
        }
    }

    private func tile(_ emotion: Emotion) -> some View {
        let isSelected = selected == emotion
        return Button {
            onPick(emotion)
        } label: {
            VStack(spacing: 6) {
                Image(systemName: emotion.symbol)
                    .font(.system(size: 22))
                    .foregroundStyle(emotion.color.contrastingInk)
                Text(emotion.label)
                    .font(WPFont.caption)
                    .foregroundStyle(emotion.color.contrastingInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background {
                RoundedRectangle(cornerRadius: 14)
                    .fill(emotion.color)
                    .shadow(color: .black.opacity(0.08), radius: 0, x: 0, y: 2)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(palette.ink, lineWidth: isSelected ? 3 : 0)
            }
            .scaleEffect(isSelected ? 1.05 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(emotion.label)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

/// The "how are you right now?" quick sheet. One tap logs a timestamped mood
/// and dismisses — the whole point is that it's faster than a check-in.
struct QuickMoodSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.logStore) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var justLogged: Emotion?

    var body: some View {
        VStack(spacing: 20) {
            Capsule()
                .fill(palette.inkSoft.opacity(0.4))
                .frame(width: 40, height: 5)
                .padding(.top, 10)

            SlimeMascot(size: 72)

            Text(justLogged == nil ? "How are you right now?" : "logged — \(justLogged!.label.lowercased())")
                .font(WPFont.cardTitle)
                .foregroundStyle(palette.ink)

            EmotionPicker(selected: justLogged) { emotion in
                store?.logMood(emotion)
                justLogged = emotion
                // Brief confirmation, then close, so it feels like one tap.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { dismiss() }
            }
            .padding(.horizontal, 16)

            Text("logs the moment — check in fully whenever you like")
                .font(WPFont.caption)
                .foregroundStyle(palette.inkSoft)

            Spacer(minLength: 8)
        }
        .padding(.bottom, 16)
        .background(palette.foam.ignoresSafeArea())
    }
}

extension Color {
    /// Dark or light ink, whichever reads on this fill.
    var contrastingInk: Color {
        estimatedLuminance > 0.6 ? Color(hex: 0x2B3950) : .white
    }
}
