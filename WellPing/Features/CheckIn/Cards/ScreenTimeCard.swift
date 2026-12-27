import SwiftUI

/// Phone use: show today's Screen Time (via a sandboxed report), then type it in.
///
/// Apple will display the number inside `DeviceActivityReport` but will not let
/// the app read it into SwiftData. So the card puts the report and the entry
/// field next to each other — look up, then enter.
struct ScreenTimeCard: View {
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL
    @Bindable var draft: CheckInDraft

    @State private var isAuthorized = ScreenTimeAuth.isAuthorized
    @State private var isRequesting = false
    @State private var authFailed = false

    private var accent: Color { palette.steps }
    private let settings = AppSettings.shared

    private var hoursBinding: Binding<Int> {
        Binding(
            get: { (draft.screenTimeMinutes ?? 0) / 60 },
            set: { hours in
                let minutes = (draft.screenTimeMinutes ?? 0) % 60
                draft.screenTimeMinutes = max(0, min(24 * 60, hours * 60 + minutes))
            }
        )
    }

    private var minutesBinding: Binding<Int> {
        Binding(
            get: { (draft.screenTimeMinutes ?? 0) % 60 },
            set: { minutes in
                let hours = (draft.screenTimeMinutes ?? 0) / 60
                draft.screenTimeMinutes = max(0, min(24 * 60, hours * 60 + minutes))
            }
        )
    }

    var body: some View {
        CheckInCardScaffold(
            kind: .screenTime,
            subtitle: screenTimeSubtitle,
            draft: draft
        ) {
            VStack(alignment: .leading, spacing: 14) {
                reportSection

                Divider().opacity(0.35)

                Text("your entry")
                    .font(WPFont.caption)
                    .foregroundStyle(palette.inkSoft)

                HStack(spacing: 10) {
                    Text(draft.screenTimeMinutes.map(Self.label) ?? "—")
                        .font(WPFont.bigNumeral)
                        .foregroundStyle(palette.ink)
                    Spacer()
                    if draft.screenTimeMinutes != nil {
                        Button("clear") { draft.screenTimeMinutes = nil }
                            .font(WPFont.caption)
                            .foregroundStyle(palette.inkSoft)
                            .buttonStyle(.plain)
                    }
                }

                HStack(spacing: 12) {
                    stepper(title: "hours", range: 0...16, value: hoursBinding)
                    stepper(title: "min", range: 0...55, step: 5, value: minutesBinding)
                }
            }
        }
        .onAppear { isAuthorized = ScreenTimeAuth.isAvailable && ScreenTimeAuth.isAuthorized }
    }

    // MARK: Report

    @ViewBuilder
    private var reportSection: some View {
        if !ScreenTimeAuth.isAvailable {
            unavailableSection
        } else if isAuthorized, let dayStart = reportDayStart {
            ScreenTimeReportHost(dayStart: dayStart)
                .id(draft.dayKey)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(authFailed
                      ? "Screen Time permission was denied. You can still enter a number below, or enable access in Settings → Screen Time."
                      : "Allow Screen Time access to show this day's total above the entry field.")
                    .font(WPFont.caption)
                    .foregroundStyle(palette.inkSoft)

                PixelButton(
                    title: isRequesting ? "Asking…" : "Show my Screen Time",
                    style: .secondary,
                    accent: accent
                ) {
                    Task {
                        isRequesting = true
                        let ok = await ScreenTimeAuth.request()
                        isAuthorized = ok
                        authFailed = !ok
                        isRequesting = false
                    }
                }
                .disabled(isRequesting)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(accent.opacity(palette.isDark ? 0.10 : 0.14))
            }
        }
    }

    /// This build has no Screen Time report: send the user to Settings to look
    /// the number up, then they enter it below.
    private var unavailableSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("This version can't show Screen Time here. Check it in Settings → Screen Time, then enter it below.")
                .font(WPFont.caption)
                .foregroundStyle(palette.inkSoft)

            PixelButton(title: "Open Screen Time", style: .secondary, accent: accent) {
                openURL(ScreenTimeAuth.screenTimeSettingsURL) { accepted in
                    if !accepted { openURL(ScreenTimeAuth.appSettingsURL) }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(accent.opacity(palette.isDark ? 0.10 : 0.14))
        }
    }

    private func stepper(title: String, range: ClosedRange<Int>, step: Int = 1, value: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(WPFont.caption)
                .foregroundStyle(palette.inkSoft)
            HStack(spacing: 8) {
                Button {
                    value.wrappedValue = max(range.lowerBound, value.wrappedValue - step)
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.title2)
                        .foregroundStyle(accent)
                }
                .buttonStyle(.plain)

                Text("\(value.wrappedValue)")
                    .font(WPFont.bodyBold)
                    .foregroundStyle(palette.ink)
                    .frame(minWidth: 28)

                Button {
                    value.wrappedValue = min(range.upperBound, value.wrappedValue + step)
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.title2)
                        .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(accent.opacity(palette.isDark ? 0.12 : 0.16))
            }
        }
    }

    /// The phone's calendar midnight for this day key — Screen Time is segmented
    /// on the device calendar, not on WellPing's lived-zone day.
    private var reportDayStart: Date? {
        DayKey.deviceCalendarStart(of: draft.dayKey)
    }

    private var isBackfill: Bool {
        draft.dayKey != settings.todayKey
    }

    private var screenTimeSubtitle: String {
        let day = isBackfill ? DayKey.displayLabel(for: draft.dayKey) : "today"
        return "See Screen Time for \(day), then enter it below — Apple won't let the app save it for you."
    }

    static func label(_ minutes: Int) -> String {
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 { return "\(rest)m" }
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }
}
