// App-target symbols (the settings sheet, the Home rules) aren't in the SPM
// library; skip under the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// Server 1.50 (#203, server PR #1669): the emergency card's ask and
    /// its switch `feature_offer` in `enabledHeroItemKinds`. Pinned on the PUT
    /// body the store really sends: a token the app cannot name rides back
    /// unchanged, the switch is offered only behind
    /// `daily.ask-emergency-wallet`, and an older server never gets it.
    @MainActor
    @Suite("Server 1.50: the feature-offer switch of the ask card", .serialized)
    struct AskFeatureOfferTests {
        /// A widgets route that stores what a PUT sends, as the real one does.
        private final class LayoutServer: APIClientProtocol, @unchecked Sendable {
            private let lock = NSLock()
            private var stored: [String: Any]
            private var bodies: [[String: Any]] = []

            init(kinds: [String]) {
                stored = [
                    "version": 1,
                    "updatedAt": "T1",
                    "widgets": [["id": "weight", "visible": true, "tileVisible": true, "order": 0]],
                    "enabledHeroItemKinds": kinds
                ]
            }

            var sentKinds: [[String]] {
                lock.withLock { bodies.compactMap { $0["enabledHeroItemKinds"] as? [String] } }
            }

            func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
                if request.method == .put {
                    guard let body = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any] else {
                        throw HLError.decoding("PUT body")
                    }
                    lock.withLock {
                        bodies.append(body)
                        for (key, value) in body where key != "baseUpdatedAt" {
                            stored[key] = value
                        }
                        stored["updatedAt"] = "T\(bodies.count + 1)"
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

        private static let walletKey = "daily.asks\ndaily.ask-emergency-wallet"
        private static let asksOnly = "daily.asks"
        /// What a 1.50 server stores: every kind on, plus a kind of a server
        /// newer than this build.
        private static let stored150 = HeroItemKind.allCases.filter { $0 != .sleepRating }.map(\.rawValue) + ["future_kind"]

        /// Exactly the save of `SettingsDashboardScreen`: the sheet's result,
        /// held to what this server takes, through the store.
        private func save(
            _ selection: Set<HeroItemKind>,
            offered: [HeroItemKind],
            featureKeys: String?,
            store: DashboardLayoutStore
        ) async {
            let chosen = HeroItemKindSelectionSheet.saved(
                selection: selection,
                offered: offered,
                stored: store.enabledHeroItemKinds
            )
            let sent = TodayHomeD.sendable(chosen, featureKeys: featureKeys, stored: store.layout.enabledHeroItemKinds)
            await store.setEnabledHeroItemKinds(sent)
        }

        private func loadedStore(kinds: [String]) async -> (LayoutServer, DashboardLayoutStore) {
            let server = LayoutServer(kinds: kinds)
            let store = DashboardLayoutStore(repo: DashboardRepository(api: server))
            await store.load()
            return (server, store)
        }

        private func withMigrationDone(_ body: () async throws -> Void) async rethrows {
            let key = DashboardLayoutStore.defaultsMigrationKey
            let before = UserDefaults.standard.object(forKey: key)
            UserDefaults.standard.set(true, forKey: key)
            defer { UserDefaults.standard.set(before, forKey: key) }
            try await body()
        }

        // MARK: - Unknown tokens

        @Test("saving 'Worth a look' sends the feature offer and an unknown kind back unchanged")
        func railPickerKeepsTokens() async {
            await withMigrationDone {
                let (server, store) = await loadedStore(kinds: Self.stored150)
                await save(
                    Set(HeroItemKind.railKinds).subtracting([.milestone]),
                    offered: HeroItemKind.railKinds,
                    featureKeys: Self.asksOnly,
                    store: store
                )
                let sent = server.sentKinds.last ?? []
                #expect(!sent.contains("milestone"))
                #expect(sent.contains("feature_offer"))
                #expect(sent.contains("upcoming_visit"))
                #expect(sent.last == "future_kind")
            }
        }

        @Test("the ask card's switches keep a kind this build cannot name, with the key or without it")
        func askSwitchesKeepUnknownKind() async {
            for keys in [Self.walletKey, Self.asksOnly] {
                await withMigrationDone {
                    let (server, store) = await loadedStore(kinds: Self.stored150)
                    let offered = TodayHomeD.offeredAskKinds(featureKeys: keys)
                    await save(Set(offered).subtracting([.syncIssue]), offered: offered, featureKeys: keys, store: store)
                    let sent = server.sentKinds.last ?? []
                    #expect(!sent.contains("sync_issue"))
                    #expect(sent.contains("feature_offer"))
                    #expect(sent.contains("future_kind"))
                }
            }
        }

        // MARK: - The switch

        @Test("the switch appears only where the server lists daily.ask-emergency-wallet, never in 'Worth a look'")
        func offeredBehindTheKey() {
            #expect(ServerFeatureKey(rawValue: "daily.ask-emergency-wallet") == .dailyAskEmergencyWallet)
            #expect(TodayHomeD.offeredAskKinds(featureKeys: Self.walletKey).last == .featureOffer)
            #expect(TodayHomeD.offeredAskKinds(featureKeys: Self.walletKey).count == 6)
            #expect(!TodayHomeD.offeredAskKinds(featureKeys: Self.asksOnly).contains(.featureOffer))
            #expect(!TodayHomeD.offeredAskKinds(featureKeys: nil).contains(.featureOffer))
            #expect(!HeroItemKind.railKinds.contains(.featureOffer))
        }

        @Test("switching 'Features' off sends the list without it and keeps the rest")
        func switchingOfferOff() async {
            await withMigrationDone {
                let (server, store) = await loadedStore(kinds: Self.stored150)
                let offered = TodayHomeD.offeredAskKinds(featureKeys: Self.walletKey)
                await save(Set(offered).subtracting([.featureOffer]), offered: offered, featureKeys: Self.walletKey, store: store)
                let sent = server.sentKinds.last ?? []
                #expect(!sent.contains("feature_offer"))
                #expect(sent.contains("dose_window"))
                #expect(sent.contains("future_kind"))
                #expect(!store.enabledHeroItemKinds.contains(.featureOffer))
            }
        }

        @Test("update path: a 1.49 server never gets feature_offer, even from a layout without the field")
        func olderServerNeverGetsTheToken() async {
            // What 1.49 stores: the nine kinds it knows.
            let stored149 = HeroItemKind.allCases.filter { !HeroItemKind.askOnlyKinds.contains($0) }.map(\.rawValue)
            await withMigrationDone {
                let (server, store) = await loadedStore(kinds: stored149)
                let offered = TodayHomeD.offeredAskKinds(featureKeys: Self.asksOnly)
                await save(Set(offered), offered: offered, featureKeys: Self.asksOnly, store: store)
                #expect(server.sentKinds.last == stored149)
            }
            // A layout without the field resolves to every kind; the save holds it back.
            let all = TodayHomeD.sendable(HeroItemKind.allCases, featureKeys: Self.asksOnly, stored: nil)
            #expect(all == HeroItemKind.allCases.filter { !HeroItemKind.askOnlyKinds.contains($0) })
            let withoutSleep = HeroItemKind.allCases.filter { $0 != .sleepRating }
            #expect(TodayHomeD.sendable(HeroItemKind.allCases, featureKeys: Self.walletKey, stored: nil) == withoutSleep)
            #expect(TodayHomeD.sendable(HeroItemKind.allCases, featureKeys: nil, stored: ["feature_offer"]) == withoutSleep)
        }

        @Test("the switch is named with the web's words in all five languages")
        func labelFromTheServerCatalogue() throws {
            #expect(HeroItemKind.featureOffer.label != "settings.dashboard.asks.kind.featureOffer")
            let url = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("HealthLog/Resources/Localizable.xcstrings")
            let catalog = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let strings = try #require(catalog["strings"] as? [String: Any])
            let entry = try #require(strings["settings.dashboard.asks.kind.featureOffer"] as? [String: Any])
            let localizations = try #require(entry["localizations"] as? [String: [String: [String: String]]])
            // `dashboard.heroItems.feature_offer` of the server's `messages/*.json`.
            let expected = ["de": "Funktionen", "en": "Features", "nl": "Functies", "ko": "기능", "es": "Funciones"]
            for (language, value) in expected {
                #expect(localizations[language]?["stringUnit"]?["value"] == value, "\(language)")
            }
        }

        // MARK: - Later

        @Test("the wallet ask's Later goes the normal dismiss way with its own key")
        func walletLater() throws {
            let json = #"""
            [{ "kind": "emergency_wallet", "tier": "due", "itemKey": "emergency_wallet:offer",
               "title": "Notfallkarte", "body": "In Wallet legen", "subject": null,
               "actions": [
                 { "labelKey": "daily.action.add", "intent": "emergency_wallet.add", "href": "/about-me/emergency-card" },
                 { "labelKey": "daily.action.later", "intent": "ask.later:emergency_wallet:offer" } ],
               "learnMore": null }]
            """#
            let ask = try #require(try HomeDFixtures.asks(json).first)
            let later = TodayAskRoute.resolve(ask.actions[1], kind: ask.kind)
            #expect(later == .later(dismissKey: "emergency_wallet:offer"))
            #expect(later.takesRowAway)
            #expect(TodayAskRoute.laterAction(of: ask) == ask.actions[1])
            #expect(TodayAskRoute.resolve(ask.actions[0], kind: ask.kind) == .emergencyWallet)
        }
    }

#endif
