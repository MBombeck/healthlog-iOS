@testable import HealthLog
import SwiftUI
import Testing

/// **The tile style decides the surface and nothing about the ring.**
///
/// There is one shipped tile surface, the plain card. A ring's colour means
/// the band and comes from the shared score ring (`ScoreRingRuleTests`), so
/// the tile appearance carries no ring ink, no ring effect and no signal.
@Suite("Insights tile appearance: one surface, no ring colour")
struct InsightsTileAppearanceTests {
    @Test("there is one tile style, and no way to pick another")
    func singleStyle() {
        #expect(InsightsTileStyle.allCases == [.plain])
        #expect(InsightsTileStyle.shippingDefault == .plain)
    }

    @Test("the shipped style stands on the plain card with the primary ink")
    func plainSurface() {
        let appearance = InsightsTileStyle.shippingDefault.appearance
        #expect(appearance.surface == .mono)
        #expect(appearance.labelColor == HLText.primary)
    }
}
