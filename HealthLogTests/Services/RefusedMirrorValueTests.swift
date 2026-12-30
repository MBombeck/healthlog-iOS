#if canImport(HealthKit)
    import Foundation
    import HealthKit
    @testable import HealthLog
    import Testing

    /// One value Apple Health refuses held back the history of its kind, on
    /// every launch again.
    @Suite("Mirror: a value Apple Health refuses")
    struct RefusedMirrorValueTests {
        private static let now = Date(timeIntervalSince1970: 1_798_113_600)
        private static let emptyHealth = HealthKitServerMirrorProbe(
            isShareAuthorized: { _ in true },
            existsWithExternalIDs: { _, _ in false },
            ownSamplesNear: { _, _ in [] }
        )

        /// Refuses every save that holds one of `bad`, as HealthKit does.
        private final class Picky: @unchecked Sendable {
            let bad: Set<Double>
            let error: Error
            private(set) var kept: [Double] = []
            private(set) var saves = 0

            init(bad: Set<Double>, error: Error) {
                self.bad = bad
                self.error = error
            }

            func save(_ objects: [HKObject]) throws {
                saves += 1
                let values = objects.compactMap { ($0 as? HKQuantitySample)?.quantity.doubleValue(for: .gramUnit(with: .kilo)) }
                guard bad.isDisjoint(with: values) else { throw error }
                kept += values
            }
        }

        private func weights(_ count: Int) async -> HealthKitServerMirrorPlanner.Plan {
            let rows = (0 ..< count).map { index in
                var row = HealthLog.Measurement(
                    id: "w-\(index)", kind: .weight, recordedAt: Self.now.addingTimeInterval(Double(-index * 60)),
                    value: .scalar(Double(index)), source: .external
                )
                row.appleHealthMirror = true
                return row
            }
            return await HealthKitServerMirrorPlanner.plan(rows, excluding: [], probe: Self.emptyHealth)
        }

        @Test("one value Health refuses is left out, the others are saved", arguments: [Set([0.0]), [7], [199], [3, 4, 150], []])
        func refusedValue(bad: Set<Double>) async {
            let health = Picky(bad: bad, error: HKError(.errorInvalidArgument))
            let outcome = await HealthKitServerMirrorPlanner.commit(weights(200), isExpired: { false }, save: { try health.save($0) })
            #expect(Set(health.kept) == Set((0 ..< 200).map(Double.init)).subtracting(bad))
            #expect(health.kept.count == 200 - bad.count, "nothing twice")
            #expect(outcome.written == 200 - bad.count)
            #expect(outcome.refused == bad.count)
            #expect(!outcome.saveFailed)
            #expect(health.saves <= 1 + bad.count * 16)
        }

        @Test("a Health that refuses everything is not asked for ever")
        func refusesAll() async {
            let health = Picky(bad: Set((0 ..< 1000).map(Double.init)), error: HKError(.errorInvalidArgument))
            let outcome = await HealthKitServerMirrorPlanner.commit(weights(1000), isExpired: { false }, save: { try health.save($0) })
            #expect(health.saves == HealthKitServerMirrorPlanner.maxSaves)
            #expect(outcome.saveFailed && !outcome.failureIsTemporary)
            #expect(outcome.refused + outcome.unexamined == 1000)
        }

        @Test("a locked phone is no verdict on the values", arguments: [HKError.Code.errorDatabaseInaccessible, .errorAuthorizationDenied])
        func lockedPhone(code: HKError.Code) async {
            let health = Picky(bad: [1], error: HKError(code))
            let outcome = await HealthKitServerMirrorPlanner.commit(weights(4), isExpired: { false }, save: { try health.save($0) })
            #expect(health.saves == 1 && health.kept.isEmpty)
            #expect(outcome.saveFailed && outcome.failureIsTemporary && outcome.refused == 0)
            #expect(outcome.unexamined == 4)
        }
    }
#endif
