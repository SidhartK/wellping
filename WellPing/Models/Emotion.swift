import SwiftUI

/// A named feeling — the mood vocabulary.
///
/// Replaces the old 1–5 mood scale with words you'll actually recognise in the
/// data later. Each emotion still carries a **valence** (1–5) so the analysis
/// layer keeps a numeric outcome to correlate against; mood stays the primary
/// outcome variable, it's just entered as a feeling rather than a number.
///
/// Edit this list freely — it's your permanent mood vocabulary, one enum.
enum Emotion: String, CaseIterable, Codable, Sendable {
    case happy, calm, productive, excited      // pleasant
    case tired, stressed, sad, anxious         // unpleasant

    var label: String {
        switch self {
        case .happy:      return "Happy"
        case .calm:       return "Calm"
        case .productive: return "Productive"
        case .excited:    return "Excited"
        case .tired:      return "Tired"
        case .stressed:   return "Stressed"
        case .sad:        return "Sad"
        case .anxious:    return "Anxious"
        }
    }

    /// 1 (low) … 5 (high). Keeps mood analysable while it's logged as a word.
    var valence: Int {
        switch self {
        case .happy, .excited: return 5
        case .calm, .productive: return 4
        case .tired, .stressed, .anxious: return 2
        case .sad: return 1
        }
    }

    var color: Color {
        switch self {
        case .happy:      return Color(hex: 0xF6B94B)   // sun
        case .calm:       return Color(hex: 0x5BC4A6)   // teal
        case .productive: return Color(hex: 0x7CC85B)   // green
        case .excited:    return Color(hex: 0xF49AC0)   // pink
        case .tired:      return Color(hex: 0x8FA9C4)   // blue-grey
        case .stressed:   return Color(hex: 0xEF8E7C)   // coral-red
        case .sad:        return Color(hex: 0x6FA6DE)   // blue
        case .anxious:    return Color(hex: 0xC6A6E6)   // lavender
        }
    }

    /// An SF Symbol that roughly reads the feeling. Cheap, legible, and it
    /// scales — good enough until/if custom faces are worth drawing.
    var symbol: String {
        switch self {
        case .happy:      return "face.smiling"
        case .calm:       return "leaf"
        case .productive: return "checkmark.seal"
        case .excited:    return "sparkles"
        case .tired:      return "moon.zzz"
        case .stressed:   return "bolt"
        case .sad:        return "cloud.rain"
        case .anxious:    return "wind"
        }
    }

    init?(label rawLabel: String) {
        guard let match = Self.allCases.first(where: {
            $0.rawValue == rawLabel || $0.label == rawLabel
        }) else { return nil }
        self = match
    }
}
