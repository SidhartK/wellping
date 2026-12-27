import XCTest
@testable import WellPing

final class FatigueOnsetTests: XCTestCase {

    /// Deterministic generator so the simulations are reproducible.
    private struct LCG {
        var state: UInt64
        mutating func uniform() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
        mutating func normal() -> Double {
            let u1 = max(uniform(), 1e-12), u2 = uniform()
            return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
        }
    }

    private func simulate(n: Int, beta: [Double], seed: UInt64) -> (X: [[Double]], y: [Double]) {
        var rng = LCG(state: seed)
        var X: [[Double]] = [], y: [Double] = []
        for _ in 0..<n {
            let x = (1..<beta.count).map { _ in rng.normal() }
            let p = Stats.logistic(zip(beta, [1.0] + x).reduce(0) { $0 + $1.0 * $1.1 })
            X.append(x)
            y.append(rng.uniform() < p ? 1 : 0)
        }
        return (X, y)
    }

    // MARK: Stats.firthLogistic

    func testRecoversKnownCoefficientsOnALargeSample() {
        let truth = [-0.5, 1.0, -0.7]
        let (X, y) = simulate(n: 4000, beta: truth, seed: 7)
        let fit = Stats.firthLogistic(X: X, y: y, days: Array(0..<X.count))!
        for (estimate, target) in zip(fit.coefficients, truth) {
            XCTAssertEqual(estimate, target, accuracy: 0.12)
        }
        // The truth should sit inside its own 95% CI.
        for index in truth.indices {
            let ci = fit.confidenceInterval(coefficient: index)
            XCTAssertTrue(ci.low < truth[index] && truth[index] < ci.high, "β\(index) CI \(ci)")
        }
    }

    /// Perfect separation sends ML to ±∞; Firth must stay finite and keep the sign.
    func testFirthStaysFiniteUnderPerfectSeparation() {
        let X: [[Double]] = (0..<20).map { [Double($0)] }
        let y: [Double] = (0..<20).map { $0 < 10 ? 0 : 1 }
        let fit = Stats.firthLogistic(X: X, y: y, days: Array(0..<20))!
        XCTAssertTrue(fit.coefficients.allSatisfy(\.isFinite))
        XCTAssertGreaterThan(fit.coefficients[1], 0)
        XCTAssertLessThan(fit.coefficients[1], 10)
    }

    /// Independent days: the HAC sandwich should agree with the model-based
    /// SE, sqrt(diag I⁻¹), to within sampling noise.
    func testSandwichMatchesModelSEOnIndependentDays() {
        let truth = [0.2, 0.8]
        let (X, y) = simulate(n: 3000, beta: truth, seed: 11)
        let fit = Stats.firthLogistic(X: X, y: y, days: Array(0..<X.count))!

        var info = [[0.0, 0.0], [0.0, 0.0]]
        for (row, _) in zip(X, y) {
            let p = fit.probability(row)
            let d = [1.0, row[0]]
            for a in 0..<2 { for b in 0..<2 { info[a][b] += p * (1 - p) * d[a] * d[b] } }
        }
        let modelSE = Stats.invert(info)!.enumerated().map { $0.element[$0.offset].squareRoot() }
        for index in 0..<2 {
            XCTAssertEqual(fit.standardErrors[index] / modelSE[index], 1, accuracy: 0.15)
        }
    }

    /// Persistent predictor + persistent latent tiredness: HAC errors must be
    /// wider than the same fit treated as independent (lag 0 → plain sandwich).
    func testNeweyWestWidensErrorsWhenDaysAreCorrelated() {
        var rng = LCG(state: 3)
        var x = 0.0, latent = 0.0
        var X: [[Double]] = [], y: [Double] = []
        for _ in 0..<400 {
            x = 0.9 * x + rng.normal() * 0.44
            latent = 0.9 * latent + rng.normal() * 0.6
            let p = Stats.logistic(0.5 * x + latent)
            X.append([x])
            y.append(rng.uniform() < p ? 1 : 0)
        }
        let days = Array(0..<X.count)
        let hac = Stats.firthLogistic(X: X, y: y, days: days, lag: 8)!
        let plain = Stats.firthLogistic(X: X, y: y, days: days, lag: 0)!
        XCTAssertGreaterThan(hac.standardErrors[1], plain.standardErrors[1] * 1.2)
    }

    func testRejectsAOneSidedOutcome() {
        let X: [[Double]] = (0..<30).map { [Double($0)] }
        XCTAssertNil(Stats.firthLogistic(X: X, y: Array(repeating: 1, count: 30), days: Array(0..<30)))
    }

    func testNeweyWestLagRuleOfThumb() {
        XCTAssertEqual(Stats.neweyWestLag(n: 40), 3)
        XCTAssertEqual(Stats.neweyWestLag(n: 100), 4)
        XCTAssertEqual(Stats.neweyWestLag(n: 5), 2)
    }

    // MARK: FatigueOnsetEngine

    /// Rows where short sleep makes tired days likely; iron never varies.
    private func rows(count: Int, seed: UInt64) -> [DayFeatures] {
        var rng = LCG(state: seed)
        let start = DayKey.date(from: "2026-01-01")!
        return (0..<count).map { i in
            let key = DayKey.offset("2026-01-01", by: i)!
            var row = DayFeatures(date: start.addingTimeInterval(Double(i) * 86_400), dayKey: key)
            let sleepDev = rng.normal()
            row.sleepDevFromMedian = sleepDev
            row.sleepDebtEWMA = rng.normal() * 0.8
            row.caffeineEWMA = 150 + rng.normal() * 40
            row.exercisedYesterday = rng.uniform() < 0.4
            row.ironAdherence14d = 1
            let p = Stats.logistic(-0.2 - 1.3 * sleepDev)
            row.fatiguedHours = rng.uniform() < p ? 3 + rng.uniform() * 3 : rng.uniform() * 2.75
            return row
        }
    }

    func testEngineFindsTheSleepEffectAndDropsAConstantPredictor() {
        guard case .ready(let result) = FatigueOnsetEngine.run(rows(count: 300, seed: 5)) else {
            return XCTFail("expected a fit")
        }
        let sleep = result.effects.first { $0.predictorID == "sleepLastNight" }!
        XCTAssertLessThan(sleep.oddsRatioCI.high, 1)          // more sleep → fewer tired days
        XCTAssertLessThan(sleep.q, 0.05)
        XCTAssertFalse(result.effects.contains { $0.predictorID == "ironAdherence" })
        XCTAssertEqual(result.dropped.map(\.label), ["Iron adherence"])
    }

    func testEffectsAreSortedByAbsoluteLogOddsPerSD() {
        guard case .ready(let result) = FatigueOnsetEngine.run(rows(count: 300, seed: 5)) else {
            return XCTFail("expected a fit")
        }
        let sizes = result.effects.map { abs(log($0.oddsRatioPerSD)) }
        XCTAssertEqual(sizes, sizes.sorted(by: >))
        XCTAssertEqual(result.effects.first?.predictorID, "sleepLastNight")   // the simulated driver
    }

    func testFullSampleIsNotAnEarlyRead() {
        guard case .ready(let result) = FatigueOnsetEngine.run(rows(count: 300, seed: 5)) else {
            return XCTFail("expected a fit")
        }
        XCTAssertFalse(result.isEarlyRead)
    }

    /// 28–39 complete days: shown, but labelled early.
    func testBetween28And40DaysIsAnEarlyRead() {
        guard case .ready(let result) = FatigueOnsetEngine.run(rows(count: 34, seed: 9)) else {
            return XCTFail("expected a fit at 33 complete days")
        }
        XCTAssertGreaterThanOrEqual(result.n, FatigueOnsetEngine.minimumSample)
        XCTAssertTrue(result.isEarlyRead)
    }

    func testEngineWaitsForEnoughDays() {
        let outcome = FatigueOnsetEngine.run(rows(count: 20, seed: 5))
        guard case .insufficient(let have, _, _) = outcome else { return XCTFail("expected insufficient") }
        XCTAssertLessThanOrEqual(have, 19)                    // day 1 has no "yesterday"
        XCTAssertGreaterThan(FatigueOnsetEngine.daysUntilReady(outcome), 0)
    }
}
