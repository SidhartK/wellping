import SwiftUI

/// Which pixel background is showing, chosen by the clock.
///
/// The **pink city (bg_sunset)** is the app's signature look and anchors the
/// evening window — which is also when the main check-in happens. The rest of
/// the day uses the sky pack. All art is CraftPix (free license).
enum TimeOfDay: CaseIterable {
    case dawn, day, sunset, dusk, night

    static func now(_ date: Date = .now) -> TimeOfDay {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "en_US_POSIX")
        switch cal.component(.hour, from: date) {
        case 5..<8:   return .dawn
        case 8..<16:  return .day
        case 16..<19: return .sunset
        case 19..<21: return .dusk
        default:      return .night
        }
    }

    var asset: String {
        switch self {
        case .dawn:   return "bg_dawn"
        case .day:    return "bg_day"
        case .sunset: return "bg_sunset"   // the pink city
        case .dusk:   return "bg_dusk"
        case .night:  return "bg_night"
        }
    }

    /// Whether foreground chrome should assume a dark sky (lighter text/cards).
    var isDim: Bool { self == .night }

    /// Light skies (day, dawn, the pink sunset city) want **dark** text; the
    /// darker evening/night skies want white. This is what keeps the date legible
    /// on a bright blue midday sky.
    var prefersDarkText: Bool {
        switch self {
        case .day, .dawn, .sunset: return true
        case .dusk, .night:        return false
        }
    }

    /// Text color for chrome floating directly on the sky.
    var inkOnSky: Color {
        prefersDarkText ? Color(hex: 0x223247) : .white
    }

    /// A frosted pill fill that contrasts with the text above.
    var frostFill: Color {
        prefersDarkText ? Color.white.opacity(0.55) : Color.black.opacity(0.32)
    }

    var label: String {
        switch self {
        case .dawn:   return "dawn"
        case .day:    return "day"
        case .sunset: return "sunset"
        case .dusk:   return "dusk"
        case .night:  return "night"
        }
    }
}

/// Full-bleed pixel sky/city background for the current time of day.
///
/// `interpolation(.none)` keeps the upscale crisp — these are 576×324 pixel-art
/// scenes blown up to fill the screen, and smoothing would turn them to mush.
struct SkyBackground: View {
    var timeOfDay: TimeOfDay = .now()
    /// Override the clock, e.g. to give a screen its own fixed sky.
    var asset: String? = nil

    var body: some View {
        // The image is bounded to the container via GeometryReader before
        // `.fill` scales it. Without this, aspect-fill reports the *scaled*
        // width (a 576px sky becomes ~1650px tall-screen), which drives the
        // parent ZStack wider than the screen and blows out every layout inside.
        GeometryReader { geo in
            Image(asset ?? timeOfDay.asset)
                .interpolation(.none)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// The mascot: Slime 1's 6-frame front idle, looped.
///
/// Honors Reduce Motion by holding on the first frame. Frames are the CraftPix
/// slime pack, cut into `slime_0…slime_5` in the asset catalog.
struct SlimeMascot: View {
    var size: CGFloat = 96
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let frameCount = 6
    private let frameDuration = 0.16

    var body: some View {
        TimelineView(.animation(minimumInterval: frameDuration, paused: reduceMotion)) { context in
            Image("slime_\(currentFrame(context.date))")
                .interpolation(.none)
                .resizable()
                .frame(width: size, height: size)
                .shadow(color: .black.opacity(0.18), radius: 0, x: 0, y: size * 0.04)
        }
        .accessibilityHidden(true)
    }

    private func currentFrame(_ date: Date) -> Int {
        guard !reduceMotion else { return 0 }
        return Int(date.timeIntervalSinceReferenceDate / frameDuration) % frameCount
    }
}

/// A frosted card that stays readable over the busy pixel backgrounds.
///
/// The plain `PixelPanel` fill can look flat on a photographic sky, so content
/// sitting directly on the background uses this: a high-opacity cream with the
/// same chunky border, so text keeps its contrast whatever sky is behind it.
struct FrostedText: ViewModifier {
    var timeOfDay: TimeOfDay
    func body(content: Content) -> some View {
        content
            .foregroundStyle(timeOfDay.inkOnSky)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background {
                Capsule().fill(timeOfDay.frostFill)
            }
    }
}

extension View {
    /// A legible pill for text floating on the sky. Text color and pill fill
    /// both adapt to whether the current sky is light or dark.
    func frosted(_ timeOfDay: TimeOfDay = .now()) -> some View {
        modifier(FrostedText(timeOfDay: timeOfDay))
    }
}
