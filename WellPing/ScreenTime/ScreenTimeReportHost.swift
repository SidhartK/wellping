import DeviceActivity
import FamilyControls
import SwiftUI

/// Context string shared with the `ScreenTimeReport` extension.
extension DeviceActivityReport.Context {
    static let wellPingTotal = Self("WellPing.TotalActivity")
}

/// Hosts Apple's sandboxed Screen Time report for one calendar day.
///
/// `DeviceActivityReport` is flaky when its filter is rebuilt on every parent
/// redraw (our check-in lives in a `ScrollView` with a live draft). Keep the
/// filter in `@State`, give the view a fixed height, and offer a manual reload.
struct ScreenTimeReportHost: View {
    @Environment(\.palette) private var palette

    /// Midnight of the calendar day to show.
    var dayStart: Date

    @State private var filter: DeviceActivityFilter?
    @State private var reloadToken = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(dayLabel)
                .font(WPFont.caption)
                .foregroundStyle(palette.inkSoft)

            Group {
                if let filter {
                    DeviceActivityReport(.wellPingTotal, filter: filter)
                        .id(reloadToken)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 72)

            Button {
                rebuildFilter()
                reloadToken = UUID()
            } label: {
                Text("reload Screen Time")
                    .font(WPFont.caption)
                    .foregroundStyle(palette.inkSoft)
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(palette.steps.opacity(palette.isDark ? 0.12 : 0.16))
        }
        .onAppear(perform: rebuildFilter)
        .onChange(of: dayStart) { _, _ in
            rebuildFilter()
            reloadToken = UUID()
        }
    }

    private var dayLabel: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = Calendar.current.timeZone
        f.dateFormat = "EEE MMM d"
        return "Screen Time · \(f.string(from: dayStart))"
    }

    private func rebuildFilter() {
        // Align to the device calendar day. Custom day-start hours confuse the
        // daily segmenter and often yield an empty/blank report.
        let cal = Calendar.current
        let interval = cal.dateInterval(of: .day, for: dayStart)
            ?? DateInterval(start: dayStart, duration: 24 * 3600)
        filter = DeviceActivityFilter(
            segment: .daily(during: interval),
            users: .all,
            devices: .all
        )
    }
}
