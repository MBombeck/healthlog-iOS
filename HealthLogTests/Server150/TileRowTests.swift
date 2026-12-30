import Foundation
@testable import HealthLog
import SwiftUI
import Testing

// swiftlint:disable force_unwrapping

/// **#203 (server 1.50, HealthLog#1577): one row of tiles on Home.**
/// The row holds as many tiles as Today's grid puts side by side at its
/// width; `tiles.order` decides which; the rest opens under "All values",
/// whose state (`tilesExpanded`) and the tile pins (`widgets[].pinned`) ride
/// in the layout. Without `tiles.order` (server 1.49) nothing changes.
@MainActor
@Suite("One row of tiles on Home (server 1.50)")
struct TileRowTests {
    // MARK: - The row at a width

    /// Windows from the folded Duo to the 13-inch iPad, as in
    /// `TodayHeroLayoutTests`.
    nonisolated static let windows: [CGFloat] = [320, 440, 466, 540, 669, 744, 834, 1032, 1133, 1376]

    @Test(
        "closed, the row follows the server's rule max(2, floor((w + 12) / 188)), at most six, even on the open Duo",
        arguments: zip(windows, Array(zip([2, 2, 2, 2, 3, 3, 4, 5, 5, 6], [2, 2, 2, 2, 2, 3, 4, 5, 5, 6])))
    )
    func capacityFollowsTheGrid(window: CGFloat, expected: (Int, Int)) {
        let content = TodayLayout.contentWidth(windowWidth: window)
        #expect(DashboardTileRow.serverColumns(width: content) == expected.0)
        #expect(DashboardTileRow.capacity(width: content, dynamicTypeSize: .large) == expected.1)
    }

    @Test("a 390 pt phone shows two tiles side by side, three from 700 pt of row, six at 1440 pt")
    func capacityAtTheAgreedWidths() {
        func capacity(_ window: CGFloat) -> Int {
            DashboardTileRow.capacity(width: TodayLayout.contentWidth(windowWidth: window), dynamicTypeSize: .large)
        }
        #expect(capacity(390) == 2)
        #expect(capacity(320) == 2)
        #expect(capacity(583) == 2)
        // Three by the server's rule, but under the odd-row width the middle
        // tile would lie on the open Duo's fold (#332).
        #expect(capacity(584) == 2)
        #expect(capacity(669) == 2)
        #expect(capacity(731) == 2)
        #expect(capacity(732) == 3)
        #expect(capacity(1440) == 6)
        #expect(capacity(2000) == 6)
        // The rule on the strip width itself: 364 is the first width with two
        // columns by the formula, 552 the first with three.
        #expect(DashboardTileRow.serverColumns(width: 363) == 2)
        #expect(DashboardTileRow.serverColumns(width: 551) == 2)
        #expect(DashboardTileRow.serverColumns(width: 552) == 3)
    }

    @Test("closed row: the columns are equal and fill the width; fewer tiles share it")
    func rowGridFillsTheWidth() {
        let grid = DashboardTileRow.rowGrid(columns: 2)
        let phone = TodayLayout.contentWidth(windowWidth: 390)
        #expect(grid.columns(width: phone, itemCount: 2) == 2)
        #expect(abs(grid.rowWidth(width: phone, count: 2) - phone) <= 0.5)
        let iPad = TodayLayout.contentWidth(windowWidth: 1376)
        #expect(DashboardTileRow.rowGrid(columns: 6).columns(width: iPad, itemCount: 6) == 6)
        // Three tiles where six fit: three columns, so they share the width.
        let three = DashboardTileRow.rowColumns(capacity: 6, count: 3)
        #expect(three == 3)
        #expect(DashboardTileRow.rowGrid(columns: three).columns(width: iPad, itemCount: 3) == 3)
        #expect(DashboardTileRow.rowColumns(capacity: 2, count: 7) == 2)
        #expect(DashboardTileRow.rowColumns(capacity: 2, count: 0) == 1)
    }

    @Test("closed row: the drawn gap is the rule's 12, so a tile is never under the rule's 176", arguments: [
        364.0, 390.0, 551.0, 552.0, 584.0, 740.0, 928.0, 1116.0, 1440.0,
    ])
    func rowGapIsTheRulesGap(width: Double) {
        let width = CGFloat(width)
        #expect(DashboardTileRow.ruleGap == 12)
        let columns = DashboardTileRow.serverColumns(width: width)
        let grid = DashboardTileRow.rowGrid(columns: columns)
        #expect(grid.spacing == DashboardTileRow.ruleGap)
        // What is drawn is what the rule counted: `columns` tiles and the
        // 12 pt between them fill the width exactly.
        let tile = grid.tileWidth(width: width, count: columns)
        #expect(abs(tile * CGFloat(columns) + DashboardTileRow.ruleGap * CGFloat(columns - 1) - width) <= 0.5)
        // The server's promise at every width its formula gives the count for.
        #expect(tile >= DashboardTileRow.ruleTileWidth - 0.5)
    }

    @Test("at the accessibility sizes the row shrinks with the grid; unmeasured is one tile")
    func capacityAtTextSizes() {
        let wide = TodayLayout.contentWidth(windowWidth: 1376)
        #expect(DashboardTileRow.capacity(width: wide, dynamicTypeSize: .accessibility1) == 2)
        #expect(DashboardTileRow.capacity(width: wide, dynamicTypeSize: .accessibility3) == 1)
        #expect(DashboardTileRow.capacity(width: 390, dynamicTypeSize: .accessibility5) == 1)
        #expect(DashboardTileRow.capacity(width: nil, dynamicTypeSize: .large) == 2)
        #expect(DashboardTileRow.capacity(width: 0, dynamicTypeSize: .large) == 2)
    }

    @Test("closed: the front of the list up to the row; open: every tile")
    func shownCount() {
        #expect(DashboardTileRow.shownCount(count: 7, capacity: 3, expanded: false) == 3)
        #expect(DashboardTileRow.shownCount(count: 7, capacity: 3, expanded: true) == 7)
        #expect(DashboardTileRow.shownCount(count: 2, capacity: 4, expanded: false) == 2)
        #expect(DashboardTileRow.shownCount(count: 5, capacity: 0, expanded: false) == 1)
    }

    /// Alex, 29 Nov 2026 (third pass, the web's start page): on Home D the
    /// row of the chosen tiles stands and the charts follow under it; without
    /// D Home stays as in build 338, on a 1.49 server every tile as a chart.
    @Test("Home D: row and charts; without D the row of 338; 1.49 every tile")
    func shapes() {
        #expect(DashboardTileRow.shape(hasServerOrder: true, homeD: true) == .rowAndCharts)
        #expect(DashboardTileRow.shape(hasServerOrder: false, homeD: true) == .rowAndCharts)
        #expect(DashboardTileRow.shape(hasServerOrder: true, homeD: false) == .row)
        #expect(DashboardTileRow.shape(hasServerOrder: false, homeD: false) == .everyTile)
    }

    /// The web opens "All values" in the strip's own grid (`one-row.ts`):
    /// the rest wraps under the row as tiles. Build 338 opened it in the
    /// chart form, and without plan D it still does.
    @Test("'All values' open: Home D keeps the row's columns, 338 opens the chart form")
    func gridColumns() {
        #expect(DashboardTileRow.gridColumns(shape: .rowAndCharts, capacity: 2, shownCount: 2, expanded: false) == 2)
        #expect(DashboardTileRow.gridColumns(shape: .rowAndCharts, capacity: 2, shownCount: 9, expanded: true) == 2)
        #expect(DashboardTileRow.gridColumns(shape: .rowAndCharts, capacity: 5, shownCount: 3, expanded: false) == 3)
        // Home D wraps and closes its last row with one column fewer: five
        // over three becomes four over four (#332).
        #expect(DashboardTileRow.gridColumns(shape: .rowAndCharts, capacity: 5, shownCount: 8, expanded: false) == 4)
        #expect(DashboardTileRow.gridColumns(shape: .rowAndCharts, capacity: 5, shownCount: 7, expanded: false) == 4)
        #expect(DashboardTileRow.gridColumns(shape: .rowAndCharts, capacity: 5, shownCount: 10, expanded: false) == 5)
        // An even row stays even: four over two on the open Duo across.
        #expect(DashboardTileRow.gridColumns(shape: .rowAndCharts, capacity: 4, shownCount: 6, expanded: false) == 4)
        // One empty place stays: the page would grow for one tile.
        #expect(DashboardTileRow.gridColumns(shape: .rowAndCharts, capacity: 6, shownCount: 11, expanded: false) == 6)
        // The closed row still holds exactly its capacity.
        #expect(DashboardTileRow.gridColumns(shape: .row, capacity: 5, shownCount: 5, expanded: false) == 5)
        #expect(DashboardTileRow.gridColumns(shape: .row, capacity: 2, shownCount: 2, expanded: false) == 2)
        #expect(DashboardTileRow.gridColumns(shape: .row, capacity: 2, shownCount: 9, expanded: true) == nil)
        #expect(DashboardTileRow.gridColumns(shape: .everyTile, capacity: 2, shownCount: 9, expanded: false) == nil)
    }

    // MARK: - Home D: the charts under the tiles (web `chart-tiles.tsx`)

    private static func widget(_ id: String, chart: Bool, tile: Bool = true, order: Int) -> DashboardWidgetConfig {
        DashboardWidgetConfig(id: id, visible: chart, tileVisible: tile, order: order)
    }

    @Test("the charts: the chart switch and data decide, sorted by saved order, BMI right after weight")
    func chartsFollowTheWebChartRow() {
        let widgets = [
            Self.widget("steps", chart: true, order: 0),
            Self.widget("weight", chart: true, tile: false, order: 3),
            Self.widget("bp", chart: true, order: 1),
            Self.widget("pulse", chart: false, order: 2),
            Self.widget("bodyFat", chart: true, order: 4),
            Self.widget("hrv", chart: true, order: 5),
            Self.widget("mood", chart: true, order: 6)
        ]
        let available: [MetricKind: MetricKind] = [
            .steps: .steps, .weight: .weight, .bmi: .bmi, .bloodPressure: .bloodPressure,
            .pulse: .pulse, .hrv: .hrv, .mood: .mood
        ]
        // Tile switch off still charts (weight); chart switch off does not
        // (pulse); no data no chart (body fat); no web chart for HRV.
        #expect(DashboardHomeCharts.ordered(widgets: widgets, available: available)
            == [.steps, .bloodPressure, .weight, .bmi, .mood])
    }

    @Test("a widget the layout does not carry has no chart; BMI needs the weight chart's data")
    func chartsNeedTheirRow() {
        let widgets = [Self.widget("weight", chart: true, order: 0)]
        #expect(DashboardHomeCharts.ordered(widgets: widgets, available: [.bmi: 1, .sleep: 2]) == [Int]())
        #expect(DashboardHomeCharts.ordered(widgets: widgets, available: [.weight: 0, .bmi: 1, .sleep: 2]) == [0, 1])
    }

    @Test("'All values' only while a tile does not fit the row")
    func offersAllValues() {
        // Home D has no "All values"; only the plain row has it.
        #expect(DashboardTileRow.offersAllValues(shape: .row))
        #expect(!DashboardTileRow.offersAllValues(shape: .rowAndCharts))
        #expect(!DashboardTileRow.offersAllValues(shape: .everyTile))
        #expect(DashboardTileRow.offersAllValues(count: 5, capacity: 4))
        #expect(!DashboardTileRow.offersAllValues(count: 4, capacity: 4))
        #expect(!DashboardTileRow.offersAllValues(count: 1, capacity: 1))
        #expect(DashboardTileRow.offersAllValues(count: 2, capacity: 1))
    }

    @Test("the sleep tile in the row reads as the web's: hours with one decimal, unit h")
    func sleepRowValue() {
        let value = SleepCompositeTile.rowHours(7.2)
        #expect(value == HLNumberFormat.decimal(7.2, fractionDigits: 1))
        #expect(value.count <= 4)
        #expect(SleepCompositeTile.rowHours(nil) == "—")
        #expect(SleepCompositeTile.rowHours(.nan) == "—")
        #expect(SleepCompositeTile.rowUnit == "h")
    }

    // MARK: - The order

    private struct Tile: Equatable {
        let id: String?
    }

    private func order(_ saved: [String?], server: [String]?, pinned: Set<String> = []) -> [String?] {
        DashboardTileRow.ordered(
            saved.map(Tile.init(id:)),
            widgetId: \.id,
            serverOrder: server,
            pinnedIds: pinned
        ).map(\.id)
    }

    @Test("tiles.order decides the row; an id without data has no tile and falls away")
    func orderFromServer() {
        // The saved order on the device, empty tiles already gone ("steps"
        // has no data, so it is not among them).
        let saved = ["weight", "bp", "pulse", "sleep"]
        let server = ["bp", "steps", "sleep", "weight", "pulse"]
        #expect(order(saved, server: server) == ["bp", "sleep", "weight", "pulse"])
    }

    @Test("without tiles.order (server 1.49) the saved order stands unchanged")
    func olderServerKeepsSavedOrder() {
        let saved: [String?] = ["weight", "bp", nil, "pulse"]
        #expect(order(saved, server: nil) == saved)
    }

    @Test("a tile tiles.order does not name yet, and one without a widget id, follow in saved order")
    func unnamedTilesFollow() {
        let saved: [String?] = ["weight", nil, "hrv", "bp"]
        #expect(order(saved, server: ["bp", "weight"]) == ["bp", "weight", nil, "hrv"])
    }

    @Test("a pin set on this device moves the tile first before the next snapshot")
    func livePinGoesFirst() {
        let saved = ["weight", "bp", "pulse"]
        #expect(order(saved, server: ["bp", "weight", "pulse"], pinned: ["pulse"]) == ["pulse", "bp", "weight"])
    }

    // MARK: - Snapshot wire

    nonisolated static let snapshot150 = #"""
    {"briefingState":"ready","tiles":{"order":["bp","weight","pulse"],
     "attention":{"bp":"range","weight":"today","pulse":"something_new"}}}
    """#
    nonisolated static let snapshot149 = #"""
    {"briefingState":"ready","tiles":{"directions":{}}}
    """#

    @Test("snapshot 1.50: tiles.order and tiles.attention read; an unknown reason falls away on its own")
    func snapshotDecodes() throws {
        let snapshot = try JSONDecoder().decode(DashboardSnapshotBriefing.self, from: Data(Self.snapshot150.utf8))
        #expect(snapshot.tileOrder == ["bp", "weight", "pulse"])
        #expect(snapshot.tileAttention == ["bp": .range, "weight": .today])
    }

    @Test("snapshot 1.49: no order, no attention, and its cached form carries neither")
    func snapshot149Unchanged() throws {
        let snapshot = try JSONDecoder().decode(DashboardSnapshotBriefing.self, from: Data(Self.snapshot149.utf8))
        #expect(snapshot.tileOrder == nil)
        #expect(snapshot.tileAttention.isEmpty)
        let raw = try #require(String(bytes: JSONEncoder().encode(snapshot), encoding: .utf8))
        #expect(!raw.contains("\"order\""))
        #expect(!raw.contains("\"attention\""))
    }

    @Test("snapshot 1.50 survives the cache round trip")
    func snapshotRoundTrip() throws {
        let snapshot = try JSONDecoder().decode(DashboardSnapshotBriefing.self, from: Data(Self.snapshot150.utf8))
        let again = try JSONDecoder().decode(DashboardSnapshotBriefing.self, from: JSONEncoder().encode(snapshot))
        #expect(again == snapshot)
    }

    // MARK: - Layout wire

    nonisolated static let layout150 = #"""
    {"version":1,"tilesExpanded":true,"updatedAt":"T1","widgets":[
     {"id":"weight","visible":true,"tileVisible":true,"order":0},
     {"id":"bp","visible":true,"tileVisible":true,"order":1,"pinned":true},
     {"id":"pulse","visible":true,"tileVisible":true,"order":2,"pinned":false}]}
    """#
    nonisolated static let layout149 = #"""
    {"version":1,"widgets":[
     {"id":"weight","visible":true,"tileVisible":true,"order":0},
     {"id":"bp","visible":true,"tileVisible":true,"order":1}]}
    """#

    private func decode(_ json: String) throws -> DashboardWidgetLayout {
        try JSONDecoder().decode(DashboardWidgetLayout.self, from: Data(json.utf8))
    }

    private func wire(_ layout: DashboardWidgetLayout) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(layout)) as? [String: Any])
    }

    private func pinnedOnWire(_ layout: DashboardWidgetLayout) throws -> [String: Bool] {
        let rows = try #require(try wire(layout)["widgets"] as? [[String: Any]])
        var result: [String: Bool] = [:]
        for row in rows {
            if let pinned = row["pinned"] as? Bool { result[row["id"] as! String] = pinned } // swiftlint:disable:this force_cast
        }
        return result
    }

    @Test("layout 1.50: pinned and tilesExpanded read; only a true pin counts")
    func layoutDecodes() throws {
        let layout = try decode(Self.layout150)
        #expect(layout.resolvedTilesExpanded)
        #expect(layout.rowPinnedIds == ["bp"])
    }

    @Test(
        "a PUT keeps the pin: reorder, show or hide, toggle and the defaults merge carry it",
        arguments: ["reorder", "hide", "show", "toggle", "merge"]
    )
    func putKeepsPinned(change: String) throws {
        let layout = try decode(Self.layout150)
        let changed = switch change {
        case "reorder": layout.reordering(["pulse", "bp", "weight"])
        case "hide": layout.settingTileVisible(forId: "bp", visible: false, moveToTailWhenShowing: false)
        case "show": layout.settingTileVisible(forId: "bp", visible: true, moveToTailWhenShowing: true)
        case "toggle": layout.togglingTileVisibility(forId: "weight")
        default: DashboardLayoutStore.mergedWithDefaults(layout)
        }
        // `pulse` came as `pinned: false` and goes back as it came.
        #expect(try pinnedOnWire(changed) == ["bp": true, "pulse": false])
    }

    @Test("pinning and unpinning a tile sends exactly that pin and leaves the others")
    func settingRowPinned() throws {
        let layout = try decode(Self.layout150)
        #expect(try pinnedOnWire(layout.settingRowPinned(forId: "weight", pinned: true))
            == ["weight": true, "bp": true, "pulse": false])
        // Unpinning SENDS `pinned: false`: the server keeps a missing field.
        #expect(try pinnedOnWire(layout.settingRowPinned(forId: "bp", pinned: false)) == ["bp": false, "pulse": false])
    }

    @Test("tilesExpanded there and back: sent only by its own helper, true and false alike")
    func tilesExpandedRoundTrip() throws {
        let closed = try decode(Self.layout149)
        #expect(!closed.resolvedTilesExpanded)
        let opened = closed.settingTilesExpanded(true)
        #expect(try wire(opened)["tilesExpanded"] as? Bool == true)
        let reread = try decode(#require(String(bytes: JSONEncoder().encode(opened), encoding: .utf8)))
        #expect(reread.resolvedTilesExpanded)
        let closedAgain = reread.settingTilesExpanded(false)
        #expect(try wire(closedAgain)["tilesExpanded"] as? Bool == false)
        #expect(!closedAgain.resolvedTilesExpanded)
        // An unrelated save leaves the key out of the request, so the server
        // keeps the choice; the layout the app holds keeps it too.
        let reordered = reread.reordering(["bp", "weight"])
        #expect(reordered.resolvedTilesExpanded)
        #expect(try wire(reordered.wireBody()).index(forKey: "tilesExpanded") == nil)
    }

    @Test("the defaults merge keeps tilesExpanded and pins, so an unchanged layout sends no PUT")
    func mergeIsANoOp() {
        var widgets = DashboardWidgetLayout.default.widgets
        widgets[1] = DashboardWidgetConfig(
            id: widgets[1].id,
            visible: widgets[1].visible,
            tileVisible: widgets[1].tileVisible,
            order: widgets[1].order,
            pinned: true
        )
        let loaded = DashboardWidgetLayout(widgets: widgets, tilesExpanded: true, updatedAt: "T1")
        #expect(DashboardLayoutStore.mergedWithDefaults(loaded) == loaded)
    }

    @Test("payload 1.49 unchanged: a layout without the new fields encodes exactly as before")
    func payload149Unchanged() throws {
        let layout = try decode(Self.layout149)
        let raw = try #require(String(bytes: JSONEncoder().encode(layout), encoding: .utf8))
        #expect(!raw.contains("pinned"))
        #expect(!raw.contains("tilesExpanded"))
        for changed in [
            layout.reordering(["bp", "weight"]),
            layout.settingTileVisible(forId: "bp", visible: false, moveToTailWhenShowing: false),
            layout.togglingTileVisibility(forId: "weight")
        ] {
            let body = try #require(String(bytes: JSONEncoder().encode(changed), encoding: .utf8))
            #expect(!body.contains("pinned"))
            #expect(!body.contains("tilesExpanded"))
        }
        let rows = try #require(try wire(layout)["widgets"] as? [[String: Any]])
        #expect(Set(rows[0].keys) == ["id", "visible", "tileVisible", "order"])
    }
}

/// The store's two saves on the real request body: "All values" sends
/// `tilesExpanded` with every pin intact, and a save that changes nothing
/// sends nothing.
@MainActor
@Suite("One row of tiles: the store's PUT", .serialized, .mockURLSession)
struct TileRowStorePutTests {
    private final class Bodies: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []

        func record(_ request: URLRequest) {
            var data = request.httpBody
            if data == nil, let stream = request.httpBodyStream {
                stream.open()
                var buffer = [UInt8](repeating: 0, count: 4096)
                var collected = Data()
                while stream.hasBytesAvailable {
                    let read = stream.read(&buffer, maxLength: 4096)
                    if read <= 0 { break }
                    collected.append(buffer, count: read)
                }
                stream.close()
                data = collected
            }
            lock.lock()
            defer { lock.unlock() }
            stored.append("\(request.httpMethod ?? "") \(data.flatMap { String(bytes: $0, encoding: .utf8) } ?? "")")
        }

        var all: [String] {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    private func makeStore(bodies: Bodies) -> DashboardLayoutStore {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            cfAccessClientID: nil,
            cfAccessClientToken: nil,
            bundleID: "dev.healthlog.app",
            appVersion: "0.1.0",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        MockURLProtocol.install { req in
            bodies.record(req)
            let http = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let echo = req.httpMethod == "GET" ? TileRowTests
                .layout150 : (bodies.all.last.map { String($0.drop { $0 != " " }.dropFirst()) } ?? "")
            return (http, Data(echo.utf8))
        }
        return DashboardLayoutStore(repo: DashboardRepository(api: api))
    }

    @Test("closing 'All values' sends tilesExpanded false and keeps the pin; the same choice again sends nothing")
    func tilesExpandedPut() async throws {
        let key = DashboardLayoutStore.defaultsMigrationKey
        let before = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        let bodies = Bodies()
        let store = makeStore(bodies: bodies)
        await store.load()
        #expect(store.tilesExpanded)
        await store.setTilesExpanded(false)
        await store.setTilesExpanded(false)
        let puts = bodies.all.filter { $0.hasPrefix("PUT") }
        #expect(puts.count == 1)
        let put = try #require(puts.first)
        #expect(put.contains("\"tilesExpanded\":false"))
        #expect(put.contains("\"pinned\":true"))
        #expect(!store.tilesExpanded)
        #expect(store.isRowPinned(forId: "bp"))
    }

    @Test("pinning a tile to the row sends it with the other pin; pinning it again sends nothing")
    func rowPinPut() async {
        let key = DashboardLayoutStore.defaultsMigrationKey
        let before = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        let bodies = Bodies()
        let store = makeStore(bodies: bodies)
        await store.load()
        #expect(await store.setRowPinned(forId: "weight", pinned: true))
        #expect(await store.setRowPinned(forId: "weight", pinned: true))
        let puts = bodies.all.filter { $0.hasPrefix("PUT") }
        #expect(puts.count == 1)
        #expect(store.layout.rowPinnedIds == ["weight", "bp"])
    }
}
