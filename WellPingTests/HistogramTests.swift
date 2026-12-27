import XCTest
@testable import WellPing

/// Binning is where a histogram quietly lies: an off-by-one at the last edge
/// drops the maximum, a zero IQR divides by zero, a fine width on a long tail
/// produces a thousand bars. Expected values are worked by hand in comments.
final class HistogramTests: XCTestCase {

    // MARK: Width rules

    func testFreedmanDiaconisRoundsUpToANiceStep() {
        // Type-7 quartiles of 1…100 are 25.75 and 75.25, IQR 49.5:
        // 2·49.5 / 100^(1/3) = 21.3, which rounds up to 25.
        let values = (1...100).map(Double.init)
        XCTAssertEqual(Histogram.freedmanDiaconisWidth(values)!, 25, accuracy: 1e-9)
    }

    func testFreedmanDiaconisFallsBackToSturgesWhenTheMiddleIsTied() {
        // IQR is zero; Sturges gives 10 / (log2 8 + 1) = 2.5.
        let values = [0.0, 0, 0, 0, 0, 0, 0, 10]
        XCTAssertEqual(Histogram.freedmanDiaconisWidth(values)!, 2.5, accuracy: 1e-9)
    }

    func testFreedmanDiaconisHasNoWidthWithoutSpread() {
        XCTAssertNil(Histogram.freedmanDiaconisWidth([4, 4, 4]))
        XCTAssertNil(Histogram.freedmanDiaconisWidth([]))
    }

    func testNiceStep() {
        XCTAssertEqual(Histogram.niceStep(0.3), 0.5, accuracy: 1e-12)
        XCTAssertEqual(Histogram.niceStep(0.12), 0.2, accuracy: 1e-12)
        XCTAssertEqual(Histogram.niceStep(1), 1, accuracy: 1e-12)
        XCTAssertEqual(Histogram.niceStep(7), 10, accuracy: 1e-12)
        XCTAssertEqual(Histogram.niceStep(21.3), 25, accuracy: 1e-12)
    }

    func testQuantileInterpolatesLinearly() {
        XCTAssertEqual(Histogram.quantile([1, 2, 3, 4], 0.25), 1.75, accuracy: 1e-12)
        XCTAssertEqual(Histogram.quantile([1, 2, 3, 4], 1), 4, accuracy: 1e-12)
    }

    // MARK: Binning

    func testFixedBinsAreHalfOpenAndKeepTheMaximum() {
        let histogram = Histogram.make([0, 0.4, 0.5, 0.99, 1.0, 2.0], binning: .fixed(width: 0.5, origin: 0))!
        XCTAssertEqual(histogram.bins.map(\.count), [2, 2, 1, 0, 1])
        XCTAssertEqual(histogram.bins.first!.lower, 0, accuracy: 1e-12)
        XCTAssertEqual(histogram.bins.last!.upper, 2.5, accuracy: 1e-12)
        XCTAssertEqual(histogram.binWidth, 0.5, accuracy: 1e-12)
    }

    func testFixedBinsHonourTheOrigin() {
        // Mood bins centred on half-points: [0.75, 1.25), [1.25, 1.75), …
        let histogram = Histogram.make([1, 1.25, 5], binning: .fixed(width: 0.5, origin: 0.75))!
        XCTAssertEqual(histogram.bins.count, 9)
        XCTAssertEqual(histogram.bins.first!.lower, 0.75, accuracy: 1e-12)
        XCTAssertEqual(histogram.bins.last!.upper, 5.25, accuracy: 1e-12)
        XCTAssertEqual(histogram.bins.map(\.count), [1, 1, 0, 0, 0, 0, 0, 0, 1])
    }

    func testEveryFiniteValueIsCountedOnce() {
        let values = [3.2, 7.9, 1.1, 5.5, .nan, .infinity, 9.0, 2.2, 2.2]
        let histogram = Histogram.make(values)!
        XCTAssertEqual(histogram.bins.map(\.count).reduce(0, +), 7)
        XCTAssertEqual(histogram.summary.n, 7)
        XCTAssertLessThanOrEqual(histogram.range.lowerBound, 1.1)
        XCTAssertGreaterThan(histogram.range.upperBound, 9.0)
    }

    func testBinsAreContiguous() {
        let histogram = Histogram.make((0..<50).map { sin(Double($0)) * 10 })!
        for (a, b) in zip(histogram.bins, histogram.bins.dropFirst()) {
            XCTAssertEqual(a.upper, b.lower, accuracy: 1e-9)
        }
    }

    func testConstantSampleIsOneBin() {
        let histogram = Histogram.make([3, 3, 3])!
        XCTAssertEqual(histogram.bins.count, 1)
        XCTAssertEqual(histogram.bins[0].count, 3)
        XCTAssertEqual(histogram.bins[0].lower, 3, accuracy: 1e-12)
    }

    func testBinCountIsCapped() {
        let values = (0...1000).map(Double.init)
        let histogram = Histogram.make(values, binning: .fixed(width: 1, origin: 0), maximumBins: 30)!
        XCTAssertLessThanOrEqual(histogram.bins.count, 30)
        XCTAssertEqual(histogram.bins.map(\.count).reduce(0, +), 1001)
    }

    func testEmptySampleHasNoHistogram() {
        XCTAssertNil(Histogram.make([]))
        XCTAssertNil(Histogram.make([.nan]))
    }

    func testSummaryMatchesStats() {
        let values = [2.0, 4, 4, 4, 5, 5, 7, 9]
        let histogram = Histogram.make(values)!
        XCTAssertEqual(histogram.summary.mean, 5, accuracy: 1e-12)
        XCTAssertEqual(histogram.summary.sd, Stats.standardDeviation(values)!, accuracy: 1e-12)
    }

    // MARK: Catalog

    func testCatalogCoversEveryModelPredictorAndTrend() {
        let ids = Set(HistogramCatalog.variables.map(\.id))
        let predictors = Set(MoodDriverEngine.predictors.map(\.id))
        let trends = Set(TrendEngine.definitions.map(\.id))
        XCTAssertTrue(predictors.isSubset(of: ids), "missing: \(predictors.subtracting(ids))")
        XCTAssertTrue(trends.isSubset(of: ids), "missing: \(trends.subtracting(ids))")
    }

    func testCatalogIdsAreUniqueAndGrouped() {
        let variables = HistogramCatalog.variables
        XCTAssertEqual(Set(variables.map(\.id)).count, variables.count)
        for variable in variables {
            XCTAssertTrue(HistogramCatalog.groups.contains(variable.group), variable.id)
        }
    }

    func testCatalogReadsDayFeatures() {
        var monday = DayFeatures(date: Date(timeIntervalSince1970: 0), dayKey: "2026-01-05")
        monday.sleepHours = 7
        monday.screenTimeMinutes = 90
        monday.mealSlotHours = [.breakfast: 8, .dinner: 19.5]
        var tuesday = DayFeatures(date: Date(timeIntervalSince1970: 86_400), dayKey: "2026-01-06")
        tuesday.sleepHours = 8
        tuesday.jetLagHours = 0

        let windows = [RestaurantFatigueEngine.DayOutcome(dayKey: "2026-01-06", tiredHours: 3, asleepHours: 1.5)]
        let entries = HistogramCatalog.entries(.init(rows: [monday, tuesday], windows: windows))
        func entry(_ id: String) -> HistogramCatalog.Entry { entries.first { $0.id == id }! }

        XCTAssertEqual(entry("sleepHours").histogram?.summary.n, 2)
        XCTAssertEqual(entry("sleepHours").histogram!.summary.mean, 7.5, accuracy: 1e-12)
        XCTAssertEqual(entry("screenTime").histogram!.summary.mean, 1.5, accuracy: 1e-12)
        XCTAssertEqual(entry("breakfastHour").histogram?.summary.n, 1)
        XCTAssertNil(entry("lunchSlotHour").histogram)
        XCTAssertNil(entry("jetLag").histogram)
        XCTAssertEqual(entry("slumpWindowHours").histogram!.summary.mean, 4.5, accuracy: 1e-12)
    }
}
