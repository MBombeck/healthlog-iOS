import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// **#282 — the account time zone, set from the phone.**
///
/// Server v1.4.25: `PUT /api/auth/me/timezone` takes `{ "timezone": … }`,
/// answers `{ data: { timezone } }` and refuses a zone its runtime does not
/// know with a 422. The store adopts the pick at once, adopts the stored
/// answer, and restores the zone before on a refusal. The question whether
/// the account should follow the device is a pure rule.
@MainActor
@Suite("SettingsStore account time zone (#282)", .serialized)
struct SettingsStoreSetAccountTimeZoneTests {
    private let session = MockURLProtocolSession()

    private func makeStore(defaults: UserDefaults) -> SettingsStore {
        let env = AppEnvironment(
            baseURL: session.baseURL,
            bundleID: "dev.healthlog.app",
            appVersion: "0.1.0",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: session.configuration)
        return SettingsStore(repo: SettingsRepository(api: api), defaults: defaults)
    }

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "SettingsStoreSetAccountTimeZoneTests.\(UUID().uuidString)")!
    }

    private final class RouterState: @unchecked Sendable {
        var putBodies: [[String: Any]] = []
        var failStatus: Int?
    }

    private func installRouter(_ state: RouterState) {
        let profileJSON = """
        {"data":{"username":"anna","displayName":"Anna","email":"anna@example.com",\
        "avatarUrl":null,"dateOfBirth":null,"gender":null,"heightCm":175,\
        "locale":"de","timezone":"Europe/Berlin","moodReminderEnabled":false},"error":null}
        """
        session.install { req in
            let path = req.url?.path ?? ""
            func reply(_ status: Int, _ body: String) -> (HTTPURLResponse, Data?) {
                (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            switch path {
            case "/api/user/profile":
                return reply(200, profileJSON)
            case "/api/integrations/healthkit":
                return reply(200, #"{"data":{"entries":[],"lastSyncedAt":null},"error":null}"#)
            case "/api/auth/me":
                return reply(200, #"{"data":{"id":"u1","username":"anna","avatarUrl":null,"timezone":"Europe/Berlin"},"error":null}"#)
            case "/api/auth/me/timezone" where req.httpMethod == "PUT":
                let body = req.httpBody ?? req.httpBodyStream.flatMap(SettingsStoreGlucoseUnitTests.consumeStream(_:))
                let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                state.putBodies.append(json)
                if let status = state.failStatus {
                    return reply(status, #"{"data":null,"error":"Not a valid IANA timezone."}"#)
                }
                let zone = json["timezone"] as? String ?? ""
                return reply(200, #"{"data":{"timezone":"\#(zone)"},"error":null}"#)
            default:
                return reply(404, "")
            }
        }
    }

    // MARK: - Setting the zone

    @Test("a pick is sent as { timezone }, adopted at once and kept after the answer")
    func setsZone() async {
        let state = RouterState()
        installRouter(state)
        let store = makeStore(defaults: makeDefaults())
        await store.load()
        #expect(store.resolvedProfileTimeZone.identifier == "Europe/Berlin")
        let pushed = ZoneProbe()
        store.onProfileTimeZoneChange = { pushed.append($0.identifier) }
        let ok = await store.setAccountTimeZone("Asia/Tokyo")
        #expect(ok)
        #expect(state.putBodies.count == 1)
        #expect(state.putBodies.first?["timezone"] as? String == "Asia/Tokyo")
        #expect(store.accountTimeZoneIdentifier == "Asia/Tokyo")
        #expect(store.resolvedProfileTimeZone.identifier == "Asia/Tokyo")
        // Once for the pick; the matching answer changes nothing.
        #expect(pushed.all == ["Asia/Tokyo"])
    }

    @Test("the zone the account already has sends nothing; a name the device cannot resolve sends nothing")
    func noOps() async {
        let state = RouterState()
        installRouter(state)
        let store = makeStore(defaults: makeDefaults())
        await store.load()
        #expect(await store.setAccountTimeZone("Europe/Berlin"))
        #expect(await !store.setAccountTimeZone("Mars/Olympus_Mons"))
        #expect(state.putBodies.isEmpty)
    }

    @Test("a refusal restores the zone before and names the error")
    func refusalRestores() async {
        let state = RouterState()
        state.failStatus = 422
        installRouter(state)
        let store = makeStore(defaults: makeDefaults())
        await store.load()
        let ok = await store.setAccountTimeZone("Asia/Tokyo")
        #expect(!ok)
        #expect(state.putBodies.count == 1)
        #expect(store.resolvedProfileTimeZone.identifier == "Europe/Berlin")
        #expect(store.error != nil)
    }

    // MARK: - Asking once

    @Test("the store asks while the device clock differs and stops after a No for that device zone")
    func asksOnce() async throws {
        let state = RouterState()
        installRouter(state)
        let defaults = makeDefaults()
        let store = makeStore(defaults: defaults)
        await store.load()
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        #expect(store.asksToFollowDeviceTimeZone(device: tokyo))
        store.declineDeviceTimeZone(tokyo)
        #expect(!store.asksToFollowDeviceTimeZone(device: tokyo))
        // Another zone is another question.
        #expect(try store.asksToFollowDeviceTimeZone(device: #require(TimeZone(identifier: "America/New_York"))))
        // Logout forgets the answers with the account.
        store.clearAccountUnitAndZone()
        #expect(AccountTimeZonePrompt.declined(in: defaults).isEmpty)
    }

    @Test("following the device ends the question: the account is then in the device zone")
    func followEndsQuestion() async throws {
        let state = RouterState()
        installRouter(state)
        let store = makeStore(defaults: makeDefaults())
        await store.load()
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        #expect(await store.setAccountTimeZone(tokyo.identifier))
        #expect(!store.asksToFollowDeviceTimeZone(device: tokyo))
    }
}

/// What a `@Sendable` zone observer saw.
private final class ZoneProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String] = []

    func append(_ identifier: String) {
        lock.withLock { seen.append(identifier) }
    }

    var all: [String] {
        lock.withLock { seen }
    }
}

@Suite("Account time zone prompt rule (#282)")
struct AccountTimeZonePromptTests {
    private typealias Prompt = AccountTimeZonePrompt
    private let berlin = TimeZone(identifier: "Europe/Berlin")!
    private let paris = TimeZone(identifier: "Europe/Paris")!
    private let tokyo = TimeZone(identifier: "Asia/Tokyo")!
    /// 22 Dec 2026, noon UTC: Berlin and Paris both at UTC+1.
    private let now = Date(timeIntervalSince1970: 1_797_940_800)

    @Test("asks when the clocks differ; not for the same zone, the same clock or an unknown account zone")
    func rule() {
        #expect(Prompt.shouldAsk(account: berlin, device: tokyo, declined: [], now: now))
        #expect(!Prompt.shouldAsk(account: berlin, device: berlin, declined: [], now: now))
        #expect(!Prompt.shouldAsk(account: berlin, device: paris, declined: [], now: now))
        #expect(!Prompt.shouldAsk(account: nil, device: tokyo, declined: [], now: now))
    }

    @Test("a No holds for that device zone only")
    func declinedPerZone() throws {
        #expect(!Prompt.shouldAsk(account: berlin, device: tokyo, declined: ["Asia/Tokyo"], now: now))
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        #expect(Prompt.shouldAsk(account: berlin, device: newYork, declined: ["Asia/Tokyo"], now: now))
    }

    @Test("the declined zones survive in defaults and are forgotten together")
    func storage() throws {
        let defaults = try #require(UserDefaults(suiteName: "AccountTimeZonePromptTests.\(UUID().uuidString)"))
        Prompt.recordDeclined("Asia/Tokyo", in: defaults)
        Prompt.recordDeclined("Asia/Tokyo", in: defaults)
        Prompt.recordDeclined("America/New_York", in: defaults)
        #expect(Prompt.declined(in: defaults) == ["Asia/Tokyo", "America/New_York"])
        Prompt.forget(in: defaults)
        #expect(Prompt.declined(in: defaults).isEmpty)
    }

    @Test("the picker lists resolvable zones sorted; the search matches the place with or without underscores")
    func pickerAndSearch() {
        let zones = Prompt.pickerZones(known: ["Europe/Berlin", "America/New_York", "Mars/Olympus_Mons", "Asia/Tokyo"])
        #expect(zones == ["America/New_York", "Asia/Tokyo", "Europe/Berlin"])
        #expect(Prompt.filter(zones, query: "") == zones)
        #expect(Prompt.filter(zones, query: "new york") == ["America/New_York"])
        #expect(Prompt.filter(zones, query: "  tokyo ") == ["Asia/Tokyo"])
        #expect(Prompt.filter(zones, query: "zzz").isEmpty)
    }
}

// swiftlint:enable force_unwrapping
