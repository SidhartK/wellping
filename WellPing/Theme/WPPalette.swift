import SwiftUI

/// The app's colors.
///
/// This is a **struct with two instances** (`.light`, `.dark`) holding *instance*
/// properties — not a caseless enum of `static let`s, which is the natural first
/// instinct and will not type-check against the `KeyPath<WPPalette, Color>` that
/// `SignalUI` uses to name an accent.
struct WPPalette {

    // Surfaces, back to front.
    let deepWater: Color
    let water: Color
    let shallow: Color
    let foam: Color

    /// The only color text is ever drawn in.
    let ink: Color
    let inkSoft: Color

    /// Per-signal accents. Decorative contrast only — never text on a surface.
    let mood: Color
    let fatigue: Color
    let caffeine: Color
    let food: Color
    let supplement: Color
    let symptom: Color
    let exercise: Color
    let steps: Color
    let sleep: Color

    /// Fallback accent for a kind with no registry entry.
    let unknown: Color

    let isDark: Bool

    static let light = WPPalette(
        deepWater:  Color(hex: 0x5B7DB1),
        water:      Color(hex: 0x8FBCE6),
        shallow:    Color(hex: 0xC4E3F5),
        foam:       Color(hex: 0xEEF7FC),
        ink:        Color(hex: 0x3A4A63),
        inkSoft:    Color(hex: 0x7286A3),
        mood:       Color(hex: 0xF5B7C4),
        fatigue:    Color(hex: 0xC9BEE8),
        caffeine:   Color(hex: 0xE8B87A),
        food:       Color(hex: 0xC9D49B),
        supplement: Color(hex: 0xF0D48A),
        symptom:    Color(hex: 0xE8A0A0),
        exercise:   Color(hex: 0xA8D8B9),
        steps:      Color(hex: 0x9FD8D2),
        sleep:      Color(hex: 0xA8B8E8),
        unknown:    Color(hex: 0xBFC9D4),
        isDark:     false
    )

    static let dark = WPPalette(
        deepWater:  Color(hex: 0x0E1826),
        water:      Color(hex: 0x1B3050),
        shallow:    Color(hex: 0x16243A),
        foam:       Color(hex: 0x22344F),
        ink:        Color(hex: 0xE8F0F8),
        inkSoft:    Color(hex: 0x93A6BF),
        mood:       Color(hex: 0xC97F92),
        fatigue:    Color(hex: 0x8E82B8),
        caffeine:   Color(hex: 0xB8894A),
        food:       Color(hex: 0x8E9B66),
        supplement: Color(hex: 0xB89F55),
        symptom:    Color(hex: 0xB87070),
        exercise:   Color(hex: 0x6FA383),
        steps:      Color(hex: 0x5F9A94),
        sleep:      Color(hex: 0x6E7FB8),
        unknown:    Color(hex: 0x54637A),
        isDark:     true
    )

    /// The readable foreground for a given accent fill.
    ///
    /// The intensity pip and numeral sit directly *on* an accent, which is the
    /// one place the "accents are never text" rule cannot apply. Picking by
    /// luminance keeps the element added to *fix* legibility from becoming the
    /// least legible thing on screen.
    func foreground(on accent: Color) -> Color {
        accent.estimatedLuminance > 0.55
            ? Color(hex: 0x2B3950)
            : Color(hex: 0xFFFFFF)
    }
}

// MARK: - Environment

private struct WPPaletteKey: EnvironmentKey {
    static let defaultValue = WPPalette.light
}

extension EnvironmentValues {
    var palette: WPPalette {
        get { self[WPPaletteKey.self] }
        set { self[WPPaletteKey.self] = newValue }
    }
}

extension View {
    /// Installs a palette for the subtree.
    ///
    /// Note the ordering trap this exists to avoid: a palette resolved from
    /// `@Environment(\.colorScheme)` *above* a `.preferredColorScheme` modifier
    /// will not see the override. Resolve below the forcing modifier, or use
    /// this to set it explicitly.
    func wpPalette(_ palette: WPPalette) -> some View {
        environment(\.palette, palette)
            .environment(\.colorScheme, palette.isDark ? .dark : .light)
    }
}

// MARK: - Color helpers

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red:   Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue:  Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }

    /// Rough perceptual luminance, used only to choose a readable foreground.
    var estimatedLuminance: Double {
        #if canImport(UIKit)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        return 0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)
        #else
        return 0.5
        #endif
    }
}
