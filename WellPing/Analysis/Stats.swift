import Foundation

/// The statistics the insights screen is allowed to use.
///
/// Deliberately small, and deliberately not a dependency. Everything here is a
/// pure function over `[Double]`, testable without a simulator, and honest about
/// its own limits — which for a single-subject observational log is the whole
/// battle. Three rules are enforced structurally rather than left to the caller:
///
/// 1. **Nothing is reported without a sample size.** Every result carries `n`, and
///    the UI refuses to draw a claim below a threshold. With a fortnight of data
///    an r of 0.5 is a coin flip.
/// 2. **A p-value is computed, not eyeballed.** An "interesting-looking" scatter
///    from twenty days is the single easiest way to fool yourself, so the real
///    two-sided p from the t distribution is shown rather than a vibe.
/// 3. **Rank correlation is the default for anything on a 1–5 scale.** Fatigue and
///    mood are ordinal: the distance from "2" to "3" is not the distance from "4"
///    to "5", and Pearson's r quietly assumes it is.
enum Stats {

    // MARK: - Descriptives

    static func mean(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    /// Sample standard deviation (n−1).
    static func standardDeviation(_ values: [Double]) -> Double? {
        guard values.count > 1, let m = mean(values) else { return nil }
        let sumSquares = values.reduce(0) { $0 + ($1 - m) * ($1 - m) }
        return (sumSquares / Double(values.count - 1)).squareRoot()
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2)
            ? (sorted[middle - 1] + sorted[middle]) / 2
            : sorted[middle]
    }

    /// Centred rolling mean, for smoothing a noisy daily series into a trend.
    ///
    /// Centred rather than trailing: a trailing average shifts every feature of
    /// the curve half a window to the right, which on a 7-day window means a
    /// three-day lie about when something changed.
    static func rollingMean(_ values: [Double?], window: Int) -> [Double?] {
        guard window > 1 else { return values }
        let half = window / 2
        return values.indices.map { index in
            let lower = max(0, index - half)
            let upper = min(values.count - 1, index + half)
            let present = (lower...upper).compactMap { values[$0] }
            // Require half the window to be present, so a single point sitting
            // in a run of blanks is not promoted into a "trend".
            guard present.count >= max(2, window / 2) else { return nil }
            return mean(present)
        }
    }

    // MARK: - Correlation

    enum Method: String {
        case pearson
        case spearman

        var label: String {
            self == .spearman ? "rank correlation" : "correlation"
        }
    }

    struct Correlation {
        let r: Double
        let n: Int
        let p: Double
        let method: Method

        /// Fisher-z 95% interval. Wide intervals are the point: they are the
        /// most honest possible rendering of "forty days is not much data".
        var confidenceInterval: (low: Double, high: Double)? {
            guard n > 3, abs(r) < 1 else { return nil }
            let z = 0.5 * log((1 + r) / (1 - r))
            let se = 1 / Double(n - 3).squareRoot()
            let lowZ = z - 1.96 * se
            let highZ = z + 1.96 * se
            return (tanh(lowZ), tanh(highZ))
        }

        var isSignificant: Bool { p < 0.05 }

        /// Cohen's conventions, which are arbitrary but at least conventional.
        var strengthLabel: String {
            switch abs(r) {
            case ..<0.1:  return "no relationship"
            case ..<0.3:  return "weak"
            case ..<0.5:  return "moderate"
            default:      return "strong"
            }
        }

        var directionLabel: String { r >= 0 ? "more" : "less" }
    }

    /// Correlate paired observations. Pairs where either side is missing must be
    /// dropped by the caller — see `Paired.build`.
    ///
    /// When `removeOutliers` is true (the default for hypothesis scoring), MAD
    /// fences drop extreme X or Y points before the correlation is computed.
    static func correlate(
        _ pairs: [(x: Double, y: Double)],
        method: Method = .spearman,
        removeOutliers: Bool = false
    ) -> Correlation? {
        let cleaned = removeOutliers ? filterOutliersMAD(pairs) : pairs
        guard cleaned.count >= 3 else { return nil }

        let xs: [Double]
        let ys: [Double]
        switch method {
        case .pearson:
            xs = cleaned.map(\.x)
            ys = cleaned.map(\.y)
        case .spearman:
            xs = ranks(cleaned.map(\.x))
            ys = ranks(cleaned.map(\.y))
        }

        guard let r = pearsonR(xs, ys) else { return nil }
        return Correlation(r: r, n: cleaned.count, p: pValue(r: r, n: cleaned.count), method: method)
    }

    /// Correlation of `x` with `y` after linearly removing the shared variance
    /// of a single control variable `z`.
    ///
    /// This is the right tool when a confounder is continuous and the sample is
    /// too small for a multi-predictor model — restaurant → fatigue controlling
    /// for sleep is the motivating case. With n in the tens, a six-predictor
    /// regression will fit noise; residualising on one control will not.
    ///
    /// Returns nil when any of the three residualisations is undefined (constant
    /// control, too few points, or a perfect fit that leaves no residual variance).
    static func partialCorrelate(
        _ triples: [(x: Double, y: Double, z: Double)],
        method: Method = .pearson
    ) -> Correlation? {
        guard triples.count >= 5 else { return nil }

        let xs: [Double]
        let ys: [Double]
        let zs: [Double]
        switch method {
        case .pearson:
            xs = triples.map(\.x)
            ys = triples.map(\.y)
            zs = triples.map(\.z)
        case .spearman:
            xs = ranks(triples.map(\.x))
            ys = ranks(triples.map(\.y))
            zs = ranks(triples.map(\.z))
        }

        guard let xResid = residuals(of: xs, on: zs),
              let yResid = residuals(of: ys, on: zs),
              let r = pearsonR(xResid, yResid)
        else { return nil }

        return Correlation(r: r, n: triples.count, p: pValue(r: r, n: triples.count), method: method)
    }

    /// Residuals of a simple linear regression of `values` on `predictor`.
    static func residuals(of values: [Double], on predictor: [Double]) -> [Double]? {
        guard values.count == predictor.count, values.count >= 3,
              let fit = fit(zip(predictor, values).map { (x: $0.0, y: $0.1) })
        else { return nil }
        let resid = zip(predictor, values).map { x, y in y - (fit.intercept + fit.slope * x) }
        // A perfect fit leaves no variance to correlate — treat as undefined.
        guard resid.map { $0 * $0 }.reduce(0, +) > 1e-12 else { return nil }
        return resid
    }

    static func pearsonR(_ xs: [Double], _ ys: [Double]) -> Double? {
        guard xs.count == ys.count, xs.count >= 3,
              let mx = mean(xs), let my = mean(ys) else { return nil }
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for index in xs.indices {
            let dx = xs[index] - mx
            let dy = ys[index] - my
            sxy += dx * dy
            sxx += dx * dx
            syy += dy * dy
        }
        // Zero variance on either side: the honest answer is "undefined", not 0.
        guard sxx > 0, syy > 0 else { return nil }
        return sxy / (sxx * syy).squareRoot()
    }

    /// Fractional ranks, averaging ties.
    ///
    /// Tie handling is not a detail here: on a five-point fatigue scale over
    /// forty days, ties are the majority of the data, and assigning them
    /// arbitrary distinct ranks would manufacture a correlation out of sort order.
    static func ranks(_ values: [Double]) -> [Double] {
        let indexed = values.enumerated().sorted { $0.element < $1.element }
        var result = [Double](repeating: 0, count: values.count)
        var position = 0
        while position < indexed.count {
            var end = position
            while end + 1 < indexed.count, indexed[end + 1].element == indexed[position].element {
                end += 1
            }
            let averageRank = Double(position + end) / 2 + 1
            for slot in position...end { result[indexed[slot].offset] = averageRank }
            position = end + 1
        }
        return result
    }

    /// Two-sided p for a correlation, from the t distribution with n−2 df.
    static func pValue(r: Double, n: Int) -> Double {
        guard n > 2 else { return 1 }
        if abs(r) >= 1 { return 0 }
        let df = Double(n - 2)
        let t = r * (df / (1 - r * r)).squareRoot()
        return twoSidedT(t: abs(t), df: df)
    }

    // MARK: - Group comparison

    struct GroupDifference {
        let labelA: String
        let labelB: String
        let meanA: Double
        let meanB: Double
        let nA: Int
        let nB: Int
        let p: Double
        /// Cohen's d, on the pooled standard deviation.
        let effectSize: Double
        var sdA: Double = 0
        var sdB: Double = 0
        /// Welch–Satterthwaite degrees of freedom.
        var welchDF: Double = 0

        var difference: Double { meanA - meanB }
        var isSignificant: Bool { p < 0.05 }
        /// One-sided Welch p for "A is higher than B".
        var pAGreater: Double { difference > 0 ? p / 2 : 1 - p / 2 }
        var n: Int { nA + nB }

        var summaryA: Summary { Summary(label: labelA, n: nA, mean: meanA, sd: sdA) }
        var summaryB: Summary { Summary(label: labelB, n: nB, mean: meanB, sd: sdB) }

        var standardError: Double {
            (sdA * sdA / Double(max(1, nA)) + sdB * sdB / Double(max(1, nB))).squareRoot()
        }

        /// Welch 95% interval for `meanA − meanB`.
        var differenceCI: (low: Double, high: Double) {
            let t = Stats.tCritical(df: welchDF)
            return (difference - t * standardError, difference + t * standardError)
        }
    }

    // MARK: - Summaries

    /// Mean with its spread — the unit an error bar is drawn from.
    struct Summary: Equatable {
        let label: String
        let n: Int
        let mean: Double
        /// Sample SD; zero for a single observation.
        let sd: Double

        var standardError: Double { n > 0 ? sd / Double(n).squareRoot() : 0 }

        /// 95% t-interval for the mean. Nil below two observations.
        var confidenceInterval: (low: Double, high: Double)? {
            guard n > 1 else { return nil }
            let half = Stats.tCritical(df: Double(n - 1)) * standardError
            return (mean - half, mean + half)
        }

        /// Fewest observations an interval is drawn for. At n = 3 the t multiplier
        /// is 4.30 and the whisker spans ±2.5 SD — wider than the data itself.
        static let minimumPlottedN = 5

        /// The 95% interval clipped to the values the outcome can take; nil below
        /// `minimumPlottedN`.
        func plottedInterval(within domain: ClosedRange<Double>? = nil) -> (low: Double, high: Double)? {
            guard n >= Self.minimumPlottedN, let ci = confidenceInterval else { return nil }
            guard let domain else { return ci }
            return (max(domain.lowerBound, ci.low), min(domain.upperBound, ci.high))
        }
    }

    static func summarize(_ values: [Double], label: String = "") -> Summary? {
        guard let m = mean(values) else { return nil }
        return Summary(label: label, n: values.count, mean: m, sd: standardDeviation(values) ?? 0)
    }

    /// Two-sided critical t for a confidence `level`, by bisection on `twoSidedT`.
    static func tCritical(df: Double, level: Double = 0.95) -> Double {
        guard df > 0 else { return .infinity }
        let alpha = 1 - level
        var low = 0.0, high = 1000.0
        for _ in 0..<100 {
            let mid = (low + high) / 2
            if twoSidedT(t: mid, df: df) > alpha { low = mid } else { high = mid }
        }
        return (low + high) / 2
    }

    /// Welch's t-test — unequal variances assumed, because "sunny days" and
    /// "grey days" are not the same size sample and there is no reason their
    /// spread should match either.
    static func compare(
        _ a: [Double], _ b: [Double], labelA: String, labelB: String,
        removeOutliers: Bool = false
    ) -> GroupDifference? {
        let groupA = removeOutliers ? filterOutliersMAD(a) : a
        let groupB = removeOutliers ? filterOutliersMAD(b) : b
        guard groupA.count >= 3, groupB.count >= 3,
              let meanA = mean(groupA), let meanB = mean(groupB),
              let sdA = standardDeviation(groupA), let sdB = standardDeviation(groupB)
        else { return nil }

        let varA = sdA * sdA / Double(groupA.count)
        let varB = sdB * sdB / Double(groupB.count)
        let se = (varA + varB).squareRoot()
        guard se > 0 else { return nil }

        let t = (meanA - meanB) / se
        // Welch–Satterthwaite degrees of freedom.
        let df = pow(varA + varB, 2)
            / (pow(varA, 2) / Double(groupA.count - 1) + pow(varB, 2) / Double(groupB.count - 1))

        let pooledVariance = ((Double(groupA.count - 1) * sdA * sdA) + (Double(groupB.count - 1) * sdB * sdB))
            / Double(groupA.count + groupB.count - 2)
        let pooledSD = pooledVariance.squareRoot()

        return GroupDifference(
            labelA: labelA,
            labelB: labelB,
            meanA: meanA,
            meanB: meanB,
            nA: groupA.count,
            nB: groupB.count,
            p: twoSidedT(t: abs(t), df: df),
            effectSize: pooledSD > 0 ? (meanA - meanB) / pooledSD : 0,
            sdA: sdA,
            sdB: sdB,
            welchDF: df
        )
    }

    // MARK: - Outliers

    /// Median absolute deviation. Nil when the series is empty.
    static func medianAbsoluteDeviation(_ values: [Double]) -> Double? {
        guard let med = median(values) else { return nil }
        return median(values.map { abs($0 - med) })
    }

    /// Drop points whose X or Y is more than `k` modified-z away from its median.
    ///
    /// Falls back to IQR fences when MAD is ~0 (ties on a coarse scale). Used
    /// before correlate/compare so one all-nighter does not own the correlation.
    static func filterOutliersMAD(
        _ pairs: [(x: Double, y: Double)],
        k: Double = 3.5
    ) -> [(x: Double, y: Double)] {
        let xs = pairs.map(\.x)
        let ys = pairs.map(\.y)
        let xKeep = inlierMask(xs, k: k)
        let yKeep = inlierMask(ys, k: k)
        return pairs.enumerated().compactMap { index, pair in
            (xKeep[index] && yKeep[index]) ? pair : nil
        }
    }

    /// Same gate for a single group (Welch arms).
    static func filterOutliersMAD(_ values: [Double], k: Double = 3.5) -> [Double] {
        let keep = inlierMask(values, k: k)
        return values.enumerated().compactMap { index, value in
            keep[index] ? value : nil
        }
    }

    /// Winsorize toward MAD fences rather than dropping (kept for callers that
    /// need a fixed n). Hypothesis scoring prefers the filter form.
    static func madWinsorize(_ values: [Double], k: Double = 3.5) -> [Double] {
        guard let fences = madFences(values, k: k) else { return values }
        return values.map { min(fences.high, max(fences.low, $0)) }
    }

    private static func inlierMask(_ values: [Double], k: Double) -> [Bool] {
        guard let fences = madFences(values, k: k) else {
            return Array(repeating: true, count: values.count)
        }
        return values.map { $0 >= fences.low && $0 <= fences.high }
    }

    private static func madFences(
        _ values: [Double], k: Double
    ) -> (low: Double, high: Double)? {
        guard values.count >= 4, let med = median(values) else { return nil }
        if let mad = medianAbsoluteDeviation(values), mad > 1e-9 {
            // Modified z-score: 0.6745 * (x − median) / MAD; fence at ±k.
            let half = (k * mad) / 0.6745
            return (med - half, med + half)
        }
        // MAD ≈ 0 on a coarse ordinal: fall back to Tukey IQR fences.
        let sorted = values.sorted()
        let q1 = percentile(sorted, 0.25)
        let q3 = percentile(sorted, 0.75)
        let iqr = q3 - q1
        guard iqr > 1e-9 else { return nil }
        return (q1 - 1.5 * iqr, q3 + 1.5 * iqr)
    }

    // MARK: - Winsorizing

    /// Clip at mean ± 3 SD of the analysis sample.
    static let winsorizeSigma = 3.0

    /// Clip every value to mean ± `k`·SD, both computed on `values` itself.
    ///
    /// Applied to both sides of every hypothesis fit before a correlation or β
    /// is computed, so one all-nighter pulls on a slope no harder than a 3σ
    /// night would. Clipping keeps n fixed, where dropping would shrink it.
    static func winsorize(_ values: [Double], k: Double = winsorizeSigma) -> [Double] {
        guard values.count >= 3, let m = mean(values),
              let sd = standardDeviation(values), sd > 0
        else { return values }
        let low = m - k * sd
        let high = m + k * sd
        return values.map { min(high, max(low, $0)) }
    }

    /// Each side clipped on its own mean and SD.
    static func winsorize(_ pairs: [(x: Double, y: Double)], k: Double = winsorizeSigma) -> [(x: Double, y: Double)] {
        zip(winsorize(pairs.map(\.x), k: k), winsorize(pairs.map(\.y), k: k)).map { (x: $0, y: $1) }
    }

    private static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let index = p * Double(sorted.count - 1)
        let lower = Int(index.rounded(.down))
        let upper = min(sorted.count - 1, lower + 1)
        let t = index - Double(lower)
        return sorted[lower] * (1 - t) + sorted[upper] * t
    }

    // MARK: - Linear fit

    struct Fit {
        let slope: Double
        let intercept: Double
        func y(at x: Double) -> Double { intercept + slope * x }
    }

    /// Ordinary least squares, for drawing a trend line through a scatter.
    static func fit(_ pairs: [(x: Double, y: Double)]) -> Fit? {
        guard pairs.count >= 3,
              let mx = mean(pairs.map(\.x)), let my = mean(pairs.map(\.y))
        else { return nil }
        var sxy = 0.0, sxx = 0.0
        for pair in pairs {
            sxy += (pair.x - mx) * (pair.y - my)
            sxx += (pair.x - mx) * (pair.x - mx)
        }
        guard sxx > 0 else { return nil }
        let slope = sxy / sxx
        return Fit(slope: slope, intercept: my - slope * mx)
    }

    // MARK: - Regression

    /// Ordinary least squares with an intercept, with everything a reader needs
    /// to judge a coefficient: standard errors, per-coefficient p, R².
    struct Regression {
        /// `[intercept, β₁, β₂, …]`.
        let coefficients: [Double]
        let standardErrors: [Double]
        let pValues: [Double]
        let rSquared: Double
        let n: Int
        /// σ̂ · (XᵀX)⁻¹, including the intercept row/column.
        let covariance: [[Double]]
        /// Overall F-test p (all slopes zero).
        let modelP: Double

        var predictorCount: Int { coefficients.count - 1 }
        var residualDF: Int { n - coefficients.count }
        var intercept: Double { coefficients[0] }
        /// First slope — the β of a one-predictor fit.
        var slope: Double { coefficients.count > 1 ? coefficients[1] : 0 }
        var slopeStandardError: Double { standardErrors.count > 1 ? standardErrors[1] : 0 }
        var slopeP: Double { pValues.count > 1 ? pValues[1] : 1 }

        var adjustedRSquared: Double {
            guard residualDF > 0 else { return rSquared }
            return 1 - (1 - rSquared) * Double(n - 1) / Double(residualDF)
        }

        func confidenceInterval(coefficient index: Int, level: Double = 0.95) -> (low: Double, high: Double) {
            let half = Stats.tCritical(df: Double(max(1, residualDF)), level: level) * standardErrors[index]
            return (coefficients[index] - half, coefficients[index] + half)
        }

        /// Fitted value for predictors `x` (no leading 1).
        func predict(_ x: [Double]) -> Double {
            zip(coefficients.dropFirst(), x).reduce(intercept) { $0 + $1.0 * $1.1 }
        }

        /// 95% band for the *mean* response at `x` — the shaded ribbon on a fit.
        func meanResponseCI(_ x: [Double], level: Double = 0.95) -> (low: Double, high: Double) {
            let row = [1.0] + x
            var variance = 0.0
            for i in row.indices {
                for j in row.indices { variance += row[i] * covariance[i][j] * row[j] }
            }
            let half = Stats.tCritical(df: Double(max(1, residualDF)), level: level) * max(0, variance).squareRoot()
            let fitted = predict(x)
            return (fitted - half, fitted + half)
        }
    }

    /// OLS of `y` on the columns of `X` (rows are observations, no intercept
    /// column — one is added). Nil when the design is singular or leaves no
    /// residual degrees of freedom.
    static func ols(X: [[Double]], y: [Double]) -> Regression? {
        let n = y.count
        guard n == X.count, let p = X.first?.count, n > p + 1,
              X.allSatisfy({ $0.count == p })
        else { return nil }
        let k = p + 1
        let design = X.map { [1.0] + $0 }

        var xtx = Array(repeating: Array(repeating: 0.0, count: k), count: k)
        var xty = Array(repeating: 0.0, count: k)
        for i in 0..<n {
            for a in 0..<k {
                xty[a] += design[i][a] * y[i]
                for b in 0..<k { xtx[a][b] += design[i][a] * design[i][b] }
            }
        }
        guard let inverse = invert(xtx) else { return nil }
        let beta = (0..<k).map { a in (0..<k).reduce(0.0) { $0 + inverse[a][$1] * xty[$1] } }

        guard let yMean = mean(y) else { return nil }
        var ssRes = 0.0, ssTot = 0.0
        for i in 0..<n {
            let fitted = zip(beta, design[i]).reduce(0.0) { $0 + $1.0 * $1.1 }
            ssRes += (y[i] - fitted) * (y[i] - fitted)
            ssTot += (y[i] - yMean) * (y[i] - yMean)
        }
        guard ssTot > 0 else { return nil }
        let df = Double(n - k)
        let sigma2 = ssRes / df
        let covariance = inverse.map { row in row.map { $0 * sigma2 } }
        let se = (0..<k).map { max(0, covariance[$0][$0]).squareRoot() }
        let pValues = (0..<k).map { index -> Double in
            guard se[index] > 0 else { return ssRes <= 1e-12 ? 0 : 1 }
            return twoSidedT(t: abs(beta[index] / se[index]), df: df)
        }
        let r2 = max(0, min(1, 1 - ssRes / ssTot))
        let modelP: Double = {
            guard r2 < 1 else { return 0 }
            let f = (r2 / Double(p)) / ((1 - r2) / df)
            return fTestP(f: f, df1: Double(p), df2: df)
        }()
        return Regression(
            coefficients: beta,
            standardErrors: se,
            pValues: pValues,
            rSquared: r2,
            n: n,
            covariance: covariance,
            modelP: modelP
        )
    }

    /// One-predictor OLS: β is the change in y per unit of x.
    static func regress(_ pairs: [(x: Double, y: Double)]) -> Regression? {
        ols(X: pairs.map { [$0.x] }, y: pairs.map(\.y))
    }

    /// Two slopes that meet at `knot`: y = a + β_below·min(x−k, 0) + β_above·max(x−k, 0).
    ///
    /// Each β is "per unit of x" on its own side of the knot, so a sleep U-shape
    /// shows as a negative β_below and a positive β_above rather than cancelling
    /// into one flat line.
    struct HingeRegression {
        let knot: Double
        let regression: Regression
        let nBelow: Int
        let nAbove: Int

        var betaBelow: Double { regression.coefficients[1] }
        var betaAbove: Double { regression.coefficients[2] }
        var seBelow: Double { regression.standardErrors[1] }
        var seAbove: Double { regression.standardErrors[2] }
        var pBelow: Double { regression.pValues[1] }
        var pAbove: Double { regression.pValues[2] }
        var ciBelow: (low: Double, high: Double) { regression.confidenceInterval(coefficient: 1) }
        var ciAbove: (low: Double, high: Double) { regression.confidenceInterval(coefficient: 2) }
        var rSquared: Double { regression.rSquared }
        var n: Int { regression.n }
        /// Fitted value at the knot.
        var valueAtKnot: Double { regression.intercept }

        static func basis(_ x: Double, knot: Double) -> [Double] {
            [min(x - knot, 0), max(x - knot, 0)]
        }

        func y(at x: Double) -> Double { regression.predict(Self.basis(x, knot: knot)) }

        func band(at x: Double) -> (low: Double, high: Double) {
            regression.meanResponseCI(Self.basis(x, knot: knot))
        }
    }

    /// Needs three points strictly on each side of the knot, or one of the
    /// slopes would be fitted through a single night.
    static func hingeRegress(_ pairs: [(x: Double, y: Double)], knot: Double) -> HingeRegression? {
        let below = pairs.filter { $0.x < knot }.count
        let above = pairs.filter { $0.x > knot }.count
        guard below >= 3, above >= 3,
              let fit = ols(X: pairs.map { HingeRegression.basis($0.x, knot: knot) }, y: pairs.map(\.y))
        else { return nil }
        return HingeRegression(knot: knot, regression: fit, nBelow: below, nAbove: above)
    }

    /// Gauss–Jordan inverse with partial pivoting. Nil when singular.
    static func invert(_ matrix: [[Double]]) -> [[Double]]? {
        let n = matrix.count
        guard n > 0, matrix.allSatisfy({ $0.count == n }) else { return nil }
        var a = matrix
        var inv = (0..<n).map { i in (0..<n).map { $0 == i ? 1.0 : 0.0 } }
        let scale = max(1e-300, matrix.flatMap { $0 }.map(abs).max() ?? 1)
        for col in 0..<n {
            var pivot = col
            for row in (col + 1)..<n where abs(a[row][col]) > abs(a[pivot][col]) { pivot = row }
            guard abs(a[pivot][col]) > 1e-12 * scale else { return nil }
            a.swapAt(pivot, col)
            inv.swapAt(pivot, col)
            let diag = a[col][col]
            for k in 0..<n {
                a[col][k] /= diag
                inv[col][k] /= diag
            }
            for row in 0..<n where row != col {
                let factor = a[row][col]
                guard factor != 0 else { continue }
                for k in 0..<n {
                    a[row][k] -= factor * a[col][k]
                    inv[row][k] -= factor * inv[col][k]
                }
            }
        }
        return inv
    }

    // MARK: - EWMA variability

    /// Weight decay per day back.
    static let ewmaAlpha = 0.15
    /// Days back that still count at all.
    static let ewmaHorizon = 28
    /// Prior days needed in the horizon, and how many of them in the last fortnight.
    static let ewmaMinimumHistory = 5
    static let ewmaMinimumRecent = 3

    /// How far today's value sits from the recent past, weighted towards the recent past:
    ///
    ///     v_t = √( Σ_{k=1…28} w_k·(x_{t−k} − x_t)² / Σ_{k=1…28} w_k ),   w_k = (1 − α)^(k−1),  α = 0.15
    ///
    /// `k` is days back; a day with no value drops out of both sums. With α = 0.15
    /// the weights halve every ~4.3 days, day 14 counts 12% of yesterday and
    /// day 28 about 1% — an effective window of about two weeks (2/α − 1 ≈ 12
    /// days). Units are those of `x` (hours for sleep length and clock times).
    /// Nil until there are `ewmaMinimumHistory` prior days in the horizon, at
    /// least `ewmaMinimumRecent` of them in the last 14.
    static func ewmaDeviation(
        current: Double,
        history: [(lag: Int, value: Double)],
        alpha: Double = ewmaAlpha
    ) -> Double? {
        let usable = history.filter { $0.lag >= 1 && $0.lag <= ewmaHorizon }
        guard usable.count >= ewmaMinimumHistory,
              usable.filter({ $0.lag <= 14 }).count >= ewmaMinimumRecent
        else { return nil }
        var weighted = 0.0
        var totalWeight = 0.0
        for entry in usable {
            let weight = pow(1 - alpha, Double(entry.lag - 1))
            weighted += weight * (entry.value - current) * (entry.value - current)
            totalWeight += weight
        }
        return (weighted / totalWeight).squareRoot()
    }

    // MARK: - Multiple comparisons

    /// Benjamini–Hochberg step-up adjusted p-values, in input order. A result
    /// with adjusted p < q is a discovery at false-discovery rate q.
    static func benjaminiHochberg(_ pValues: [Double]) -> [Double] {
        let m = pValues.count
        let order = pValues.indices.sorted { pValues[$0] < pValues[$1] }
        var adjusted = [Double](repeating: 1, count: m)
        var running = 1.0
        for rank in stride(from: m - 1, through: 0, by: -1) {
            let index = order[rank]
            running = min(running, pValues[index] * Double(m) / Double(rank + 1))
            adjusted[index] = min(1, running)
        }
        return adjusted
    }

    // MARK: - t distribution

    /// Two-sided tail probability of Student's t.
    ///
    /// Via the regularised incomplete beta function, which is the standard
    /// closed form: `p = I_{df/(df+t²)}(df/2, 1/2)`. Worth the fifty lines —
    /// with samples this small, a normal approximation is wrong by enough to
    /// change whether something reads as significant.
    static func twoSidedT(t: Double, df: Double) -> Double {
        guard df > 0, t.isFinite else { return 1 }
        let x = df / (df + t * t)
        return min(1, max(0, incompleteBeta(a: df / 2, b: 0.5, x: x)))
    }

    /// Upper-tail probability of the F distribution: `I_{d2/(d2+d1·F)}(d2/2, d1/2)`.
    static func fTestP(f: Double, df1: Double, df2: Double) -> Double {
        guard f.isFinite, f > 0, df1 > 0, df2 > 0 else { return f.isInfinite ? 0 : 1 }
        let x = df2 / (df2 + df1 * f)
        return min(1, max(0, incompleteBeta(a: df2 / 2, b: df1 / 2, x: x)))
    }

    /// Regularised incomplete beta `I_x(a, b)`, by continued fraction
    /// (Numerical Recipes §6.4).
    private static func incompleteBeta(a: Double, b: Double, x: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        let logBeta = lgamma(a + b) - lgamma(a) - lgamma(b)
            + a * log(x) + b * log(1 - x)
        // The continued fraction converges quickly only on one side of the
        // symmetry point, so reflect when needed.
        if x < (a + 1) / (a + b + 2) {
            return exp(logBeta) * betaContinuedFraction(a: a, b: b, x: x) / a
        } else {
            return 1 - exp(logBeta) * betaContinuedFraction(a: b, b: a, x: 1 - x) / b
        }
    }

    private static func betaContinuedFraction(a: Double, b: Double, x: Double) -> Double {
        let tiny = 1e-30
        let epsilon = 3e-12
        let qab = a + b, qap = a + 1, qam = a - 1

        var c = 1.0
        var d = 1 - qab * x / qap
        if abs(d) < tiny { d = tiny }
        d = 1 / d
        var result = d

        for m in 1...200 {
            let mDouble = Double(m)
            let m2 = 2 * mDouble

            var aa = mDouble * (b - mDouble) * x / ((qam + m2) * (a + m2))
            d = 1 + aa * d
            if abs(d) < tiny { d = tiny }
            c = 1 + aa / c
            if abs(c) < tiny { c = tiny }
            d = 1 / d
            result *= d * c

            aa = -(a + mDouble) * (qab + mDouble) * x / ((a + m2) * (qap + m2))
            d = 1 + aa * d
            if abs(d) < tiny { d = tiny }
            c = 1 + aa / c
            if abs(c) < tiny { c = tiny }
            d = 1 / d
            let delta = d * c
            result *= delta

            if abs(delta - 1) < epsilon { break }
        }
        return result
    }
}

// MARK: - Pairing

/// Builds the complete-case pairs a correlation needs.
///
/// Separate from `Stats` because *which* rows to drop is a data-modelling
/// decision, not a statistical one, and getting it wrong is the most likely way
/// to produce a confidently wrong number here. Missing is not zero: a day with
/// no caffeine logged is not a day with zero caffeine, and averaging the two
/// together is how you conclude coffee helps you sleep.
enum Paired {
    static func build(
        _ rows: [DayFeatures],
        x: (DayFeatures) -> Double?,
        y: (DayFeatures) -> Double?
    ) -> [(x: Double, y: Double)] {
        rows.compactMap { row in
            guard let xValue = x(row), let yValue = y(row) else { return nil }
            return (x: xValue, y: yValue)
        }
    }

    /// Same, but pairing today's predictor with **tomorrow's** outcome.
    ///
    /// Needed for anything where the effect is expected to arrive late — a
    /// restaurant meal showing up as next-day fatigue. Matches on day keys
    /// rather than array position so a gap in logging cannot silently pair
    /// Monday with Thursday.
    static func lagged(
        _ rows: [DayFeatures],
        lag: Int,
        x: (DayFeatures) -> Double?,
        y: (DayFeatures) -> Double?
    ) -> [(x: Double, y: Double)] {
        let byKey = Dictionary(uniqueKeysWithValues: rows.map { ($0.dayKey, $0) })
        return rows.compactMap { row in
            guard let xValue = x(row),
                  let laterKey = DayKey.offset(row.dayKey, by: lag),
                  let later = byKey[laterKey],
                  let yValue = y(later)
            else { return nil }
            return (x: xValue, y: yValue)
        }
    }

    /// Lagged pairs with a control taken from the **outcome** day.
    ///
    /// Sleep the night after a restaurant meal is the confounder for next-day
    /// fatigue; it lives on the later row, not the meal row.
    static func laggedControlled(
        _ rows: [DayFeatures],
        lag: Int,
        x: (DayFeatures) -> Double?,
        y: (DayFeatures) -> Double?,
        controllingFor: (DayFeatures) -> Double?
    ) -> [(x: Double, y: Double, z: Double)] {
        let byKey = Dictionary(uniqueKeysWithValues: rows.map { ($0.dayKey, $0) })
        return rows.compactMap { row in
            guard let xValue = x(row),
                  let laterKey = DayKey.offset(row.dayKey, by: lag),
                  let later = byKey[laterKey],
                  let yValue = y(later),
                  let zValue = controllingFor(later)
            else { return nil }
            return (x: xValue, y: yValue, z: zValue)
        }
    }
}
