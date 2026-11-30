import SwiftUI

/// **The surface of an Insights score tile.**
///
/// One shipped look: the plain card every other card of the app stands on.
/// The style decides the tile's surface only. A ring's colour is never the
/// tile's to choose: it means the band and comes from ``HLScoreRingLockup``.
enum InsightsTileStyle: String, CaseIterable, Identifiable {
    case plain

    var id: String {
        rawValue
    }

    /// The sole shipped style.
    static let shippingDefault: InsightsTileStyle = .plain

    /// The render appearance of this style.
    var appearance: InsightsTileAppearance {
        InsightsTileAppearance(style: self)
    }
}

/// The resolved surface of a tile: its kind and the ink of the name on it.
struct InsightsTileAppearance {
    enum Surface: Equatable {
        /// The flat `HLCard` surface.
        case mono
        /// One shared neutral warm gradient on every tile.
        case restrainedGradient
    }

    let style: InsightsTileStyle
    let surface: Surface

    init(style: InsightsTileStyle) {
        self.style = style
        surface = .mono
    }

    /// The ink of the name under the ring.
    var labelColor: Color {
        HLText.primary
    }
}
