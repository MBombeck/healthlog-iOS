#if canImport(HealthKit)
    import Foundation
    import HealthKit
    @testable import HealthLog
    import Testing

    /// Bughunt #5 (12/2026): a deleted summed or pulse sample has no server row
    /// of its own, and its deleted object carries no date. The deletion marks
    /// the catch-up span so the next sweep sums those days again.
    @Suite("Summed and pulse deletions mark the sweep (bughunt #5)", .serialized)
    struct SummedDeletionSweepMarkTests {
        static let owner = "account-a"
        static let now = Date(timeIntervalSince1970: 1_790_000_000)

        private static func scratch() throws -> UserDefaults {
            try #require(UserDefaults(suiteName: "test.summed.deletion.\(UUID().uuidString)"))
        }

        private static var utc: Calendar {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
            return calendar
        }

        @Test("a deleted step sample takes the next day-total sweep 30 days back")
        func stepDeletionReachesTheCatchUpSpan() throws {
            let defaults = try Self.scratch()
            let kick = HealthSampleDeletionForwarder.markSweepDays(
                forDeletionsOf: HKQuantityTypeIdentifier.stepCount.rawValue,
                count: 1,
                ownerID: Self.owner,
                now: Self.now,
                defaults: defaults,
                calendar: Self.utc
            )

            #expect(kick == .dayTotals)
            let mark = try #require(HealthKitStatsDirtyDays.read(ownerID: Self.owner, defaults: defaults))
            let windowStart = HealthKitStatisticsSyncCoordinator.sweepWindowStart(
                now: Self.now,
                lookbackDays: 7,
                lastCompletedSweepEnd: Self.now.addingTimeInterval(-3600),
                calendar: Self.utc
            )
            let from = HealthKitStatisticsSyncCoordinator.sweepFrom(windowStart, dirty: mark, calendar: Self.utc)
            let expected = Self.utc.startOfDay(for: Self.now.addingTimeInterval(-30 * 86400))
            #expect(from == expected, "a sample deleted two weeks after its day is summed again")
        }

        @Test("a deleted pulse sample marks the settled bucket days of the span dirty")
        func pulseDeletionDirtiesSettledDays() throws {
            let defaults = try Self.scratch()
            let today = HRBucketSyncLedger.day(of: Self.now)
            HRBucketSyncLedgerStore.update(userId: Self.owner, defaults: defaults, now: Self.now) { ledger in
                ledger.settledDays = [today - 3, today - 20, today - 60]
            }

            let kick = HealthSampleDeletionForwarder.markSweepDays(
                forDeletionsOf: HKQuantityTypeIdentifier.heartRate.rawValue,
                count: 2,
                ownerID: Self.owner,
                now: Self.now,
                defaults: defaults
            )

            #expect(kick == .pulseBuckets)
            let ledger = HRBucketSyncLedgerStore.load(userId: Self.owner, defaults: defaults)
            #expect(ledger.dirtyDays == [today - 3, today - 20])
        }

        @Test("a raw-kept type and an empty page mark nothing")
        func otherDeletionsMarkNothing() throws {
            let defaults = try Self.scratch()

            #expect(HealthSampleDeletionForwarder.markSweepDays(
                forDeletionsOf: HKQuantityTypeIdentifier.bodyMass.rawValue,
                count: 1,
                ownerID: Self.owner,
                now: Self.now,
                defaults: defaults
            ) == nil)
            #expect(HealthSampleDeletionForwarder.markSweepDays(
                forDeletionsOf: HKQuantityTypeIdentifier.stepCount.rawValue,
                count: 0,
                ownerID: Self.owner,
                now: Self.now,
                defaults: defaults
            ) == nil)
            #expect(HealthKitStatsDirtyDays.read(ownerID: Self.owner, defaults: defaults) == nil)
        }
    }
#endif
