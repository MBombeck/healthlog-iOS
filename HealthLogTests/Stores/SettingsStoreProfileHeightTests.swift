import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// An empty profile height is filled from Apple Health, a stored one never
/// (#297). Over the real `APIClient`; the router keeps what was written.
@MainActor
@Suite("SettingsStore height from Apple Health", .serialized, .mockURLSession)
struct SettingsStoreProfileHeightTests {
    private final class RouterState: @unchecked Sendable {
        var height: Double?
        var writes: [Double] = []
        var failStatus: Int?
        init(height: Double?) {
            self.height = height
        }
    }

    private func makeStore(defaults: UserDefaults) -> SettingsStore {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            cfAccessClientID: nil,
            cfAccessClientToken: nil,
            bundleID: "dev.healthlog.app",
            appVersion: "0.1.0",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        return SettingsStore(repo: SettingsRepository(api: api), defaults: defaults)
    }

    private func makeDefaults() -> UserDefaults {
        let defaults = UserDefaults(suiteName: "SettingsStoreProfileHeightTests.\(UUID().uuidString)")!
        defaults.set(true, forKey: SettingsStore.unitPreferenceMigratedKey)
        defaults.set(true, forKey: SettingsStore.cycleOptInMigratedKey)
        return defaults
    }

    private func installRouter(_ state: RouterState) {
        MockURLProtocol.install { req in
            func answer(_ status: Int, _ body: String) -> (HTTPURLResponse, Data?) {
                (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            switch req.url?.path ?? "" {
            case "/api/user/profile":
                if req.httpMethod == "PATCH" {
                    if let status = state.failStatus { return answer(status, #"{"data":null,"error":"nope"}"#) }
                    let body = req.httpBody ?? req.httpBodyStream
                        .flatMap(SettingsStoreAccountLanguageTests.consumeStream(_:))
                    let sent = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                    if let height = sent?["heightCm"] as? Double {
                        state.writes.append(height)
                        state.height = height
                    }
                }
                let height = state.height.map { "\($0)" } ?? "null"
                return answer(200, """
                {"data":{"username":"anna","displayName":"Anna","email":"anna@example.com",\
                "avatarUrl":null,"dateOfBirth":null,"gender":null,"heightCm":\(height),\
                "locale":"de","timezone":"Europe/Berlin","moodReminderEnabled":false},"error":null}
                """)
            case "/api/integrations/healthkit":
                return answer(200, #"{"data":{"entries":[],"lastSyncedAt":null},"error":null}"#)
            case "/api/auth/me":
                return answer(200, #"{"data":{"id":"u1","username":"anna","avatarUrl":null},"error":null}"#)
            default:
                return answer(404, #"{"data":null,"error":"not found"}"#)
            }
        }
    }

    @Test("an empty height takes the newest one from Apple Health, in whole centimetres, once")
    func emptyIsFilled() async {
        let state = RouterState(height: nil)
        installRouter(state)
        let store = makeStore(defaults: makeDefaults())
        await store.load()
        #expect(store.profileHeightIsOpen)

        #expect(await store.fillEmptyHeight { 177.8 })
        #expect(state.writes == [178])
        #expect(store.profile?.heightCmRounded == 178)
        #expect(await !(store.fillEmptyHeight { 180 }))
        #expect(state.writes == [178])
    }

    @Test("a stored height is never replaced, also when only the server knows it")
    func storedIsKept() async {
        let state = RouterState(height: nil)
        installRouter(state)
        let store = makeStore(defaults: makeDefaults())
        await store.load()
        // Entered on the web after this app read the profile.
        state.height = 165
        #expect(await !(store.fillEmptyHeight { 178 }))
        #expect(state.writes.isEmpty)
        #expect(state.height == 165)
    }

    @Test("a height the person removed stays removed")
    func removedStaysEmpty() async {
        let state = RouterState(height: 165)
        installRouter(state)
        let store = makeStore(defaults: makeDefaults())
        await store.load()
        await store.fillEmptyHeight { 178 }
        state.height = nil
        await store.load()
        #expect(!store.profileHeightIsOpen)
        #expect(await !(store.fillEmptyHeight { 178 }))
        #expect(state.writes.isEmpty)
    }

    @Test("no height in Apple Health, or one outside the server's range, writes nothing", arguments: [
        nil, 49.9, 300.5, 1.78, Double.nan
    ] as [Double?])
    func unusableHeight(value: Double?) async {
        let state = RouterState(height: nil)
        installRouter(state)
        let store = makeStore(defaults: makeDefaults())
        await store.load()
        #expect(await !(store.fillEmptyHeight { value }))
        #expect(state.writes.isEmpty)
        #expect(store.profileHeightIsOpen, "a height that appears later may still fill it")
    }

    @Test("a server error shows nothing and the next foreground tries again; logout forgets the answer")
    func failureIsQuiet() async {
        let defaults = makeDefaults()
        let state = RouterState(height: nil)
        state.failStatus = 503
        installRouter(state)
        let store = makeStore(defaults: defaults)
        await store.load()
        #expect(await !(store.fillEmptyHeight { 178 }))
        #expect(store.error == nil)
        #expect(store.profileHeightIsOpen)

        state.failStatus = nil
        #expect(await store.fillEmptyHeight { 178 })
        #expect(defaults.bool(forKey: SettingsStore.profileHeightSettledKey))
        store.clearOnLogout()
        #expect(!defaults.bool(forKey: SettingsStore.profileHeightSettledKey))
    }
}

// swiftlint:enable force_unwrapping
