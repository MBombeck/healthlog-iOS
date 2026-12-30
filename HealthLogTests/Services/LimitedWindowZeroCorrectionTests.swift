import Foundation
@testable import HealthLog
import Synchronization
import Testing

#if canImport(HealthKit)

    /// H2 (BUGHUNT-1-SYNC) — the zero correction of a day total must stay
    /// inside what the read could see. With a limited Apple Health window the
    /// read starts later than the sweep's `from`; a posted day before that
    /// start is unknown, not empty, and must keep its total on the server.
    @Suite("Zero correction stays inside the readable window (H2)", .serialized)
    struct LimitedWindowZeroCorrectionTests {
        typealias Durability = HealthKitStatsDurabilityTests

        /// A read whose window starts at `floor`.
        final class WindowedReader: HealthKitDailyStatsReading, Sendable {
            let rows: [HealthKitDailyStatRow]
            let floor: Date?

            init(rows: [HealthKitDailyStatRow], floor: Date?) {
                self.rows = rows
                self.floor = floor
            }

            func dailyRowsForAllDefaults(from _: Date, to _: Date) async -> HealthKitDailyStatsRead {
                HealthKitDailyStatsRead(
                    rows: rows,
                    failedTypes: 0,
                    unreadableBefore: floor.map { [Durability.steps: $0] } ?? [:]
                )
            }

            func dailyRows(for _: HealthKitCumulativeTypeConfig, from _: Date, to _: Date) async throws -> [HealthKitDailyStatRow] {
                []
            }
        }

        private static func sweep(reader: WindowedReader, posted: [Int]) async throws -> [String] {
            let owner = Durability.owner
            let defaults = try #require(UserDefaults(suiteName: "test.hk.stats.window.\(UUID().uuidString)"))
            let registry = AuthenticatedSessionLeaseRegistry()
            registry.activate(ownerID: owner)
            let lease = try HealthSyncAuthenticatedLease.admit(
                from: registry, ownerID: owner, source: .dailyStatistics, bearerProvider: { "bearer-w" }
            )
            let api = StatsRecordingAPI()
            let cache = try HealthKitDailyStatsCache(modelContainer: HealthKitDailyStatsCache.makeInMemory())
            for offset in posted {
                try await cache.write(
                    ownerUserID: owner, hkIdentifier: Durability.steps, dayKey: Durability.dayKey(offset), lastPostedValue: 4200
                )
            }
            let uploader = MeasurementBatchUploader(
                api: api,
                throttle: BatchSyncThrottle(maxPerWindow: 600, window: 60.0, jitter: 0 ... 0),
                authenticationSnapshot: {
                    MeasurementUploadAuthenticationSnapshot(ownerUserID: owner, bearerToken: "bearer-w")
                }
            )
            nonisolated(unsafe) let unsafeDefaults = defaults
            let retry = try OutboxQueue(inMemory: true, currentOwnerProvider: { owner })
            let coordinator = HealthKitStatisticsSyncCoordinator(
                statisticsService: reader,
                cache: cache,
                uploader: uploader,
                calendar: Durability.utc,
                clock: { Durability.now },
                admission: { lease },
                retry: retry,
                defaultsProvider: { unsafeDefaults }
            )
            _ = await coordinator.sync(lookbackDays: 7)
            withExtendedLifetime(registry) {}
            return api.posts.flatMap(\.externalIds)
        }

        private static func id(_ offset: Int) -> String {
            "stats:\(Durability.steps):\(Durability.dayKey(offset))"
        }

        @Test("a posted day before the window start keeps its total; a readable empty day goes out as 0")
        func dayBeforeTheWindowIsNotZeroed() async throws {
            // Window from D-3, rows on D-2 and D-1; D-5 and D-3 were posted before.
            let reader = WindowedReader(
                rows: [Durability.row(2, value: 300), Durability.row(1, value: 400)],
                floor: Durability.day(3)
            )
            let posted = try await Self.sweep(reader: reader, posted: [5, 3])

            #expect(!posted.contains(Self.id(5)), "D-5 lies before the readable window: unknown, not empty")
            #expect(posted.contains(Self.id(3)), "D-3 is readable and empty now: corrected to 0")
        }

        @Test("an unknown window corrects nothing")
        func unknownWindowCorrectsNothing() async throws {
            let reader = WindowedReader(rows: [Durability.row(1, value: 400)], floor: .distantFuture)
            let posted = try await Self.sweep(reader: reader, posted: [3])

            #expect(!posted.contains(Self.id(3)))
        }

        @Test("update path: a read without a window entry (full access) still corrects, as before")
        func fullAccessStillCorrects() async throws {
            let reader = WindowedReader(rows: [Durability.row(1, value: 400)], floor: nil)
            let posted = try await Self.sweep(reader: reader, posted: [3])

            #expect(posted.contains(Self.id(3)))
        }

        @Test("nutrients: a remembered day before the window start keeps its total, an unknown window sends no 0")
        func nutrientLedgerHonoursTheWindow() throws {
            let defaults = try #require(UserDefaults(suiteName: "nutrient-window-\(UUID().uuidString)"))
            let ledger = NutrientDayTotals(defaults: defaults, ledger: .onDevice(), ownerID: "p")
            ledger.rememberStored(
                [
                    NutrientIntakeEntryDTO(day: "2026-11-15", nutrient: .protein, unit: "g", amount: 50),
                    NutrientIntakeEntryDTO(day: "2026-11-18", nutrient: .protein, unit: "g", amount: 60),
                    NutrientIntakeEntryDTO(day: "2026-11-15", nutrient: .water, unit: "ml", amount: 500)
                ],
                now: Date(timeIntervalSince1970: 1_795_000_000)
            )
            let read = [
                NutrientIntakeEntryDTO(day: "2026-11-19", nutrient: .protein, unit: "g", amount: 30),
                NutrientIntakeEntryDTO(day: "2026-11-19", nutrient: .water, unit: "ml", amount: 900)
            ]

            let corrected = ledger.withZeroCorrections(
                read,
                fromDay: "2026-11-12",
                toDay: "2026-11-19",
                readFromDay: ["protein": "2026-11-17", "water": nil]
            )

            #expect(!corrected.contains(NutrientIntakeEntryDTO(day: "2026-11-15", nutrient: .protein, unit: "g", amount: 0)))
            #expect(corrected.contains(NutrientIntakeEntryDTO(day: "2026-11-18", nutrient: .protein, unit: "g", amount: 0)))
            #expect(!corrected.contains { $0.nutrient == .water && $0.amount == 0 }, "unknown window: no 0")
        }
    }

#endif
