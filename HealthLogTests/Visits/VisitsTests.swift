import Foundation
@testable import HealthLog
import SwiftData
import SwiftUI
import Testing

// swiftlint:disable force_unwrapping

/// The visit list (HealthLog#2043): the wire contract of `GET /api/encounters`,
/// the split into upcoming and past, the notes with their line breaks, a
/// server without the route, the cache an older build left behind, and the
/// visit page's height following its text.
@Suite("Visits", .serialized, .mockURLSession)
@MainActor
struct VisitsTests {
    /// A server 1.50 answer as `toEncounterDTO` and the list route build it:
    /// links on every row, `preparation` on the booked one, a series ref, the
    /// procedure fields, `meta` from the list cap. The last past row has no
    /// id and must be left out without failing the list.
    nonisolated static let listJSON = #"""
    {"data":{"upcoming":[
      {"id":"enc_next","occurredAt":"2026-12-21T08:30:00.000Z","status":"PLANNED","kind":"SPECIALIST",
       "practitioner":{"id":"p1","name":"Dr. Weber","specialty":"Dermatologie","practice":"Hautpraxis am Markt",
         "location":null,"phone":null,"note":null,"createdAt":"2026-01-01T00:00:00.000Z","updatedAt":"2026-01-01T00:00:00.000Z"},
       "reason":"Fragen:\n- Muttermal Schulter\n- Creme täglich?","outcome":null,"bodySite":null,"laterality":null,
       "reminderNextDueAt":"2026-12-20T08:30:00.000Z","links":{"documents":[],"labResults":[],"conditions":[]},
       "preparation":{"from":"2026-09-01","to":"2026-12-21","basis":"default","since":null},
       "series":null,"createdAt":"2026-12-01T10:00:00.000Z","updatedAt":"2026-12-01T10:00:00.000Z"}
    ],"past":[
      {"id":"enc_done","occurredAt":"2026-11-20T09:15:00.000Z","status":"DONE","kind":"ROUTINE",
       "practitioner":null,"reason":null,"outcome":"Blutdruck leicht erhöht.\r\nWeiter messen.","bodySite":"Knie",
       "laterality":"LEFT","reminderNextDueAt":null,
       "links":{"documents":[{"id":"d1","label":null,"date":null,"redacted":true}],"labResults":[],"conditions":[]},
       "preparation":null,"series":{"id":"s1","title":"Physio","position":2,"plannedSessions":6},
       "createdAt":"2026-11-20T10:00:00.000Z","updatedAt":"2026-11-20T10:00:00.000Z"},
      {"occurredAt":"2026-10-01T09:00:00.000Z","status":"DONE"}
    ]},"error":null,"meta":{"truncated":false}}
    """#

    private struct StubReach: ReachabilityProviding, @unchecked Sendable {
        let online: Bool
        var isOnlineStream: AsyncStream<Bool> {
            get async {
                AsyncStream { c in
                    c.yield(online)
                    c.finish()
                }
            }
        }

        func isCurrentlyOnline() async -> Bool {
            online
        }
    }

    private static func makeAPI() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.1.0",
            buildNumber: "1"
        )
        return APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
    }

    private static func answer(_ status: Int, _ body: String) {
        MockURLProtocol.install { req in
            (
                HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                Data(body.utf8)
            )
        }
    }

    private nonisolated static func date(_ text: String) -> Date {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) ?? .distantPast
    }

    // MARK: - Wire contract

    @Test("the server's list decodes: both arms, who, kind, status, reason and outcome; a row without id is left out")
    func decodesServerAnswer() async throws {
        Self.answer(200, Self.listJSON)
        let list = try await VisitsRepository(api: Self.makeAPI()).list()
        #expect(list.upcoming.map(\.id) == ["enc_next"])
        #expect(list.past.map(\.id) == ["enc_done"])
        let next = try #require(list.upcoming.first)
        #expect(next.status == "PLANNED")
        #expect(next.kind == "SPECIALIST")
        #expect(next.practitioner == Visit.Practitioner(
            id: "p1", name: "Dr. Weber", specialty: "Dermatologie", practice: "Hautpraxis am Markt"
        ))
        #expect(next.reason == "Fragen:\n- Muttermal Schulter\n- Creme täglich?")
        #expect(next.outcome == nil)
        #expect(next.occurredAt == Self.date("2026-12-21T08:30:00.000Z"))
        let done = try #require(list.past.first)
        #expect(done.practitioner == nil)
        #expect(done.reason == nil, "a key-rotation gap reads as no reason")
        #expect(done.outcome == "Blutdruck leicht erhöht.\r\nWeiter messen.")
    }

    @Test("an empty or older answer decodes to two empty arms")
    func decodesEmptyShapes() throws {
        for raw in [#"{}"#, #"{"upcoming":[]}"#, #"{"upcoming":null,"past":"x"}"#] {
            let list = try JSONDecoder.hlDefault.decode(VisitList.self, from: Data(raw.utf8))
            #expect(list == VisitList(), "\(raw)")
        }
    }

    @Test("the list survives the round trip through the cache encoding")
    func cacheRoundTrip() throws {
        let visit = Visit(
            id: "v1", occurredAt: Self.date("2026-11-20T09:15:00.000Z"), status: "DONE", kind: "ROUTINE",
            practitioner: .init(name: "Dr. A", specialty: nil, practice: nil), reason: "a\nb", outcome: nil
        )
        let list = VisitList(upcoming: [], past: [visit])
        let data = try JSONEncoder.hlDefault.encode(list)
        #expect(try JSONDecoder.hlDefault.decode(VisitList.self, from: data) == list)
    }

    // MARK: - Order

    @Test("upcoming soonest first, past newest first, split at now; a visit whose time came moves to past")
    func splitAndOrder() {
        let now = Self.date("2026-12-12T12:00:00.000Z")
        func visit(_ id: String, _ at: String) -> Visit {
            Visit(id: id, occurredAt: Self.date(at))
        }
        let visits = [
            visit("far", "2027-02-01T08:00:00.000Z"),
            visit("old", "2025-01-01T08:00:00.000Z"),
            visit("soon", "2026-12-13T08:00:00.000Z"),
            // Was upcoming in yesterday's cached answer; its time has come.
            visit("thisMorning", "2026-12-12T08:00:00.000Z"),
            visit("lastMonth", "2026-11-12T08:00:00.000Z"),
            visit("soon", "2026-12-13T08:00:00.000Z")
        ]
        let split = VisitsStore.split(visits, now: now)
        #expect(split.upcoming.map(\.id) == ["soon", "far"])
        #expect(split.past.map(\.id) == ["thisMorning", "lastMonth", "old"])
    }

    @Test("the store shows the arms in that order after a load")
    func storeOrders() async {
        Self.answer(200, Self.listJSON)
        let store = VisitsStore(repository: VisitsRepository(api: Self.makeAPI())) { Self.date("2026-12-12T12:00:00.000Z") }
        await store.load()
        #expect(store.upcoming.map(\.id) == ["enc_next"])
        #expect(store.past.map(\.id) == ["enc_done"])
        #expect(store.all.map(\.id) == ["enc_next", "enc_done"])
        #expect(store.visit(id: "enc_done")?.kind == "ROUTINE")
        #expect(store.lastError == nil)
        #expect(!store.isRouteMissing)
    }

    // MARK: - Notes

    @Test("reason and outcome keep every line break; only blank edges go")
    func notesKeepLineBreaks() {
        #expect(VisitsPresentation.note("Fragen:\n- eins\n- zwei") == "Fragen:\n- eins\n- zwei")
        #expect(VisitsPresentation.note("eins\r\nzwei\rdrei") == "eins\nzwei\ndrei")
        #expect(VisitsPresentation.note("\n  Absatz eins\n\nAbsatz zwei  \n\n") == "Absatz eins\n\nAbsatz zwei")
        #expect(VisitsPresentation.note("  \n ") == nil)
        #expect(VisitsPresentation.note(nil) == nil)
    }

    @Test("the row: practice, else name, else kind; status only when called off or missed")
    func rowWording() {
        let at = Self.date("2026-11-20T09:15:00.000Z")
        let practice = Visit(id: "1", occurredAt: at, practitioner: .init(name: "Dr. A", specialty: "Derma", practice: " Praxis B "))
        #expect(VisitsPresentation.title(practice) == "Praxis B")
        #expect(VisitsPresentation.detail(practice)?.hasSuffix(", Derma") == true)
        let named = Visit(id: "2", occurredAt: at, practitioner: .init(name: "Dr. A", specialty: nil, practice: "  "))
        #expect(VisitsPresentation.title(named) == "Dr. A")
        let bare = Visit(id: "3", occurredAt: at, kind: "EMERGENCY")
        #expect(VisitsPresentation.title(bare) == String(localized: "visit.kind.emergency"))
        #expect(VisitsPresentation.kindName("SOMETHING_NEW") == String(localized: "visit.kind.other"))
        #expect(VisitsPresentation.rowStatus(Visit(id: "4", occurredAt: at, status: "DONE")) == nil)
        #expect(VisitsPresentation
            .rowStatus(Visit(id: "5", occurredAt: at, status: "CANCELLED")) == String(localized: "visit.status.cancelled"))
        #expect(VisitsPresentation.rowStatus(Visit(id: "6", occurredAt: at, status: "NO_SHOW")) == String(localized: "visit.status.noShow"))
    }

    // MARK: - A server without visits

    @Test("404 hides the area: no error, the row goes", arguments: [404, 403])
    func missingRouteHides(status: Int) async {
        Self.answer(status, #"{"data":null,"error":"Not found"}"#)
        let store = VisitsStore(repository: VisitsRepository(api: Self.makeAPI()))
        await store.load()
        #expect(store.isRouteMissing)
        #expect(store.lastError == nil, "a missing route is not an error")
        #expect(store.hasLoaded)
        #expect(store.isEmpty)
        #expect(!VisitsAvailability.isAvailable(serverVersion: "1.50.0", routeMissing: store.isRouteMissing))
        // A later answer brings it back.
        Self.answer(200, Self.listJSON)
        await store.load()
        #expect(!store.isRouteMissing)
    }

    @Test("a server older than the route never shows the row; an unknown version does until it answers")
    func availabilityByVersion() {
        #expect(!VisitsAvailability.isAvailable(serverVersion: "1.36.9", routeMissing: false))
        #expect(VisitsAvailability.isAvailable(serverVersion: "1.37.2", routeMissing: false))
        #expect(VisitsAvailability.isAvailable(serverVersion: "1.50.0", routeMissing: false))
        #expect(VisitsAvailability.isAvailable(serverVersion: nil, routeMissing: false))
        #expect(!VisitsAvailability.isAvailable(serverVersion: nil, routeMissing: true))
    }

    @Test("a transport failure is an error, not a hidden area")
    func failureIsError() async {
        Self.answer(422, #"{"data":null,"error":"invalid"}"#)
        let store = VisitsStore(repository: VisitsRepository(api: Self.makeAPI()))
        await store.load()
        #expect(!store.isRouteMissing)
        #expect(store.lastError != nil)
        #expect(!store.hasLoaded)
    }

    // MARK: - Update path

    @Test("a cache an older build filled, without visits, reads the list from the network without error")
    func cacheWithoutVisits() async throws {
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        let swr = SWRCoordinator(cache: cache, reachability: StubReach(online: true))
        // An older build cached other lists, never `.visits`.
        _ = try await swr.fetchCachingFirst(.allergies, decoding: [String].self) { [] }
        await swr.drainPendingWrites()
        #expect(await cache.read(.visits, as: VisitList.self) == nil)
        nonisolated(unsafe) var calls = 0
        MockURLProtocol.install { req in
            if req.targets("/api/encounters") { calls += 1 }
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(Self.listJSON.utf8))
        }
        let store = VisitsStore(repository: VisitsRepository(api: Self.makeAPI(), swr: swr)) {
            Self.date("2026-12-12T12:00:00.000Z")
        }
        await store.load()
        #expect(calls == 1)
        #expect(store.lastError == nil)
        #expect(store.all.count == 2)
        await swr.drainPendingWrites()
        // The second open within the TTL serves the cache.
        await store.load()
        #expect(calls == 1)
        #expect(store.all.count == 2)
    }

    @Test("an empty cached list renders as the empty page, not an error")
    func emptyCachedList() async throws {
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        let swr = SWRCoordinator(cache: cache, reachability: StubReach(online: false))
        let writer = SWRCoordinator(cache: cache, reachability: StubReach(online: true))
        _ = try await writer.fetchCachingFirst(.visits, decoding: VisitList.self) { VisitList() }
        await writer.drainPendingWrites()
        let store = VisitsStore(repository: VisitsRepository(api: Self.makeAPI(), swr: swr))
        await store.load()
        #expect(store.hasLoaded)
        #expect(store.isEmpty)
        #expect(store.lastError == nil)
    }

    @Test("sign-out forgets the visits and the missing route")
    func logoutClears() {
        let store = VisitsStore(repository: VisitsRepository(api: Self.makeAPI()))
        store.seedForTesting(VisitList(upcoming: [Visit(id: "v", occurredAt: .now.addingTimeInterval(3600), reason: "PHI")]))
        #expect(!store.isEmpty)
        store.clearOnLogout()
        #expect(store.isEmpty)
        #expect(!store.hasLoaded)
        #expect(!store.isRouteMissing)
    }

    // MARK: - Layout

    @Test("the visit page grows with the note: every line is drawn, nothing scrolls inside a box")
    func pageGrowsWithNote() throws {
        func height(lines: Int) throws -> Int {
            let note = (1 ... lines).map { "Zeile \($0)" }.joined(separator: "\n")
            let visit = Visit(id: "v", occurredAt: Self.date("2026-11-20T09:15:00.000Z"), reason: note, outcome: note)
            let renderer = ImageRenderer(content: VStack(alignment: .leading) { VisitDetailContent(visit: visit) }
                .frame(width: 390))
            renderer.scale = 1
            return try #require(renderer.cgImage).height
        }
        let short = try height(lines: 2)
        let long = try height(lines: 22)
        // Twenty more lines in each of two notes: far more than a capped box
        // or a "show more" fold would add.
        #expect(long - short > 20 * 2 * 12, "short \(short), long \(long)")
    }
}
