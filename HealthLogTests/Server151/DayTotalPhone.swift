#if canImport(HealthKit)
    import Foundation
    @testable import HealthLog
    import Synchronization
    import Testing

    /// The two routes a day total goes to.
    enum DayTotalRoute: String, CaseIterable, CustomTestStringConvertible {
        case nutrients
        case steps

        var testDescription: String {
            rawValue
        }

        var path: String {
            self == .nutrients ? "/api/nutrients/batch" : "/api/measurements/batch"
        }

        static let everyKey = [
            "nutrients.replaces", "nutrients.computed-at", "measurements.stats-replaces", "measurement.stats-computed-at"
        ]
    }

    /// The server's side of the rule (`day-total-replaces.ts`): one stored total
    /// per account and day.
    final class DayTotalServer: APIClientProtocol, Sendable {
        struct Stored: Equatable {
            var total: Double
            var computedAt: String?
        }

        struct State {
            var stored: [String: Stored] = [:]
            var sent: [[String: Any]] = []
            var losesAnswer = false
            /// 1.50: takes whatever comes last.
            var knowsReplaces = true
            /// Runs while a request is on its way.
            var onTheWay: (@Sendable () -> Void)?
        }

        private let state = Mutex(State())

        func set(_ change: @Sendable (inout State) -> Void) {
            state.withLock { change(&$0) }
        }

        func total(_ day: String, account: String = "account-a") -> Double? {
            state.withLock { $0.stored[account + "|" + day]?.total }
        }

        /// The entries received for `day`, as `replaces`: a number, `null` or
        /// `absent`, behind the amount.
        func received(_ day: String) -> [String] {
            state.withLock { state in
                state.sent.filter { Self.day(of: $0) == day }.map { entry in
                    let claim = switch entry["replaces"] {
                    case nil: "absent"
                    case is NSNull: "null"
                    case let claims as [Double]: "\(claims)"
                    case let claim?: "\(claim)"
                    }
                    return "\(entry["amount"] ?? entry["value"] ?? "?") replaces \(claim)"
                }
            }
        }

        func computedAt(_ day: String) -> [String?] {
            state.withLock { $0.sent.filter { Self.day(of: $0) == day }.map { $0["computedAt"] as? String } }
        }

        private static func day(of entry: [String: Any]) -> String {
            entry["day"] as? String ?? (entry["externalId"] as? String).map { String($0.suffix(10)) } ?? ""
        }

        static func verdict(_ total: Double, computedAt: String?, claim: Any?, stored: Stored) -> String? {
            if let computedAt, let kept = stored.computedAt, kept > computedAt { return "stale" }
            guard total < stored.total, let claim else { return nil }
            return (claim as? [Double] ?? [claim as? Double ?? -1]).contains(stored.total) ? nil : "lower_than_stored"
        }

        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            let body = try #require(request.body)
            let account = (request.extraHeaders["Authorization"] ?? "").replacingOccurrences(of: "Bearer ", with: "")
            state.withLock { $0.onTheWay }?()
            let answer = try state.withLock { try Self.answer(body, account: account, state: &$0) }
            if state.withLock({ $0.losesAnswer }) { throw HLError.offline }
            return try JSONDecoder.hlDefault.decode(T.self, from: answer)
        }

        private static func answer(_ body: Data, account: String, state: inout State) throws -> Data {
            let object = try JSONSerialization.jsonObject(with: body) as? [String: Any]
            let entries = object?["entries"] as? [[String: Any]] ?? []
            var results: [[String: Any]] = []
            var skipped: [[String: Any]] = []
            for (index, entry) in entries.enumerated() {
                state.sent.append(entry)
                let key = account + "|" + day(of: entry)
                let total = entry["amount"] as? Double ?? entry["value"] as? Double ?? -1
                let computedAt = entry["computedAt"] as? String
                let old = state.stored[key]
                let refusal = old.flatMap {
                    verdict(total, computedAt: computedAt, claim: state.knowsReplaces ? entry["replaces"] : nil, stored: $0)
                }
                if let refusal {
                    results.append(["index": index, "status": "skipped", "reason": refusal])
                    skipped.append(["index": index, "reason": refusal])
                } else {
                    state.stored[key] = Stored(total: total, computedAt: computedAt)
                    results.append(["index": index, "status": old == nil ? "inserted" : "updated"])
                }
            }
            return try JSONSerialization.data(withJSONObject: [
                "processed": entries.count, "inserted": 0, "updated": 0, "duplicates": 0, "skipped": skipped, "entries": results
            ] as [String: Any])
        }

        func sendVoid(_: APIRequest<EmptyPayload>) async throws {}
        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.unknown("test stub: download not implemented")
        }
    }

    /// One phone with its own Apple Health, sending to a ``DayTotalServer``.
    final class DayTotalPhone: Sendable {
        /// 2026-12-24 12:00 UTC.
        static let noon = Date(timeIntervalSince1970: 1_798_113_600)
        static let today = "2026-12-24"
        static let yesterday = "2026-12-23"

        private final class Health: NutrientDailyRowsProviding, HealthKitDailyStatsReading, Sendable {
            let totals = Mutex<[String: Double]>([:])
            /// Runs while Apple Health is being read.
            let whileReading = Mutex<(@Sendable () -> Void)?>(nil)

            static var utc: Calendar {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = .gmt
                return calendar
            }

            private func rows(_ identifier: String, unit: String) -> [HealthKitDailyStatRow] {
                whileReading.withLock { $0 }?()
                return totals.withLock { $0 }.sorted { $0.key < $1.key }.compactMap { day, total in
                    HealthKitStatisticsSyncCoordinator.dayStart(of: day, calendar: Self.utc).map {
                        HealthKitDailyStatRow(
                            hkIdentifier: identifier, dayStart: $0, dayKey: day, value: total, unit: unit, timeZoneIdentifier: "GMT"
                        )
                    }
                }
            }

            func dayCalendar() async -> Calendar {
                Self.utc
            }

            func dailyRows(
                forNutrientIdentifier identifier: String, wireUnit: String, from _: Date, to _: Date
            ) async throws -> [HealthKitDailyStatRow] {
                identifier == "HKQuantityTypeIdentifierDietaryWater" ? rows(identifier, unit: wireUnit) : []
            }

            func dailyRowsForAllDefaults(from _: Date, to _: Date) async -> HealthKitDailyStatsRead {
                HealthKitDailyStatsRead(rows: rows("HKQuantityTypeIdentifierStepCount", unit: "steps"), failedTypes: 0)
            }

            func dailyRows(for _: HealthKitCumulativeTypeConfig, from _: Date, to _: Date) async throws -> [HealthKitDailyStatRow] {
                []
            }
        }

        let server: DayTotalServer
        let ledger: DayTotalLedger
        nonisolated(unsafe) let defaults: UserDefaults
        let cache: HealthKitDailyStatsCache
        private let health = Health()
        private let nutrients: NutrientDailySyncCoordinator?
        private let steps: HealthKitStatisticsSyncCoordinator?
        /// Retained: the lease holds the registry weakly.
        private let registry = AuthenticatedSessionLeaseRegistry()
        private let account: String

        init(
            _ route: DayTotalRoute,
            server: DayTotalServer,
            account: String = "account-a",
            ledger: DayTotalLedger = .onDevice(),
            keys: [String] = DayTotalRoute.everyKey,
            cache: HealthKitDailyStatsCache? = nil,
            defaults: UserDefaults? = nil
        ) throws {
            self.server = server
            self.ledger = ledger
            self.account = account
            let name = "day-total-phone-\(UUID().uuidString)"
            let store = try defaults ?? #require(UserDefaults(suiteName: name))
            store.set(keys, forKey: KnownServerVersion.capabilitiesDefaultsKey)
            self.defaults = store
            self.cache = try cache ?? HealthKitDailyStatsCache(modelContainer: HealthKitDailyStatsCache.makeInMemory())
            nonisolated(unsafe) let shared = store
            let clock = ClockBox()
            clockBox = clock
            guard route == .steps else {
                let keychain = InMemoryKeychain()
                try keychain.setString("bearer", forKey: KeychainKey.authToken)
                try keychain.setString(account, forKey: KeychainKey.userID)
                nutrients = NutrientDailySyncCoordinator(
                    statisticsService: health, api: AccountAPI(server: server, account: account), keychain: keychain,
                    isModuleEnabled: { true }, clock: { clock.now }, defaultsProvider: { shared }, dayTotals: ledger
                )
                steps = nil
                return
            }
            nutrients = nil
            registry.activate(ownerID: account)
            let lease = try HealthSyncAuthenticatedLease.admit(
                from: registry, ownerID: account, source: .dailyStatistics, bearerProvider: { account }
            )
            steps = HealthKitStatisticsSyncCoordinator(
                statisticsService: health,
                cache: self.cache,
                uploader: MeasurementBatchUploader(
                    api: server,
                    throttle: BatchSyncThrottle(maxPerWindow: 600, window: 60, jitter: 0 ... 0),
                    authenticationSnapshot: { .init(ownerUserID: account, bearerToken: account) }
                ),
                calendar: Health.utc,
                clock: { clock.now },
                admission: { lease },
                defaultsProvider: { shared },
                dayTotals: ledger
            )
        }

        final class ClockBox: Sendable {
            private let value = Mutex(DayTotalPhone.noon)
            var now: Date {
                get { value.withLock { $0 } }
                set { value.withLock { $0 = newValue } }
            }
        }

        let clockBox: ClockBox

        /// Sets the keys the server lists now.
        func serverLists(_ keys: [String]) {
            defaults.set(keys, forKey: KnownServerVersion.capabilitiesDefaultsKey)
        }

        func whileReading(_ work: @escaping @Sendable () -> Void) {
            health.whileReading.withLock { $0 = work }
        }

        /// Apple Health now shows exactly these totals, and a sweep runs a
        /// minute after the one before.
        func sweep(_ totals: [String: Double]) async {
            clockBox.now.addTimeInterval(60)
            health.totals.withLock { $0 = totals }
            _ = await nutrients?.sync()
            _ = await steps?.sync(lookbackDays: 7)
        }
    }

    /// The nutrient route carries no bearer in the request it hands over.
    private struct AccountAPI: APIClientProtocol {
        let server: DayTotalServer
        let account: String

        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            try await server.send(APIRequest(
                method: request.method, path: request.path, body: request.body, extraHeaders: ["Authorization": "Bearer \(account)"]
            ))
        }

        func sendVoid(_: APIRequest<EmptyPayload>) async throws {}
        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.unknown("test stub: download not implemented")
        }
    }
#endif
