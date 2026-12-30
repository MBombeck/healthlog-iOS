#if !SWIFT_PACKAGE && canImport(HealthKit)

    import Foundation
    import HealthKit
    @testable import HealthLog
    import Synchronization
    import Testing

    /// **The read lock hangs on a marker; the marker must find its way back.**
    ///
    /// Since the lock (``HealthKitReadPermission``) nothing reads Apple Health
    /// while `hl.healthkit.requestedAt.<user>` is missing. The marker used to
    /// heal only from a granted WRITE type. Review finding: an installation
    /// that answered the sheet while the Keychain held a blank account id
    /// (b266 to b268, marker under `_anonymous`) and allowed reading only had
    /// no way back. After the update its whole HealthKit sync stood still.
    ///
    /// The existing installation is the test case throughout; the fresh one
    /// is the counter-check: without an answer nothing reads.
    @Suite("HealthKit: the sheet marker heals itself (update path)")
    @MainActor
    struct HealthKitReadMarkerHealingTests {
        private nonisolated static let account = "usr_existing"

        /// Apple Health as the store sees it: write statuses and which types
        /// the system calls answered.
        private final class Health: HealthKitServiceProtocol, @unchecked Sendable {
            struct State {
                var write: HKReadinessStore.AuthStatus = .notDetermined
                /// Identifiers the system calls answered; `nil`: it cannot say.
                var answered: Set<String>? = []
                var noted = 0
                var readingWasOpenWhenNoted: [Bool] = []
            }

            static let read: Set<HKObjectType> = [
                HKQuantityType(.heartRate), HKQuantityType(.stepCount), HKQuantityType(.bodyMass),
                // Joined the sheet in a later release.
                HKQuantityType(.appleSleepingWristTemperature)
            ]

            let state = Mutex(State())
            private let defaults: UserDefaults
            private let userID: String?

            init(defaults: UserDefaults, userID: String?) {
                self.defaults = defaults
                self.userID = userID
            }

            func isAvailable() -> Bool {
                true
            }

            func authorizationStatus(for _: HKObjectType) -> HKAuthorizationStatus {
                .notDetermined
            }

            func authorizationStatuses(for types: Set<HKSampleType>) -> [String: HKReadinessStore.AuthStatus] {
                let write = state.withLock { $0.write }
                return Dictionary(uniqueKeysWithValues: types.map { ($0.identifier, write) })
            }

            func authorizationRequestStatus(
                toShare: Set<HKSampleType>,
                read: Set<HKObjectType>
            ) async -> HKAuthorizationRequestStatus {
                guard let answered = state.withLock({ $0.answered }) else { return .unknown }
                let asked = Set(toShare.map(\.identifier)).union(read.map(\.identifier))
                return asked.isSubset(of: answered) ? .unnecessary : .shouldRequest
            }

            /// The facade's part: reading opens and the importers that were
            /// asked for while it was closed start. Whether it was closed is
            /// what decides that they start, so it is recorded.
            func noteReadingAnswered() async {
                let wasOpen = HealthKitReadPermission.isGranted(userID: userID, defaults: defaults)
                state.withLock {
                    $0.noted += 1
                    $0.readingWasOpenWhenNoted.append(wasOpen)
                }
                HealthKitReadPermission.noteAnswered(userID: userID, defaults: defaults)
            }

            func requestAuthorization(read _: Set<HKObjectType>, write _: Set<HKSampleType>) async throws {}
            func resetAuthDisabledTypes() async {}

            func defaultReadTypes() -> Set<HKObjectType> {
                Self.read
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

        private struct Installation {
            let defaults: UserDefaults
            let health: Health
            let store: HKReadinessStore
            let userID: String?

            var reads: Bool {
                HealthKitReadPermission.isGranted(userID: userID, defaults: defaults)
            }

            var noted: Int {
                health.state.withLock { $0.noted }
            }
        }

        /// iPhone B from a backup in which this account had answered on iPhone A.
        @Test("a phone set up from a backup reads once its own Apple Health calls the sheet answered, and not before", arguments: [
            (Optional(false), false), (nil, false), (true, true)
        ])
        func restoredPhone(isAnsweredHere: Bool?, reads: Bool) async throws {
            let restored = try installation { defaults in
                defaults.set(true, forKey: HKReadinessStore.requestedKey(for: Self.account))
                defaults.set(1.0, forKey: HKReadinessStore.lastSyncedKey(for: Self.account))
                HealthKitAnchorDeviceBinding.reconcile(defaults: defaults, keychain: InMemoryKeychain())
                HealthKitAnchorDeviceBinding.reconcile(defaults: defaults, keychain: InMemoryKeychain())
            }
            let all = Set(Health.read.map(\.identifier)).union([HKQuantityType(.bodyMass).identifier])
            restored.health.state.withLock { $0.answered = isAnsweredHere.map { $0 ? all : [] } }
            #expect(!restored.reads)
            #expect(!restored.store.migrateRequestedMarkerFromGrants(), "launch adopts nothing")
            await restored.store.refresh()
            #expect(restored.reads == reads)
            #expect(restored.noted == (reads ? 1 : 0), "the importers start with it")
            #expect(restored.store.shouldShowDashboardBanner == !reads, "otherwise the dashboard offers the sheet")
        }

        @Test("another account on that phone is asked for itself")
        func otherAccountOnARestoredPhone() async throws {
            let restored = try installation { defaults in
                defaults.set(true, forKey: HKReadinessStore.requestedKey(for: "someone-else"))
                HealthKitAnchorDeviceBinding.reconcile(defaults: defaults, keychain: InMemoryKeychain())
                HealthKitAnchorDeviceBinding.reconcile(defaults: defaults, keychain: InMemoryKeychain())
            }
            let all = Set(Health.read.map(\.identifier)).union([HKQuantityType(.bodyMass).identifier])
            restored.health.state.withLock { $0.answered = all }
            await restored.store.refresh()
            #expect(!restored.reads)
        }

        /// An installation as the update finds it: `prepare` plants what the
        /// earlier build left in its defaults.
        private func installation(
            userID: String? = HealthKitReadMarkerHealingTests.account,
            prepare: (UserDefaults) -> Void = { _ in }
        ) throws -> Installation {
            let suite = "hl.tests.markerHealing.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            prepare(defaults)
            let keychain = InMemoryKeychain()
            if let userID { try keychain.setString(userID, forKey: KeychainKey.userID) }
            let health = Health(defaults: defaults, userID: userID)
            let store = HKReadinessStore(
                healthKit: health,
                backgroundSync: StubBackgroundSyncCoordinator(),
                keychain: keychain,
                defaults: defaults
            )
            return Installation(defaults: defaults, health: health, store: store, userID: userID)
        }

        private nonisolated static func plantAnonymousMarker(_ defaults: UserDefaults) {
            defaults.set(true, forKey: HKReadinessStore.requestedKey(for: nil))
        }

        // MARK: - The finding: sheet answered under `_anonymous`, reading only

        @Test("update path: marker under _anonymous, read-only grant: the launch step opens reading for the account")
        func anonymousMarkerHealsAtLaunch() throws {
            let app = try installation(prepare: Self.plantAnonymousMarker)
            // Reading only: no write type is granted, and Apple Health is not asked at launch.
            #expect(!app.reads, "this is the standstill of the finding")

            #expect(app.store.migrateRequestedMarkerFromGrants(), "observers and importers are armed at launch")

            #expect(app.reads)
            #expect(app.store.hasEverRequestedAuthorization)
            #expect(!app.defaults.bool(forKey: HKReadinessStore.requestedKey(for: nil)), "the anonymous marker went to the account")
        }

        @Test("update path: the same installation healed in a running session starts the importers that were held back")
        func anonymousMarkerHealsThroughTheFacade() async throws {
            let app = try installation(prepare: Self.plantAnonymousMarker)
            app.health.state.withLock { $0.answered = nil } // the system cannot say

            await app.store.refresh()

            #expect(app.reads)
            #expect(app.noted == 1, "the heal goes through noteReadingAnswered()")
            #expect(
                app.health.state.withLock { $0.readingWasOpenWhenNoted } == [false],
                "reading was still closed when the facade heard of it, so it starts what was held back"
            )
            #expect(app.store.state != .notRequested)

            await app.store.refresh()
            #expect(app.noted == 1, "healed once, not at every refresh")
        }

        @Test("the account that took the anonymous marker keeps it; the next account on the device is asked for itself")
        func anonymousMarkerIsHandedOverOnce() throws {
            let first = try installation(prepare: Self.plantAnonymousMarker)
            #expect(first.store.migrateRequestedMarkerFromGrants())

            let keychain = InMemoryKeychain()
            try keychain.setString("usr_next", forKey: KeychainKey.userID)
            let next = HKReadinessStore(
                healthKit: first.health,
                backgroundSync: StubBackgroundSyncCoordinator(),
                keychain: keychain,
                defaults: first.defaults
            )
            #expect(!next.migrateRequestedMarkerFromGrants())
            #expect(!HealthKitReadPermission.isGranted(userID: "usr_next", defaults: first.defaults))
        }

        // MARK: - Anchors or a sync on record, marker missing

        private nonisolated static let evidence: [String: @Sendable (UserDefaults) -> Void] = [
            "lastSyncedAt": { $0.set(1_795_000_000.0, forKey: HKReadinessStore.lastSyncedKey(for: account)) },
            "sample anchor": {
                let token = HKReadinessStore.partitionToken(for: account)
                $0.set(Data([1]), forKey: "hl.healthkit.anchor.\(token).HKQuantityTypeIdentifierHeartRate")
            },
            "workout anchor": { $0.set(Data([1]), forKey: "hl.workout.hk.anchor." + HKReadinessStore.partitionToken(for: account)) },
            "ECG anchor": { $0.set(Data([1]), forKey: "hl.ecg.hk.anchor." + HKReadinessStore.partitionToken(for: account)) }
        ]

        @Test(
            "update path: the account has synced or holds an anchor, the marker is missing: reading opens",
            arguments: ["lastSyncedAt", "sample anchor", "workout anchor", "ECG anchor"]
        )
        func accountEvidenceHeals(kind: String) async throws {
            let plant = try #require(Self.evidence[kind])
            let app = try installation(prepare: plant)
            #expect(!app.reads)
            #expect(HealthKitReadPermission.hasAccountEvidence(userID: Self.account, defaults: app.defaults))

            #expect(app.store.migrateRequestedMarkerFromGrants())
            #expect(app.reads)

            // The same proof in a running session goes through the facade.
            let running = try installation(prepare: plant)
            await running.store.refresh()
            #expect(running.reads)
            #expect(running.noted == 1)
        }

        @Test("another account's anchors and syncs prove nothing for this one, and the anonymous partition is no account")
        func foreignEvidenceDoesNotHeal() async throws {
            let app = try installation { defaults in
                defaults.set(1_795_000_000.0, forKey: HKReadinessStore.lastSyncedKey(for: "usr_other"))
                defaults.set(Data([1]), forKey: "hl.healthkit.anchor.usr_other.HKQuantityTypeIdentifierHeartRate")
                defaults.set(Data([1]), forKey: "hl.workout.hk.anchor.usr_other")
                defaults.set(1_795_000_000.0, forKey: HKReadinessStore.lastSyncedKey(for: nil))
            }
            #expect(!app.store.migrateRequestedMarkerFromGrants())
            await app.store.refresh()
            #expect(!app.reads)
            #expect(app.noted == 0)
            #expect(!HealthKitReadPermission.hasAccountEvidence(userID: nil, defaults: app.defaults))
        }

        // MARK: - Apple Health's own answer belongs to the device, not to an account

        private nonisolated static var everythingAnswered: Set<String> {
            Set(Health.read.map(\.identifier))
        }

        @Test(
            "a second account on the device without traces of its own is not healed, with a read grant or a full grant",
            arguments: [HKReadinessStore.AuthStatus.notDetermined, .sharingAuthorized]
        )
        func secondAccountIsAskedItself(write: HKReadinessStore.AuthStatus) async throws {
            // The first account answered the sheet on this device; Apple Health
            // calls it answered for whoever signs in next.
            let app = try installation(userID: "usr_second")
            app.health.state.withLock {
                $0.answered = Self.everythingAnswered
                $0.write = write
            }

            #expect(!app.store.migrateRequestedMarkerFromGrants(), "nothing is armed at launch")
            await app.store.refresh()
            await app.store.refresh()

            #expect(!app.reads, "this device's health data never leaves for an account that was not asked")
            #expect(app.noted == 0, "no importer starts")
            #expect(!app.store.hasEverRequestedAuthorization)
            #expect(app.store.state == .notRequested, "the account gets its own onboarding step")
        }

        @Test("the account that took the anonymous marker does not open the device for the next one, full grant or not")
        func secondAccountAfterHandover() async throws {
            let first = try installation(prepare: Self.plantAnonymousMarker)
            first.health.state.withLock {
                $0.answered = Self.everythingAnswered
                $0.write = .sharingAuthorized
            }
            await first.store.refresh()
            #expect(first.reads)

            let keychain = InMemoryKeychain()
            try keychain.setString("usr_second", forKey: KeychainKey.userID)
            let second = HKReadinessStore(
                healthKit: first.health,
                backgroundSync: StubBackgroundSyncCoordinator(),
                keychain: keychain,
                defaults: first.defaults
            )
            await second.refresh()
            #expect(!HealthKitReadPermission.isGranted(userID: "usr_second", defaults: first.defaults))
            #expect(second.state == .notRequested)
            #expect(first.noted == 1, "only the first account's heal reached the facade")
        }

        @Test("update path: an installation from before the marker, full grant and a sync on record: reading opens")
        func oldInstallationWithGrantAndTracesHeals() async throws {
            let app = try installation { defaults in
                defaults.set(1_795_000_000.0, forKey: HKReadinessStore.lastSyncedKey(for: Self.account))
            }
            app.health.state.withLock { $0.write = .sharingAuthorized }
            #expect(app.store.migrateRequestedMarkerFromGrants())
            await app.store.refresh()
            #expect(app.reads)
            #expect(app.store.state.isFullyGranted)
        }

        // MARK: - The counter-check

        @Test("a fresh installation that never answered the sheet reads nothing, at launch or later")
        func freshInstallationReadsNothing() async throws {
            let app = try installation()

            #expect(!app.store.migrateRequestedMarkerFromGrants(), "nothing is armed at launch")
            await app.store.refresh()
            await app.store.refresh()

            #expect(!app.reads)
            #expect(app.noted == 0, "no importer is started")
            #expect(app.store.state == .notRequested)
            #expect(!app.store.hasEverRequestedAuthorization)
        }

        @Test("a fresh installation on which Apple Health cannot say reads nothing either")
        func unknownSystemAnswerReadsNothing() async throws {
            let app = try installation()
            app.health.state.withLock { $0.answered = nil }
            await app.store.refresh()
            #expect(!app.reads)
            #expect(app.noted == 0)
        }

        @Test("an app without an account id and without any answer reads nothing")
        func anonymousFreshReadsNothing() async throws {
            let app = try installation(userID: nil)
            #expect(!app.store.migrateRequestedMarkerFromGrants())
            await app.store.refresh()
            #expect(!app.reads)
        }

        // MARK: - The real facade, the keys

        @Test("update path with the real facade: the healed marker opens the service's own read lock")
        func realFacadeOpens() async throws {
            let suite = "hl.tests.markerHealing.facade.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            Self.plantAnonymousMarker(defaults)
            let keychain = InMemoryKeychain()
            try keychain.setString(Self.account, forKey: KeychainKey.userID)
            let service = HealthKitService(
                keychain: keychain,
                bundleID: "dev.healthlog.app",
                defaultsSuiteName: suite,
                workoutSyncDependencies: WorkoutSyncDependencies()
            )
            let store = HKReadinessStore(
                healthKit: service,
                backgroundSync: StubBackgroundSyncCoordinator(),
                keychain: keychain,
                defaults: defaults
            )
            #expect(await !service.readingPermitted)

            await store.refresh()

            #expect(await service.readingPermitted)
            #expect(store.hasEverRequestedAuthorization)
        }

        @Test("the evidence keys are the ones their owners write")
        func evidenceKeysMatchTheirOwners() {
            #expect(HealthKitReadPermission.sampleAnchorKeyPrefix == HealthKitService.anchorDefaultsKeyPrefix)
            #expect(HealthKitReadPermission.ecgAnchorKeyPrefix == EcgSyncCoordinator.anchorKeyPrefix)
            #expect(HealthKitService.partitionToken(for: Self.account) == HKReadinessStore.partitionToken(for: Self.account))
            #expect(
                HealthKitBackfillWindowStore.partitionToken(for: Self.account) == HKReadinessStore.partitionToken(for: Self.account)
            )
        }

        @Test("the workout anchor key is the one the workout import writes")
        func workoutAnchorKeyMatchesItsOwner() throws {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let source = try String(
                contentsOf: root.appendingPathComponent("HealthLog/Services/HealthKitService.swift"),
                encoding: .utf8
            )
            #expect(source.contains("\"\(HealthKitReadPermission.workoutAnchorKeyPrefix)\" + Self.partitionToken(for: userID)"))
        }
    }

#endif
