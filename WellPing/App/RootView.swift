import SwiftUI

struct RootView: View {
    @Environment(DeepLinks.self) private var deepLinks
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection: Int
    @State private var whatsNew = WhatsNewCenter.shared

    init(initialTab: Int = 0) {
        _selection = State(initialValue: initialTab)
    }

    private let tabs: [(String, String)] = [
        ("Today", "drop.fill"),
        ("History", "calendar"),
        ("Insights", "chart.bar.fill"),
        ("Histograms", "chart.bar.xaxis"),
        ("Settings", "gearshape.fill"),
    ]

    var body: some View {
        ZStack(alignment: .top) {
            TabView(selection: $selection) {
                TankView().tag(0)
                CalendarView().tag(1)
                InsightsView().tag(2)
                HistogramsView().tag(3)
                SettingsView().tag(4)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()

            TopTabBar(tabs: tabs, selection: $selection)
        }
        .wpPalette(.light)
        // Every route presents from Today, so bring it on screen first. On a
        // cold launch the tap can land before this view exists.
        .onAppear {
            if deepLinks.pending != nil { selection = 0 }
            // A notification tap goes straight to its check-in; the sheet waits.
            if deepLinks.pending == nil { whatsNew.presentIfUnseen() }
        }
        .onChange(of: deepLinks.requestID) { _, _ in
            selection = 0
        }
        // Marked unseen in Settings → shows again next time the app comes forward.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, deepLinks.pending == nil { whatsNew.presentIfUnseen() }
        }
        .sheet(isPresented: $whatsNew.isPresented, onDismiss: { whatsNew.markSeen() }) {
            WhatsNewSheet(onShowInsights: { selection = 2 })
                .wpPalette(.light)
        }
    }
}

/// A transparent, floating top navigation bar. Sits over the sky in place of the
/// old bottom tab bar, so the top of the screen isn't dead space.
struct TopTabBar: View {
    @Environment(\.palette) private var palette
    let tabs: [(String, String)]
    @Binding var selection: Int

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(tabs.enumerated()), id: \.offset) { index, tab in
                Button {
                    selection = index
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: tab.1)
                            .font(.system(size: 16))
                        Text(tab.0)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                    }
                    .foregroundStyle(selection == index ? palette.deepWater : palette.inkSoft)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background {
                        if selection == index {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(palette.foam.opacity(0.7))
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(palette.deepWater.opacity(0.2), lineWidth: 1)
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
    }
}

extension View {
    /// Reserves room at the top of a screen's scrollable content so the first
    /// item clears the floating `TopTabBar` (~62pt).
    func topBarInset() -> some View {
        padding(.top, 62)
    }
}
