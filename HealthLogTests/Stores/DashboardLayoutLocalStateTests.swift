import Foundation
@testable import HealthLog
import Testing

/// Review finding 6: the thinned layout a PUT carries was also set as the
/// app's own state. Until the answer came, `todayCardVisible`, the ring
/// choice, the hero order, `tilesExpanded` and the server's token were gone:
/// the top card jumped back, the rings jumped, "All values" closed under the
/// finger. The layout the app holds is now always "what stood before plus the
/// change"; only the request is thinned, and a failed save puts back exactly
/// what stood before.
@MainActor
@Suite("Dashboard layout: the app's own state during a save", .serialized)
struct DashboardLayoutLocalStateTests {
    /// Holds a request until the test lets it through.
    private actor Gate {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            isOpen = true
            for waiter in waiters {
                waiter.resume()
            }
            waiters = []
        }
    }

    /// A server that keeps what a PUT leaves out, as the real one does.
    private final class LayoutServer: APIClientProtocol, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String: Any]
        private var bodies: [[String: Any]] = []
        private var failing = false
        private var gates: [Gate] = []
        private var revision = 1

        init(stored: String) throws {
            guard let object = try JSONSerialization.jsonObject(with: Data(stored.utf8)) as? [String: Any] else {
                throw HLError.decoding("fixture")
            }
            self.stored = object
        }

        var putBodies: [[String: Any]] {
            lock.withLock { bodies }
        }

        func failPuts() {
            lock.withLock { failing = true }
        }

        /// The next PUT waits at `gate` (after it was recorded).
        func hold(at gate: Gate) {
            lock.withLock { gates.append(gate) }
        }

        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            if request.method == .put {
                guard let body = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any] else {
                    throw HLError.decoding("PUT body")
                }
                let (gate, fails) = lock.withLock { () -> (Gate?, Bool) in
                    bodies.append(body)
                    return (gates.isEmpty ? nil : gates.removeFirst(), failing)
                }
                await gate?.wait()
                if fails { throw HLError.server(status: 500, code: nil, message: "down") }
                lock.withLock {
                    for (key, value) in body where key != "baseUpdatedAt" {
                        stored[key] = value
                    }
                    revision += 1
                    stored["updatedAt"] = "T\(revision)"
                }
            }
            let data = try lock.withLock { try JSONSerialization.data(withJSONObject: stored) }
            return try JSONDecoder.hlDefault.decode(T.self, from: data)
        }

        func sendVoid(_: APIRequest<EmptyPayload>) async throws {}

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.canceled
        }
    }

    /// Every preference set to something that is not its default.
    private static let stored = #"""
    {"version":1,"updatedAt":"T1","todayCardVisible":false,"tilesExpanded":true,
     "selectedScoreRings":["READINESS","SLEEP_SCORE"],
     "heroRingOrder":["READINESS","HEALTH_SCORE","SLEEP_SCORE"],
     "enabledHeroItemKinds":["milestone"],
     "widgets":[{"id":"weight","visible":true,"tileVisible":true,"order":0},
                {"id":"bp","visible":true,"tileVisible":true,"order":1,"pinned":true},
                {"id":"pulse","visible":true,"tileVisible":true,"order":2}]}
    """#

    private struct Fixture {
        let server: LayoutServer
        let store: DashboardLayoutStore
        let loaded: DashboardWidgetLayout
    }

    /// A store that has read the stored layout, the defaults migration done.
    private func makeLoaded() async throws -> Fixture {
        let server = try LayoutServer(stored: Self.stored)
        let store = DashboardLayoutStore(repo: DashboardRepository(api: server))
        await store.load()
        return Fixture(server: server, store: store, loaded: store.layout)
    }

    private func withMigrationDone(_ body: () async throws -> Void) async rethrows {
        let key = DashboardLayoutStore.defaultsMigrationKey
        let before = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        try await body()
    }

    /// Waits until the server has seen `count` PUTs.
    private func waitForPuts(_ count: Int, on server: LayoutServer) async {
        for _ in 0 ..< 2000 where server.putBodies.count < count {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func expectPreferencesKept(_ store: DashboardLayoutStore, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!store.todayCardVisible, "the top card must not come back while a save is under way", sourceLocation: sourceLocation)
        #expect(store.selectedScoreRings == [.readiness, .sleepScore], sourceLocation: sourceLocation)
        #expect(store.heroRingOrder == [.readiness, .healthScore, .sleepScore], sourceLocation: sourceLocation)
        #expect(store.enabledHeroItemKinds == [.milestone], sourceLocation: sourceLocation)
        #expect(store.layout.updatedAt == "T1", sourceLocation: sourceLocation)
    }

    @Test(
        "while a PUT is under way the layout keeps every field the request leaves out",
        arguments: ["rowPin", "tilesExpanded", "toggle", "reorder", "pin"]
    )
    func localFieldsSurviveThePut(change: String) async throws {
        try await withMigrationDone {
            let fixture = try await makeLoaded()
            let (server, store) = (fixture.server, fixture.store)
            expectPreferencesKept(store)
            let gate = Gate()
            server.hold(at: gate)

            let save = Task { @MainActor in
                switch change {
                case "rowPin": _ = await store.setRowPinned(forId: "weight", pinned: true)
                case "tilesExpanded": await store.setTilesExpanded(false)
                case "toggle": await store.toggleTileVisible(forId: "pulse")
                case "reorder": await store.reorder(["pulse", "bp", "weight"])
                default: _ = await store.setPinned(forId: "pulse", pinned: false)
                }
            }
            await waitForPuts(1, on: server)

            // The request is in flight: the app's state is "before plus the change".
            expectPreferencesKept(store)
            #expect(store.tilesExpanded == (change != "tilesExpanded"), "All values must not close under the finger")
            #expect(store.isRowPinned(forId: "bp"))

            // And the request itself is thin: the widgets and only what this save changes.
            let body = try #require(server.putBodies.first)
            let sentPreferences = Set(body.keys).subtracting(["version", "widgets", "baseUpdatedAt"])
            #expect(sentPreferences == (change == "tilesExpanded" ? ["tilesExpanded"] : []))
            #expect(body["baseUpdatedAt"] as? String == "T1")

            await gate.open()
            await save.value
            #expect(store.error == nil)
            #expect(!store.todayCardVisible)
            #expect(store.selectedScoreRings == [.readiness, .sleepScore])
            #expect(store.layout.updatedAt == "T2")
        }
    }

    @Test("each preference is sent by its own save and by no other")
    func preferenceSavesSendOnlyTheirField() async throws {
        try await withMigrationDone {
            let fixture = try await makeLoaded()
            let (server, store) = (fixture.server, fixture.store)

            await store.setTodayCardVisible(true)
            await store.setEnabledHeroItemKinds([.doseWindow])
            await store.setScoreRings(selected: [.recovery], heroOrder: nil)
            await store.setScoreRings(selected: [.recovery], heroOrder: [.recovery, .healthScore])

            let sent = server.putBodies.map { Set($0.keys).subtracting(["version", "widgets", "baseUpdatedAt"]) }
            #expect(sent == [
                ["todayCardVisible"],
                ["enabledHeroItemKinds"],
                ["selectedScoreRings"],
                ["selectedScoreRings", "heroRingOrder"]
            ])
            // What the other saves left out is still what the server stored.
            #expect(store.tilesExpanded)
            #expect(store.todayCardVisible)
            #expect(store.enabledHeroItemKinds == [.doseWindow])
        }
    }

    @Test(
        "a failed save puts back exactly what stood before, every preference included",
        arguments: ["rowPin", "tilesExpanded", "todayCard", "rings"]
    )
    func failedSaveRollsBack(change: String) async throws {
        try await withMigrationDone {
            let fixture = try await makeLoaded()
            let (server, store) = (fixture.server, fixture.store)
            server.failPuts()

            switch change {
            case "rowPin":
                let held = await store.setRowPinned(forId: "weight", pinned: true)
                #expect(!held, "a pin the server refused is not reported as held")
            case "tilesExpanded": await store.setTilesExpanded(false)
            case "todayCard": await store.setTodayCardVisible(true)
            default: await store.setScoreRings(selected: [.recovery], heroOrder: [.recovery, .healthScore])
            }

            #expect(server.putBodies.count == 1)
            #expect(store.layout == fixture.loaded)
            #expect(store.tilesExpanded, "the stored choice stands again after a failed save")
            #expect(store.error != nil)
            expectPreferencesKept(store)
        }
    }

    @Test("an earlier save that answers late neither wipes nor rolls back the change made after it")
    func laterChangeSurvivesAnEarlierAnswer() async throws {
        try await withMigrationDone {
            let fixture = try await makeLoaded()
            let (server, store) = (fixture.server, fixture.store)
            let gate = Gate()
            server.hold(at: gate)

            let first = Task { @MainActor in _ = await store.setRowPinned(forId: "weight", pinned: true) }
            await waitForPuts(1, on: server)
            // The second tap, while the first save is still out.
            await store.setTilesExpanded(false)
            #expect(!store.tilesExpanded)
            #expect(store.isRowPinned(forId: "weight"))

            await gate.open()
            await first.value
            #expect(!store.tilesExpanded, "the answer to the first save must not reopen the list")
            #expect(store.isRowPinned(forId: "weight"))
            #expect(!store.todayCardVisible)
        }
    }

    @Test("the request body: version, widgets and the named preferences, never the token")
    func wireBodyIsThin() throws {
        let full = try JSONDecoder.hlDefault.decode(DashboardWidgetLayout.self, from: Data(Self.stored.utf8))
        func keys(_ layout: DashboardWidgetLayout) throws -> Set<String> {
            let object = try JSONSerialization.jsonObject(with: JSONEncoder.hlDefault.encode(layout))
            return try Set(#require(object as? [String: Any]).keys)
        }
        #expect(try keys(full.wireBody()) == ["version", "widgets"])
        #expect(try keys(full.wireBody(sending: [.tilesExpanded])) == ["version", "widgets", "tilesExpanded"])
        #expect(full.wireBody().updatedAt == nil)
        #expect(full.wireBody().widgets == full.widgets)

        // Every editing helper returns the whole layout: before plus the change.
        let edits: [DashboardWidgetLayout] = [
            full.reordering(["pulse", "bp", "weight"]),
            full.togglingTileVisibility(forId: "pulse"),
            full.settingTileVisible(forId: "pulse", visible: false, moveToTailWhenShowing: false),
            full.settingRowPinned(forId: "weight", pinned: true),
            full.settingTilesExpanded(false),
            full.settingTodayCardVisible(true),
            full.settingEnabledHeroItemKinds([.doseWindow]),
            full.settingSelectedScoreRings([.recovery])
        ]
        for edited in edits {
            #expect(edited != full)
            #expect(edited.updatedAt == "T1")
            #expect(edited.heroRingOrder != nil && edited.selectedScoreRings != nil)
            #expect(edited.enabledHeroItemKinds != nil && edited.todayCardVisible != nil && edited.tilesExpanded != nil)
        }
        #expect(full.settingRowPinned(forId: "weight", pinned: true).resolvedTodayCardVisible == false)
        #expect(full.settingTodayCardVisible(true).resolvedTilesExpanded)
    }
}
