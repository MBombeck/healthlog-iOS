@testable import HealthLog
import SwiftUI
import Testing
import UIKit

/// WCAG AA for the text roles, the same floor the web holds (design contract
/// web and iOS, 3.1): body and secondary text reach 4.5:1 on the card and the
/// page, in light and in dark. The token's alpha is laid over the surface
/// before the ratio is taken, because that is what the screen paints.
///
/// Focus rings and menus are drawn by iOS itself and are not pinned here
/// (`docs/ui-standards.md`, platform deviations).
@Suite("Text role contrast")
@MainActor
struct TextRoleContrastTests {
    private static let styles: [UIUserInterfaceStyle] = [.light, .dark]

    /// Page, card and the recessed fill.
    private static let surfaces: [(name: String, color: Color)] = [
        ("page", HLSurface.primary),
        ("card", HLSurface.secondary),
        ("recessed", HLSurface.tertiary)
    ]

    /// One resolved colour, its channels in 0...1.
    private struct RGBA {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0

        init(_ color: UIColor) {
            color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        }
    }

    private static func rgba(_ color: Color, _ style: UIUserInterfaceStyle) -> RGBA {
        RGBA(UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style)))
    }

    /// `ink` laid over an opaque `surface` at the ink's own alpha.
    private static func blend(_ ink: Color, over surface: Color, _ style: UIUserInterfaceStyle) -> (fg: UIColor, bg: UIColor) {
        let fg = rgba(ink, style)
        let bg = rgba(surface, style)
        let blended = UIColor(
            red: fg.alpha * fg.red + (1 - fg.alpha) * bg.red,
            green: fg.alpha * fg.green + (1 - fg.alpha) * bg.green,
            blue: fg.alpha * fg.blue + (1 - fg.alpha) * bg.blue,
            alpha: 1
        )
        return (blended, UIColor(red: bg.red, green: bg.green, blue: bg.blue, alpha: 1))
    }

    private static func ratio(_ ink: Color, on surface: Color, _ style: UIUserInterfaceStyle) -> Double {
        let pair = blend(ink, over: surface, style)
        return HLContrastClamp.contrastRatio(foreground: pair.fg, background: pair.bg)
    }

    @Test("primary and secondary text reach 4.5:1 on page, card and recessed fill", arguments: [UIUserInterfaceStyle.light, .dark])
    func textRolesReachAA(style: UIUserInterfaceStyle) {
        let inks: [(name: String, color: Color)] = [
            ("HLText.primary", HLText.primary),
            ("HLText.secondary", HLText.secondary),
            ("HLColor.textPrimary", HLColor.textPrimary),
            ("HLColor.textSecondary", HLColor.textSecondary)
        ]
        for ink in inks {
            for surface in Self.surfaces {
                let value = Self.ratio(ink.color, on: surface.color, style)
                #expect(
                    value >= HLContrastClamp.wcagAATextRatio,
                    "\(ink.name) on \(surface.name), style \(style.rawValue): \(value):1"
                )
            }
        }
    }

    @Test("secondary text is the contract's 72 % light and 70 % dark, in both token families")
    func secondaryAlphaMatchesContract() {
        for ink in [HLText.secondary, HLColor.textSecondary] {
            let light = Self.rgba(ink, .light)
            let dark = Self.rgba(ink, .dark)
            #expect((light.alpha * 100).rounded() == 72)
            #expect((dark.alpha * 100).rounded() == 70)
        }
    }

    @Test("the old 65 % secondary failed AA on the light card, so the floor is a real guard")
    func oldSecondaryFailedOnCard() {
        let ink = UIColor(red: 0x2E / 255, green: 0x2B / 255, blue: 0x27 / 255, alpha: 0.65)
        let old = Self.ratio(Color(uiColor: ink), on: HLSurface.secondary, .light)
        #expect(old < HLContrastClamp.wcagAATextRatio, "65 % now holds on the card: \(old):1")
    }

    @Test("the warning colour holds 4.5:1 on its 15 % wash over card and page in light")
    func warningHoldsOnItsWash() {
        // The web moved `--warning` from #A34D14 to #96460F because the old
        // one read 4.4:1 on this wash (axe); the app follows.
        for surface in [HLSurface.secondary, HLSurface.primary] {
            let wash = Self.blend(HLColor.statusWarn.opacity(0.15), over: surface, .light).fg
            let value = HLContrastClamp.contrastRatio(
                foreground: UIColor(HLColor.statusWarn).resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)),
                background: wash
            )
            #expect(value >= HLContrastClamp.wcagAATextRatio, "warning on its wash: \(value):1")
        }
    }

    @Test("widget and Live Activity text reaches 4.5:1 on their card", arguments: [UIUserInterfaceStyle.light, .dark])
    func liveActivityTextReachesAA(style: UIUserInterfaceStyle) {
        let inks: [(name: String, color: Color)] = [
            ("text", LAColor.text),
            ("textSecondary", LAColor.textSecondary),
            ("success", LAColor.success),
            ("warn", LAColor.warn),
            ("danger", LAColor.danger)
        ]
        for ink in inks {
            let value = Self.ratio(ink.color, on: LAColor.surface, style)
            #expect(
                value >= HLContrastClamp.wcagAATextRatio,
                "LAColor.\(ink.name), style \(style.rawValue): \(value):1"
            )
        }
    }

    @Test("Live Activity secondary text is the app's secondary laid over the card")
    func liveActivitySecondaryMatchesApp() {
        for style in Self.styles {
            let app = RGBA(Self.blend(HLText.secondary, over: LAColor.surface, style).fg)
            let widget = Self.rgba(LAColor.textSecondary, style)
            // Within one step of 255 per channel (rounding of the composite).
            #expect(abs(app.red - widget.red) <= 1.5 / 255)
            #expect(abs(app.green - widget.green) <= 1.5 / 255)
            #expect(abs(app.blue - widget.blue) <= 1.5 / 255)
        }
    }
}
