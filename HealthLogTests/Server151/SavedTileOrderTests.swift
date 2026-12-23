import Foundation
@testable import HealthLog
import Testing

/// Bughunt #15: from server 1.51 (`dashboard.saved-tile-order`) the tile pin
/// `widgets[].pinned` is gone. A PUT that sends it has it dropped, so the
/// "Always in the row" switch sprang back with error haptics on every tap.
@Suite("Saved tile order (server 1.51): no row pin")
struct SavedTileOrderTests {
    private let layoutJSON = #"""
    {"version":1,"widgets":[
     {"id":"weight","visible":true,"tileVisible":true,"order":0},
     {"id":"bp","visible":true,"tileVisible":true,"order":1,"pinned":true}]}
    """#

    @Test("the app knows the server's key")
    func keyIsKnown() {
        let stored = ServerFeatureKeys.joined(["dashboard.saved-tile-order"])
        #expect(ServerFeatureKeys.isOpen(.dashboardSavedTileOrder, in: stored))
        #expect(!ServerFeatureKeys.isOpen(.dashboardSavedTileOrder, in: ServerFeatureKeys.joined(["daily.asks"])))
    }

    @Test("with the key the tile menu offers no row pin; without it (1.50) it does")
    func menuGate() {
        #expect(!DashboardTileRow.offersRowPin(shape: .row, savedTileOrder: true))
        #expect(!DashboardTileRow.offersRowPin(shape: .rowAndCharts, savedTileOrder: true))
        #expect(DashboardTileRow.offersRowPin(shape: .row, savedTileOrder: false))
        #expect(!DashboardTileRow.offersRowPin(shape: .everyTile, savedTileOrder: false))
    }

    @Test("with the key a stale pin no longer moves a tile up; the saved order stands")
    func rowIgnoresPins() {
        let saved = ["weight", "bp", "pulse"]
        let pins = DashboardTileRow.livePinnedIds(["pulse"], savedTileOrder: true)
        let ordered = DashboardTileRow.ordered(saved, widgetId: { $0 }, serverOrder: saved, pinnedIds: pins)
        #expect(ordered == saved)
        #expect(DashboardTileRow.livePinnedIds(["pulse"], savedTileOrder: false) == ["pulse"])
    }

    @Test("with the key a save sends no `pinned`; without it the pin rides along")
    func wireDropsPins() throws {
        let layout = try JSONDecoder().decode(DashboardWidgetLayout.self, from: Data(layoutJSON.utf8))
        let without = try #require(String(data: JSONEncoder().encode(layout.wireBody(sendsRowPins: false)), encoding: .utf8))
        #expect(!without.contains("pinned"))
        let with = try #require(String(data: JSONEncoder().encode(layout.wireBody(sendsRowPins: true)), encoding: .utf8))
        #expect(with.contains("\"pinned\":true"))
    }
}
