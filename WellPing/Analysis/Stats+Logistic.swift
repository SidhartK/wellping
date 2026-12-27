import Foundation

/// Logistic regression for interpretable effects on small, autocorrelated series.
///
/// Two departures from textbook maximum likelihood, both for small *n*:
///
/// 1. **Firth's penalised likelihood.** ML log-odds are biased away from zero by
///    O(1/n), and diverge outright when a predictor separates the outcome (every
///    short-sleep day tired). Firth adds ½·log|I(β)| to the log-likelihood, which
///    removes the O(1/n) bias and keeps every estimate finite.
/// 2. **Newey–West (HAC) sandwich standard errors.** Days are not independent —
///    the EWMA predictors carry ~60% of yesterday by construction, and tired
///    days come in runs — so the model-based I⁻¹ understates uncertainty.
///    Var(β̂) = I⁻¹ B I⁻¹, B = Σₜ Σₛ k(|dₜ − dₛ|) sₜ sₛᵀ with Bartlett weights
///    k(j) = max(0, 1 − j/(L+1)) on **calendar** distance, so gaps in the log
///    are handled and B stays positive semi-definite (Bochner).
extension Stats {

    struct LogisticFit {
        /// `[intercept, β₁, …]`, log-odds.
        let coefficients: [Double]
        /// Newey–West standard errors.
        let standardErrors: [Double]
        /// Two-sided p from t with n − k df (a small-sample guard on the HAC z).
        let pValues: [Double]
        let n: Int
        /// Days with y = 1.
        let events: Int
        let lag: Int
        let iterations: Int

        var residualDF: Int { n - coefficients.count }

        func confidenceInterval(coefficient index: Int, level: Double = 0.95) -> (low: Double, high: Double) {
            let half = Stats.tCritical(df: Double(max(1, residualDF)), level: level) * standardErrors[index]
            return (coefficients[index] - half, coefficients[index] + half)
        }

        func probability(_ x: [Double]) -> Double {
            Stats.logistic(zip(coefficients, [1.0] + x).reduce(0) { $0 + $1.0 * $1.1 })
        }
    }

    static func logistic(_ z: Double) -> Double {
        z >= 0 ? 1 / (1 + exp(-z)) : exp(z) / (1 + exp(z))
    }

    /// Andrews-style rule of thumb, ⌊4(n/100)^(2/9)⌋, at least 1.
    static func neweyWestLag(n: Int) -> Int {
        max(1, Int((4 * pow(Double(n) / 100, 2.0 / 9)).rounded(.down)))
    }

    /// Firth-penalised logistic regression with Newey–West standard errors.
    ///
    /// - Parameters:
    ///   - X: predictors per row, **no** leading 1.
    ///   - y: outcomes, 0 or 1.
    ///   - days: calendar day index per row (for the HAC weights).
    ///   - lag: Bartlett bandwidth L; defaults to `neweyWestLag(n:)`.
    /// - Returns: nil when the design is singular, both outcomes are not present,
    ///   or there are no residual degrees of freedom.
    static func firthLogistic(
        X: [[Double]],
        y: [Double],
        days: [Int],
        lag: Int? = nil,
        maxIterations: Int = 100,
        tolerance: Double = 1e-8
    ) -> LogisticFit? {
        let n = y.count
        guard n == X.count, n == days.count, let p = X.first?.count,
              X.allSatisfy({ $0.count == p })
        else { return nil }
        let k = p + 1
        let events = y.filter { $0 > 0.5 }.count
        guard n > k, events > 0, events < n else { return nil }

        let design = X.map { [1.0] + $0 }
        var beta = [Double](repeating: 0, count: k)
        var probs = [Double](repeating: 0.5, count: n)
        var infoInverse = [[Double]]()
        var leverage = [Double](repeating: 0, count: n)
        var iterations = 0

        func refresh() -> Bool {
            probs = design.map { row in logistic(zip(beta, row).reduce(0) { $0 + $1.0 * $1.1 }) }
            var info = Array(repeating: Array(repeating: 0.0, count: k), count: k)
            for i in 0..<n {
                let w = probs[i] * (1 - probs[i])
                for a in 0..<k { for b in 0..<k { info[a][b] += w * design[i][a] * design[i][b] } }
            }
            guard let inverse = invert(info) else { return false }
            infoInverse = inverse
            // hᵢ = wᵢ · xᵢᵀ I⁻¹ xᵢ — diagonal of the weighted hat matrix.
            for i in 0..<n {
                let w = probs[i] * (1 - probs[i])
                var quad = 0.0
                for a in 0..<k { for b in 0..<k { quad += design[i][a] * inverse[a][b] * design[i][b] } }
                leverage[i] = w * quad
            }
            return true
        }

        guard refresh() else { return nil }
        while iterations < maxIterations {
            iterations += 1
            // Firth-modified score: U* = Σ xᵢ (yᵢ − pᵢ + hᵢ(½ − pᵢ)).
            var score = [Double](repeating: 0, count: k)
            for i in 0..<n {
                let r = y[i] - probs[i] + leverage[i] * (0.5 - probs[i])
                for a in 0..<k { score[a] += design[i][a] * r }
            }
            var step = (0..<k).map { a in (0..<k).reduce(0.0) { $0 + infoInverse[a][$1] * score[$1] } }
            // logistf's maxstep: cap the largest coordinate move at 5 log-odds.
            let largest = step.map(abs).max() ?? 0
            if largest > 5 { step = step.map { $0 * 5 / largest } }
            beta = zip(beta, step).map(+)
            guard refresh() else { return nil }
            if largest < tolerance { break }
        }

        // Per-row modified scores, then the Bartlett-weighted meat on calendar distance.
        let scores: [[Double]] = (0..<n).map { i in
            let r = y[i] - probs[i] + leverage[i] * (0.5 - probs[i])
            return design[i].map { $0 * r }
        }
        let bandwidth = lag ?? neweyWestLag(n: n)
        var meat = Array(repeating: Array(repeating: 0.0, count: k), count: k)
        for t in 0..<n {
            for s in 0..<n {
                let weight = max(0, 1 - Double(abs(days[t] - days[s])) / Double(bandwidth + 1))
                guard weight > 0 else { continue }
                for a in 0..<k { for b in 0..<k { meat[a][b] += weight * scores[t][a] * scores[s][b] } }
            }
        }
        // HC1-style n/(n−k) small-sample scaling.
        let scale = Double(n) / Double(n - k)
        let covariance = (0..<k).map { a in
            (0..<k).map { b in
                var total = 0.0
                for c in 0..<k { for d in 0..<k { total += infoInverse[a][c] * meat[c][d] * infoInverse[d][b] } }
                return total * scale
            }
        }

        let se = (0..<k).map { max(0, covariance[$0][$0]).squareRoot() }
        let df = Double(n - k)
        let pValues = (0..<k).map { index -> Double in
            guard se[index] > 0 else { return 1 }
            return twoSidedT(t: abs(beta[index] / se[index]), df: df)
        }

        return LogisticFit(
            coefficients: beta,
            standardErrors: se,
            pValues: pValues,
            n: n,
            events: events,
            lag: bandwidth,
            iterations: iterations
        )
    }
}
