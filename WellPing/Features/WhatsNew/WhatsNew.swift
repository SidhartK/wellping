import SwiftUI
import Observation

/// The one-time "what's new" sheet.
///
/// To announce a future update, change `currentID` and `items`: everyone whose
/// stored id differs sees the sheet once more. Settings → What's new can mark
/// it unseen again (it then reappears the next time the app opens) or show it
/// on the spot.
enum WhatsNew {
    static let currentID = "2026-11-fatigue"
    static let title = "fatigue, measured better"

    struct Item: Identifiable {
        var id: String { title }
        let symbol: String
        let title: String
        let bullets: [String]
    }

    static let items: [Item] = [
        Item(
            symbol: "moon.zzz.fill",
            title: "Fatigue = time tired or napping",
            bullets: ["Overlaps count once", "Sleep and dizziness no longer count"]
        ),
        Item(
            symbol: "sun.max.fill",
            title: "New: Alert %",
            bullets: ["Share of waking hours you were alert"]
        ),
        Item(
            symbol: "chart.bar.fill",
            title: "Fatigue card in Insights",
            bullets: [
                "How often you have a tired day (\(TiredDay.label)+)",
                "Average hours on either side of \(TiredDay.label)",
                "Your alert %",
            ]
        ),
        Item(
            symbol: "point.3.connected.trianglepath.dotted",
            title: "What goes with a tired day",
            bullets: [
                "Unlocks after \(FatigueOnsetEngine.minimumSample) complete days",
                "Compares sleep, sleep debt, caffeine, exercise and iron",
            ]
        ),
    ]
}

/// Observable owner of the sheet's state. `AppSettings` properties are
/// computed from UserDefaults, which Observation cannot see, so the seen flag
/// lives here as a stored property and writes through.
@Observable
final class WhatsNewCenter {
    static let shared = WhatsNewCenter()

    var isPresented = false

    /// Stored (and therefore observed); persisted on every change.
    var hasSeenCurrent: Bool {
        didSet { settings.lastSeenWhatsNew = hasSeenCurrent ? WhatsNew.currentID : nil }
    }

    @ObservationIgnored private let settings: AppSettings

    init(settings: AppSettings = .shared) {
        self.settings = settings
        hasSeenCurrent = settings.lastSeenWhatsNew == WhatsNew.currentID
    }

    func presentIfUnseen() {
        #if DEBUG
        // Screenshot and QA runs drive the UI by launch argument; a sheet would cover it.
        if ProcessInfo.processInfo.arguments.contains("-skipWhatsNew") { return }
        #endif
        if !hasSeenCurrent { isPresented = true }
    }

    func showNow() { isPresented = true }

    func markSeen() { hasSeenCurrent = true }
}

struct WhatsNewSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    /// Jumps to Insights; the sheet dismisses itself first.
    var onShowInsights: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    VStack(spacing: 10) {
                        SlimeMascot(size: 84)
                        Text("what's new")
                            .font(WPFont.caption)
                            .foregroundStyle(palette.inkSoft)
                        Text(WhatsNew.title)
                            .font(WPFont.screenTitle)
                            .foregroundStyle(palette.ink)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 36)

                    ForEach(WhatsNew.items) { item in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: item.symbol)
                                .font(.system(size: 16))
                                .foregroundStyle(palette.fatigue)
                                .frame(width: 32, height: 32)
                                .background(Circle().fill(palette.fatigue.opacity(0.16)))
                            VStack(alignment: .leading, spacing: 8) {
                                Text(item.title)
                                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                                    .foregroundStyle(palette.ink)
                                ForEach(item.bullets, id: \.self) { bullet in
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        Text("•")
                                        Text(bullet)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .font(WPFont.caption)
                                    .foregroundStyle(palette.inkSoft)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }

            VStack(spacing: 10) {
                PixelButton(title: "Show me in Insights") {
                    dismiss()
                    onShowInsights()
                }
                PixelButton(title: "Got it", style: .secondary) {
                    dismiss()
                }
                Text("You can see this again from Settings → What's new.")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.inkSoft)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .background(palette.foam.ignoresSafeArea())
    }
}
