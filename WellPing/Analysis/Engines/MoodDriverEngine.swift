import Foundation

/// Ranks which logged habits most move day-to-day mood via permutation importance.
///
/// This is the on-device stand-in for "train a model and run SHAP": with personal
/// *n* in the dozens, a small ridge regression plus column shuffles is honest
/// enough to surface relative importance without inventing causal certainty.
///
/// **Runs automatically** once there are enough mood days and a usable predictor
/// matrix (`minimumSample`). Until then `run` returns `nil` and Insights stays quiet.
enum MoodDriverEngine {

    /// Days with a mood mean before the ranking is shown at all.
    static let minimumSample = 60
    /// A predictor must be present on at least this fraction of mood days.
    static let minimumCoverage = 0.55
    /// Light ridge keeps collinear habits (steps vs exercise) from exploding.
    static let ridgeLambda = 1e-2
    /// Shuffles per column — enough for a stable ranking, cheap on-device.
    static let permutations = 24

    struct Predictor {
        let id: String
        let label: String
        let extract: (DayFeatures) -> Double?
    }

    struct Driver: Identifiable, Equatable {
        var id: String { predictorID }
        let predictorID: String
        let label: String
        /// Mean increase in MSE when this column is shuffled (higher = more important).
        let importance: Double
        /// Share of total positive importance, 0–1.
        let share: Double
        /// Sign of the ridge coefficient after standardising predictors (+ → higher mood).
        let direction: Double
        /// Standard error of `share` across the shuffles — how settled the estimate is,
        /// not a sampling interval over days.
        var shareSE: Double = 0

        /// 95% t-interval for `share` across the `permutations` shuffles, floored at zero.
        var shareInterval: (low: Double, high: Double) {
            let half = Stats.tCritical(df: Double(MoodDriverEngine.permutations - 1)) * shareSE
            return (max(0, share - half), share + half)
        }
    }

    struct Ranking: Equatable {
        let n: Int
        let predictorsUsed: Int
        let drivers: [Driver]
        /// Baseline MSE of the fitted model (for debugging / tests).
        let baselineMSE: Double
    }

    /// Candidates considered for the matrix. Sparse ones drop out via coverage.
    static let predictors: [Predictor] = [
        Predictor(id: "sleepHours", label: "Sleep hours", extract: { $0.sleepHours }),
        Predictor(id: "sleepDebtEWMA", label: "Sleep debt", extract: { $0.sleepDebtEWMA }),
        Predictor(id: "wakeConsistency", label: "EWMA-dev wake time", extract: { $0.wakeTimeEWMADev }),
        Predictor(id: "sleepVariability", label: "EWMA-dev sleep length", extract: { $0.sleepHoursEWMADev }),
        Predictor(id: "bedtimeVariability", label: "EWMA-dev bedtime", extract: { $0.bedTimeEWMADev }),
        Predictor(id: "steps", label: "Steps", extract: { $0.steps }),
        Predictor(id: "exerciseMinutes", label: "Exercise", extract: { $0.exerciseMinutes }),
        Predictor(id: "climbingMinutes", label: "Climbing", extract: { $0.climbingMinutes }),
        Predictor(id: "caffeineEWMA", label: "Recent caffeine", extract: { $0.caffeineEWMA }),
        Predictor(id: "eveningCaffeine", label: "Evening caffeine", extract: { $0.eveningCaffeineMg }),
        Predictor(id: "morningCaffeine", label: "Morning caffeine", extract: { $0.morningCaffeineMg }),
        Predictor(id: "screenTime", label: "Screen time", extract: { $0.screenTimeMinutes }),
        Predictor(id: "awakeSunlight", label: "Sunlight while awake", extract: { $0.awakeSunlightHours }),
        Predictor(id: "sunlight", label: "Sunlight", extract: { $0.sunlightHours }),
        Predictor(id: "mealCount", label: "Meals", extract: { Double($0.mealCount) }),
        Predictor(id: "mealTiming", label: "Meals off usual times", extract: { $0.mealTimingDeviationHours }),
        Predictor(id: "mealGap", label: "Longest meal gap", extract: { $0.longestMealGapHours }),
        Predictor(id: "napMinutes", label: "Naps", extract: { $0.napMinutes }),
        Predictor(id: "jetLag", label: "Jet lag", extract: { $0.jetLagHours }),
        Predictor(id: "vitamins", label: "Vitamin frequency", extract: { $0.supplementFrequency7d }),
    ]

    /// How many more mood days until the ranking can appear (0 when ready or past).
    static func daysUntilReady(_ rows: [DayFeatures]) -> Int {
        let n = rows.filter { $0.moodMean != nil }.count
        return max(0, minimumSample - n)
    }

    /// `nil` until `minimumSample` mood days and at least two usable predictors.
    static func run(
        _ rows: [DayFeatures],
        seed: UInt64 = 0xC0FFEE
    ) -> Ranking? {
        let moodRows = rows.filter { $0.moodMean != nil }
        guard moodRows.count >= minimumSample else { return nil }

        let yRaw = moodRows.map { $0.moodMean! }
        guard let ySD = Stats.standardDeviation(yRaw), ySD > 1e-9 else { return nil }

        // Keep predictors with enough coverage on mood days.
        var usable: [(Predictor, [Double])] = []
        for predictor in predictors {
            let values = moodRows.map { predictor.extract($0) }
            let present = values.compactMap { $0 }
            guard Double(present.count) / Double(moodRows.count) >= minimumCoverage,
                  let median = Stats.median(present),
                  Stats.standardDeviation(present).map({ $0 > 1e-9 }) == true
            else { continue }
            let filled = values.map { $0 ?? median }
            usable.append((predictor, filled))
        }
        guard usable.count >= 2 else { return nil }

        let n = moodRows.count
        let p = usable.count

        // Standardise so coefficients / importance are on a comparable scale.
        var X = Array(repeating: Array(repeating: 0.0, count: p), count: n)
        var means = Array(repeating: 0.0, count: p)
        var scales = Array(repeating: 1.0, count: p)
        for j in 0..<p {
            let col = usable[j].1
            let mean = Stats.mean(col)!
            let sd = Stats.standardDeviation(col)!
            means[j] = mean
            scales[j] = sd
            for i in 0..<n {
                X[i][j] = (col[i] - mean) / sd
            }
        }
        let yMean = Stats.mean(yRaw)!
        let y = yRaw.map { ($0 - yMean) / ySD }

        guard let beta = ridgeCoefficients(X: X, y: y, lambda: ridgeLambda) else { return nil }
        let baseline = meanSquaredError(X: X, y: y, beta: beta)

        var rng = SplitMix64(seed: seed)
        var importances = Array(repeating: 0.0, count: p)
        var importanceSEs = Array(repeating: 0.0, count: p)
        for j in 0..<p {
            var deltas: [Double] = []
            for _ in 0..<permutations {
                var shuffled = X
                shuffleColumn(&shuffled, column: j, rng: &rng)
                guard let b = ridgeCoefficients(X: shuffled, y: y, lambda: ridgeLambda) else { continue }
                deltas.append(meanSquaredError(X: shuffled, y: y, beta: b) - baseline)
            }
            importances[j] = deltas.reduce(0, +) / Double(permutations)
            importanceSEs[j] = (Stats.standardDeviation(deltas) ?? 0) / Double(max(1, deltas.count)).squareRoot()
        }

        // Negative importance (shuffle helps) is noise — clamp before sharing.
        let positive = importances.map { max(0, $0) }
        let sum = positive.reduce(0, +)
        var drivers: [Driver] = []
        for j in 0..<p {
            drivers.append(Driver(
                predictorID: usable[j].0.id,
                label: usable[j].0.label,
                importance: positive[j],
                share: sum > 0 ? positive[j] / sum : 0,
                direction: beta[j],
                shareSE: sum > 0 ? importanceSEs[j] / sum : 0
            ))
        }
        drivers.sort { $0.importance > $1.importance }

        return Ranking(
            n: n,
            predictorsUsed: p,
            drivers: drivers,
            baselineMSE: baseline
        )
    }

    // MARK: - Linear algebra (plain Foundation)

    /// Solves (XᵀX + λI)β = Xᵀy for standardised design matrix X.
    static func ridgeCoefficients(X: [[Double]], y: [Double], lambda: Double) -> [Double]? {
        let n = X.count
        guard n > 0, let p = X.first?.count, p > 0, y.count == n else { return nil }

        var xtx = Array(repeating: Array(repeating: 0.0, count: p), count: p)
        var xty = Array(repeating: 0.0, count: p)
        for i in 0..<n {
            for j in 0..<p {
                xty[j] += X[i][j] * y[i]
                for k in j..<p {
                    xtx[j][k] += X[i][j] * X[i][k]
                }
            }
        }
        for j in 0..<p {
            for k in 0..<j { xtx[j][k] = xtx[k][j] }
            xtx[j][j] += lambda
        }
        return solveSymmetric(xtx, xty)
    }

    static func meanSquaredError(X: [[Double]], y: [Double], beta: [Double]) -> Double {
        let n = X.count
        guard n > 0 else { return 0 }
        var sum = 0.0
        for i in 0..<n {
            var pred = 0.0
            for j in 0..<beta.count { pred += X[i][j] * beta[j] }
            let err = y[i] - pred
            sum += err * err
        }
        return sum / Double(n)
    }

    /// Gaussian elimination with partial pivoting on an augmented [A|b] system.
    private static func solveSymmetric(_ aIn: [[Double]], _ bIn: [Double]) -> [Double]? {
        let n = bIn.count
        var a = aIn
        var b = bIn
        for col in 0..<n {
            var pivot = col
            var best = abs(a[col][col])
            for row in (col + 1)..<n {
                let v = abs(a[row][col])
                if v > best { best = v; pivot = row }
            }
            guard best > 1e-12 else { return nil }
            if pivot != col {
                a.swapAt(pivot, col)
                b.swapAt(pivot, col)
            }
            let diag = a[col][col]
            for row in (col + 1)..<n {
                let factor = a[row][col] / diag
                if factor == 0 { continue }
                for k in col..<n {
                    a[row][k] -= factor * a[col][k]
                }
                b[row] -= factor * b[col]
            }
        }
        var x = Array(repeating: 0.0, count: n)
        for i in stride(from: n - 1, through: 0, by: -1) {
            var sum = b[i]
            for k in (i + 1)..<n { sum -= a[i][k] * x[k] }
            guard abs(a[i][i]) > 1e-12 else { return nil }
            x[i] = sum / a[i][i]
        }
        return x
    }

    private static func shuffleColumn(_ X: inout [[Double]], column: Int, rng: inout SplitMix64) {
        let n = X.count
        guard n > 1 else { return }
        var values = X.map { $0[column] }
        for i in stride(from: n - 1, through: 1, by: -1) {
            let j = Int(rng.next() % UInt64(i + 1))
            values.swapAt(i, j)
        }
        for i in 0..<n { X[i][column] = values[i] }
    }
}

/// Tiny deterministic RNG so permutation rankings are stable in tests / across launches.
private struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 0xDEADBEEF : seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
