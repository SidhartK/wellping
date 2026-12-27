import SwiftUI

/// A span of the day, in fractional hours (e.g. 14.5 = 2:30pm).
///
/// Hours may exceed 24 for a span that runs past midnight — a 22→26 span is
/// 10pm to 2am, which is how `SignalPersistence` writes it and how it reads back.
struct HourSpan: Identifiable, Hashable {
    let id: UUID
    var start: Double
    var end: Double

    init(id: UUID = UUID(), start: Double, end: Double) {
        self.id = id
        self.start = start
        self.end = end
    }

    var lo: Double { min(start, end) }
    var hi: Double { max(start, end) }
    var hours: Double { hi - lo }

    /// Normalized so `start <= end`, which every editing gesture wants.
    var sorted: HourSpan { HourSpan(id: id, start: lo, end: hi) }
}

/// Paint stretches of a day by dragging, then fix them up by the quarter hour.
///
/// On flight days, pass `travel` so the track splits into departure-zone clocks,
/// an unlabeled in-air band, then arrival-zone clocks.
struct SpanEditor: View {
    @Environment(\.palette) private var palette

    @Binding var spans: [HourSpan]
    var accent: Color
    /// Visible range. Defaults to the waking day, 6am → midnight.
    var startHour: Double = 6
    var spanHours: Double = 18
    /// Copy for the empty state, since "tired" and "coffee" want different words.
    var emptyHint: String = "drag across the timeline to add a stretch"
    /// When set on a flight day, the track splits into depart zone · flight · arrive zone.
    var travel: TravelDayContext? = nil

    @State private var dragging: HourSpan?
    @State private var draggingEdge: EdgeDrag?
    @State private var selection: UUID?

    private let snap: Double = 0.25
    private let trackHeight: CGFloat = 88
    private let labelEvery = 3

    private var segments: [DayTrackSegment] {
        travel?.trackSegments(startHour: startHour, spanHours: spanHours) ?? []
    }

    private struct EdgeDrag {
        let id: UUID
        let isStart: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geo in
                track(width: geo.size.width)
            }
            .frame(height: trackHeight)

            if spans.isEmpty {
                Text(emptyHint)
                    .font(WPFont.caption)
                    .foregroundStyle(palette.inkSoft)
            } else {
                spanList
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

            ForEach(displaySpans) { span in
                spanBar(span, width: width)
            }

            tickLabels(width: width)
            segmentHeaders(width: width)
        }
        .contentShape(Rectangle())
        .gesture(paintGesture(width: width))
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

    private var displaySpans: [HourSpan] {
        dragging.map { spans + [$0] } ?? spans
    }

    private func spanBar(_ span: HourSpan, width: CGFloat) -> some View {
        let x0 = x(for: max(startHour, span.lo), width: width)
        let x1 = x(for: min(startHour + spanHours, span.hi), width: width)
        let isSelected = selection == span.id
        let barHeight: CGFloat = trackHeight - 40

        return ZStack {
            RoundedRectangle(cornerRadius: 7)
                .fill(accent.opacity(isSelected ? 0.95 : 0.8))
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(palette.ink.opacity(isSelected ? 0.55 : 0), lineWidth: 2)
                }

            if x1 - x0 > 54 {
                Text("\(label(for: span.lo, short: true))–\(label(for: span.hi, short: true))")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.foreground(on: accent))
            }
        }
        .frame(width: max(8, x1 - x0), height: barHeight)
        .overlay(alignment: .leading) { edgeHandle(span, isStart: true, width: width) }
        .overlay(alignment: .trailing) { edgeHandle(span, isStart: false, width: width) }
        .position(x: (x0 + x1) / 2, y: barHeight / 2 + 18)
        .onTapGesture {
            selection = isSelected ? nil : span.id
        }
        .accessibilityLabel("Stretch from \(label(for: span.lo)) to \(label(for: span.hi))")
    }

    @ViewBuilder
    private func edgeHandle(_ span: HourSpan, isStart: Bool, width: CGFloat) -> some View {
        if selection == span.id, dragging == nil {
            Capsule()
                .fill(palette.foam)
                .overlay { Capsule().strokeBorder(palette.ink.opacity(0.4), lineWidth: 1.5) }
                .frame(width: 12, height: 28)
                .contentShape(Rectangle().inset(by: -14))
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { value in
                            draggingEdge = EdgeDrag(id: span.id, isStart: isStart)
                            moveEdge(of: span.id, isStart: isStart, to: value.location.x, width: width)
                        }
                        .onEnded { _ in
                            draggingEdge = nil
                            normalize(span.id)
                        }
                )
        }
    }

    // MARK: - Gestures

    private func paintGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                guard draggingEdge == nil else { return }
                let a = snapped(hour(for: value.startLocation.x, width: width))
                let b = snapped(hour(for: value.location.x, width: width))
                if dragging == nil {
                    dragging = HourSpan(start: a, end: b)
                } else {
                    dragging?.end = b
                }
            }
            .onEnded { _ in
                defer { dragging = nil }
                guard let d = dragging, d.hours >= snap else { return }
                let new = HourSpan(start: d.lo, end: d.hi)
                spans.append(new)
                selection = new.id
            }
    }

    private func moveEdge(of id: UUID, isStart: Bool, to x: CGFloat, width: CGFloat) {
        guard let index = spans.firstIndex(where: { $0.id == id }) else { return }
        let value = snapped(hour(for: x, width: width))
        if isStart {
            spans[index].start = min(value, spans[index].end - snap)
        } else {
            spans[index].end = max(value, spans[index].start + snap)
        }
    }

    private func normalize(_ id: UUID) {
        guard let index = spans.firstIndex(where: { $0.id == id }) else { return }
        spans[index] = spans[index].sorted
    }

    // MARK: - Numeric editing

    private var spanList: some View {
        VStack(spacing: 6) {
            ForEach(spans.sorted { $0.lo < $1.lo }) { span in
                spanRow(span)
            }
        }
    }

    @ViewBuilder
    private func spanRow(_ span: HourSpan) -> some View {
        let isSelected = selection == span.id

        VStack(spacing: 8) {
            Button {
                selection = isSelected ? nil : span.id
            } label: {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(accent)
                        .frame(width: 10, height: 10)
                    Text("\(label(for: span.lo)) – \(label(for: span.hi))")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(palette.ink)
                    Text(durationLabel(span))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.inkSoft)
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
                    nudgeRow(span, isStart: true)
                    nudgeRow(span, isStart: false)
                    Button {
                        spans.removeAll { $0.id == span.id }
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

    private func nudgeRow(_ span: HourSpan, isStart: Bool) -> some View {
        let value = isStart ? span.lo : span.hi
        return HStack(spacing: 8) {
            Text(isStart ? "from" : "to")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(palette.inkSoft)
                .frame(width: 34, alignment: .leading)

            nudgeButton("−15", span: span, isStart: isStart, delta: -snap)
            nudgeButton("−1h", span: span, isStart: isStart, delta: -1)

            Text(label(for: value))
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.ink)
                .frame(minWidth: 66)

            nudgeButton("+1h", span: span, isStart: isStart, delta: 1)
            nudgeButton("+15", span: span, isStart: isStart, delta: snap)
        }
    }

    private func nudgeButton(_ title: String, span: HourSpan, isStart: Bool, delta: Double) -> some View {
        Button {
            nudge(span.id, isStart: isStart, by: delta)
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

    private func nudge(_ id: UUID, isStart: Bool, by delta: Double) {
        guard let index = spans.firstIndex(where: { $0.id == id }) else { return }
        var span = spans[index].sorted
        if isStart {
            span.start = min(max(startHour - 6, span.start + delta), span.end - snap)
        } else {
            span.end = max(min(startHour + spanHours + 6, span.end + delta), span.start + snap)
        }
        spans[index] = span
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

    private func durationLabel(_ span: HourSpan) -> String {
        let minutes = Int((span.hours * 60).rounded())
        if minutes < 60 { return "\(minutes)m" }
        let hours = Double(minutes) / 60
        return hours == hours.rounded() ? "\(Int(hours))h" : String(format: "%.1fh", hours)
    }
}
