import SwiftUI

/// Named layout roles over the existing spacing ladder.
///
/// Screen code states the job (`pageMargin`, `cardGap`) instead of the step
/// (`lg`, `xl`), so the same element class has the same measure on every
/// screen. `HLSpace` and `HLRadius` stay as the ladder underneath.
public enum HLLayout {
    /// Horizontal page margin of every screen outside onboarding.
    public static let pageMargin: CGFloat = 16
    /// Width up to which a text or list column grows; beyond it the column
    /// stays centred, so lines stay readable on an iPad or an open Duo.
    public static let readableWidth: CGFloat = 720
    /// Measured width from which two blocks stand side by side: two columns
    /// of 360 plus the gap between them.
    ///
    /// Retired for new layout: a new threshold derives from ``module`` and
    /// ``cardGap`` (``pairMinimum``). It stays for the pages already built on
    /// it, so they keep their look until each one moves to the module grid.
    public static let sideBySideMinimum: CGFloat = 736
    /// The content width from which Today puts its tiles right under the
    /// hero: the one sanctioned use of the retired ``sideBySideMinimum``,
    /// kept for the block order the device test of build 312 settled.
    public static let todayTilesFirstMinimum: CGFloat = sideBySideMinimum

    /// Widest a grid tile grows, so ring and value never float in empty space.
    public static let tileMaxWidth: CGFloat = 320
    /// Widest a button with a short title grows (in a state lockup, a card):
    /// on a wide window a full-width bar of 700 pt reads as a frame, not a button.
    public static let actionMaxWidth: CGFloat = 320
    /// Gap between the navigation area and the first element of a page.
    public static let pageTop: CGFloat = 12
    /// Free room below the last element of a page.
    public static let pageBottom: CGFloat = 32
    /// The one gap between two cards, across and down alike: card to card,
    /// tile to tile, column to column. Equal to the page margin.
    public static let cardGap: CGFloat = 16
    /// Gap inside a tile grid. Tiles are cards, so it is the card gap: a grid
    /// beside a column must not stand tighter than the column gap.
    public static let tileGap: CGFloat = cardGap
    /// Gap between the cells of a statistic row (Min, Ø, Max). Tighter than
    /// ``cardGap``: the cells are recessed parts of one card, not cards of
    /// their own, and four of them share a phone-wide row.
    public static let statCellGap: CGFloat = 8
    /// Narrowest a statistic cell gets before its row breaks: four cells
    /// still stand side by side in a card on a 320 pt window.
    public static let statCellMinWidth: CGFloat = 52
    /// Narrowest a statistic cell gets when it carries a word or a length of
    /// time: two side by side in a card on a 320 pt window, three on a phone's
    /// page.
    public static let statCellWideMinWidth: CGFloat = 120
    /// The same from the accessibility sizes on: the longest single word of a
    /// label ("Aufgezeichnet") measures 144 at the first of them.
    public static let statCellWideLargeTypeMinWidth: CGFloat = 150
    /// Room above a section header.
    public static let sectionGapBefore: CGFloat = 24
    /// Room between a section header and the first card under it.
    public static let sectionGapAfter: CGFloat = 8
    /// Inner padding of a card: on every side around free content, on the
    /// sides of a row card.
    public static let cardInset: CGFloat = 16
    /// Minimum height of a row. A row grows with its text, never below this.
    public static let rowMinHeight: CGFloat = 44
    /// Gap between a row's leading symbol and its text.
    public static let rowGap: CGFloat = 12
    /// Vertical room between two rows of a card.
    public static let rowSpacing: CGFloat = 16
    /// Distance from one single-line row to the next. Rows in a card and rows
    /// in a list or form stand on this one grid.
    public static let rowPitch: CGFloat = rowMinHeight + rowSpacing
    /// Room above the first and below the last row of a row card: half a row
    /// spacing, so n single-line rows measure n row pitches, in a card as in
    /// a list section.
    public static let rowCardInsetVertical: CGFloat = rowSpacing / 2
    /// Room from a start page card's heading to its first content, the same
    /// in every card of the start page (Alex, 28 Nov 2026). Carried by
    /// ``HLHomeCardStack``; `HomeCardHeadingGapTests` compares the rendered gap.
    public static let homeCardHeadingGap: CGFloat = 12
    /// Room between two rows of a start page card ("To do today"), measured
    /// from the end of one row's meta line to the next row's title.
    public static let homeRowSpacing: CGFloat = 12
    /// Height of a full-width button.
    public static let buttonHeight: CGFloat = 48
    /// Height of the onboarding button, the one sanctioned exception.
    public static let onboardingButtonHeight: CGFloat = 56
    /// Gap between the two buttons of a pair, side by side and stacked.
    public static let buttonGap: CGFloat = 8
    /// Side length of an icon button, visible circle and hit area alike.
    public static let iconButton: CGFloat = 44
    /// Base side length of a row's symbol chip. Scaled with the text next to
    /// it by ``HLSettingsIconChip``.
    public static let rowIcon: CGFloat = 26
    /// Base point size of the glyph inside the row's symbol chip.
    public static let rowIconGlyph: CGFloat = 13
    /// Visible height of a selectable chip. Its hit area is ``iconButton``.
    public static let chipHeight: CGFloat = 32

    /// The side of a hero figure's square (the cycle ring with its glow).
    public static let heroSide: CGFloat = 360
    /// The same in a window under ``heroShortWindow``: a phone's small screen
    /// or the outer screen of the Duo, where the figure must leave room for
    /// what stands under it.
    public static let heroShortSide: CGFloat = 320
    /// The window height under which a hero takes ``heroShortSide``.
    public static let heroShortWindow: CGFloat = 700

    /// The side of a hero figure in a window `windowHeight` high, bars and
    /// safe areas included. Not measured yet (0) it is ``heroSide``.
    public static func heroSide(windowHeight: CGFloat) -> CGFloat {
        windowHeight > 0 && windowHeight < heroShortWindow ? heroShortSide : heroSide
    }

    // MARK: Module grid

    /// The narrowest card the app carries: a 320 pt window less its margins
    /// is 288, rounded up. Every column threshold is a count of modules and
    /// card gaps.
    public static let module: CGFloat = 300
    /// The gap between a list and its detail: one page margin on each pane,
    /// so the list's selection pill never meets the first card of the detail.
    public static let paneGap: CGFloat = 2 * pageMargin
    /// Two modules and a gap: from here a page holds two columns.
    public static let pairMinimum: CGFloat = moduleRun(2)
    /// Three modules and two gaps.
    public static let tripleMinimum: CGFloat = moduleRun(3)
    /// Four modules and three gaps.
    public static let quadMinimum: CGFloat = moduleRun(4)
    /// The widest a surface page (tiles, pairs of cards) grows: four modules.
    /// Beyond it the page stands centred.
    public static let surfaceMaxWidth: CGFloat = quadMinimum
    /// The column of the onboarding: the width of a form sheet, so a step
    /// on an iPad or an open Duo stands as it stands in a 540 pt sheet and
    /// never holds two columns (it stays under ``pairMinimum``). Every
    /// window up to it, every iPhone and the Duo's outer screen among them,
    /// fills the whole width as before.
    public static let onboardingColumnWidth: CGFloat = 540
    /// The width range of the regular shell's sidebar column.
    public static let sidebarWidth = HLColumnWidth(minimum: 280, ideal: 320, maximum: 360)
    /// The window width from which the sidebar stands beside the detail:
    /// the sidebar at its ideal width, two modules and a page margin on
    /// each side, so the page beside it always keeps two columns. The open
    /// Duo across (951) stays under it and keeps the sidebar folded.
    public static let sidebarBesideMinimum: CGFloat = sidebarWidth.ideal + pairMinimum + 2 * pageMargin

    /// The width of `count` modules side by side with the card gap between.
    public static func moduleRun(_ count: Int) -> CGFloat {
        let modules = CGFloat(max(1, count))
        return modules * module + (modules - 1) * cardGap
    }

    /// The stage of the module grid at `width`, the width the element is
    /// given (never the window's): as many modules as fit with the card gap
    /// between them, `floor((width + 16) / 316)`, from one to four.
    public static func stage(width: CGFloat) -> HLLayoutStage {
        guard width.isFinite, width > 0 else { return .single }
        let fitting = Int(((width + cardGap) / (module + cardGap)).rounded(.down))
        return HLLayoutStage(rawValue: min(HLLayoutStage.quad.rawValue, max(1, fitting))) ?? .single
    }

    /// The stage at `width` and a text size: from the first accessibility
    /// size on at most ``HLLayoutStage/pair``, from AX3 on
    /// ``HLLayoutStage/single``. The stage is capped, never the text.
    public static func stage(width: CGFloat, dynamicTypeSize: DynamicTypeSize) -> HLLayoutStage {
        let stage = stage(width: width)
        if dynamicTypeSize >= .accessibility3 { return .single }
        if dynamicTypeSize.isAccessibilitySize { return min(stage, .pair) }
        return stage
    }

    /// The widest an action of a card or a bottom bar grows on a page whose
    /// content gets `pageContentWidth`: ``actionMaxWidth`` from two modules
    /// on, no limit (`nil`, the whole width) on a phone-wide page, at AX3 and
    /// above, and where no page says its width. The page decides, never the
    /// card, so the buttons of two cards on one page are always equal.
    public static func actionWidthLimit(
        pageContentWidth: CGFloat?,
        dynamicTypeSize: DynamicTypeSize = .large
    ) -> CGFloat? {
        guard let pageContentWidth,
              stage(width: pageContentWidth, dynamicTypeSize: dynamicTypeSize) >= .pair else { return nil }
        return actionMaxWidth
    }

    /// Page insets as one value, for scaffolds that take `EdgeInsets`.
    public static let pageInsets = EdgeInsets(
        top: pageTop,
        leading: pageMargin,
        bottom: pageBottom,
        trailing: pageMargin
    )
}

/// A column's width range, as `navigationSplitViewColumnWidth` takes it.
public struct HLColumnWidth: Equatable, Sendable {
    public let minimum: CGFloat
    public let ideal: CGFloat
    public let maximum: CGFloat

    public init(minimum: CGFloat, ideal: CGFloat, maximum: CGFloat) {
        self.minimum = minimum
        self.ideal = ideal
        self.maximum = maximum
    }
}

/// How many modules of the grid fit the width an element is given
/// (``HLLayout/stage(width:)``). The stage decides whether a page has two
/// columns, whether a list and its detail stand side by side and how tall a
/// main chart is. How many tiles stand in a row is the grid's own rule.
public enum HLLayoutStage: Int, Comparable, CaseIterable, Sendable {
    /// One column: every phone, the folded Duo, a form sheet.
    case single = 1
    /// Two modules: the open Duo, every iPad upright.
    case pair
    /// Three modules: the 13-inch iPad across beside its sidebar.
    case triple
    /// Four modules: a large Stage Manager window, an external display.
    case quad

    /// The number of modules side by side.
    public var modules: Int {
        rawValue
    }

    /// The narrowest width that reaches this stage.
    public var minimumWidth: CGFloat {
        self == .single ? 0 : HLLayout.moduleRun(rawValue)
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}
