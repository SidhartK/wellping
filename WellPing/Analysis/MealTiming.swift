import Foundation

/// Meal timing, reduced to numbers the irregular-meals hypotheses can use.
///
/// Meals are logged as free clock times, not slots, so breakfast / lunch /
/// dinner are inferred from windows: the *first* meal in each window is that
/// slot's meal, and anything else that day is a snack for timing purposes.
enum MealTiming {

    static let slots: [MealSlot] = [.breakfast, .lunch, .dinner]

    /// Hours before this read as the previous evening (a 00:30 dinner is 24.5).
    static let dayRollHour = 4.0

    static func normalized(_ hour: Double) -> Double {
        hour < dayRollHour ? hour + 24 : hour
    }

    /// Breakfast 04–11, lunch 11–16, afternoon snack 16–17, dinner 17 onward.
    static func slot(forHour raw: Double) -> MealSlot {
        let hour = normalized(raw)
        switch hour {
        case ..<11: return .breakfast
        case ..<16: return .lunch
        case ..<17: return .snack
        default:    return .dinner
        }
    }

    static func slotHours(_ hours: [Double]) -> [MealSlot: Double] {
        var result: [MealSlot: Double] = [:]
        for hour in hours.map(normalized).sorted() {
            let slot = slot(forHour: hour)
            if slots.contains(slot), result[slot] == nil { result[slot] = hour }
        }
        return result
    }

    /// Mean absolute distance from the personal average of each slot present.
    static func deviation(
        _ slotHours: [MealSlot: Double],
        averages: [MealSlot: Double],
        minimumSlots: Int = 2
    ) -> Double? {
        let distances = slots.compactMap { slot -> Double? in
            guard let hour = slotHours[slot], let average = averages[slot] else { return nil }
            return abs(hour - average)
        }
        guard distances.count >= minimumSlots else { return nil }
        return Stats.mean(distances)
    }

    /// Per-slot mean over every day that had that slot. A slot seen on fewer
    /// than `minimumDays` days has no average yet.
    static func averages(_ days: [[MealSlot: Double]], minimumDays: Int = 3) -> [MealSlot: Double] {
        var result: [MealSlot: Double] = [:]
        for slot in slots {
            let hours = days.compactMap { $0[slot] }
            guard hours.count >= minimumDays, let mean = Stats.mean(hours) else { continue }
            result[slot] = mean
        }
        return result
    }

    static func longestGap(_ hours: [Double]) -> Double? {
        let sorted = hours.map(normalized).sorted()
        guard sorted.count >= 2 else { return nil }
        return zip(sorted, sorted.dropFirst()).map { $1 - $0 }.max()
    }
}
