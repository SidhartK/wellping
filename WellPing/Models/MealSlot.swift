import Foundation

/// When a meal happened.
///
/// Meal slots rather than clock times, on the same "resolution matched to
/// recall" rule that gives fatigue four day-parts: at 11pm you remember *lunch*,
/// not that lunch was at 12:40. And 0–48h lag analysis — the resolution the
/// restaurant question actually needs — does not benefit from anything finer.
enum MealSlot: String, Codable, Hashable, CaseIterable, Sendable {
    case breakfast
    case lunch
    case dinner
    case snack

    var label: String {
        switch self {
        case .breakfast: return "Breakfast"
        case .lunch:     return "Lunch"
        case .dinner:    return "Dinner"
        case .snack:     return "Snack"
        }
    }

    /// Representative hour, used to give the stored event a real timestamp so
    /// the day-detail timeline can place it.
    var representativeHour: Int {
        switch self {
        case .breakfast: return 8
        case .lunch:     return 13
        case .dinner:    return 19
        case .snack:     return 16
        }
    }

    var dayPart: DayPart {
        switch self {
        case .breakfast: return .morning
        case .lunch:     return .afternoon
        case .snack:     return .afternoon
        case .dinner:    return .evening
        }
    }
}

/// A caffeinated drink, with an estimated dose.
///
/// **These numbers are soft and the design assumes it.** Boba caffeine varies
/// 40–100mg for a nominally identical 16oz cup depending on steep time and
/// whether the shop brews fresh or uses powdered concentrate. Espresso is
/// steadier but still ranges 63–75mg per shot.
///
/// Two consequences, both honored in `Analysis/`:
/// - engines rank days by caffeine *tercile* rather than trusting absolute mg
/// - `caffeineCount` is kept alongside `caffeineDose` as a dose-free fallback
///
/// Dose exists to separate "one small latte" from "three lattes and a boba" —
/// a distinction these figures easily support — not to detect a 20mg difference,
/// which they do not.
///
/// Edit freely: this is the one table you are meant to tune to your own drinks.
enum CaffeineDrink: String, Codable, Hashable, CaseIterable, Sendable {
    case mokaPot         // the user's usual: 8.5g dark roast / one cup of coffee
    /// 2 tsp black tea steeped in one cup of water + milk.
    case blackTea
    case latteSmall
    case latteMedium
    case latteLarge
    case milkTeaBlack
    case milkTeaGreen
    case milkTeaOolong
    case other

    /// Drinks offered on the check-in card. Everything else stays for import /
    /// seeding / older rows.
    static let checkInChoices: [CaffeineDrink] = [.mokaPot, .blackTea]

    var label: String {
        switch self {
        case .mokaPot:       return "Coffee"
        case .blackTea:      return "Tea"
        case .latteSmall:    return "Latte S"
        case .latteMedium:   return "Latte M"
        case .latteLarge:    return "Latte L"
        case .milkTeaBlack:  return "Boba black"
        case .milkTeaGreen:  return "Boba green"
        case .milkTeaOolong: return "Boba oolong"
        case .other:         return "Other"
        }
    }

    /// Short label for the tappable chip under a span ("1 coffee", "½ tea").
    var shortLabel: String {
        switch self {
        case .mokaPot:  return "coffee"
        case .blackTea: return "tea"
        default:        return label.lowercased()
        }
    }

    /// Estimated milligrams for a full serving.
    var estimatedMg: Double {
        switch self {
        case .mokaPot:       return 100   // 8.5g dark roast ≈ 12mg/g extracted
        case .blackTea:      return 50    // ~2 tsp loose black tea, cup + milk
        case .latteSmall:    return 75    // ~1 espresso shot
        case .latteMedium:   return 150   // 2 shots — a 16oz grande latte
        case .latteLarge:    return 225   // 3 shots — large iced
        case .milkTeaBlack:  return 60    // reported 50–70 per 16oz
        case .milkTeaGreen:  return 40    // reported 30–50
        case .milkTeaOolong: return 45
        case .other:         return 80    // generic cup of coffee
        }
    }

    static func from(label: String?) -> CaffeineDrink {
        guard let label else { return .mokaPot }
        return Self.allCases.first { $0.label.compare(label, options: .caseInsensitive) == .orderedSame }
            ?? (label.localizedCaseInsensitiveContains("tea") ? .blackTea : .mokaPot)
    }
}
