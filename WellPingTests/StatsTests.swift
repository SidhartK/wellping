import XCTest
@testable import WellPing

/// The statistics are the one part of this app that can be *confidently wrong*.
///
/// A broken chart is obvious. A p-value that is off by a factor of two looks
/// exactly like a correct one and gets believed, so each function here is checked
/// against a value computed independently (R / SciPy) rather than against
/// whatever the implementation happened to return first.
final class StatsTests: XCTestCase {

    // MARK: Descriptives

    func testMeanAndStandardDeviationUseTheSampleFormula() {
        let values = [2.0, 4.0, 4.0, 4.0, 5.0, 5.0, 7.0, 9.0]
        XCTAssertEqual(Stats.mean(values)!, 5.0, accuracy: 1e-9)
        // n−1 in the denominator: 2.138, not the population 2.0.
        XCTAssertEqual(Stats.standardDeviation(values)!, 2.13809, accuracy: 1e-4)
    }

    func testStandardDeviationNeedsTwoPoints() {
        XCTAssertNil(Stats.standardDeviation([3.0]))
    }

    func testMedianHandlesEvenAndOddCounts() {
        XCTAssertEqual(Stats.median([1, 3, 2])!, 2)
        XCTAssertEqual(Stats.median([1, 2, 3, 4])!, 2.5)
    }

    // MARK: Correlation

    func testPearsonOnAPerfectLine() {
        let pairs = (1...10).map { (x: Double($0), y: Double($0) * 2 + 1) }
        let result = Stats.correlate(pairs, method: .pearson)!
        XCTAssertEqual(result.r, 1.0, accuracy: 1e-9)
        XCTAssertEqual(result.n, 10)
    }

    func testPearsonMatchesAKnownValue() {
        // Sxy = 8, Sxx = Syy = 10, so r = 0.8 exactly.
        let xs: [Double] = [1, 2, 3, 4, 5]
        let ys: [Double] = [2, 1, 4, 3, 5]
        let pairs = zip(xs, ys).map { (x: $0, y: $1) }
        XCTAssertEqual(Stats.correlate(pairs, method: .pearson)!.r, 0.8, accuracy: 1e-9)
    }

    /// The reason Spearman is the default for fatigue and mood: a monotone but
    /// bent relationship is perfect on ranks and only middling on raw values.
    func testSpearmanSeesMonotoneRelationshipsPearsonMisses() {
        let pairs = (1...10).map { (x: Double($0), y: pow(Double($0), 3)) }
        let spearman = Stats.correlate(pairs, method: .spearman)!
        let pearson = Stats.correlate(pairs, method: .pearson)!
        XCTAssertEqual(spearman.r, 1.0, accuracy: 1e-9)
        XCTAssertLessThan(pearson.r, 0.95)
    }

    /// Ties are the majority of the data on a five-point scale, so mishandling
    /// them would manufacture correlation out of sort order.
    func testRanksAverageTies() {
        XCTAssertEqual(Stats.ranks([10, 20, 20, 30]), [1, 2.5, 2.5, 4])
        XCTAssertEqual(Stats.ranks([5, 5, 5]), [2, 2, 2])
    }

    func testCorrelationIsNilWithoutVariance() {
        let pairs = (1...8).map { (x: Double($0), y: 3.0) }
        XCTAssertNil(Stats.correlate(pairs, method: .pearson))
    }

    func testCorrelationNeedsThreePairs() {
        XCTAssertNil(Stats.correlate([(x: 1, y: 2), (x: 2, y: 3)]))
    }

    // MARK: p-values

    /// Checked against `2 * pt(-abs(t), df)` in R. Getting these wrong is how
    /// noise gets promoted to a finding, so the tolerance is tight.
    func testTwoSidedTMatchesKnownValues() {
        XCTAssertEqual(Stats.twoSidedT(t: 2.0, df: 10), 0.0733, accuracy: 1e-4)
        XCTAssertEqual(Stats.twoSidedT(t: 1.0, df: 5), 0.3632, accuracy: 1e-4)
        XCTAssertEqual(Stats.twoSidedT(t: 3.5, df: 30), 0.00148, accuracy: 1e-5)
        // t = 0 is "no evidence at all", which is p = 1, not p = 0.
        XCTAssertEqual(Stats.twoSidedT(t: 0, df: 20), 1.0, accuracy: 1e-9)
    }

    func testPValueForACorrelation() {
        // r = 0.5, n = 20 → t = 2.4495 on 18 df → two-sided p = 0.02477.
        XCTAssertEqual(Stats.pValue(r: 0.5, n: 20), 0.02477, accuracy: 1e-5)
    }

    /// The headline honesty check: a moderate correlation on two weeks of data
    /// must *not* come out significant.
    func testModerateCorrelationOnTwoWeeksIsNotSignificant() {
        XCTAssertGreaterThan(Stats.pValue(r: 0.45, n: 14), 0.05)
        // The same correlation on two months is.
        XCTAssertLessThan(Stats.pValue(r: 0.45, n: 60), 0.05)
    }

    func testConfidenceIntervalWidensOnSmallSamples() {
        let small = Stats.Correlation(r: 0.5, n: 12, p: 0.1, method: .pearson)
        let large = Stats.Correlation(r: 0.5, n: 120, p: 0.001, method: .pearson)
        let smallCI = small.confidenceInterval!
        let largeCI = large.confidenceInterval!
        XCTAssertGreaterThan(smallCI.high - smallCI.low, largeCI.high - largeCI.low)
        // Twelve days cannot rule out "no relationship".
        XCTAssertLessThan(smallCI.low, 0)
        XCTAssertGreaterThan(largeCI.low, 0)
    }

    // MARK: Group comparison

    func testWelchComparisonOnClearlySeparatedGroups() {
        let sunny = [4.0, 4.5, 5.0, 4.0, 4.5, 5.0, 4.5, 4.0]
        let grey = [2.0, 2.5, 3.0, 2.0, 2.5, 3.0, 2.5, 2.0]
        let result = Stats.compare(sunny, grey, labelA: "sunny", labelB: "grey")!
        XCTAssertEqual(result.meanA, 4.4375, accuracy: 1e-4)
        XCTAssertEqual(result.difference, 2.0, accuracy: 1e-4)
        XCTAssertLessThan(result.p, 0.001)
        XCTAssertGreaterThan(result.effectSize, 2)
    }

    func testWelchComparisonFindsNothingInIdenticalGroups() {
        let a = [3.0, 3.5, 4.0, 3.0, 3.5, 4.0]
        let result = Stats.compare(a, a, labelA: "a", labelB: "b")!
        XCTAssertEqual(result.p, 1.0, accuracy: 1e-6)
        XCTAssertFalse(result.isSignificant)
    }

    func testComparisonNeedsThreeInEachArm() {
        XCTAssertNil(Stats.compare([1, 2], [3, 4, 5], labelA: "a", labelB: "b"))
    }

    // MARK: Outliers

    func testMADFilterDropsExtremePairs() {
        var pairs = (1...20).map { (x: Double($0), y: Double($0)) }
        pairs.append((x: 1000, y: 1000))
        let cleaned = Stats.filterOutliersMAD(pairs)
        XCTAssertEqual(cleaned.count, 20)
        XCTAssertFalse(cleaned.contains { $0.x == 1000 })
    }

    func testMADWinsorizeCapsExtremes() {
        let values = [1.0, 2, 3, 4, 5, 100]
        let capped = Stats.madWinsorize(values)
        XCTAssertLessThan(capped.last!, 100)
        XCTAssertEqual(capped[0], 1, accuracy: 1e-9)
    }

    func testCorrelateWithOutlierRemovalIgnoresSpike() {
        var pairs = (1...30).map { (x: Double($0), y: Double($0)) }
        pairs.append((x: 1, y: 10_000))
        let withOutlier = Stats.correlate(pairs, method: .pearson, removeOutliers: false)!
        let cleaned = Stats.correlate(pairs, method: .pearson, removeOutliers: true)!
        XCTAssertLessThan(withOutlier.r, cleaned.r)
        XCTAssertEqual(cleaned.r, 1.0, accuracy: 1e-6)
    }

    // MARK: Fits and smoothing

    func testLeastSquaresRecoversASlope() {
        let pairs = (0...9).map { (x: Double($0), y: 3.0 * Double($0) - 2) }
        let fit = Stats.fit(pairs)!
        XCTAssertEqual(fit.slope, 3.0, accuracy: 1e-9)
        XCTAssertEqual(fit.intercept, -2.0, accuracy: 1e-9)
    }

    /// Centred, not trailing: the peak of a spike must stay where it happened.
    func testRollingMeanIsCentred() {
        var values = [Double?](repeating: 0, count: 9)
        values[4] = 9
        let smoothed = Stats.rollingMean(values, window: 3)
        XCTAssertEqual(smoothed[4]!, 3.0, accuracy: 1e-9)
        XCTAssertEqual(smoothed[3]!, 3.0, accuracy: 1e-9)
        XCTAssertEqual(smoothed[5]!, 3.0, accuracy: 1e-9)
        XCTAssertEqual(smoothed[0]!, 0.0, accuracy: 1e-9)
    }

    /// One point in a sea of blanks is not a trend, and must not be drawn as one.
    func testRollingMeanRefusesToSmoothIsolatedPoints() {
        let values: [Double?] = [nil, nil, nil, 5, nil, nil, nil]
        let smoothed = Stats.rollingMean(values, window: 7)
        XCTAssertNil(smoothed[3])
    }

    // MARK: Partial correlation

    /// When y is driven only by z, the partial of x with y | z must vanish.
    func testPartialCorrelationRemovesASharedConfounder() {
        // x independent of noise; y = 2z + noise. So raw x–y is noise, but more
        // importantly: build y = x + 3z so raw r(x,y) is strong and partial is ~0? 
        // Better: x = z + ε1, y = z + ε2 — raw r high, partial ~0.
        var triples: [(x: Double, y: Double, z: Double)] = []
        for i in 1...40 {
            let z = Double(i)
            let x = z + Double((i % 5) - 2) * 0.1
            let y = z + Double((i % 7) - 3) * 0.1
            triples.append((x, y, z))
        }
        let raw = Stats.correlate(triples.map { (x: $0.x, y: $0.y) }, method: .pearson)!
        let partial = Stats.partialCorrelate(triples, method: .pearson)!
        XCTAssertGreaterThan(abs(raw.r), 0.9)
        XCTAssertLessThan(abs(partial.r), 0.25)
    }

    /// A real x→y effect that is not mediated by z must survive residualising.
    func testPartialCorrelationKeepsAnIndependentEffect() {
        var triples: [(x: Double, y: Double, z: Double)] = []
        for i in 1...40 {
            let x = Double(i)
            let z = Double((i * 3) % 11)
            let y = 2 * x + 0.1 * z
            triples.append((x, y, z))
        }
        let partial = Stats.partialCorrelate(triples, method: .pearson)!
        XCTAssertGreaterThan(partial.r, 0.9)
    }

    func testPartialCorrelationNeedsFivePoints() {
        let triples = (1...4).map { (x: Double($0), y: Double($0) * 2, z: Double($0)) }
        XCTAssertNil(Stats.partialCorrelate(triples))
    }

    // MARK: Pairing

    func testPairingDropsRowsMissingEitherSide() {
        var rows = [
            DayFeatures(date: .now, dayKey: "2026-07-01"),
            DayFeatures(date: .now, dayKey: "2026-07-02"),
            DayFeatures(date: .now, dayKey: "2026-07-03"),
        ]
        rows[0].sleepHours = 7; rows[0].moodMean = 4
        rows[1].sleepHours = 8                          // no mood
        rows[2].moodMean = 3                            // no sleep

        let pairs = Paired.build(rows, x: { $0.sleepHours }, y: { $0.moodMean })
        XCTAssertEqual(pairs.count, 1)
        XCTAssertEqual(pairs[0].x, 7)
    }

    /// A gap in logging must not pair Monday with Thursday — the lag is in days,
    /// not in array positions.
    func testLaggedPairingMatchesOnDayKeysNotIndices() {
        var monday = DayFeatures(date: .now, dayKey: "2026-07-06")
        var thursday = DayFeatures(date: .now, dayKey: "2026-07-09")
        monday.mealsByLocation = [.out: 1]
        thursday.fatigueLoad = 4

        let pairs = Paired.lagged(
            [monday, thursday], lag: 1,
            x: { $0.mealsWithKnownLocation > 0 ? Double($0.ateOutOrTakeout) : nil },
            y: { $0.fatigueLoad > 0 ? $0.fatigueLoad : nil }
        )
        XCTAssertTrue(pairs.isEmpty)

        var tuesday = DayFeatures(date: .now, dayKey: "2026-07-07")
        tuesday.fatigueLoad = 4
        let adjacent = Paired.lagged(
            [monday, tuesday], lag: 1,
            x: { $0.mealsWithKnownLocation > 0 ? Double($0.ateOutOrTakeout) : nil },
            y: { $0.fatigueLoad > 0 ? $0.fatigueLoad : nil }
        )
        XCTAssertEqual(adjacent.count, 1)
        XCTAssertEqual(adjacent[0].y, 4)
    }

    func testLaggedControlledTakesControlFromOutcomeDay() {
        var monday = DayFeatures(date: .now, dayKey: "2026-07-06")
        var tuesday = DayFeatures(date: .now, dayKey: "2026-07-07")
        monday.mealsByLocation = [.out: 1]
        tuesday.fatigueLoad = 5
        tuesday.sleepHours = 6

        let triples = Paired.laggedControlled(
            [monday, tuesday],
            lag: 1,
            x: { $0.mealsWithKnownLocation > 0 ? Double($0.ateOutOrTakeout) : nil },
            y: { $0.fatigueLoad > 0 ? $0.fatigueLoad : nil },
            controllingFor: { $0.sleepHours }
        )
        XCTAssertEqual(triples.count, 1)
        XCTAssertEqual(triples[0].z, 6)
    }
}

// MARK: - Regression, R², hinge

final class RegressionTests: XCTestCase {

    /// Same data as `testPearsonMatchesAKnownValue`: β = Sxy/Sxx = 0.8,
    /// a = 0.6, R² = r² = 0.64, SE(β) = √(1.2/10).
    func testSimpleRegressionMatchesHandComputedValues() {
        let pairs = zip([1.0, 2, 3, 4, 5], [2.0, 1, 4, 3, 5]).map { (x: $0, y: $1) }
        let fit = Stats.regress(pairs)!
        XCTAssertEqual(fit.slope, 0.8, accuracy: 1e-9)
        XCTAssertEqual(fit.intercept, 0.6, accuracy: 1e-9)
        XCTAssertEqual(fit.rSquared, 0.64, accuracy: 1e-9)
        XCTAssertEqual(fit.slopeStandardError, (1.2 / 10).squareRoot(), accuracy: 1e-9)
        XCTAssertEqual(fit.residualDF, 3)
        // The slope t-test and the correlation t-test are the same test.
        XCTAssertEqual(fit.slopeP, Stats.pValue(r: 0.8, n: 5), accuracy: 1e-9)
        XCTAssertEqual(fit.modelP, fit.slopeP, accuracy: 1e-6)
    }

    func testMultipleRegressionRecoversCoefficients() {
        var X: [[Double]] = []
        var y: [Double] = []
        for i in 0..<30 {
            let a = Double(i)
            let b = Double((i * 7) % 11)
            let noise = Double((i % 3) - 1) * 0.01
            X.append([a, b])
            y.append(1 + 2 * a - 3 * b + noise)
        }
        let fit = Stats.ols(X: X, y: y)!
        XCTAssertEqual(fit.coefficients[0], 1, accuracy: 0.05)
        XCTAssertEqual(fit.coefficients[1], 2, accuracy: 0.01)
        XCTAssertEqual(fit.coefficients[2], -3, accuracy: 0.01)
        XCTAssertGreaterThan(fit.rSquared, 0.999)
        XCTAssertLessThan(fit.pValues[1], 0.001)
        let ci = fit.confidenceInterval(coefficient: 1)
        XCTAssertLessThan(ci.low, 2)
        XCTAssertGreaterThan(ci.high, 2)
    }

    func testRegressionRefusesSingularDesign() {
        let X = (0..<10).map { [Double($0), 2 * Double($0)] }
        XCTAssertNil(Stats.ols(X: X, y: (0..<10).map(Double.init)))
        XCTAssertNil(Stats.regress([(x: 1, y: 1), (x: 2, y: 2)]))
    }

    func testMeanResponseBandIsNarrowestAtTheMean() {
        let pairs: [(x: Double, y: Double)] = (0..<20).map { i in
            let x = Double(i)
            let wobble = Double((i * 5) % 3)
            return (x: x, y: x + wobble)
        }
        let fit = Stats.regress(pairs)!
        let atMean = fit.meanResponseCI([9.5])
        let atEdge = fit.meanResponseCI([0])
        XCTAssertLessThan(atMean.high - atMean.low, atEdge.high - atEdge.low)
        XCTAssertEqual((atMean.low + atMean.high) / 2, fit.predict([9.5]), accuracy: 1e-9)
    }

    /// A V: slope −3 below 7, +2 above. One straight line would call this flat.
    func testHingeRegressionRecoversBothSlopes() {
        let pairs: [(x: Double, y: Double)] = stride(from: 4.0, through: 10.0, by: 0.5).map { x in
            let offset: Double = x - 7
            let y: Double = offset < 0 ? 10 - 3 * offset : 10 + 2 * offset
            return (x: x, y: y)
        }
        let hinge = Stats.hingeRegress(pairs, knot: 7)!
        XCTAssertEqual(hinge.betaBelow, -3, accuracy: 1e-9)
        XCTAssertEqual(hinge.betaAbove, 2, accuracy: 1e-9)
        XCTAssertEqual(hinge.valueAtKnot, 10, accuracy: 1e-9)
        XCTAssertEqual(hinge.rSquared, 1, accuracy: 1e-9)
        XCTAssertEqual(hinge.nBelow, 6)
        XCTAssertEqual(hinge.nAbove, 6)
        XCTAssertEqual(hinge.y(at: 5), 16, accuracy: 1e-9)

        let straight = Stats.regress(pairs)!
        XCTAssertLessThan(straight.rSquared, hinge.rSquared)
    }

    func testHingeNeedsThreePointsEachSide() {
        let pairs = [4.0, 5, 8, 9, 10, 11].map { (x: $0, y: $0) }
        XCTAssertNil(Stats.hingeRegress(pairs, knot: 7.5))
    }

    // MARK: Distributions and summaries

    /// qt(0.975, df) in R.
    func testCriticalTMatchesTables() {
        XCTAssertEqual(Stats.tCritical(df: 10), 2.2281, accuracy: 1e-3)
        XCTAssertEqual(Stats.tCritical(df: 4), 2.7764, accuracy: 1e-3)
        XCTAssertEqual(Stats.tCritical(df: 1000), 1.9623, accuracy: 1e-3)
    }

    /// For df1 = 2 the F upper tail is closed-form: (1 + 2F/df2)^(−df2/2).
    func testFTestMatchesClosedForm() {
        XCTAssertEqual(Stats.fTestP(f: 4, df1: 2, df2: 10), pow(1.8, -5), accuracy: 1e-6)
        XCTAssertEqual(Stats.fTestP(f: 0, df1: 2, df2: 10), 1, accuracy: 1e-9)
    }

    func testSummaryCarriesStandardErrorAndInterval() {
        let summary = Stats.summarize([1, 2, 3, 4, 5], label: "x")!
        XCTAssertEqual(summary.mean, 3, accuracy: 1e-9)
        XCTAssertEqual(summary.standardError, 2.5.squareRoot() / 5.0.squareRoot(), accuracy: 1e-9)
        let ci = summary.confidenceInterval!
        XCTAssertEqual(ci.high - 3, 2.7764 * summary.standardError, accuracy: 1e-3)
        XCTAssertNil(Stats.summarize([4])!.confidenceInterval)
    }

    func testGroupDifferenceExposesErrorBars() {
        let a = [4.0, 4.5, 5.0, 4.0, 4.5, 5.0]
        let b = [2.0, 2.5, 3.0, 2.0, 2.5, 3.0]
        let diff = Stats.compare(a, b, labelA: "a", labelB: "b")!
        XCTAssertEqual(diff.summaryA.mean, diff.meanA, accuracy: 1e-9)
        XCTAssertGreaterThan(diff.summaryA.standardError, 0)
        let ci = diff.differenceCI
        XCTAssertLessThan(ci.low, 2)
        XCTAssertGreaterThan(ci.high, 2)
        XCTAssertGreaterThan(ci.low, 0)
    }

    // MARK: CI correctness

    /// A 95% CI of a mean is mean ± t(n−1)·SD/√n — about 2 SE, not 2 SD.
    func testMeanIntervalIsTTimesStandardErrorNotTwoSD() {
        let values = (0..<25).map { Double($0 % 5) }
        let summary = Stats.summarize(values)!
        let ci = summary.confidenceInterval!
        let half = (ci.high - ci.low) / 2
        XCTAssertEqual(half, 2.0639 * summary.sd / 5, accuracy: 1e-3)
        XCTAssertLessThan(half, summary.sd)
        XCTAssertEqual((ci.high + ci.low) / 2, summary.mean, accuracy: 1e-12)
    }

    func testCriticalTIsLargeForTinySamples() {
        XCTAssertEqual(Stats.tCritical(df: 1), 12.706, accuracy: 1e-2)
        XCTAssertEqual(Stats.tCritical(df: 2), 4.303, accuracy: 1e-3)
        XCTAssertEqual(Stats.tCritical(df: 1000), 1.962, accuracy: 1e-3)
    }

    /// Roughly 95% of intervals from repeated samples should cover the true mean.
    func testMeanIntervalCoverage() {
        var rng = SeededRandom(seed: 11)
        var covered = 0
        let trials = 2000
        for _ in 0..<trials {
            let sample = (0..<8).map { _ in
                (0..<12).reduce(0.0) { acc, _ in acc + Double(rng.next(upTo: 1000)) / 1000 } - 6
            }
            let ci = Stats.summarize(sample)!.confidenceInterval!
            if ci.low <= 0 && ci.high >= 0 { covered += 1 }
        }
        XCTAssertEqual(Double(covered) / Double(trials), 0.95, accuracy: 0.02)
    }

    func testPlottedIntervalHidesTinySamplesAndClipsToTheDomain() {
        XCTAssertNil(Stats.summarize([1, 5, 3, 2])!.plottedInterval())
        let summary = Stats.summarize([1, 1, 5, 5, 1, 5])!
        let raw = summary.confidenceInterval!
        XCTAssertLessThan(raw.low, 1)
        let clipped = summary.plottedInterval(within: 1...5)!
        XCTAssertEqual(clipped.low, 1)
        XCTAssertEqual(clipped.high, min(5, raw.high), accuracy: 1e-12)
    }

    // MARK: Winsorizing

    func testWinsorizeClipsToThreeSigmaOfTheSample() {
        var values = (0..<30).map { Double($0 % 6) }
        values.append(100)
        let mean = Stats.mean(values)!
        let sd = Stats.standardDeviation(values)!
        let clipped = Stats.winsorize(values)
        XCTAssertEqual(clipped.count, values.count)
        XCTAssertEqual(clipped.last!, mean + 3 * sd, accuracy: 1e-9)
        XCTAssertEqual(Array(clipped.dropLast()), Array(values.dropLast()))
    }

    func testWinsorizeLeavesTinyOrFlatSamplesAlone() {
        XCTAssertEqual(Stats.winsorize([1, 100]), [1, 100])
        XCTAssertEqual(Stats.winsorize([4, 4, 4, 4]), [4, 4, 4, 4])
    }

    func testWinsorizedPairsClipEachSideOnItsOwn() {
        var pairs = (1...30).map { (x: Double($0), y: Double($0)) }
        pairs.append((x: 15, y: 10_000))
        let clipped = Stats.winsorize(pairs)
        XCTAssertEqual(clipped.last!.x, 15)
        XCTAssertLessThan(clipped.last!.y, 10_000)
        let raw = Stats.correlate(pairs, method: .pearson)!
        let fixed = Stats.correlate(clipped, method: .pearson)!
        XCTAssertGreaterThan(fixed.r, raw.r)
    }

    func testHypothesisFitsSeeClippedValues() {
        var rows: [DayFeatures] = []
        for i in 0..<40 {
            var row = DayFeatures(date: Date(timeIntervalSince1970: Double(i) * 86_400), dayKey: DayKey.offset("2026-01-01", by: i)!)
            row.awakeSunlightHours = Double(i % 10)
            row.moodMean = 2 + Double(i % 10) * 0.3
            rows.append(row)
        }
        rows[5].awakeSunlightHours = 400
        let hypothesis = Hypothesis.all.first { $0.id == "mood.awakeSunlight" }!
        let result = HypothesisEngine.evaluate(hypothesis, on: rows)
        let xs = rows.compactMap(\.awakeSunlightHours)
        let cap = Stats.mean(xs)! + 3 * Stats.standardDeviation(xs)!
        XCTAssertEqual(result.points.map(\.x).max()!, cap, accuracy: 1e-9)
        XCTAssertEqual(result.points.count, 40)
        XCTAssertTrue(result.statisticLine?.contains("clipped ±3σ") == true)
    }

    // MARK: EWMA variability

    func testEWMADeviationMatchesTheFormula() {
        let history: [(lag: Int, value: Double)] = [(1, 7), (2, 8), (3, 6), (5, 7), (8, 9)]
        let current = 7.5
        var numerator = 0.0
        var denominator = 0.0
        for entry in history {
            let w = pow(0.85, Double(entry.lag - 1))
            numerator += w * pow(entry.value - current, 2)
            denominator += w
        }
        let value = Stats.ewmaDeviation(current: current, history: history)!
        XCTAssertEqual(value, (numerator / denominator).squareRoot(), accuracy: 1e-12)
    }

    func testEWMADeviationIsZeroForASteadyRun() {
        let history = (1...10).map { (lag: $0, value: 7.0) }
        XCTAssertEqual(Stats.ewmaDeviation(current: 7, history: history)!, 0, accuracy: 1e-12)
    }

    func testEWMADeviationWeightsRecentDaysMore() {
        let recentOff = [(lag: 1, value: 9.0)] + (2...8).map { (lag: $0, value: 7.0) }
        let oldOff = (1...7).map { (lag: $0, value: 7.0) } + [(lag: 8, value: 9.0)]
        XCTAssertGreaterThan(
            Stats.ewmaDeviation(current: 7, history: recentOff)!,
            Stats.ewmaDeviation(current: 7, history: oldOff)!
        )
    }

    func testEWMADeviationNeedsEnoughRecentHistory() {
        XCTAssertNil(Stats.ewmaDeviation(current: 7, history: (1...4).map { (lag: $0, value: 7.0) }))
        let allOld = (15...25).map { (lag: $0, value: 7.0) }
        XCTAssertNil(Stats.ewmaDeviation(current: 7, history: allOld), "needs 3 of the last 14 days")
        let beyondHorizon = (1...3).map { (lag: $0, value: 7.0) } + (29...40).map { (lag: $0, value: 1.0) }
        XCTAssertNil(Stats.ewmaDeviation(current: 7, history: beyondHorizon), "days past 28 do not count")
    }

    // MARK: Multiple comparisons

    func testBenjaminiHochbergMatchesHandComputedValues() {
        let adjusted = Stats.benjaminiHochberg([0.01, 0.04, 0.03, 0.2])
        XCTAssertEqual(adjusted[0], 0.04, accuracy: 1e-12)
        XCTAssertEqual(adjusted[1], 0.04 * 4 / 3, accuracy: 1e-12)
        XCTAssertEqual(adjusted[2], 0.04 * 4 / 3, accuracy: 1e-12)
        XCTAssertEqual(adjusted[3], 0.2, accuracy: 1e-12)
        XCTAssertEqual(Stats.benjaminiHochberg([]), [])
    }

    func testOneSidedWelchHalvesTheTwoSidedPInTheRightDirection() {
        let high = [5.0, 6, 5.5, 6.5, 5, 6]
        let low = [3.0, 4, 3.5, 4.5, 3, 4]
        let up = Stats.compare(high, low, labelA: "a", labelB: "b")!
        XCTAssertEqual(up.pAGreater, up.p / 2, accuracy: 1e-12)
        let down = Stats.compare(low, high, labelA: "a", labelB: "b")!
        XCTAssertEqual(down.pAGreater, 1 - down.p / 2, accuracy: 1e-12)
    }
}

// MARK: - Mood driver permutation importance

final class MoodDriverEngineTests: XCTestCase {

    func testDaysUntilReadyCountsMoodDays() {
        var rows: [DayFeatures] = []
        for i in 0..<40 {
            var row = DayFeatures(date: .now, dayKey: String(format: "2026-01-%02d", (i % 28) + 1))
            row.moodMean = 3
            rows.append(row)
        }
        XCTAssertEqual(MoodDriverEngine.daysUntilReady(rows), MoodDriverEngine.minimumSample - 40)
        XCTAssertNil(MoodDriverEngine.run(rows))
    }

    func testPermutationImportanceRanksTheTrueDriverFirst() {
        // Mood ≈ steps (strong) + noise; screen time is noise only.
        var rows: [DayFeatures] = []
        for i in 0..<MoodDriverEngine.minimumSample {
            var row = DayFeatures(
                date: Date(timeIntervalSince1970: Double(i) * 86_400),
                dayKey: String(format: "2026-%02d-%02d", (i / 28) + 1, (i % 28) + 1)
            )
            let steps = Double((i * 37) % 12_000)
            let screen = Double((i * 11) % 200)
            row.steps = steps
            row.screenTimeMinutes = screen
            row.sleepHours = 7.5
            row.caffeineEWMA = 100
            row.mealCount = 3
            row.napMinutes = 0
            row.jetLagHours = 0
            row.exerciseMinutes = 0
            row.climbingMinutes = 0
            row.moodMean = 2.0 + steps / 4000.0 + Double((i % 5) - 2) * 0.05
            rows.append(row)
        }

        let ranking = MoodDriverEngine.run(rows, seed: 42)
        XCTAssertNotNil(ranking)
        XCTAssertGreaterThanOrEqual(ranking!.n, MoodDriverEngine.minimumSample)
        XCTAssertEqual(ranking!.drivers.first?.predictorID, "steps")
        XCTAssertGreaterThan(ranking!.drivers.first!.share, 0.2)
    }

    func testRidgeRecoversKnownCoefficients() {
        // y = 2*x0 - 1*x1 on standardised-ish data.
        let X: [[Double]] = [
            [1, 0], [2, 1], [3, 1], [4, 2], [5, 2],
            [6, 3], [7, 3], [8, 4], [9, 4], [10, 5],
        ]
        let y = X.map { 2 * $0[0] - $0[1] }
        let beta = MoodDriverEngine.ridgeCoefficients(X: X, y: y, lambda: 1e-6)!
        XCTAssertEqual(beta[0], 2, accuracy: 0.05)
        XCTAssertEqual(beta[1], -1, accuracy: 0.05)
    }
}
