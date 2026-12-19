// Diese Suite testet App-Target-Symbole (`HKReadinessStore`), die in der
// SPM-Library nicht enthalten sind.
#if !SWIFT_PACKAGE && canImport(HealthKit)

    import Foundation
    import HealthKit
    @testable import HealthLog
    import Synchronization
    import Testing

    /// **The status read runs on neither the main thread nor the cooperative
    /// pool.**
    ///
    /// `HKHealthStore.authorizationStatus(for:)` is synchronous XPC to
    /// `healthd`. While `healthd` is still starting (a freshly booted device,
    /// a busy simulator) that call waits for minutes. The readiness refresh
    /// is a leg of every foreground pass and runs on the main actor; reading
    /// the statuses there froze the whole UI for as long as `healthd` took
    /// (release candidate 1.7.1, AuthJourneyUITest: "main thread busy for
    /// 30.0s", spindump in `HealthKitService.authorizationStatuses(for:)`).
    /// On the cooperative pool the same reads took its threads, and the
    /// sign-out stalled behind them. They run on ``HealthKitBlockingRead``.
    @MainActor
    @Suite("HealthKit status reads run on the blocking-read queue")
    struct HKReadinessStatusReadOffMainTests {
        private static func makeStore(service: some HealthKitServiceProtocol) throws -> HKReadinessStore {
            let keychain = InMemoryKeychain()
            try keychain.setString("user-off-main", forKey: KeychainKey.userID)
            return try HKReadinessStore(
                healthKit: service,
                backgroundSync: StubBackgroundSyncCoordinator(),
                keychain: keychain,
                defaults: #require(UserDefaults(suiteName: "off-main.\(UUID().uuidString)"))
            )
        }

        @Test("refresh reads the write statuses on the blocking-read queue")
        func refreshReadsOnBlockingQueue() async throws {
            let service = ThreadRecordingStatusService()
            let store = try Self.makeStore(service: service)
            await store.refresh()
            #expect(service.reads == [HealthKitBlockingRead.queueLabel])
            #expect(store.writeAuthorizationStatuses.isEmpty == false)
        }

        @Test("the re-authorization snapshot reads on the blocking-read queue too")
        func requestAuthorizationReadsOnBlockingQueue() async throws {
            let service = ThreadRecordingStatusService()
            let store = try Self.makeStore(service: service)
            await store.requestAuthorization()
            #expect(service.reads.isEmpty == false)
            #expect(service.reads.allSatisfy { $0 == HealthKitBlockingRead.queueLabel })
        }

        /// The failure itself: reads stuck in `healthd` must not starve the
        /// cooperative pool. Far more stuck reads than the pool has threads,
        /// and an unrelated task still runs.
        @Test("stuck blocking reads leave the cooperative pool free", .timeLimit(.minutes(1)))
        func stuckReadsDoNotStarveThePool() async {
            let release = DispatchSemaphore(value: 0)
            let stuck = 16
            let reads = Task.detached {
                await withTaskGroup(of: Int.self) { group in
                    for index in 0 ..< stuck {
                        group.addTask {
                            await HealthKitBlockingRead.run {
                                release.wait()
                                return index
                            }
                        }
                    }
                    return await group.reduce(0) { $0 + $1 }
                }
            }
            // Let the reads reach the queue and block there.
            try? await Task.sleep(for: .milliseconds(200))
            let unrelated = await Task.detached { 42 }.value
            #expect(unrelated == 42)
            for _ in 0 ..< stuck {
                release.signal()
            }
            #expect(await reads.value == (0 ..< stuck).reduce(0, +))
        }
    }

    /// Records, for every batched status read, the label of the queue it ran
    /// on. Everything else is inert.
    final class ThreadRecordingStatusService: HealthKitServiceProtocol, Sendable {
        private let recorded = Mutex<[String]>([])

        var reads: [String] {
            recorded.withLock { $0 }
        }

        func authorizationStatuses(for types: Set<HKSampleType>) -> [String: HKReadinessStore.AuthStatus] {
            let label = String(cString: __dispatch_queue_get_label(nil))
            recorded.withLock { $0.append(label) }
            return Dictionary(uniqueKeysWithValues: types.map { ($0.identifier, .sharingAuthorized) })
        }

        func isAvailable() -> Bool {
            true
        }

        func authorizationStatus(for _: HKObjectType) -> HKAuthorizationStatus {
            .notDetermined
        }

        func requestAuthorization(read _: Set<HKObjectType>, write _: Set<HKSampleType>) async throws {}
        func resetAuthDisabledTypes() async {}

        func defaultReadTypes() -> Set<HKObjectType> {
            [HKQuantityType(.bodyMass)]
        }

        func defaultWriteTypes() -> Set<HKSampleType> {
            [HKQuantityType(.bodyMass)]
        }

        func writeMeasurement(_: HealthLog.Measurement) async throws {}
        func writeMoodEntry(_: MoodEntry) async throws {}
        func startBackgroundDeliveries() async throws {}
        func write(_: HealthLog.Measurement) async throws {}
        func writeMood(_: MoodEntry) async throws {}
        func deleteMood(id _: String) async throws {}
        func requestMoodAuthorization() async throws {}
        func startMoodImport(repo _: MoodRepository, userID _: String?) async {}
        func stopMoodImport() async {}
        func resetMoodImport() async {}
        func activateBackgroundDeliveries() async throws {}
        func runBackgroundSyncPass() async {}
        func attachUploader(_: MeasurementBatchUploader) async {}
        func attachDeletionReconciler(_: MeasurementDeletionReconciler) async {}
        func setInitialBackfillCutoff(_: Date?) async {}
    }

#endif
