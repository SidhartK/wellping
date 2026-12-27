import SwiftUI

/// An instant on the day, in fractional hours (e.g. 14.5 = 2:30pm).
struct HourPoint: Identifiable, Hashable {
    let id: UUID
    var hour: Double

    init(id: UUID = UUID(), hour: Double) {
        self.id = id
        self.hour = hour
    }
}

/// Mark instants on a day by tapping, then nudge them by the quarter hour.
///
/// Same track language as `SpanEditor`. On flight days, pass `travel` so the
/// track splits into departure-zone clocks, an in-air band, then arrival clocks.
struct PointEditor: View {
    @Environment(\.palette) private var palette

    @Binding var points: [HourPoint]
    @Binding var selection: UUID?
    var accent: Color
    var startHour: Double = 6
    var spanHours: Double = 18
    var emptyHint: String = "tap the timeline to mark a time"
    var travel: TravelDayContext? = nil

    @State private var draggingID: UUID?

    private let snap: Double = 0.25
    private let trackHeight: CGFloat = 88
    private let labelEvery = 3
    private let markerSize: CGFloat = 18
    private let hitHours: Double = 0.35

    private var segments: [DayTrackSegment] {
        travel?.trackSegments(startHour: startHour, spanHours: spanHours) ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geo in
                track(width: geo.size.width)
            }
            .frame(height: trackHeight)

            if points.isEmpty {
                Text(emptyHint)
                    .font(WPFont.caption)
                    .foregroundStyle(palette.inkSoft)
            } else {
                pointList
            }
        }
        .onChange(of: points.map(\.id)) { _, ids in
            if let selection, !ids.contains(selection) {
                self.selection = nil
            }
        }
    }

    // MARK: - Track

    private func track(width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 10)
                .fill(palette.inkSoft.opacity(0.12))

            segmentBands(width: width)
            gridlines(width: width)

            ForEach(points) { point in
                marker(point, width: width)
            }

            tickLabels(width: width)
            segmentHeaders(width: width)
        }
        .contentShape(Rectangle())
        .gesture(tapOrDrag(width: width))
    }

    @ViewBuilder
    private func segmentBands(width: CGFloat) -> some View {
        if !segments.isEmpty {
            ForEach(segments) { segment in
                let x0 = x(for: segment.startHour, width: width)
                let x1 = x(for: segment.endHour, width: width)
                Rectangle()
                    .fill(segment.isFlight
                          ? palette.inkSoft.opacity(0.22)
                          : palette.foam.opacity(0.35))
                    .frame(width: max(1, x1 - x0), height: trackHeight - 22)
                    .position(x: (x0 + x1) / 2, y: (trackHeight - 22) / 2 + 14)
            }
        }
    }

    @ViewBuilder
    private func segmentHeaders(width: CGFloat) -> some View {
        if !segments.isEmpty {
            ForEach(segments) { segment in
                let x0 = x(for: segment.startHour, width: width)
                let x1 = x(for: segment.endHour, width: width)
                Text(segment.isFlight ? "flight" : segment.label)
                    .font(.system(size: 8, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.inkSoft)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: max(24, x1 - x0 - 4))
                    .position(x: (x0 + x1) / 2, y: 8)
            }
        }
    }

    private func gridlines(width: CGFloat) -> some View {
        let hours = Int(spanHours)
        return ZStack(alignment: .topLeading) {
            ForEach(0...hours, id: \.self) { offset in
                let hour = startHour + Double(offset)
                if segmentContaining(hour)?.isFlight != true {
                    let isMajor = Int(hour) % 3 == 0
                    Rectangle()
                        .fill(palette.inkSoft.opacity(isMajor ? 0.35 : 0.16))
                        .frame(width: isMajor ? 1.5 : 1, height: trackHeight - 30)
                        .position(x: x(for: hour, width: width), y: (trackHeight - 30) / 2 + 14)
                }
            }
        }
    }

    private func tickLabels(width: CGFloat) -> some View {
        let hours = Int(spanHours)
        return ZStack(alignment: .topLeading) {
            ForEach(0...hours, id: \.self) { offset in
                let hour = startHour + Double(offset)
                if segmentContaining(hour)?.isFlight != true, Int(hour) % labelEvery == 0 {
                    Text(label(for: hour, short: true))
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(palette.inkSoft)
                        .position(x: x(for: hour, width: width), y: trackHeight - 7)
                }
            }
        }
    }

    private func marker(_ point: HourPoint, width: CGFloat) -> some View {
        let isSelected = selection == point.id
        let barHeight: CGFloat = trackHeight - 40
        return Capsule()
            .fill(accent.opacity(isSelected ? 1 : 0.85))
            .overlay {
                Capsule()
                    .strokeBorder(palette.ink.opacity(isSelected ? 0.55 : 0), lineWidth: 2)
            }
            .frame(width: markerSize * (isSelected ? 0.55 : 0.4), height: barHeight)
            .position(x: x(for: point.hour, width: width), y: barHeight / 2 + 18)
            .accessibilityLabel("Meal at \(label(for: point.hour))")
    }

    // MARK: - Gestures

    private func tapOrDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let travel = hypot(value.translation.width, value.translation.height)
                if draggingID == nil {
                    guard travel >= 4 else { return }
                    let h = hour(for: value.startLocation.x, width: width)
                    if let id = nearestID(to: h) ?? selection {
                        draggingID = id
                        selection = id
                    }
                }
                guard let id = draggingID else { return }
                move(id, to: value.location.x, width: width)
            }
            .onEnded { value in
                defer { draggingID = nil }
                let travel = hypot(value.translation.width, value.translation.height)
                if travel < 4 {
                    handleTap(at: value.startLocation.x, width: width)
                }
            }
    }

    private func handleTap(at x: CGFloat, width: CGFloat) {
        let h = snapped(hour(for: x, width: width))
        if let id = nearestID(to: h) {
            selection = selection == id ? nil : id
            return
        }
        let point = HourPoint(hour: h)
        points.append(point)
        selection = point.id
    }

    private func nearestID(to hour: Double) -> UUID? {
        points
            .map { ($0.id, abs($0.hour - hour)) }
            .filter { $0.1 <= hitHours }
            .min { $0.1 < $1.1 }
            .map(\.0)
    }

    private func move(_ id: UUID, to x: CGFloat, width: CGFloat) {
        guard let index = points.firstIndex(where: { $0.id == id }) else { return }
        points[index].hour = snapped(hour(for: x, width: width))
    }

    // MARK: - Numeric editing

    private var pointList: some View {
        VStack(spacing: 6) {
            ForEach(points.sorted { $0.hour < $1.hour }) { point in
                pointRow(point)
            }
        }
    }

    @ViewBuilder
    private func pointRow(_ point: HourPoint) -> some View {
        let isSelected = selection == point.id

        VStack(spacing: 8) {
            Button {
                selection = isSelected ? nil : point.id
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(accent)
                        .frame(width: 10, height: 10)
                    Text(label(for: point.hour))
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(palette.ink)
                    Spacer(minLength: 0)
                    Image(systemName: isSelected ? "chevron.up" : "slider.horizontal.3")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.inkSoft)
                }
                .frame(minHeight: 34)
            }
            .buttonStyle(.plain)

            if isSelected {
                VStack(spacing: 6) {
                    nudgeRow(point)
                    Button {
                        points.removeAll { $0.id == point.id }
                        selection = nil
                    } label: {
                        Text("remove")
                            .font(WPFont.caption)
                            .foregroundStyle(palette.symptom)
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                    }
                    .buttonStyle(.plain)
                }
                .padding(8)
                .background {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(accent.opacity(palette.isDark ? 0.10 : 0.14))
                }
            }
        }
    }

    private func nudgeRow(_ point: HourPoint) -> some View {
        HStack(spacing: 8) {
            Text("at")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(palette.inkSoft)
                .frame(width: 34, alignment: .leading)

            nudgeButton("−15", point: point, delta: -snap)
            nudgeButton("−1h", point: point, delta: -1)

            Text(label(for: point.hour))
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.ink)
                .frame(minWidth: 66)

            nudgeButton("+1h", point: point, delta: 1)
            nudgeButton("+15", point: point, delta: snap)
        }
    }

    private func nudgeButton(_ title: String, point: HourPoint, delta: Double) -> some View {
        Button {
            nudge(point.id, by: delta)
        } label: {
            Text(title)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.ink)
                .frame(width: 36, height: 30)
                .background {
                    RoundedRectangle(cornerRadius: 6).fill(palette.foam.opacity(0.9))
                }
        }
        .buttonStyle(.plain)
    }

    private func nudge(_ id: UUID, by delta: Double) {
        guard let index = points.firstIndex(where: { $0.id == id }) else { return }
        let lo = startHour - 6
        let hi = startHour + spanHours + 6
        points[index].hour = min(max(lo, points[index].hour + delta), hi)
    }

    // MARK: - Geometry

    private func x(for hour: Double, width: CGFloat) -> CGFloat {
        let clamped = min(max(hour, startHour), startHour + spanHours)
        return CGFloat((clamped - startHour) / spanHours) * width
    }

    private func hour(for x: CGFloat, width: CGFloat) -> Double {
        startHour + Double(max(0, min(1, x / max(1, width)))) * spanHours
    }

    private func snapped(_ h: Double) -> Double { (h / snap).rounded() * snap }

    private func segmentContaining(_ hour: Double) -> DayTrackSegment? {
        segments.first { $0.contains(hour) }
    }

    private func label(for hour: Double, short: Bool = false) -> String {
        if let travel {
            return travel.displayClock(elapsedHour: hour, short: short)
        }
        return short ? shortClock(hour) : clock(hour)
    }

    private func shortClock(_ h: Double) -> String {
        let normalized = h.truncatingRemainder(dividingBy: 24)
        let hr = Int(normalized)
        let minutes = Int(((normalized - Double(hr)) * 60).rounded())
        let suffix = hr < 12 ? "a" : "p"
        var display = hr % 12
        if display == 0 { display = 12 }
        return minutes == 0 ? "\(display)\(suffix)" : String(format: "%d:%02d%@", display, minutes, suffix)
    }

    private func clock(_ h: Double) -> String {
        let normalized = h.truncatingRemainder(dividingBy: 24)
        let hr = Int(normalized)
        let minutes = Int(((normalized - Double(hr)) * 60).rounded())
        let suffix = hr < 12 ? "AM" : "PM"
        var display = hr % 12
        if display == 0 { display = 12 }
        return String(format: "%d:%02d %@", display, minutes, suffix)
    }
}
