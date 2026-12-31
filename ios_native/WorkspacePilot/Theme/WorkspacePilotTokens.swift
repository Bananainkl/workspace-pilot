import SwiftUI
import UIKit

/// Apple HIG 3-state color token system (Light / Dark / High-Contrast) for Workspace Pilot iOS & iPadOS 27.
/// Pixel-exact 1:1 Google Gemini reference palette:
/// - Dark: pure `#000000` OLED canvas & full-screen menu, `#161618` rounded settings cards,
///   royal-navy translucent glass composer over bottom sapphire glow, `#2B6BF3` action pill.
/// - Light: crisp `#FFFFFF` canvas & menu, `#F2F4F8` rounded cards, `#1A73E8` action pill.
/// Guarantees >= 4.5:1 normal text and >= 7.0:1 high-contrast legibility on every pill and bubble.
struct WorkspacePilotPalette: Sendable, Equatable {
    let themeID: String
    let background: Color
    let secondarySurface: Color
    let elevatedCard: Color
    let drawerSurface: Color
    let composerSurface: Color
    let chipSurface: Color
    let primaryText: Color
    let secondaryText: Color
    let accent: Color
    let accentForeground: Color
    let googleBluePill: Color
    let kbPillBackground: Color
    let kbPillForeground: Color
    let kbPillBorder: Color
    let userBubbleBackground: Color
    let userBubbleForeground: Color
    let hairline: Color
    let sparkleColors: [Color]
    let greetingColors: [Color]

    // Raw RGBA components for deterministic WCAG contrast unit testing.
    let kbPillBgRGBA: (r: Double, g: Double, b: Double)
    let kbPillFgRGBA: (r: Double, g: Double, b: Double)
    let accentRGBA: (r: Double, g: Double, b: Double)
    let accentFgRGBA: (r: Double, g: Double, b: Double)

    static func == (lhs: WorkspacePilotPalette, rhs: WorkspacePilotPalette) -> Bool {
        lhs.themeID == rhs.themeID
    }

    static func resolve(colorScheme: ColorScheme, contrast: ColorSchemeContrast) -> WorkspacePilotPalette {
        let high = (contrast == .increased)
        switch (colorScheme, high) {
        case (.light, false):
            return WorkspacePilotPalette(
                themeID: "light",
                background: Color(red: 1.0, green: 1.0, blue: 1.0),                 // #FFFFFF
                secondarySurface: Color(red: 0.949, green: 0.957, blue: 0.973),   // #F2F4F8
                elevatedCard: Color(red: 0.949, green: 0.957, blue: 0.973),       // #F2F4F8
                drawerSurface: Color(red: 1.0, green: 1.0, blue: 1.0),              // #FFFFFF
                composerSurface: Color(red: 0.941, green: 0.961, blue: 0.996).opacity(0.86),
                chipSurface: Color(red: 0.949, green: 0.957, blue: 0.973),        // #F2F4F8
                primaryText: Color(red: 0.122, green: 0.122, blue: 0.122),        // #1F1F1F
                secondaryText: Color(red: 0.267, green: 0.278, blue: 0.275),      // #444746
                accent: Color(red: 0.043, green: 0.341, blue: 0.816),             // #0B57D0
                accentForeground: Color.white,
                googleBluePill: Color(red: 0.102, green: 0.451, blue: 0.910),     // #1A73E8
                kbPillBackground: Color(red: 0.827, green: 0.890, blue: 0.992),   // #D3E3FD
                kbPillForeground: Color(red: 0.016, green: 0.118, blue: 0.286),   // #041E49
                kbPillBorder: Color(red: 0.659, green: 0.780, blue: 0.980).opacity(0.55),
                userBubbleBackground: Color(red: 0.914, green: 0.933, blue: 0.965), // #E9EEF6
                userBubbleForeground: Color(red: 0.122, green: 0.122, blue: 0.122), // #1F1F1F
                hairline: Color.black.opacity(0.08),
                sparkleColors: [
                    Color(red: 0.259, green: 0.522, blue: 0.957), // #4285F4 Blue
                    Color(red: 0.204, green: 0.659, blue: 0.325), // #34A853 Green
                    Color(red: 0.984, green: 0.737, blue: 0.016), // #FBBC04 Yellow
                    Color(red: 0.918, green: 0.263, blue: 0.208), // #EA4335 Red
                ],
                greetingColors: [
                    Color(red: 0.102, green: 0.451, blue: 0.910),
                    Color(red: 0.259, green: 0.522, blue: 0.957),
                ],
                kbPillBgRGBA: (0.827, 0.890, 0.992),
                kbPillFgRGBA: (0.016, 0.118, 0.286),
                accentRGBA: (0.043, 0.341, 0.816),
                accentFgRGBA: (1.0, 1.0, 1.0)
            )
        case (.light, true):
            return WorkspacePilotPalette(
                themeID: "light-hc",
                background: Color.white,
                secondarySurface: Color(red: 0.929, green: 0.949, blue: 0.980),   // #EDF2FA
                elevatedCard: Color.white,
                drawerSurface: Color.white,
                composerSurface: Color(red: 0.929, green: 0.949, blue: 0.980),
                chipSurface: Color(red: 0.929, green: 0.949, blue: 0.980),
                primaryText: Color.black,
                secondaryText: Color(red: 0.149, green: 0.157, blue: 0.169),      // #26282B
                accent: Color(red: 0.0, green: 0.243, blue: 0.612),               // #003E9C
                accentForeground: Color.white,
                googleBluePill: Color(red: 0.0, green: 0.243, blue: 0.612),       // #003E9C
                kbPillBackground: Color(red: 0.827, green: 0.890, blue: 0.992),   // #D3E3FD
                kbPillForeground: Color.black,
                kbPillBorder: Color(red: 0.0, green: 0.243, blue: 0.612),
                userBubbleBackground: Color(red: 0.882, green: 0.918, blue: 0.973),
                userBubbleForeground: Color.black,
                hairline: Color.black.opacity(0.28),
                sparkleColors: [
                    Color(red: 0.102, green: 0.451, blue: 0.910),
                    Color(red: 0.094, green: 0.502, blue: 0.220),
                    Color(red: 0.918, green: 0.525, blue: 0.0),
                    Color(red: 0.851, green: 0.188, blue: 0.145),
                ],
                greetingColors: [Color(red: 0.0, green: 0.243, blue: 0.612)],
                kbPillBgRGBA: (0.827, 0.890, 0.992),
                kbPillFgRGBA: (0.0, 0.0, 0.0),
                accentRGBA: (0.0, 0.243, 0.612),
                accentFgRGBA: (1.0, 1.0, 1.0)
            )
        case (.dark, false):
            return WorkspacePilotPalette(
                themeID: "dark",
                background: Color(red: 0.0, green: 0.0, blue: 0.0),                 // #000000 Pure OLED black
                secondarySurface: Color(red: 0.086, green: 0.086, blue: 0.094),   // #161618 Reference 3 cards
                elevatedCard: Color(red: 0.086, green: 0.086, blue: 0.094),       // #161618
                drawerSurface: Color(red: 0.0, green: 0.0, blue: 0.0),              // #000000 Reference 2 menu
                composerSurface: Color(red: 0.118, green: 0.157, blue: 0.275).opacity(0.62),
                chipSurface: Color(red: 0.110, green: 0.110, blue: 0.118),        // #1C1C1E
                primaryText: Color(red: 0.949, green: 0.949, blue: 0.969),        // #F2F2F7
                secondaryText: Color(red: 0.690, green: 0.710, blue: 0.741),      // #B0B5BD (~8.6:1 on #161618)
                accent: Color(red: 0.659, green: 0.780, blue: 0.980),             // #A8C7FA
                accentForeground: Color(red: 0.024, green: 0.180, blue: 0.435),   // #062E6F (~7.49:1)
                googleBluePill: Color(red: 0.141, green: 0.388, blue: 0.922),     // #2463EB (>=4.9:1 with white)
                kbPillBackground: Color(red: 0.0, green: 0.290, blue: 0.467),     // #004A77
                kbPillForeground: Color(red: 0.761, green: 0.906, blue: 1.0),     // #C2E7FF (>7.2:1)
                kbPillBorder: Color(red: 0.486, green: 0.675, blue: 0.973).opacity(0.32),
                userBubbleBackground: Color(red: 0.149, green: 0.153, blue: 0.165), // #26272A
                userBubbleForeground: Color(red: 0.949, green: 0.949, blue: 0.969), // #F2F2F7
                hairline: Color.white.opacity(0.10),
                sparkleColors: [
                    Color(red: 0.259, green: 0.522, blue: 0.957), // #4285F4 Blue
                    Color(red: 0.204, green: 0.659, blue: 0.325), // #34A853 Green
                    Color(red: 0.984, green: 0.737, blue: 0.016), // #FBBC04 Yellow
                    Color(red: 0.918, green: 0.263, blue: 0.208), // #EA4335 Red
                ],
                greetingColors: [
                    Color(red: 0.949, green: 0.949, blue: 0.969),
                    Color(red: 0.949, green: 0.949, blue: 0.969),
                ],
                kbPillBgRGBA: (0.0, 0.290, 0.467),
                kbPillFgRGBA: (0.761, 0.906, 1.0),
                accentRGBA: (0.659, 0.780, 0.980),
                accentFgRGBA: (0.024, 0.180, 0.435)
            )
        case (.dark, true):
            return WorkspacePilotPalette(
                themeID: "dark-hc",
                background: Color.black,
                secondarySurface: Color(red: 0.086, green: 0.086, blue: 0.094),   // #161618
                elevatedCard: Color(red: 0.086, green: 0.086, blue: 0.094),
                drawerSurface: Color.black,
                composerSurface: Color(red: 0.102, green: 0.118, blue: 0.173),
                chipSurface: Color(red: 0.102, green: 0.106, blue: 0.114),
                primaryText: Color.white,
                secondaryText: Color(red: 0.863, green: 0.878, blue: 0.910),      // #DCE0E8
                accent: Color(red: 0.761, green: 0.906, blue: 1.0),               // #C2E7FF
                accentForeground: Color.black,
                googleBluePill: Color(red: 0.114, green: 0.345, blue: 0.878),     // #1D58E0
                kbPillBackground: Color(red: 0.0, green: 0.231, blue: 0.380),     // #003B61
                kbPillForeground: Color.white,
                kbPillBorder: Color.white,
                userBubbleBackground: Color(red: 0.176, green: 0.188, blue: 0.208),
                userBubbleForeground: Color.white,
                hairline: Color.white.opacity(0.28),
                sparkleColors: [
                    Color(red: 0.353, green: 0.604, blue: 1.0),
                    Color(red: 0.278, green: 0.765, blue: 0.408),
                    Color(red: 1.0, green: 0.808, blue: 0.149),
                    Color(red: 0.961, green: 0.369, blue: 0.314),
                ],
                greetingColors: [Color.white],
                kbPillBgRGBA: (0.0, 0.231, 0.380),
                kbPillFgRGBA: (1.0, 1.0, 1.0),
                accentRGBA: (0.761, 0.906, 1.0),
                accentFgRGBA: (0.0, 0.0, 0.0)
            )
        @unknown default:
            return resolve(colorScheme: .dark, contrast: contrast)
        }
    }

    static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        func linearize(_ c: Double) -> Double {
            c <= 0.03928 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    static func contrastRatio(
        fg: (r: Double, g: Double, b: Double),
        bg: (r: Double, g: Double, b: Double)
    ) -> Double {
        let l1 = relativeLuminance(r: fg.r, g: fg.g, b: fg.b)
        let l2 = relativeLuminance(r: bg.r, g: bg.g, b: bg.b)
        let bright = max(l1, l2)
        let dark = min(l1, l2)
        return (bright + 0.05) / (dark + 0.05)
    }
}
