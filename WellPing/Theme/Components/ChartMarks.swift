import SwiftUI
import Charts

/// Flat cap for the ends of an error bar. Sized per use with `symbolSize(CGSize)`,
/// so one shape serves vertical and horizontal whiskers.
struct ErrorBarCap: ChartSymbolShape {
    var perceptualUnitRect: CGRect { CGRect(x: 0, y: 0, width: 1, height: 1) }

    func path(in rect: CGRect) -> Path {
        Path(rect)
    }
}

/// A vertical 95% interval whisker, drawn over a bar or point at `x`.
struct ErrorBarMark<X: Plottable>: ChartContent {
    let xLabel: String
    let x: X
    let low: Double
    let high: Double
    let color: Color
    var capWidth: CGFloat = 10

    var body: some ChartContent {
        RuleMark(
            x: .value(xLabel, x),
            yStart: .value("95% CI low", low),
            yEnd: .value("95% CI high", high)
        )
        .lineStyle(StrokeStyle(lineWidth: 1.5))
        .foregroundStyle(color)

        PointMark(x: .value(xLabel, x), y: .value("95% CI low", low))
            .symbol(ErrorBarCap())
            .symbolSize(CGSize(width: capWidth, height: 1.5))
            .foregroundStyle(color)

        PointMark(x: .value(xLabel, x), y: .value("95% CI high", high))
            .symbol(ErrorBarCap())
            .symbolSize(CGSize(width: capWidth, height: 1.5))
            .foregroundStyle(color)
    }
}

/// The one-line key under a chart saying what its whiskers or bands mean.
struct ChartNote: View {
    @Environment(\.palette) private var palette
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(WPFont.caption)
            .foregroundStyle(palette.inkSoft)
            .fixedSize(horizontal: false, vertical: true)
    }
}

enum ChartFormat {
    /// An hour on the extended 0–30 scale as a short clock label ("11p", "1a").
    static func hour(_ value: Double) -> String {
        let hour = ((Int(value.rounded(.down)) % 24) + 24) % 24
        let display = hour % 12 == 0 ? 12 : hour % 12
        return "\(display)\(hour < 12 ? "a" : "p")"
    }

    static func number(_ value: Double) -> String {
        if abs(value) >= 1000 { return String(format: "%.1fk", value / 1000) }
        if value == value.rounded() { return "\(Int(value))" }
        return abs(value) < 1 ? String(format: "%.2f", value) : String(format: "%.1f", value)
    }
}
