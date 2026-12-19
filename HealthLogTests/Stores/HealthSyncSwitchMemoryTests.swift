// App-target symbols (the three Apple Health switch stores); the SPM test
// build skips the file.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// **HealthLog #1741 — the Apple Health switches after a sign-out.**
    ///
    /// Every sign-out forces mood, medication and ECG sync off so another
    /// account inherits nothing. The same account (same server, same user id)
    /// gets them back at its next sign-in; another account, or the same id on
    /// another server, does not. The update path is covered: a switch turned on
    /// before the memory existed is recorded at the next launch.
    @Suite("#1741 — Apple Health switches come back for the same account", .mockURLSession)
    @MainActor
    struct HealthSyncSwitchMemoryTests {
        private static let serverA = String(repeating: "a", count: 64)
        private static let serverB = String(repeating: "b", count: 64)

        @MainActor
        private struct Rig {
            let defaults: UserDefaults
            let keychain = InMemoryKeychain()
            let writer = SpyRestoreWriter()
            let ecgSync = SpyRestoreEcgSync()
            let mood: MoodHealthSyncStore
            let ecg: EcgHealthSyncStore
            let medications: MedicationHealthSyncStore
            let reader = InertRestoreMedicationReader()

            init(defaults: UserDefaults) throws {
                self.defaults = defaults
                mood = try MoodHealthSyncStore(
                    healthKit: writer,
                    moodRepo: Self.moodRepository(),
                    keychain: keychain,
                    defaults: defaults
                )
                ecg = EcgHealthSyncStore(healthKit: writer, sync: ecgSync, defaults: defaults, keychain: keychain)
                let (api, _) = MedFixtures.makeAPI()
                medications = try MedicationHealthSyncStore(
                    repo: MedicationsRepository(api: api, outbox: OutboxQueue(inMemory: true)),
                    keychain: keychain,
                    reader: reader,
                    defaults: defaults
                )
                medications.ledgerStorage = .userDefaults(defaults)
            }

            func signIn(user: String, server: String = serverA) throws {
                try keychain.setString(user, forKey: KeychainKey.userID)
                try keychain.setString(server, forKey: KeychainKey.credentialHostFingerprint)
            }

            /// The order production runs: credentials go first, then the
            /// cascade forces the switches off.
            func signOut() async throws {
                try keychain.remove(forKey: KeychainKey.userID)
                try keychain.remove(forKey: KeychainKey.credentialHostFingerprint)
                await mood.deactivateOnLogout()
                await medications.deactivateOnLogout()
                await ecg.deactivateOnLogout()
            }

            func restoreAfterSignIn() async {
                await mood.restoreRememberedChoice()
                await medications.restoreRememberedChoice()
                await ecg.restoreRememberedChoice()
            }

            func switchAllOn() async {
                await mood.setEnabled(true)
                await medications.setEnabled(true)
                await ecg.setEnabled(true)
            }

            var allOn: Bool {
                mood.enabled && medications.enabled && ecg.enabled
            }

            var allOff: Bool {
                !mood.enabled && !medications.enabled && !ecg.enabled
            }

            private static func moodRepository() throws -> MoodRepository {
                let (api, _) = MedFixtures.makeAPI()
                return try MoodRepository(api: api, outbox: OutboxQueue(inMemory: true))
            }
        }

        private static func isolatedDefaults() throws -> UserDefaults {
            let name = "test.switchMemory.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: name))
            defaults.removePersistentDomain(forName: name)
            return defaults
        }

        @Test("the same account signing in again gets all three switches back, without a permission question")
        func sameAccountGetsSwitchesBack() async throws {
            let rig = try Rig(defaults: Self.isolatedDefaults())
            try rig.signIn(user: "user-1")
            await rig.switchAllOn()
            #expect(rig.allOn)
            let questionsBefore = rig.writer.authorizationRequests
            let importsBefore = rig.writer.moodImportStarts

            try await rig.signOut()
            #expect(rig.allOff, "a sign-out still forces every switch off")
            #expect(rig.defaults.bool(forKey: MoodHealthSyncStore.prefKey) == false)

            try rig.signIn(user: "user-1")
            await rig.restoreAfterSignIn()

            #expect(rig.allOn)
            #expect(rig.defaults.bool(forKey: MoodHealthSyncStore.prefKey))
            #expect(rig.defaults.bool(forKey: MedicationHealthSyncStore.prefKey))
            #expect(rig.defaults.bool(forKey: EcgHealthSyncStore.prefKey))
            #expect(rig.writer.authorizationRequests == questionsBefore, "no second permission sheet")
            #expect(rig.writer.moodImportStarts == importsBefore + 1, "the mood importer runs again")
            #expect(rig.ecgSync.triggerCount >= 2, "the ECG sweep runs again")
        }

        @Test("another account on the same device inherits nothing")
        func otherAccountStaysOff() async throws {
            let rig = try Rig(defaults: Self.isolatedDefaults())
            try rig.signIn(user: "user-1")
            await rig.switchAllOn()
            try await rig.signOut()

            try rig.signIn(user: "user-2")
            await rig.restoreAfterSignIn()

            #expect(rig.allOff)
        }

        @Test("the same user id on another server is another owner")
        func sameIdOtherServerStaysOff() async throws {
            let rig = try Rig(defaults: Self.isolatedDefaults())
            try rig.signIn(user: "user-1", server: Self.serverA)
            await rig.switchAllOn()
            try await rig.signOut()

            try rig.signIn(user: "user-1", server: Self.serverB)
            await rig.restoreAfterSignIn()

            #expect(rig.allOff)
        }

        @Test("a switch turned off by hand stays off after the next sign-in")
        func switchedOffStaysOff() async throws {
            let rig = try Rig(defaults: Self.isolatedDefaults())
            try rig.signIn(user: "user-1")
            await rig.switchAllOn()
            await rig.mood.setEnabled(false)
            try await rig.signOut()

            try rig.signIn(user: "user-1")
            await rig.restoreAfterSignIn()

            #expect(!rig.mood.enabled)
            #expect(rig.medications.enabled)
            #expect(rig.ecg.enabled)
        }

        @Test("update path: switches on from an older build are recorded at launch and come back")
        func updatePathRecordsAtLaunch() async throws {
            let defaults = try Self.isolatedDefaults()
            // An installation from before the memory: prefs on, no memory key.
            defaults.set(true, forKey: MoodHealthSyncStore.prefKey)
            defaults.set(true, forKey: MedicationHealthSyncStore.prefKey)
            defaults.set(true, forKey: EcgHealthSyncStore.prefKey)
            let rig = try Rig(defaults: defaults)
            try rig.signIn(user: "user-1")
            #expect(rig.allOn)
            #expect(!defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix(HealthSyncSwitchMemory.keyPrefix) })

            await rig.mood.activateIfEnabled()
            await rig.medications.activateIfEnabled()
            await rig.ecg.activateIfEnabled()
            try await rig.signOut()
            try rig.signIn(user: "user-1")
            await rig.restoreAfterSignIn()

            #expect(rig.allOn)
        }

        @Test("a deleted account takes its switches along, also after the keychain wipe")
        func deletionForgets() async throws {
            let rig = try Rig(defaults: Self.isolatedDefaults())
            try rig.signIn(user: "user-1")
            await rig.switchAllOn()
            // Deletion: the keychain is wiped before the cascade runs.
            try rig.keychain.remove(forKey: KeychainKey.userID)
            rig.mood.forgetRememberedChoice()
            rig.medications.forgetRememberedChoice()
            rig.ecg.forgetRememberedChoice()
            try await rig.signOut()

            try rig.signIn(user: "user-1")
            await rig.restoreAfterSignIn()

            #expect(rig.allOff)
            #expect(!rig.defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix(HealthSyncSwitchMemory.keyPrefix) })
        }

        @Test("nothing is remembered without a signed-in account")
        func noOwnerNoMemory() async throws {
            let rig = try Rig(defaults: Self.isolatedDefaults())
            await rig.switchAllOn()
            try await rig.signOut()
            await rig.restoreAfterSignIn()

            #expect(rig.allOff)
            #expect(!rig.defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix(HealthSyncSwitchMemory.keyPrefix) })
        }
    }

    // MARK: - Doubles

    private final class SpyRestoreWriter: AnyHealthKitWriter, @unchecked Sendable {
        private let lock = NSLock()
        private var _authorizationRequests = 0
        private var _moodImportStarts = 0

        var authorizationRequests: Int {
            lock.withLock { _authorizationRequests }
        }

        var moodImportStarts: Int {
            lock.withLock { _moodImportStarts }
        }

        func requestMoodAuthorization() async throws {
            lock.withLock { _authorizationRequests += 1 }
        }

        func requestEcgAuthorizationIfNeeded() async throws {
            lock.withLock { _authorizationRequests += 1 }
        }

        func requestCycleAuthorizationIfNeeded() async throws {}
        func requestNutrientAuthorizationIfNeeded() async throws {}

        func startMoodImport(repo _: MoodRepository, userID _: String?) async {
            lock.withLock { _moodImportStarts += 1 }
        }

        func write(_: HealthLog.Measurement) async throws {}
        func writeMood(_: MoodEntry) async throws {}
        func deleteMood(id _: String) async throws {}
        func stopMoodImport() async {}
        func resetMoodImport() async {}
        func activateBackgroundDeliveries() async throws {}
        func runBackgroundSyncPass() async {}
        func attachUploader(_: MeasurementBatchUploader) async {}
        func attachDeletionReconciler(_: MeasurementDeletionReconciler) async {}
        func setInitialBackfillCutoff(_: Date?) async {}
        func stopWorkoutImportObserver() async {}
        func resetWorkoutImportObserver() async {}
    }

    private final class SpyRestoreEcgSync: EcgSyncing, @unchecked Sendable {
        private let lock = NSLock()
        private var _triggerCount = 0
        var triggerCount: Int {
            lock.withLock { _triggerCount }
        }

        func triggerEcgSync() async {
            lock.withLock { _triggerCount += 1 }
        }
    }

    /// Available, grants at once, reads nothing.
    private struct InertRestoreMedicationReader: AppleHealthMedicationReading {
        var isAvailable: Bool {
            true
        }

        func requestAuthorization() async throws {}

        func readMedications() async throws -> [AppleHealthMedicationRecord] {
            []
        }

        func readDoseEvents(since _: Date?) async throws -> [AppleHealthDoseRecord] {
            []
        }
    }

#endif
