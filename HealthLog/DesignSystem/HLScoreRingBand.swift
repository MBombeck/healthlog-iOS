import SwiftUI

/// **The one band of score rings** (plan 2.3, #333): Home's score row and
/// the score row at the head of Insights are this band with their own tile.
///
/// Always one line, never a second row:
/// - Up to ``HLScoreRingBandLayout/standardCount`` rings (the default the
///   person never changed) always stand whole and share the line, whatever
///   the width. Which rings stand is the server's (`heroRings.shown`); the
///   band draws what it is given and never fills a place itself.
/// - From a fourth ring the person chose by hand: where every ring has its
///   ``HLTileRole/ring`` minimum, the line holds them all; where not, it
///   scrolls sideways with at least three in view and a part of the next one
///   (``HLScoreRingBandLayout/peek``) cut at the edge, so the cut ring says there is more.
/// - A ring tile never grows past ``HLTileRole/ring``'s cap (320 pt); a
///   short line stands centred. The ring inside keeps its size at every
///   width: the place around it grows, the ring does not.
///
/// The band measures the width it is given, never the window, and the
/// tiles never widen it, so the measurement cannot feed back.
public enum HLScoreRingBandLayout {
    /// The rings of a row that was never changed by hand.
    public static let standardCount = 3

    /// The share of the next tile that shows at the edge of a scrolling line.
    public static let peek: CGFloat = 0.3

    /// How the line stands at a width.
    public struct Arrangement: Equatable, Sendable {
        /// The width of each tile's place.
        public let tileWidth: CGFloat
        /// Whether the line scrolls sideways; `false` where every tile stands.
        public let scrolls: Bool
        /// The whole tiles in view.
        public let inView: Int

        public init(tileWidth: CGFloat, scrolls: Bool, inView: Int) {
            self.tileWidth = tileWidth
            self.scrolls = scrolls
            self.inView = inView
        }
    }

    /// The line for `count` tiles in a band `width` wide.
    ///
    /// - `minimum`: the narrowest a tile may get before the line scrolls
    ///   (only from the fourth tile on); `maximum`: the widest it grows.
    /// - `bleed`: how far a scrolling line runs past the band's edges (the
    ///   card inset, the page margin); the cut tile shows across it.
    /// - `narrowest`: no tile's place is narrower than this (the ring itself).
    ///
    /// Unmeasured (`width` zero) up to three tiles stand at `minimum`, more
    /// scroll with three in view.
    public static func arrangement(
        width: CGFloat,
        count: Int,
        minimum: CGFloat = HLTileRole.ring.minimumWidth,
        maximum: CGFloat = HLLayout.tileMaxWidth,
        spacing: CGFloat = HLSpace.sm,
        bleed: CGFloat = HLLayout.pageMargin,
        narrowest: CGFloat = 0
    ) -> Arrangement {
        let ceiling = max(minimum, maximum)
        guard count > 0 else { return Arrangement(tileWidth: minimum, scrolls: false, inView: 0) }
        guard width > 0, width.isFinite else {
            let scrolls = count > standardCount
            return Arrangement(tileWidth: minimum, scrolls: scrolls, inView: scrolls ? standardCount : count)
        }
        let gaps = spacing * CGFloat(count - 1)
        let share = (width - gaps) / CGFloat(count)
        if count <= standardCount || share >= minimum {
            return Arrangement(tileWidth: max(narrowest, min(ceiling, share)), scrolls: false, inView: count)
        }
        let visible = width + bleed
        func place(whole: Int) -> CGFloat {
            (visible - spacing * CGFloat(whole)) / (CGFloat(whole) + peek)
        }
        // As many whole tiles as stand at the minimum, never fewer than the
        // standard three: a person who chose more sees three and swipes.
        let whole = (1 ..< count).reversed().first { place(whole: $0) >= minimum } ?? 1
        let inView = min(count - 1, max(standardCount, whole))
        return Arrangement(tileWidth: max(narrowest, min(ceiling, place(whole: inView))), scrolls: true, inView: inView)
    }

    /// The width of a scrolling line's place with `inView` whole tiles and
    /// ``peek`` of the next one in a band `width` wide.
    public static func scrollPlace(
        width: CGFloat,
        inView: Int,
        spacing: CGFloat = HLSpace.sm,
        bleed: CGFloat = HLLayout.pageMargin
    ) -> CGFloat {
        let places = CGFloat(max(1, inView))
        return (width + bleed - spacing * places) / (places + peek)
    }
}

/// The view of ``HLScoreRingBandLayout``: the tiles in one line, still or
/// scrolling, each in a place of the arrangement's width and as tall as the
/// tallest of the line.
public struct HLScoreRingBand<Data: RandomAccessCollection, Tile: View>: View where Data.Element: Identifiable {
    private let data: Data
    private let minimumTileWidth: CGFloat
    private let maximumTileWidth: CGFloat
    private let spacing: CGFloat
    private let bleed: CGFloat
    private let narrowestTile: CGFloat
    private let tile: (Data.Element) -> Tile

    @State private var width: CGFloat = 0

    /// - Parameters:
    ///   - minimumTileWidth: the ring role's minimum by default.
    ///   - maximumTileWidth: the ring role's cap by default.
    ///   - bleed: how far a scrolling line runs past the band's edges.
    ///   - narrowestTile: the ring's side, so no place is narrower than it.
    public init(
        _ data: Data,
        minimumTileWidth: CGFloat = HLTileRole.ring.minimumWidth,
        maximumTileWidth: CGFloat = HLLayout.tileMaxWidth,
        spacing: CGFloat = HLSpace.sm,
        bleed: CGFloat = HLLayout.pageMargin,
        narrowestTile: CGFloat = 0,
        @ViewBuilder tile: @escaping (Data.Element) -> Tile
    ) {
        self.data = data
        self.minimumTileWidth = minimumTileWidth
        self.maximumTileWidth = maximumTileWidth
        self.spacing = spacing
        self.bleed = bleed
        self.narrowestTile = narrowestTile
        self.tile = tile
    }

    public var body: some View {
        let layout = HLScoreRingBandLayout.arrangement(
            width: width,
            count: data.count,
            minimum: minimumTileWidth,
            maximum: maximumTileWidth,
            spacing: spacing,
            bleed: bleed,
            narrowest: narrowestTile
        )
        Group {
            if layout.scrolls {
                ScrollView(.horizontal) {
                    line(layout)
                        .scrollTargetLayout()
                }
                // The line runs out past the band's edges: the first tile
                // starts at the band's edge, the cut one shows across the
                // margin. Swiping settles on a tile, never between two.
                .contentMargins(.horizontal, bleed, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .scrollIndicators(.hidden)
                .padding(.horizontal, -bleed)
            } else if width > 0 {
                line(layout)
                    .frame(maxWidth: .infinity)
            } else {
                // Unmeasured: the tiles share the line until the first width
                // arrives, so the first frame never runs past the band.
                HStack(alignment: .top, spacing: spacing) {
                    ForEach(data) { element in
                        tile(element).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    /// The tiles side by side, each in a place of the arrangement's width and
    /// as tall as the tallest of the line.
    private func line(_ layout: HLScoreRingBandLayout.Arrangement) -> some View {
        HStack(alignment: .top, spacing: spacing) {
            ForEach(data) { element in
                tile(element)
                    .frame(width: layout.tileWidth)
                    // Every tile as tall as the tallest, its content from the top.
                    .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
