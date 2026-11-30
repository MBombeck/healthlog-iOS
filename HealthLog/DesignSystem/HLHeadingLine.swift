import SwiftUI

/// A heading stands on one line.
///
/// Tab and page titles, section headers, column headers, card titles and the
/// titles in the bar never break onto a second line in the standard text
/// sizes, up to and including xxxLarge. A heading that is a little too wide
/// shrinks a little; one that is still too wide is cut at its end. The copy
/// is written so that neither happens at the smallest window width (see
/// ``HLHeadingKind``, guarded by `HeadingFitTests`).
///
/// In the accessibility sizes (AX1 to AX5) a heading may wrap instead: there a
/// line holds only a few words, and a cut title could no longer be read
/// (HIG, Typography: "avoid truncating text" in larger sizes).
public enum HLHeadingLine {
    /// How far a heading may shrink before its end is cut off.
    public static let minimumScale: CGFloat = 0.85
    /// The largest text size in which a heading keeps to one line.
    public static let largestOneLineSize: DynamicTypeSize = .xxxLarge

    /// Whether a heading keeps to one line at a text size.
    public nonisolated static func isOneLine(at typeSize: DynamicTypeSize) -> Bool {
        typeSize <= largestOneLineSize
    }

    /// The line limit of a heading at a text size: one, or none in the
    /// accessibility sizes.
    public nonisolated static func lineLimit(at typeSize: DynamicTypeSize) -> Int? {
        isOneLine(at: typeSize) ? 1 : nil
    }

    /// How far a heading may shrink at a text size. In the accessibility
    /// sizes it wraps instead and keeps its size.
    public nonisolated static func scale(_ scale: CGFloat = minimumScale, at typeSize: DynamicTypeSize) -> CGFloat {
        isOneLine(at: typeSize) ? scale : 1
    }
}

/// Where a heading stands, and so how much room it has on the narrowest
/// window and in which face it is set.
public enum HLHeadingKind: String, CaseIterable, Sendable {
    /// The large title of a tab or a page (``HLTabHeader``).
    case tabTitle
    /// A section header of rank area, a column header.
    case areaHeader
    /// A section header of rank group, every settings header.
    case groupHeader
    /// The title of a card, inside its inset.
    case cardTitle
    /// The small label inside a card (``HLCardLabel``).
    case cardLabel
    /// The inline title in the bar of a page or a sheet, between a button
    /// on each side.
    case navTitle

    /// The narrowest window the app lays out for: an iPad window in Split
    /// View or Stage Manager. Every iPhone is wider.
    public static let smallestWindowWidth: CGFloat = 320

    /// The width of the line the heading has in a window of `windowWidth`.
    public func availableWidth(in windowWidth: CGFloat) -> CGFloat {
        switch self {
        case .tabTitle, .areaHeader, .groupHeader:
            windowWidth - 2 * HLLayout.pageMargin
        case .cardTitle, .cardLabel:
            windowWidth - 2 * HLLayout.pageMargin - 2 * HLLayout.cardInset
        case .navTitle:
            // The title is centred, so the wider side counts twice: a bar
            // button and the gap to it on each side.
            windowWidth - 2 * (HLLayout.pageMargin + HLLayout.iconButton + HLSpace.sm)
        }
    }

    /// How far the heading may shrink. The bar does not shrink its title.
    public var minimumScale: CGFloat {
        switch self {
        case .tabTitle: HLTabHeaderMetrics.minimumTitleScale
        case .areaHeader, .groupHeader, .cardTitle, .cardLabel: HLHeadingLine.minimumScale
        case .navTitle: 1
        }
    }

    /// The face of the heading at a text size. The bar's title keeps 17 pt
    /// at every size, as the system sets it.
    @MainActor
    public func font(typeSize: DynamicTypeSize) -> UIFont {
        let (style, weight): (UIFont.TextStyle, UIFont.Weight) = switch self {
        case .tabTitle: (.largeTitle, .bold)
        case .areaHeader: (.headline, .semibold)
        case .groupHeader, .cardLabel: (.footnote, .semibold)
        case .cardTitle: (.subheadline, .semibold)
        case .navTitle: (.body, .semibold)
        }
        let size: CGFloat = if self == .navTitle {
            17
        } else {
            UIFont.preferredFont(
                forTextStyle: style,
                compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
            ).pointSize
        }
        return UIFont.systemFont(ofSize: size, weight: weight)
    }

    /// The width a heading takes at full size.
    @MainActor
    public func naturalWidth(of text: String, typeSize: DynamicTypeSize) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font(typeSize: typeSize)]).width)
    }

    /// Whether a heading, shrunk as far as it may, fits its line without
    /// being cut off.
    @MainActor
    public func fits(_ text: String, windowWidth: CGFloat, typeSize: DynamicTypeSize) -> Bool {
        naturalWidth(of: text, typeSize: typeSize) * minimumScale <= availableWidth(in: windowWidth)
    }
}

/// One line up to xxxLarge, shrinking to `scale`, then cut at the end; in
/// the accessibility sizes the heading wraps.
private struct HLHeadingLineModifier: ViewModifier {
    let scale: CGFloat
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content
            .lineLimit(HLHeadingLine.lineLimit(at: dynamicTypeSize))
            .minimumScaleFactor(HLHeadingLine.scale(scale, at: dynamicTypeSize))
            .truncationMode(.tail)
    }
}

public extension View {
    /// Keeps a heading on one line (``HLHeadingLine``). The text roles of
    /// headings bring it with `.hlText`; a heading set in its own face adds
    /// it here.
    func hlHeadingLine(scale: CGFloat = HLHeadingLine.minimumScale) -> some View {
        modifier(HLHeadingLineModifier(scale: scale))
    }
}
