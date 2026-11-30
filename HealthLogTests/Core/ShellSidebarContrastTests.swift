@testable import HealthLog
import SwiftUI
import Testing
import UIKit

/// The sidebar's chosen row stays readable in light and dark: white words
/// and symbol on a monochrome pill at AA or better, the pill a shape of its
/// own on the sidebar, the other rows' symbols in the primary ink. In dark
/// the pill was the app's near-white tint under white words (store pictures
/// of 30 Nov 2026, about 1.1:1).
@MainActor
@Suite("Shell sidebar contrast")
struct ShellSidebarContrastTests {
    /// The sidebar's own grey as iOS 27 draws it behind the rows, measured in
    /// the store pictures (iPad Pro 13-inch): light `#E4E6E5`, dark `#1F242A`.
    private static let sidebarLight = UIColor(red: 0xE4 / 255, green: 0xE6 / 255, blue: 0xE5 / 255, alpha: 1)
    private static let sidebarDark = UIColor(red: 0x1F / 255, green: 0x24 / 255, blue: 0x2A / 255, alpha: 1)

    private static func sidebar(_ style: UIUserInterfaceStyle) -> UIColor {
        style == .dark ? sidebarDark : sidebarLight
    }

    /// The colour as it stands on `base`, its alpha laid over it.
    private static func flattened(_ color: Color, on base: UIColor, style: UIUserInterfaceStyle) -> UIColor {
        let traits = UITraitCollection(userInterfaceStyle: style)
        var fg = (r: CGFloat(0), g: CGFloat(0), b: CGFloat(0), a: CGFloat(0))
        var bg = (r: CGFloat(0), g: CGFloat(0), b: CGFloat(0), a: CGFloat(0))
        UIColor(color).resolvedColor(with: traits).getRed(&fg.r, green: &fg.g, blue: &fg.b, alpha: &fg.a)
        base.resolvedColor(with: traits).getRed(&bg.r, green: &bg.g, blue: &bg.b, alpha: &bg.a)
        return UIColor(
            red: fg.a * fg.r + (1 - fg.a) * bg.r,
            green: fg.a * fg.g + (1 - fg.a) * bg.g,
            blue: fg.a * fg.b + (1 - fg.a) * bg.b,
            alpha: 1
        )
    }

    private static func pill(_ style: UIUserInterfaceStyle) -> UIColor {
        flattened(ShellSidebarStyle.selectionFill, on: sidebar(style), style: style)
    }

    @Test(
        "White words and symbol on the chosen row's pill reach AA (4.5:1), light and dark",
        arguments: [UIUserInterfaceStyle.light, .dark]
    )
    func wordsOnPill(style: UIUserInterfaceStyle) {
        let words = HLContrastClamp.contrastRatio(foreground: .white, background: Self.pill(style))
        #expect(words >= 4.5, "white on the pill at \(words):1")
        let symbol = Self.flattened(
            ShellSidebarStyle.symbolInk(isSelected: true), on: Self.pill(style), style: style
        )
        let symbolRatio = HLContrastClamp.contrastRatio(foreground: symbol, background: Self.pill(style))
        #expect(symbolRatio >= 4.5, "the chosen symbol on the pill at \(symbolRatio):1")
    }

    @Test(
        "The pill stands out from the sidebar as a shape, light and dark",
        arguments: [UIUserInterfaceStyle.light, .dark]
    )
    func pillOnSidebar(style: UIUserInterfaceStyle) {
        let ratio = HLContrastClamp.contrastRatio(foreground: Self.pill(style), background: Self.sidebar(style))
        #expect(ratio >= 1.5, "the pill on the sidebar at \(ratio):1")
    }

    @Test(
        "The other rows' symbols keep the primary ink at AA on the sidebar, light and dark",
        arguments: [UIUserInterfaceStyle.light, .dark]
    )
    func symbolsOffPill(style: UIUserInterfaceStyle) {
        let ink = Self.flattened(ShellSidebarStyle.symbolInk(isSelected: false), on: Self.sidebar(style), style: style)
        let ratio = HLContrastClamp.contrastRatio(foreground: ink, background: Self.sidebar(style))
        #expect(ratio >= 4.5, "a symbol on the sidebar at \(ratio):1")
    }

    @Test(
        "The pill is monochrome: no hue, in light and dark",
        arguments: [UIUserInterfaceStyle.light, .dark]
    )
    func pillIsMonochrome(style: UIUserInterfaceStyle) {
        var c = (r: CGFloat(0), g: CGFloat(0), b: CGFloat(0), a: CGFloat(0))
        Self.pill(style).getRed(&c.r, green: &c.g, blue: &c.b, alpha: &c.a)
        let spread = max(c.r, c.g, c.b) - min(c.r, c.g, c.b)
        #expect(spread <= 0.05, "the pill carries a hue (\(spread))")
    }

    @Test("Before the fix the dark pill was the near-white tint: the old pairing fails AA")
    func oldDarkPairingFails() {
        let old = Self.flattened(HLText.primary, on: Self.sidebarDark, style: .dark)
        #expect(HLContrastClamp.contrastRatio(foreground: .white, background: old) < 4.5)
    }
}
