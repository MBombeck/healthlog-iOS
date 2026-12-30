import Foundation
@testable import HealthLog
import os
import Testing

// swiftlint:disable force_unwrapping

/// **The recovery family from `GET /api/analytics?slice=summaries`.**
///
/// What the page may show is decided here, and three rules carry it:
/// - only a type with a reading in the last 30 days belongs to the family
///   (the server's `avg30` is `null` otherwise), so Alex's cardio recovery from
///   2024 or a heart rate that stopped in spring never stands on the page;
/// - `latest` and `avg30` pass through exactly as the server sent them;
/// - the server's `recoveryEmpty` decides why an empty page is empty.
///
/// Plus the HRV measures with readings, from which the HRV page takes RMSSD
/// whenever there is any (#2013, `HRVMeasureRuleTests`).
@Suite("RecoveryInsights — family from the summaries slice (1.4 B3)", .serialized, .mockURLSession)
struct RecoveryInsightsRepositoryTests {
    private func makeAPI() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.4.0",
            buildNumber: "1"
        )
        return APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
    }

    /// One summaries entry: a type with its count, newest value and 30-day mean
    /// (`nil` → JSON `null`, the server's "no reading in 30 days").
    struct Entry {
        let type: String
        var count = 30
        let latest: Double
        let avg30: Double?
    }

    /// How the slice carries `recoveryEmpty`.
    enum Reason {
        case absent
        case null
        case value(String)
    }

    static func body(_ entries: [Entry], reason: Reason = .null) -> Data {
        let inner = entries.map { entry in
            let avg30 = entry.avg30.map { "\($0)" } ?? "null"
            return "\"\(entry.type)\":{\"count\":\(entry.count),\"latest\":\(entry.latest),"
                + "\"mean\":\(entry.latest),\"avg7\":null,\"avg30\":\(avg30)}"
        }.joined(separator: ",")
        let tail = switch reason {
        case .absent: ""
        case .null: ",\"recoveryEmpty\":null"
        case let .value(value): ",\"recoveryEmpty\":\"\(value)\""
        }
        return Data("{\"data\":{\"summaries\":{\(inner)}\(tail),\"lastSeenByType\":{}},\"error\":null}".utf8)
    }

    private func serve(_ data: Data, status: Int = 200) {
        MockURLProtocol.install { req in
            (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, data)
        }
    }

    /// Alex's account on 21.10.: WHOOP daily since June, cardio recovery last
    /// seen in 2024, SDNN until June, RMSSD daily.
    static let alex: [Entry] = [
        Entry(type: "RECOVERY_SCORE", count: 277, latest: 83, avg30: 71.4),
        Entry(type: "DAY_STRAIN", count: 139, latest: 12.4, avg30: 11.8),
        Entry(type: "AVERAGE_HEART_RATE", count: 139, latest: 66, avg30: 64.2),
        Entry(type: "MAX_HEART_RATE", count: 139, latest: 158, avg30: 151.6),
        Entry(type: "ENERGY_EXPENDITURE_KJ", count: 139, latest: 10460, avg30: 10203.5),
        Entry(type: "CARDIO_RECOVERY", count: 4, latest: 28, avg30: nil),
        Entry(type: "HEART_RATE_VARIABILITY", count: 412, latest: 44.1, avg30: nil),
        Entry(type: "HRV_RMSSD", count: 139, latest: 55.3, avg30: 52.7)
    ]

    @Test("reads the summaries slice and keeps the server's values unchanged, in page order")
    func readsTheSliceVerbatim() async throws {
        let repo = RecoveryInsightsRepository(api: makeAPI())
        nonisolated(unsafe) var path: String?
        nonisolated(unsafe) var query: String?
        let body = Self.body(Self.alex)
        MockURLProtocol.install { req in
            path = req.url?.path
            query = req.url?.query
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }

        let family = try #require(try await repo.fetch())
        #expect(path == "/api/analytics")
        #expect(query?.contains("slice=summaries") == true)
        #expect(family.items.map(\.id) == [
            "RECOVERY_SCORE", "DAY_STRAIN", "AVERAGE_HEART_RATE", "MAX_HEART_RATE", "ENERGY_EXPENDITURE_KJ"
        ])
        let energy = try #require(family.item(for: "ENERGY_EXPENDITURE_KJ"))
        #expect(energy.latest == 10460)
        #expect(energy.average30 == 10203.5)
        #expect(family.item(for: "DAY_STRAIN")?.average30 == 11.8)
    }

    @Test("a type without a reading in the last 30 days never joins the family")
    func staleTypesStayOff() {
        let summaries: [String: MeasurementAvailabilityDTO.CountSummary] = [
            // Plenty of history, nothing in 30 days: the server sends avg30 null.
            "MAX_HEART_RATE": .init(count: 120, latest: 171, mean: 160, avg30: nil),
            "DAY_STRAIN": .init(count: 30, latest: 9.1, mean: 10, avg30: 10.4),
            // Cardio recovery has its own page, current or not.
            "CARDIO_RECOVERY": .init(count: 4, latest: 28, mean: 29, avg30: 28)
        ]
        let family = RecoveryInsightsRepository.buildFamily(from: summaries)
        #expect(family.items.map(\.id) == ["DAY_STRAIN"])
    }

    @Test("recoveryEmpty is the server's: a reason, null, or the general note on an older server")
    func recoveryEmptyPassesThrough() async throws {
        let cases: [(Reason, String?)] = [
            (.value("oura_permission"), "oura_permission"),
            (.value("general"), "general"),
            (.null, nil),
            (.absent, MeasurementAvailabilityDTO.unreportedReason)
        ]
        for (reason, expected) in cases {
            let repo = RecoveryInsightsRepository(api: makeAPI())
            serve(Self.body([], reason: reason))
            let family = try #require(try await repo.fetch())
            #expect(family.emptyReason == expected, "\(reason)")
            #expect(!family.hasContent)
        }
    }

    @Test("an empty family is still a value: it carries the reason and the HRV measures")
    func emptyFamilyIsAValue() async throws {
        let repo = RecoveryInsightsRepository(api: makeAPI())
        serve(Self.body([
            Entry(type: "HEART_RATE_VARIABILITY", latest: 44, avg30: nil),
            Entry(type: "HRV_RMSSD", latest: 55, avg30: 52)
        ], reason: .value("general")))
        let family = try #require(try await repo.fetch())
        #expect(family.items.isEmpty)
        #expect(family.emptyReason == "general")
        #expect(family.hrvMeasuresWithReadings == [.hrvRMSSD, .hrv])
        #expect(family.hrvMeasure() == .hrvRMSSD)
    }

    @Test(
        "the HRV measures count every reading, not only the last 30 days",
        arguments: [
            (nil as Double?, 52.7 as Double?),
            (46.0, 52.7),
            (nil, nil),
            (46.0, nil)
        ]
    )
    func hrvMeasuresAreAllTime(sdnn: Double?, rmssd: Double?) {
        var summaries: [String: MeasurementAvailabilityDTO.CountSummary] = [
            "HRV_RMSSD": .init(count: 30, latest: 55, mean: 54, avg30: rmssd),
            "HEART_RATE_VARIABILITY": .init(count: 400, latest: 44, mean: 45, avg30: sdnn)
        ]
        // Whether either is current does not matter: RMSSD leads.
        #expect(RecoveryInsightsRepository.buildFamily(from: summaries).hrvMeasure() == .hrvRMSSD)
        summaries["HRV_RMSSD"] = .init(count: 0, latest: nil, mean: nil, avg30: nil)
        #expect(RecoveryInsightsRepository.buildFamily(from: summaries).hrvMeasure() == .hrv)
        summaries["HEART_RATE_VARIABILITY"] = nil
        #expect(RecoveryInsightsRepository.buildFamily(from: summaries).hrvMeasure() == nil, "no HRV of either kind")
    }

    @Test("1.4 B4: an RMSSD-only wearable lights the HRV page")
    func rmssdLightsTheHRVPage() {
        #expect(InsightsContainerScreen.pageKinds(for: [.hrvRMSSD, .dayStrain]).contains(.hrv))
        #expect(!InsightsContainerScreen.pageKinds(for: [.pulse]).contains(.hrv))
    }

    @Test("403, 404 and 422 are the calm empty state, not an error")
    func gatedIsNil() async throws {
        for status in [403, 404, 422] {
            let repo = RecoveryInsightsRepository(api: makeAPI())
            serve(Data(), status: status)
            #expect(try await repo.fetch() == nil, "\(status)")
        }
    }

    @Test("a failed read throws instead of passing for an empty page")
    func failureThrows() async {
        let repo = RecoveryInsightsRepository(api: makeAPI())
        serve(Data("{\"data\":null,\"error\":\"boom\"}".utf8), status: 500)
        await #expect(throws: (any Error).self) { try await repo.fetch() }
    }

    /// **One read of the slice for both of its Insights readers (#204).**
    /// The strip's availability and this family used to keep a row each, so
    /// opening Insights asked for the slice twice whenever the two reads fell
    /// further apart than the client's short hold on a landed answer (a slow
    /// main thread was enough). Now both read the `.measurementAvailability`
    /// row. Each repository gets its own client here, so nothing but the
    /// shared row can join the two reads.
    @Test("availability and the recovery family share one row: the slice is read once")
    func availabilityAndFamilyShareOneRead() async throws {
        let swr = try SWRCoordinator(cache: SWRCache(modelContainer: SWRCache.makeInMemory()), reachability: Online())
        nonisolated(unsafe) var requests = 0
        let body = Self.body(Self.alex)
        MockURLProtocol.install { req in
            requests += 1
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
        let measurements = try MeasurementsRepository(api: makeAPI(), outbox: OutboxQueue(inMemory: true), swr: swr)
        let recovery = RecoveryInsightsRepository(api: makeAPI(), swr: swr)

        let kinds = try await measurements.availableKinds()
        let family = try #require(try await recovery.fetch())
        #expect(requests == 1)
        #expect(kinds.contains(.recoveryScore))
        #expect(family.items.first?.id == "RECOVERY_SCORE")
        #expect(family.item(for: "DAY_STRAIN")?.latest == 12.4)
        #expect(family.item(for: "CARDIO_RECOVERY") == nil)

        // The other order, from an empty row: the family first, then the
        // strip, still one read.
        await swr.invalidate([.measurementAvailability])
        requests = 0
        _ = try await recovery.fetch()
        _ = try await measurements.availableKinds()
        #expect(requests == 1)
    }

    /// The row round-trips the server's `recoveryEmpty` exactly, `null`
    /// included: a cached `null` must not come back as an older server's
    /// missing field (the general note).
    @Test("a cached slice keeps recoveryEmpty as the server sent it")
    func cachedSliceKeepsRecoveryEmpty() throws {
        for reason in [Reason.null, .value("oura_permission"), .absent] {
            let wire = try JSONDecoder.hlDefault.decode(
                Envelope.self,
                from: Self.body([Entry(type: "DAY_STRAIN", latest: 9, avg30: 10)], reason: reason)
            ).data
            let cached = try JSONDecoder.hlDefault.decode(
                MeasurementAvailabilityDTO.self,
                from: JSONEncoder().encode(wire)
            )
            #expect(cached.recoveryEmpty == wire.recoveryEmpty, "\(reason)")
            #expect(cached.summaries["DAY_STRAIN"]?.latest == 9)
        }
    }

    private struct Envelope: Decodable {
        let data: MeasurementAvailabilityDTO
    }

    private final class Online: ReachabilityProviding, @unchecked Sendable {
        var isOnlineStream: AsyncStream<Bool> {
            get async {
                AsyncStream { continuation in
                    continuation.yield(true)
                    continuation.finish()
                }
            }
        }

        func isCurrentlyOnline() async -> Bool {
            true
        }
    }
}

/// **The store: family, HRV measure, honest failure.**
@MainActor
@Suite("RecoveryInsightsStore — the family and the HRV measure (1.4 B3)", .serialized, .mockURLSession)
struct RecoveryInsightsStoreTests {
    private func makeAPI() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.4.0",
            buildNumber: "1"
        )
        return APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
    }

    private func serve(_ data: Data, status: Int = 200) {
        MockURLProtocol.install { req in
            (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, data)
        }
    }

    @Test("the HRV page shows RMSSD whenever there is any; every other page shows itself")
    func hrvDisplayKind() async {
        let store = RecoveryInsightsStore(repo: RecoveryInsightsRepository(api: makeAPI()))
        // Not loaded yet: SDNN, as the page always stood.
        #expect(store.displayKind(for: .hrv) == .hrv)
        serve(RecoveryInsightsRepositoryTests.body(RecoveryInsightsRepositoryTests.alex))
        await store.load()
        #expect(store.displayKind(for: .hrv) == .hrvRMSSD)
        #expect(store.displayKind(for: .pulse) == .pulse)
        #expect(store.displayKind(for: .restingHeartRate) == .restingHeartRate)
    }

    @Test("a failed first load is a failure, not an empty page; a refresh recovers")
    func failureIsNotEmpty() async {
        let store = RecoveryInsightsStore(repo: RecoveryInsightsRepository(api: makeAPI()))
        serve(Data("{\"data\":null,\"error\":\"boom\"}".utf8), status: 500)
        await store.load()
        #expect(store.hasSettledOnce)
        #expect(store.loadFailed)
        #expect(store.family == nil)

        serve(RecoveryInsightsRepositoryTests.body(RecoveryInsightsRepositoryTests.alex))
        await store.refresh()
        #expect(!store.loadFailed)
        #expect(store.hasContent)
    }

    @Test("a failed refresh keeps the page that is on screen")
    func refreshFailureKeepsFamily() async {
        let store = RecoveryInsightsStore(repo: RecoveryInsightsRepository(api: makeAPI()))
        serve(RecoveryInsightsRepositoryTests.body(RecoveryInsightsRepositoryTests.alex))
        await store.load()
        serve(Data("{\"data\":null,\"error\":\"boom\"}".utf8), status: 500)
        await store.refresh()
        #expect(store.hasContent)
        #expect(!store.loadFailed)
    }

    private struct Online: ReachabilityProviding {
        var isOnlineStream: AsyncStream<Bool> {
            get async { AsyncStream { $0.finish() } }
        }

        func isCurrentlyOnline() async -> Bool {
            true
        }
    }

    /// The family of the account before must not come back after the sign-out:
    /// the next account loads only while there is none (`family == nil`).
    ///
    /// The summaries are a shared read (``SharedReadFlights``), which belongs
    /// to no caller. `endsSharedReads: false` leaves it running, so its answer
    /// does arrive, long after the clear.
    @Test("an answer 1.5 s late never reaches the store the sign-out cleared", arguments: [true, false])
    func lateAnswerAfterSignOut(endsSharedReads: Bool) async throws {
        let body = RecoveryInsightsRepositoryTests.body(RecoveryInsightsRepositoryTests.alex)
        let asked = OSAllocatedUnfairLock(initialState: 0)
        MockURLProtocol.install { req in
            let turn = asked.withLock { $0 += 1
                return $0
            }
            if turn == 1 { Thread.sleep(forTimeInterval: 1.5) }
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
        let api = makeAPI()
        let swr = try SWRCoordinator(cache: SWRCache(modelContainer: SWRCache.makeInMemory()), reachability: Online())
        let store = RecoveryInsightsStore(repo: RecoveryInsightsRepository(api: api, swr: swr))
        let loads = OutlivingLoads()
        let load = loads.start { await store.load() }
        while asked.withLock({ $0 }) == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }

        // The order of `AppContainer.endReadsAndPurgeCaches()`, then the clear.
        loads.cancelAll()
        if endsSharedReads { await api.cancelSharedReads() }
        await swr.invalidateAll()
        await loads.settle(within: endsSharedReads ? .seconds(1) : .milliseconds(50))
        if endsSharedReads { #expect(loads.isIdle, "the shared read held the sign-out up") }
        store.clearOnLogout()

        await load.value
        #expect(store.family == nil, "the family of the account before is back")
        #expect(!store.hasSettledOnce && !store.loadFailed)

        // The next account finds nothing and loads its own.
        await store.load()
        if endsSharedReads { #expect(asked.withLock { $0 } == 2, "the old answer served the next account") }
        #expect(store.hasContent)
    }

    @Test("logout clears the family")
    func clearOnLogout() async {
        let store = RecoveryInsightsStore(repo: RecoveryInsightsRepository(api: makeAPI()))
        serve(RecoveryInsightsRepositoryTests.body(RecoveryInsightsRepositoryTests.alex))
        await store.load()
        store.clearOnLogout()
        #expect(store.family == nil)
        #expect(!store.hasSettledOnce)
    }
}

// swiftlint:enable force_unwrapping
