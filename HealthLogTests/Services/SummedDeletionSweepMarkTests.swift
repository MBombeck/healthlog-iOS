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

        private static func sent(_ daysBack: [Int], type: String = HKQuantityTypeIdentifier.stepCount.rawValue) -> DayTotalLedger {
            let ledger = DayTotalLedger.onDevice()
            ledger.remember(daysBack.map { offset in
                let day = utc.date(byAdding: .day, value: -offset, to: now) ?? now
                return .init(series: type, day: HealthKitStatisticsService.dayKey(for: day, calendar: utc), amount: 9, unit: "count")
            }, family: .measurements, ownerID: owner, now: now)
            return ledger
        }

        @Test("only days this phone sent are summed again: none, a few, never beyond the span", arguments: [
            ([Int](), nil), ([2, 5], 5), ([2, 40], 2)
        ] as [([Int], Int?)])
        func onlyOwnDays(sentDaysBack: [Int], reach: Int?) throws {
            let defaults = try Self.scratch()
            HealthSampleDeletionForwarder.markSweepDays(
                forDeletionsOf: HKQuantityTypeIdentifier.stepCount.rawValue,
                count: 1,
                ownerID: Self.owner,
                now: Self.now,
                defaults: defaults,
                calendar: Self.utc,
                sentHere: Self.sent(sentDaysBack),
                isSettledPhone: false
            )
            let from = HealthKitStatsDirtyDays.read(ownerID: Self.owner, defaults: defaults)?.from
            #expect(from == reach.map { Self.utc.startOfDay(for: Self.now.addingTimeInterval(-Double($0) * 86400)) })
        }

        @Test("another type's days say nothing")
        func otherType() throws {
            let defaults = try Self.scratch()
            HealthSampleDeletionForwarder.markSweepDays(
                forDeletionsOf: HKQuantityTypeIdentifier.stepCount.rawValue,
                count: 1,
                ownerID: Self.owner,
                now: Self.now,
                defaults: defaults,
                calendar: Self.utc,
                sentHere: Self.sent([20], type: HKQuantityTypeIdentifier.flightsClimbed.rawValue),
                isSettledPhone: false
            )
            #expect(HealthKitStatsDirtyDays.read(ownerID: Self.owner, defaults: defaults) == nil)
        }

        @Test("a deleted step sample takes the next day-total sweep back to the first day sent, up to 30 days")
        func stepDeletionReachesTheCatchUpSpan() throws {
            let defaults = try Self.scratch()
            let kick = HealthSampleDeletionForwarder.markSweepDays(
                forDeletionsOf: HKQuantityTypeIdentifier.stepCount.rawValue,
                count: 1,
                ownerID: Self.owner,
                now: Self.now,
                defaults: defaults,
                calendar: Self.utc,
                sentHere: Self.sent([30, 14, 1]),
                isSettledPhone: false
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

        @Test("a deleted pulse sample marks the settled bucket days of the span dirty that this phone sent")
        func pulseDeletionDirtiesSettledDays() throws {
            let defaults = try Self.scratch()
            let today = HRBucketSyncLedger.day(of: Self.now)
            HRBucketSyncLedgerStore.update(userId: Self.owner, defaults: defaults, now: Self.now) { ledger in
                ledger.settledDays = [today - 3, today - 10, today - 20, today - 60]
            }
            let sentHere = DayTotalLedger.onDevice()
            for day in [today - 3, today - 20, today - 40] {
                sentHere.notePulse([HRBucketSyncLedger.start(ofDay: day)], day: day, ownerID: Self.owner, now: Self.now)
            }

            let kick = HealthSampleDeletionForwarder.markSweepDays(
                forDeletionsOf: HKQuantityTypeIdentifier.heartRate.rawValue,
                count: 2,
                ownerID: Self.owner,
                now: Self.now,
                defaults: defaults,
                sentHere: sentHere,
                isSettledPhone: false
            )

            #expect(kick == .pulseBuckets)
            let ledger = HRBucketSyncLedgerStore.load(userId: Self.owner, defaults: defaults)
            #expect(ledger.dirtyDays == [today - 3, today - 20])
            #expect(ledger.deletionDays == [today - 3, today - 20])
        }

        /// Right after an update the ledger knows no day; 1.7.3 read 30 again.
        @Test("a phone long in use sums the whole span again, whatever the ledger knows")
        func settledPhone() throws {
            let defaults = try Self.scratch()
            let today = HRBucketSyncLedger.day(of: Self.now)
            HRBucketSyncLedgerStore.update(userId: Self.owner, defaults: defaults, now: Self.now) {
                $0.settledDays = [today - 3, today - 20, today - 60]
            }
            for type in [HKQuantityTypeIdentifier.stepCount, .heartRate] {
                HealthSampleDeletionForwarder.markSweepDays(
                    forDeletionsOf: type.rawValue, count: 1, ownerID: Self.owner, now: Self.now, defaults: defaults,
                    calendar: Self.utc, sentHere: .onDevice(), isSettledPhone: true
                )
            }
            let from = HealthKitStatsDirtyDays.read(ownerID: Self.owner, defaults: defaults)?.from
            #expect(from == Self.now.addingTimeInterval(-30 * 86400))
            let ledger = HRBucketSyncLedgerStore.load(userId: Self.owner, defaults: defaults)
            #expect(ledger.dirtyDays == [today - 3, today - 20])
            #expect(ledger.deletionDays.isEmpty, "a window is taken back only when this phone sent it")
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
