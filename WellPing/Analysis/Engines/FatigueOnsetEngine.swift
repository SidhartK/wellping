import Foundation

/// **Was today a tired day?** — tired or napping for `TiredDay.thresholdHours`
/// or more.
///
/// The split was first "any tiredness", but that is ~92% of days: too few
/// untired days to estimate anything. Model: Firth logistic
/// regression with Newey–West standard errors (`Stats.firthLogistic`).
///
/// **For learning, not forecasting.** Every choice here favours coefficients
/// that mean something over predictions that score well:
/// - no penalty beyond Firth's (ridge would shrink the effects and void the CIs);
/// - no lagged outcome (it would absorb part of the sleep effect);
/// - sleep split into *last night* and *the nights before*, so the two are not
///   the same variable twice;
/// - complete cases only — imputed values bias coefficients — and a predictor
///   too sparse to keep is dropped and named, not silently filled in.
///
/// Effects are odds ratios with 95% CIs, Benjamini–Hochberg adjusted across
/// the predictors actually fitted.
enum FatigueOnsetEngine {

    /// Complete days before the model is shown — matches the two-factor
    /// hypotheses. Firth keeps the estimates finite this early; the CIs are wide.
    static let minimumSample = 28
    /// Below this the result is labelled an early read: Newey–West errors run
    /// a little narrow under ~40 days.
    static let confidentSample = 40
    /// Fewer than this many tired *or* untired days and the log-odds are noise.
    static let minimumPerOutcome = 8
    /// A predictor must be present on at least this share of outcome days.
    static let minimumCoverage = 0.5

    struct Predictor {
        let id: String
        let label: String
        /// Odds ratios are reported per this many units…
        let step: Double
        /// …named like this, e.g. "per extra hour".
        let perStep: String
        let extract: (_ row: DayFeatures, _ yesterday: DayFeatures?) -> Double?
    }

    /// The pre-registered feature set. Edit here; nothing else needs to change.
    static let predictors: [Predictor] = [
        Predictor(
            id: "sleepLastNight", label: "Sleep vs usual", step: 1, perStep: "per extra hour slept",
            extract: { row, _ in row.sleepDevFromMedian }
        ),
        Predictor(
            id: "sleepDebtBefore", label: "Earlier sleep debt", step: 1, perStep: "per hour of debt",
            extract: { _, yesterday in yesterday?.sleepDebtEWMA }
        ),
        Predictor(
            id: "caffeineHabit", label: "Caffeine habit", step: 100, perStep: "per 100 mg/day",
            extract: { row, _ in row.caffeineEWMA }
        ),
        Predictor(
            id: "exercisedYesterday", label: "Exercised yesterday", step: 1, perStep: "yes vs no",
            extract: { row, _ in row.exercisedYesterday.map { $0 ? 1 : 0 } }
        ),
        Predictor(
            id: "ironAdherence", label: "Iron adherence", step: 0.25, perStep: "per 25% more days",
            extract: { row, _ in row.ironAdherence14d }
        ),
    ]

    struct Effect: Identifiable, Equatable {
        var id: String { predictorID }
        let predictorID: String
        let label: String
        let perStep: String
        /// Log-odds per unit.
        let beta: Double
        let oddsRatio: Double
        let oddsRatioCI: (low: Double, high: Double)
        /// Odds ratio per SD of the predictor — comparable across rows.
        let oddsRatioPerSD: Double
        let oddsRatioPerSDCI: (low: Double, high: Double)
        let p: Double
        /// Benjamini–Hochberg across the fitted predictors.
        let q: Double

        static func == (a: Effect, b: Effect) -> Bool {
            a.predictorID == b.predictorID && a.beta == b.beta && a.p == b.p && a.q == b.q
        }
    }

    struct Dropped: Equatable {
        let label: String
        let reason: String
    }

    struct Result: Equatable {
        let n: Int
        let tiredDays: Int
        let lag: Int
        let effects: [Effect]
        let dropped: [Dropped]
        /// P(tired) at the average of every predictor.
        let baselineProbability: Double

        var isEarlyRead: Bool { n < FatigueOnsetEngine.confidentSample }
    }

    enum Outcome: Equatable {
        case ready(Result)
        /// Not enough complete days, or too few of one outcome.
        case insufficient(have: Int, tired: Int, untired: Int)
    }

    static func run(_ rows: [DayFeatures]) -> Outcome {
        let byKey = Dictionary(uniqueKeysWithValues: rows.map { ($0.dayKey, $0) })
        let outcomeRows = rows.filter { $0.fatiguedHours != nil }
        guard let firstKey = outcomeRows.first?.dayKey else {
            return .insufficient(have: 0, tired: 0, untired: 0)
        }

        // Predictor values per outcome day (nil where missing).
        let values: [[Double?]] = outcomeRows.map { row in
            let yesterday = DayKey.offset(row.dayKey, by: -1).flatMap { byKey[$0] }
            return predictors.map { $0.extract(row, yesterday) }
        }

        // Drop sparse or constant predictors, naming each.
        var kept: [Int] = []
        var dropped: [Dropped] = []
        for (column, predictor) in predictors.enumerated() {
            let present = values.compactMap { $0[column] }
            let coverage = Double(present.count) / Double(max(1, values.count))
            if coverage < minimumCoverage {
                dropped.append(Dropped(label: predictor.label, reason: "logged on \(Int((coverage * 100).rounded()))% of days"))
            } else if (Stats.standardDeviation(present) ?? 0) < 1e-9 {
                dropped.append(Dropped(label: predictor.label, reason: "never varies"))
            } else {
                kept.append(column)
            }
        }

        // Complete cases on the kept predictors.
        var X: [[Double]] = []
        var y: [Double] = []
        var days: [Int] = []
        for (index, row) in outcomeRows.enumerated() {
            let picked = kept.map { values[index][$0] }
            guard picked.allSatisfy({ $0 != nil }), let hours = row.fatiguedHours,
                  let day = DayKey.daysBetween(firstKey, row.dayKey)
            else { continue }
            X.append(picked.map { $0! })
            y.append(TiredDay.isTired(hours) ? 1 : 0)
            days.append(day)
        }

        let tired = y.filter { $0 > 0.5 }.count
        let untired = y.count - tired
        guard !kept.isEmpty, y.count >= minimumSample,
              min(tired, untired) >= minimumPerOutcome,
              let fit = Stats.firthLogistic(X: X, y: y, days: days)
        else {
            return .insufficient(have: y.count, tired: tired, untired: untired)
        }

        let qValues = Stats.benjaminiHochberg(Array(fit.pValues.dropFirst()))
        let means = kept.indices.map { c in Stats.mean(X.map { $0[c] }) ?? 0 }

        let effects: [Effect] = kept.enumerated().map { c, column in
            let predictor = predictors[column]
            let index = c + 1
            let beta = fit.coefficients[index]
            let ci = fit.confidenceInterval(coefficient: index)
            let sd = Stats.standardDeviation(X.map { $0[c] }) ?? 0
            return Effect(
                predictorID: predictor.id,
                label: predictor.label,
                perStep: predictor.perStep,
                beta: beta,
                oddsRatio: exp(beta * predictor.step),
                oddsRatioCI: (exp(ci.low * predictor.step), exp(ci.high * predictor.step)),
                oddsRatioPerSD: exp(beta * sd),
                oddsRatioPerSDCI: (exp(ci.low * sd), exp(ci.high * sd)),
                p: fit.pValues[index],
                q: qValues[c]
            )
        }
        // Biggest impact first: |log-odds| per SD, the scale on which habits
        // measured in hours, mg and yes/no are comparable.
        .sorted { abs(log($0.oddsRatioPerSD)) > abs(log($1.oddsRatioPerSD)) }

        return .ready(Result(
            n: fit.n,
            tiredDays: fit.events,
            lag: fit.lag,
            effects: effects,
            dropped: dropped,
            baselineProbability: fit.probability(means)
        ))
    }

    /// Complete days still needed, for the "N more days" teaser.
    static func daysUntilReady(_ outcome: Outcome) -> Int {
        guard case .insufficient(let have, let tired, let untired) = outcome else { return 0 }
        let byTotal = minimumSample - have
        let byBalance = minimumPerOutcome - min(tired, untired)
        return max(0, byTotal, byBalance)
    }
}
