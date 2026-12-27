import DeviceActivity
import SwiftUI

/// Shared context string — must match the main app's `DeviceActivityReport` call.
extension DeviceActivityReport.Context {
    static let wellPingTotal = Self("WellPing.TotalActivity")
}

struct ActivityReport {
    let totalDuration: TimeInterval
}

/// Sums the filtered interval's usage into one duration for display.
///
/// Keep this cheap: the report extension is memory-capped (~100MB). Walking
/// every app/category often kills the process and the host shows a blank box.
struct TotalActivityReport: DeviceActivityReportScene {
    let context: DeviceActivityReport.Context = .wellPingTotal
    let content: (ActivityReport) -> TotalActivityView

    func makeConfiguration(
        representing data: DeviceActivityResults<DeviceActivityData>
    ) async -> ActivityReport {
        var total: TimeInterval = 0
        for await device in data {
            for await segment in device.activitySegments {
                total += segment.totalActivityDuration
            }
        }
        return ActivityReport(totalDuration: total)
    }
}

struct TotalActivityView: View {
    let report: ActivityReport

    var body: some View {
        // Explicit colors: the extension process does not reliably inherit the
        // host app's palette / color scheme, so `.primary` can render invisible.
        VStack(alignment: .leading, spacing: 2) {
            Text("from Screen Time")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(Color(white: 0.35))
            Text(Self.format(report.totalDuration))
                .font(.system(size: 32, weight: .bold, design: .rounded))
                .foregroundStyle(Color(white: 0.08))
                .minimumScaleFactor(0.7)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }

    private static func format(_ interval: TimeInterval) -> String {
        let totalMinutes = Int(interval / 60)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if totalMinutes <= 0 { return "0m" }
        if hours == 0 { return "\(minutes)m" }
        return minutes == 0 ? "\(hours)h" : "\(hours)h \(minutes)m"
    }
}
