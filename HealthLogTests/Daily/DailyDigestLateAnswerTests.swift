// App-target symbols (APIClient, stores) aren't in the SPM library; skip under
// the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    // swiftlint:disable force_unwrapping

    /// **A digest that answers after its account left is nobody's.**
    ///
    /// The store wrote whatever arrived: signed out during a slow read, the
    /// day of the account before stood in the store again and counted as fresh
    /// for five minutes, long enough for the next account to see it.
    @MainActor
    @Suite("DailyDigest: late answers", .serialized, .mockURLSession)
    struct DailyDigestLateAnswerTests {
        private nonisolated static func digest(for request: URLRequest) -> (HTTPURLResponse, Data?) {
            (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                Data(#"{"data":\#(DailyMorningTests.digestJSON),"error":null}"#.utf8)
            )
        }

        private func makeStore() -> DailyDigestStore {
            let env = AppEnvironment(
                baseURL: URL(string: "https://test.healthlog.local")!,
                bundleID: "dev.healthlog.app",
                appVersion: "1.0",
                buildNumber: "1"
            )
            let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
            let store = DailyDigestStore(repo: DailyDigestRepository(api: api))
            store.morningOffered = { false }
            return store
        }

        @Test("an answer that comes after the clear stays out: the next account finds nothing and asks itself")
        func lateAnswerAfterTheClear() async {
            let asked = Phase09Counter()
            let answer = DispatchSemaphore(value: 0)
            MockURLProtocol.install { request in
                asked.record("read")
                if asked.count == 1 { _ = answer.wait(timeout: .now() + 20) }
                return Self.digest(for: request)
            }
            let store = makeStore()
            var told = 0
            store.onDidLoad = { told += 1 }

            let late = Task { await store.load() }
            #expect(await phase09AwaitCondition { asked.count == 1 })
            // The server's features changed meanwhile: one more read is owed.
            await store.reloadAfterCapabilityChange()
            store.clearOnLogout()
            answer.signal()
            await late.value

            #expect(store.digest == nil, "the day of the account before is back")
            #expect(store.error == nil)
            #expect(!store.hasLoadedOnce)
            #expect(store.loadedDayKey == nil)
            #expect(told == 0)
            #expect(asked.count == 1, "the read owed to the account before went out for nobody")

            await store.refreshIfStale()
            #expect(asked.count == 2, "the late answer counted as a fresh read")
            #expect(store.digest != nil)
        }
    }

    // swiftlint:enable force_unwrapping
#endif
