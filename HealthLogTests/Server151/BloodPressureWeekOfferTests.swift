#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// #308: the offer on Home needs a server that can start the week.
    @MainActor
    @Suite("Blood pressure week: the offer on Home", .serialized, .mockURLSession)
    struct BloodPressureWeekOfferTests {
        private static let environment = AppEnvironment(
            // swiftlint:disable:next force_unwrapping
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app", appVersion: "1.0", buildNumber: "1"
        )

        @Test("without the feature key the offer is no row, with it it is")
        func offerNeedsItsKey() async {
            let digest = HomeDFixtures.digestJSON(asks: #"""
            [{"kind":"bp_week_offer","tier":"decision","itemKey":"bp_week_offer:m1","title":"Week","body":null,"actions":[]},
             {"kind":"sync_issue","tier":"decision","itemKey":"sync_issue:x","title":"Sync","body":null,"actions":[]}]
            """#)
            MockURLProtocol.install { request in
                (
                    HTTPURLResponse(
                        url: request.url ?? URL(fileURLWithPath: "/"), statusCode: 200, httpVersion: nil,
                        headerFields: ["Content-Type": "application/json"]
                    ) ?? HTTPURLResponse(),
                    Data(#"{"data":\#(digest),"error":null}"#.utf8)
                )
            }
            let environment = Self.environment
            let api = APIClient(environment: environment, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
            let store = DailyDigestStore(repo: DailyDigestRepository(api: api))
            store.morningOffered = { false }
            store.bloodPressureWeekOffered = { false }
            await store.load()
            #expect(store.shownAsks.map(\.kind) == ["sync_issue"])
            store.bloodPressureWeekOffered = { true }
            #expect(store.shownAsks.map(\.kind) == ["bp_week_offer", "sync_issue"])
        }
    }

#endif
