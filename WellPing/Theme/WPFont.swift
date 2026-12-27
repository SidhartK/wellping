import SwiftUI

/// Type scale.
///
/// **Split on purpose:** the pixel face is used for headers and large numerals
/// only; body text and anything the user typed uses the system font and honors
/// Dynamic Type. Pixel fonts are charming in 8pt doses and hostile in paragraphs,
/// and they do not scale for accessibility.
///
/// The pixel face is currently a **monospaced system fallback**. Dropping
/// `PressStart2P-Regular.ttf` (SIL OFL) into `WellPing/Resources/` and adding it
/// to `UIAppFonts` makes `pixelFontName` resolve and every call site upgrades
/// with no other change.
enum WPFont {

    /// Set once the TTF is bundled. `nil` uses the monospaced system fallback.
    static let pixelFontName: String? = {
        let candidate = "PressStart2P-Regular"
        #if canImport(UIKit)
        return UIFont(name: candidate, size: 12) != nil ? candidate : nil
        #else
        return nil
        #endif
    }()

    /// Pixel face. Never use for more than a few words.
    static func pixel(_ size: CGFloat) -> Font {
        if let pixelFontName {
            return .custom(pixelFontName, fixedSize: size)
        }
        return .system(size: size, weight: .bold, design: .monospaced)
    }

    static var screenTitle: Font { pixel(16) }
    static var cardTitle: Font { pixel(13) }
    static var chipNumeral: Font { pixel(10) }
    static var bigNumeral: Font { pixel(28) }

    /// Body text. Scales with Dynamic Type.
    // Everything is monospaced — it reads as retro/pixel and keeps digits and
    // chips aligned. Body text still uses the system monospaced face (legible at
    // paragraph length) rather than the chunky pixel face.
    static var body: Font { .system(.body, design: .monospaced) }
    static var bodyBold: Font { .system(.body, design: .monospaced).weight(.semibold) }
    static var caption: Font { .system(.caption, design: .monospaced) }
    static var footnote: Font { .system(.footnote, design: .monospaced) }
}

/// Layout constants, so spacing stays consistent without a magic number per view.
enum WPMetrics {
    /// Chunky 8-bit border width.
    static let borderWidth: CGFloat = 3
    /// Buttons/chips use sharp pixel corners; cards keep a slightly softer radius.
    static let cornerRadius: CGFloat = 4
    static let cardPadding: CGFloat = 16
    static let chipSpacing: CGFloat = 8
    static let sectionSpacing: CGFloat = 20

    /// Minimum tap target. Every chip and button meets this.
    static let minTapTarget: CGFloat = 44
}
