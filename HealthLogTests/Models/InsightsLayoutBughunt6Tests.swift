import Foundation
import Testing
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif

/// M10 (bughunt 6) in an extension of the layout suite, so its body stays
/// within the length rule.
extension InsightsLayoutTests {
    /// M10 (bughunt 6): the web can hide or move `body-fat` and `ketones`.
    /// Any iOS layout PUT used to drop both rows, so the web's choice was lost.
    @Test("M10: filteringForServer keeps body-fat and ketones")
    func filteringForServerKeepsBodyFatAndKetones() {
        let layout = InsightsLayout(tiles: [
            InsightsLayoutTile(id: InsightsLayoutTileId.overview, visible: true, order: 0),
            InsightsLayoutTile(id: "body-fat", visible: false, order: 1),
            InsightsLayoutTile(id: "ketones", visible: false, order: 2)
        ])
        let filtered = layout.filteringForServer()
        #expect(filtered.tiles.map(\.id) == ["overview", "body-fat", "ketones"])
        #expect(filtered.tiles.allSatisfy { $0.id == "overview" || !$0.visible })
    }
}
