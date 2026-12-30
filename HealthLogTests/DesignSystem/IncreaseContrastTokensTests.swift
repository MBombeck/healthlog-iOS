@testable import HealthLog
import SwiftUI
import Testing
import UIKit

/// **#325 — Increase Contrast changes the ink.**
///
/// No colour set had a high contrast appearance, so the setting left the app
/// unchanged, and tertiary text sat near 3.6:1 on the light surfaces. The
/// secondary, tertiary, separator and status sets now carry `contrast: high`
/// variants in light and dark. These checks resolve each token with the trait
/// on and composite its alpha over the page, card and inset surfaces.
@Suite("Increase Contrast token variants (#325)")
@MainActor
struct IncreaseContrastTokensTests {
    private static let surfaces = [HLSurface.primary, HLSurface.secondary, HLSurface.tertiary]
    private static let styles: [UIUserInterfaceStyle] = [.light, .dark]

    private static func traits(_ style: UIUserInterfaceStyle, high: Bool) -> UITraitCollection {
        UITraitCollection { traits in
            traits.userInterfaceStyle = style
            traits.accessibilityContrast = high ? .high : .normal
        }
    }

    /// The token's colour as it lands on `surface`: its alpha blended over
    /// the surface, because the contrast formula reads opaque colours.
    private static func composited(_ color: Color, on surface: Color, traits: UITraitCollection) -> UIColor {
        let foreground = UIColor(color).resolvedColor(with: traits)
        let background = UIColor(surface).resolvedColor(with: traits)
        var fr: CGFloat = 0, fg: CGFloat = 0, fb: CGFloat = 0, fa: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        foreground.getRed(&fr, green: &fg, blue: &fb, alpha: &fa)
        background.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        return UIColor(
            red: fr * fa + br * (1 - fa),
            green: fg * fa + bg * (1 - fa),
            blue: fb * fa + bb * (1 - fa),
            alpha: 1
        )
    }

    private static func worstRatio(_ color: Color, style: UIUserInterfaceStyle, high: Bool) -> Double {
        let traits = traits(style, high: high)
        return surfaces.map { surface in
            HLContrastClamp.contrastRatio(
                foreground: composited(color, on: surface, traits: traits),
                background: UIColor(surface).resolvedColor(with: traits)
            )
        }.min() ?? 0
    }

    /// White words stand on this ground. The banners used the status ink for
    /// it, which turns lighter exactly where the words need it darker.
    @Test("white reads on a failure banner and on its button in every appearance", arguments: [false, true])
    func whiteOnFailureGround(high: Bool) {
        let needed = high ? 7 : HLContrastClamp.wcagAATextRatio
        for style in Self.styles {
            let traits = Self.traits(style, high: high)
            let ground = UIColor(HLColor.statusBadFill).resolvedColor(with: traits)
            let button = Self.composited(HLColor.statusBadFillControl, on: HLColor.statusBadFill, traits: traits)
            for surface in [ground, button] {
                let ratio = HLContrastClamp.contrastRatio(foreground: .white, background: surface)
                #expect(ratio >= needed, "style \(style.rawValue) high \(high): \(ratio)")
            }
        }
    }

    @Test("tertiary text reaches 4.5:1 on every surface with Increase Contrast on")
    func tertiaryReadsAsText() {
        for style in Self.styles {
            for token in [HLText.tertiary, HLColor.textTertiary] {
                let ratio = Self.worstRatio(token, style: style, high: true)
                #expect(ratio >= HLContrastClamp.wcagAATextRatio, "style \(style.rawValue): \(ratio)")
            }
        }
    }

    @Test("secondary text and the status colours reach 7:1 with Increase Contrast on")
    func secondaryAndStatusReachAAA() {
        let tokens = [
            HLText.secondary, HLColor.textSecondary,
            HLColor.statusOK, HLColor.statusWarn, HLColor.statusBad
        ]
        for style in Self.styles {
            for token in tokens {
                let ratio = Self.worstRatio(token, style: style, high: true)
                #expect(ratio >= 7, "\(token) style \(style.rawValue): \(ratio)")
            }
        }
    }

    @Test("every high contrast variant is at least as strong as the normal one")
    func highContrastNeverWeakens() {
        let tokens = [
            HLText.secondary, HLText.tertiary, HLColor.textSecondary, HLColor.textTertiary,
            HLColor.separator, HLColor.statusOK, HLColor.statusWarn, HLColor.statusBad
        ]
        for style in Self.styles {
            for token in tokens {
                let normal = Self.worstRatio(token, style: style, high: false)
                let high = Self.worstRatio(token, style: style, high: true)
                #expect(high >= normal, "\(token) style \(style.rawValue): \(normal) -> \(high)")
            }
        }
    }

    @Test("the setting changes the tertiary ink, so the variants are wired")
    func variantsAreDistinct() {
        for style in Self.styles {
            let normal = UIColor(HLText.tertiary).resolvedColor(with: Self.traits(style, high: false))
            let high = UIColor(HLText.tertiary).resolvedColor(with: Self.traits(style, high: true))
            #expect(normal != high, "style \(style.rawValue)")
        }
    }

    @Test("the normal appearance keeps the tuned ramp")
    func normalAppearanceUnchanged() {
        let light = Self.traits(.light, high: false)
        #expect(TokensRegressionTests.resolvedAlpha2(of: HLText.tertiary, traits: light) == 0.6)
        #expect(TokensRegressionTests.resolvedAlpha2(of: HLText.secondary, traits: light) == 0.72)
        #expect(TokensRegressionTests.resolvedHex(of: HLColor.statusBad, traits: light) == 0xB23E3B)
    }
}
