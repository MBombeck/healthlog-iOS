import Foundation
@testable import HealthLog
import Testing

/// **A profile without a zone takes this device's, once** (HealthLog #2279).
///
/// Server 1.51.0: `/api/auth/me` says `timezoneSet: false` and names a stand-in
/// in `timezone`; `PUT /api/auth/me/timezone` with `onlyIfUnset` fills the
/// profile, never replaces a zone, and answers the zone it has afterwards.
@MainActor
@Suite("SettingsStore: fill a profile without a time zone", .serialized)
struct SettingsStoreFillAccountTimeZoneTests {
    private let session = MockURLProtocolSession()
    private let device = TimeZone.current.identifier
    /// Never the zone of a machine that runs the tests.
    private static let standIn = "Pacific/Chatham"

    private final class Server: @unchecked Sendable {
        var zoneFields = #""timezone":"Pacific/Chatham","timezoneSet":false"#
        var access = ""
        /// What the profile holds after the write; `nil` stores what was sent.
        var answer: String?
        var isReachable = true
        var bodies: [[String: Any]] = []
    }

    private func makeStore(_ defaults: UserDefaults) -> SettingsStore {
        let env = AppEnvironment(baseURL: session.baseURL, bundleID: "dev.healthlog.app", appVersion: "0.1.0", buildNumber: "1")
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: session.configuration)
        return SettingsStore(repo: SettingsRepository(api: api), defaults: defaults)
    }

    private func makeDefaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "SettingsStoreFillAccountTimeZoneTests.\(UUID().uuidString)"))
    }

    private func install(_ server: Server) {
        session.install { req in
            func reply(_ status: Int, _ body: String) throws -> (HTTPURLResponse, Data?) {
                let url = try #require(req.url)
                return try (#require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)), Data(body.utf8))
            }
            switch req.url?.path ?? "" {
            case "/api/user/profile":
                return try reply(200, """
                {"data":{"username":"anna","displayName":"Anna","email":"anna@example.com","avatarUrl":null,"dateOfBirth":null,\
                "gender":null,"heightCm":175,"locale":"de","timezone":"Pacific/Chatham","moodReminderEnabled":false},"error":null}
                """)
            case "/api/integrations/healthkit":
                return try reply(200, #"{"data":{"entries":[],"lastSyncedAt":null},"error":null}"#)
            case "/api/auth/me":
                guard server.isReachable else { throw URLError(.notConnectedToInternet) }
                return try reply(
                    200,
                    #"{"data":{"id":"u1","username":"anna","avatarUrl":null,\#(server.zoneFields)\#(server.access)},"error":null}"#
                )
            case "/api/auth/me/timezone" where req.httpMethod == "PUT":
                let body = req.httpBody ?? req.httpBodyStream.flatMap(SettingsStoreGlucoseUnitTests.consumeStream(_:))
                let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                server.bodies.append(json)
                if server.answer == "refused" { return try reply(422, #"{"data":null,"error":"no"}"#) }
                let stored = server.answer ?? json["timezone"] as? String ?? ""
                return try reply(200, #"{"data":{"timezone":"\#(stored)"},"error":null}"#)
            default:
                return try reply(404, "")
            }
        }
    }

    @Test("an empty profile is filled with the device's zone, under the condition, and only once")
    func fillsOnce() async throws {
        let server = Server()
        install(server)
        let store = try makeStore(makeDefaults())
        await store.load()
        #expect(server.bodies.count == 1)
        #expect(server.bodies.first?["timezone"] as? String == device)
        #expect(server.bodies.first?["onlyIfUnset"] as? Bool == true)
        #expect(store.resolvedProfileTimeZone.identifier == device)
        #expect(!store.accountTimeZoneIsUnset)

        server.zoneFields = #""timezone":"\#(device)","timezoneSet":true"#
        await store.load()
        #expect(server.bodies.count == 1)
    }

    @Test("a second device was faster: its zone comes back and counts")
    func otherDeviceWasFaster() async throws {
        let server = Server()
        server.answer = "Asia/Tokyo"
        install(server)
        let store = try makeStore(makeDefaults())
        await store.load()
        #expect(store.resolvedProfileTimeZone.identifier == "Asia/Tokyo")
    }

    @Test("a set zone, and a server that does not say, are never written", arguments: [
        #""timezone":"Pacific/Chatham","timezoneSet":true"#, #""timezone":"Pacific/Chatham""#
    ])
    func neverReplaces(fields: String) async throws {
        let server = Server()
        server.zoneFields = fields
        install(server)
        let store = try makeStore(makeDefaults())
        await store.load()
        #expect(server.bodies.isEmpty)
        #expect(store.resolvedProfileTimeZone.identifier == Self.standIn)
    }

    @Test("nothing is written while another record is open, or may be", arguments: [
        """
        ,"accountAccess":{"accounts":[],"active":{"accountId":"u2","username":"sam","level":"manage","recordKind":"managed",\
        "sections":null,"canWrite":true},"recordKind":"managed","canSwitch":true}
        """,
        #","accountAccess":"unreadable""#
    ])
    func otherRecord(access: String) async throws {
        let server = Server()
        server.access = access
        install(server)
        let store = try makeStore(makeDefaults())
        await store.load()
        #expect(server.bodies.isEmpty)
        #expect(store.resolvedProfileTimeZone.identifier == device)
    }

    @Test("a write that fails leaves the device's zone, also on the next start offline, and is tried again")
    func survivesFailure() async throws {
        let server = Server()
        server.answer = "refused"
        install(server)
        let defaults = try makeDefaults()
        let store = makeStore(defaults)
        await store.load()
        #expect(server.bodies.count == 1)
        #expect(store.resolvedProfileTimeZone.identifier == device)

        server.isReachable = false
        let next = makeStore(defaults)
        await next.load()
        #expect(next.resolvedProfileTimeZone.identifier == device, "not the stand-in the profile names")

        server.isReachable = true
        server.answer = nil
        await next.load()
        #expect(server.bodies.count == 2)
        #expect(!next.accountTimeZoneIsUnset)
    }

    @Test("the same zone picked by hand is still sent while the profile has none, and signing out forgets")
    func pickedByHand() async throws {
        let server = Server()
        server.answer = "refused"
        install(server)
        let store = try makeStore(makeDefaults())
        await store.load()
        server.answer = nil
        #expect(await store.setAccountTimeZone(device))
        #expect(server.bodies.count == 2)
        #expect(server.bodies.last?["onlyIfUnset"] == nil)
        #expect(!store.accountTimeZoneIsUnset)

        store.defaults.set(true, forKey: SettingsStore.accountTimeZoneUnsetKey)
        store.clearAccountUnitAndZone()
        #expect(!store.accountTimeZoneIsUnset)
    }
}
