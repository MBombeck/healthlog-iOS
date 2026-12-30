#if canImport(HealthKit) && !SWIFT_PACKAGE
    import Foundation
    import HealthKit
    @testable import HealthLog
    import Testing

    /// One Apple Health sheet, asked once.
    ///
    /// Up to 1.6 the dietary types were requested when the Nutrition screen
    /// opened, the reproductive types on a foreground with cycle tracking on,
    /// and the symptom diary types from a card after the server took them. A
    /// new installation is now asked for all of them in the first sheet, no
    /// screen asks on its own, and an installation from before is asked once,
    /// for what is still open, from the dashboard card.
    @MainActor
    @Suite("The one Apple Health sheet and its update path")
    struct HealthKitFirstSheetTests {
        // MARK: - Fixtures

        private struct Harness {
            let store: HKReadinessStore
            let service: StubRMSSDAuthorizationService
            let defaults: UserDefaults
        }

        private final class Flags: @unchecked Sendable {
            var cycle = false
            var nutrients = false
            var heightOpen = false
            var mood = true
            var collectedTypes: [Set<String>] = []
        }

        private static let user = "usr_firstsheet"

        /// The announced types a 1.47 server maps: all but the wheelchair day
        /// totals (1.51.0).
        private static let announcedAt147 = HealthKitBasalEnergy.announcedLateReadIdentifiers
            .filter { !HealthKitWheelchairTypes.identifiers.contains($0) }

        /// A store on the defaults an installation has: `connected` is someone
        /// who went through the sheet before (the update path), otherwise a
        /// fresh installation. `status` is what iOS says about any type.
        private static func harness(
            connected: Bool,
            status: HKAuthorizationRequestStatus,
            server: String = "1.47.6",
            flags: Flags? = nil
        ) throws -> Harness {
            let defaults = try #require(UserDefaults(suiteName: "hl.tests.firstsheet.\(UUID().uuidString)"))
            let keychain = InMemoryKeychain()
            try keychain.setString(user, forKey: KeychainKey.userID)
            try keychain.setString("token-A", forKey: KeychainKey.authToken)
            if connected {
                defaults.set(true, forKey: HKReadinessStore.requestedKey(for: user))
                defaults.set(1_760_000_000.0, forKey: HKReadinessStore.lastSyncedKey(for: user))
                // The two older late types were settled long ago.
                defaults.set(true, forKey: HKReadinessStore.rmssdReadRequestedKey(for: user))
                defaults.set(true, forKey: HKReadinessStore.waistReadRequestedKey(for: user))
            }
            HealthKitServerTypeGate.record(ServerVersionInfo(version: server), defaults: defaults)
            KnownServerVersion.record(ServerVersionInfo(version: server), defaults: defaults)
            let service = StubRMSSDAuthorizationService(status: status, failing: false)
            let store = HKReadinessStore(
                healthKit: service,
                backgroundSync: StubBackgroundSyncCoordinator(),
                keychain: keychain,
                defaults: defaults
            )
            if let flags {
                store.featureGates = HealthKitFeatureGates(
                    includesCycle: { flags.cycle },
                    nutrientsEnabled: { flags.nutrients },
                    profileHeightOpen: { flags.heightOpen },
                    moodEnabled: { flags.mood },
                    afterCollectedRequest: { flags.collectedTypes.append($0) }
                )
            }
            return Harness(store: store, service: service, defaults: defaults)
        }

        private static var micronutrients: Set<String> {
            Set(NutrientCatalog.all.map(\.hkIdentifier))
        }

        private static var macros: Set<String> {
            Set(NutrientCatalog.macros.map(\.hkIdentifier))
        }

        private static var cycleTypes: Set<String> {
            Set(CycleHealthKitImporter.readCategoryTypes().map(\.identifier))
        }

        private static func identifiers(_ types: Set<HKObjectType>) -> Set<String> {
            Set(types.map(\.identifier))
        }

        // MARK: - What the sheet holds

        @Test("the sheet asks for every dietary type and the symptom diary, whatever the server takes")
        func extrasHoldNutrientsAndSymptoms() {
            let read = Self.identifiers(HealthKitFirstSheet.extraReadTypes(includingCycle: false))
            #expect(read.isSuperset(of: Self.micronutrients))
            #expect(read.isSuperset(of: Self.macros))
            #expect(read.isSuperset(of: Set(AppleHealthSymptomCatalog.identifiers)))
            #expect(read.contains(AppleHealthIngestTypes.phq9))
            #expect(HealthKitFirstSheet.extraWriteTypes(includingCycle: false).isEmpty)
        }

        @Test("the reproductive types join only where the cycle gate is open, read and write")
        func cycleTypesFollowTheGate() {
            let without = Self.identifiers(HealthKitFirstSheet.extraReadTypes(includingCycle: false))
            #expect(without.isDisjoint(with: HealthKitFirstSheetIdentifiers.cycleCore))
            #expect(without.isDisjoint(with: HealthKitFirstSheetIdentifiers.cycleOnlyReads))

            let with = Self.identifiers(HealthKitFirstSheet.extraReadTypes(includingCycle: true))
            #expect(with.isSuperset(of: Self.cycleTypes))
            #expect(with.contains(CycleBasalTemperature.identifier))
            let share = Set(HealthKitFirstSheet.extraWriteTypes(includingCycle: true).map(\.identifier))
            #expect(share == Self.cycleTypes)
        }

        @Test("routes, medications and clinical records stay out of the sheet")
        func separateDialogsStaySeparate() {
            let read = HealthKitFirstSheet.extraReadTypes(includingCycle: true)
            let names = Self.identifiers(read)
            #expect(!read.contains(HKSeriesType.workoutRoute()))
            #expect(!names.contains { $0.localizedCaseInsensitiveContains("medication") })
            #expect(!names.contains { $0.localizedCaseInsensitiveContains("clinical") })
        }

        @Test("the platform-free cycle list is the importer's set without the shared symptoms")
        func cycleCoreMatchesTheImporter() {
            let symptoms = Set(CycleHealthKitMapping.symptomKeyByIdentifier.keys)
            #expect(Set(HealthKitFirstSheetIdentifiers.cycleCore) == Self.cycleTypes.subtracting(symptoms))
        }

        // MARK: - A new installation

        @Test("connecting asks once, for the default sets and the feature types together")
        func connectAsksForEverythingInOneRequest() async throws {
            let flags = Flags()
            flags.cycle = true
            let h = try Self.harness(connected: false, status: .shouldRequest, flags: flags)

            await h.store.requestAuthorization()

            #expect(h.service.requests.count == 1)
            let request = try #require(h.service.requests.first)
            let read = Self.identifiers(request.read)
            #expect(read.isSuperset(of: Self.micronutrients.union(Self.macros)))
            #expect(read.isSuperset(of: Self.cycleTypes))
            #expect(Set(request.write.map(\.identifier)) == Self.cycleTypes)
        }

        @Test("without the cycle gate the same request leaves the reproductive types out")
        func connectWithoutCycle() async throws {
            let h = try Self.harness(connected: false, status: .shouldRequest, flags: Flags())
            await h.store.requestAuthorization()
            let request = try #require(h.service.requests.first)
            #expect(Self.identifiers(request.read).isDisjoint(with: HealthKitFirstSheetIdentifiers.cycleCore))
            #expect(request.write.isEmpty)
        }

        @Test("answered in the first sheet: no card, no request, with every feature on")
        func answeredInOnboardingIsNeverAskedAgain() async throws {
            let flags = Flags()
            flags.cycle = true
            flags.nutrients = true
            let h = try Self.harness(connected: true, status: .unnecessary, server: "1.48.1", flags: flags)

            #expect(await h.store.pendingAnnouncedReadTypes().isEmpty)
            #expect(await !(h.store.requestAnnouncedReadAuthorization()))
            #expect(await !(h.store.requestLateReadAuthorizationIfNeeded()))
            #expect(h.service.requests.isEmpty)
        }

        @Test("before the first sheet nothing is offered on the side: the sheet itself asks")
        func nothingBeforeTheFirstSheet() async throws {
            let flags = Flags()
            flags.nutrients = true
            let h = try Self.harness(connected: false, status: .shouldRequest, flags: flags)
            #expect(await h.store.pendingAnnouncedReadTypes().isEmpty)
            #expect(h.service.requests.isEmpty)
        }

        // MARK: - The update path: an installation from before

        @Test("module on, never asked here: the card offers the dietary types, one request asks for all open types")
        func existingInstallIsAskedOnceForWhatIsOpen() async throws {
            let flags = Flags()
            flags.nutrients = true
            let h = try Self.harness(connected: true, status: .shouldRequest, flags: flags)

            // The foreground opens nothing by itself.
            #expect(await !(h.store.requestLateReadAuthorizationIfNeeded()))
            #expect(h.service.requests.isEmpty)
            let pending = await Set(h.store.pendingAnnouncedReadTypes())
            #expect(pending.isSuperset(of: Self.micronutrients))
            #expect(pending.isDisjoint(with: Self.macros), "server 1.47 does not take the macros yet")
            #expect(pending.isSuperset(of: Set(Self.announcedAt147)))
            #expect(pending.isDisjoint(with: HealthKitWheelchairTypes.identifiers), "the wheelchair totals wait for 1.51.0")

            #expect(await h.store.requestAnnouncedReadAuthorization())
            #expect(h.service.requests.count == 1, "one sheet for everything that was open")
            let request = try #require(h.service.requests.first)
            #expect(Self.identifiers(request.read) == pending)
            #expect(
                request.write == [HKQuantityType(.waistCircumference), HKObjectType.stateOfMindType()],
                "waist (#374) and mood are the types asked for sharing"
            )
            #expect(flags.collectedTypes == [pending], "the feature importers are told")
            #expect(await h.store.pendingAnnouncedReadTypes().isEmpty)
            #expect(await !(h.store.requestAnnouncedReadAuthorization()))
            #expect(h.service.requests.count == 1)
        }

        @Test("a later server update: the macros are offered then, once, with whatever else is new")
        func serverUpdateIsCollected() async throws {
            let flags = Flags()
            flags.nutrients = true
            let h = try Self.harness(connected: true, status: .shouldRequest, flags: flags)
            #expect(await h.store.requestAnnouncedReadAuthorization())

            HealthKitServerTypeGate.record(ServerVersionInfo(version: "1.48.1"), defaults: h.defaults)
            KnownServerVersion.record(ServerVersionInfo(version: "1.48.1"), defaults: h.defaults)
            let pending = await Set(h.store.pendingAnnouncedReadTypes())
            #expect(pending.isSuperset(of: Self.macros))
            #expect(pending.isDisjoint(with: Self.micronutrients), "answered before, not asked twice")

            #expect(await h.store.requestAnnouncedReadAuthorization())
            #expect(h.service.requests.count == 2)
            #expect(await h.store.pendingAnnouncedReadTypes().isEmpty)
        }

        @Test("height is offered only while the profile has none, and only once (#297)")
        func heightFollowsTheProfile() async throws {
            let height = "HKQuantityTypeIdentifierHeight"
            #expect(Self.identifiers(HealthKitFirstSheet.extraReadTypes(includingCycle: false)).contains(height))
            #expect(HealthAccessTypeNaming.localizationKey(for: height) != nil)

            let flags = Flags()
            let h = try Self.harness(connected: true, status: .shouldRequest, flags: flags)
            #expect(await !(h.store.pendingAnnouncedReadTypes().contains(height)))

            flags.heightOpen = true
            #expect(await h.store.pendingAnnouncedReadTypes().contains(height))
            #expect(await h.store.requestAnnouncedReadAuthorization())
            #expect(await !(h.store.pendingAnnouncedReadTypes().contains(height)))

            HKReadinessStore.clearPersisted(for: Self.user, in: h.defaults)
            let key = HKReadinessStore.announcedReadRequestedKeyPrefix(for: height)
                + HKReadinessStore.partitionToken(for: Self.user)
            #expect(!h.defaults.bool(forKey: key))
        }

        @Test("module off: an installation from before is not asked for dietary types")
        func moduleOffIsLeftAlone() async throws {
            let h = try Self.harness(connected: true, status: .shouldRequest, flags: Flags())
            let pending = await Set(h.store.pendingAnnouncedReadTypes())
            #expect(pending.isDisjoint(with: Self.micronutrients.union(Self.macros)))
            #expect(pending.isDisjoint(with: HealthKitFirstSheetIdentifiers.cycleCore))
        }

        @Test("cycle tracking on, never asked here: the same card, and the request shares what cycle tracking writes")
        func cycleRidesTheCollectedSheet() async throws {
            let flags = Flags()
            flags.cycle = true
            let h = try Self.harness(connected: true, status: .shouldRequest, flags: flags)
            let pending = await h.store.pendingAnnouncedReadTypes()
            #expect(Set(pending).isSuperset(of: Self.cycleTypes))
            #expect(pending.count == Set(pending).count, "a shared symptom is listed once")

            #expect(await h.store.requestAnnouncedReadAuthorization())
            let request = try #require(h.service.requests.first)
            #expect(h.service.requests.count == 1)
            #expect(
                Set(request.write.map(\.identifier))
                    == Self.cycleTypes.union([
                        HKQuantityTypeIdentifier.waistCircumference.rawValue,
                        HKObjectType.stateOfMindType().identifier
                    ])
            )
        }

        @Test("waist read before: the card asks once more, for sharing it (#374)")
        func waistIsAskedForSharingOnce() async throws {
            let waist = HKQuantityTypeIdentifier.waistCircumference.rawValue
            let h = try Self.harness(connected: true, status: .shouldRequest, flags: Flags())
            #expect(await h.store.pendingAnnouncedReadTypes().contains(waist))
            #expect(await h.store.requestAnnouncedReadAuthorization())
            #expect(await !(h.store.pendingAnnouncedReadTypes().contains(waist)))

            HKReadinessStore.clearPersisted(for: Self.user, in: h.defaults)
            let key = HKReadinessStore.waistWriteRequestedKeyPrefix + HKReadinessStore.partitionToken(for: Self.user)
            #expect(!h.defaults.bool(forKey: key))
        }

        @Test("ECG and mood never asked by iOS: the card names them, the request shares mood, once")
        func ecgAndMoodRideTheCard() async throws {
            let ecg = HKObjectType.electrocardiogramType().identifier
            let mood = HKObjectType.stateOfMindType().identifier
            #expect(HKReadinessStore.ecgIdentifier == ecg)
            #expect(HealthKitServer144Types.stateOfMindRuntimeIdentifier == mood)

            let flags = Flags()
            let h = try Self.harness(connected: true, status: .shouldRequest, flags: flags)
            #expect(await Set(h.store.pendingAnnouncedReadTypes()).isSuperset(of: [ecg, mood]))
            #expect(await h.store.requestAnnouncedReadAuthorization())
            let request = try #require(h.service.requests.first)
            #expect(request.read.contains(HKObjectType.electrocardiogramType()))
            #expect(request.write.contains(HKObjectType.stateOfMindType()))
            #expect(flags.collectedTypes.first?.isSuperset(of: [ecg, mood]) == true, "the two syncs start")
            #expect(await h.store.pendingAnnouncedReadTypes().isEmpty)

            // Answered in the first sheet, or mood switched off: not asked.
            let answered = try Self.harness(connected: true, status: .unnecessary, flags: Flags())
            #expect(await answered.store.pendingAnnouncedReadTypes().isEmpty)
            let without = Flags()
            without.mood = false
            let off = try Self.harness(connected: true, status: .shouldRequest, flags: without)
            let pending = await off.store.pendingAnnouncedReadTypes()
            #expect(pending.contains(ecg) && !pending.contains(mood))

            await off.store.declineAnnouncedReadTypes()
            HKReadinessStore.clearPersisted(for: Self.user, in: off.defaults)
            let key = HKReadinessStore.announcedReadRequestedKeyPrefix(for: ecg) + HKReadinessStore.partitionToken(for: Self.user)
            #expect(!off.defaults.bool(forKey: key))
        }

        @Test("\"Not now\" on the card: nothing is asked and the card stays away")
        func notNowIsRemembered() async throws {
            let flags = Flags()
            flags.nutrients = true
            flags.cycle = true
            let h = try Self.harness(connected: true, status: .shouldRequest, flags: flags)
            #expect(await !(h.store.pendingAnnouncedReadTypes().isEmpty))

            await h.store.declineAnnouncedReadTypes()

            #expect(await h.store.pendingAnnouncedReadTypes().isEmpty)
            #expect(h.service.requests.isEmpty)
            // The settings page keeps the way back.
            #expect(await !(h.store.pendingAnnouncedReadTypes(ignoringFlags: true).isEmpty))
        }

        @Test("the feature flags go with the user")
        func logoutClearsFeatureFlags() async throws {
            let flags = Flags()
            flags.nutrients = true
            flags.cycle = true
            let h = try Self.harness(connected: true, status: .shouldRequest, flags: flags)
            await h.store.declineAnnouncedReadTypes()
            let token = HKReadinessStore.partitionToken(for: Self.user)
            let nutrientKey = HKReadinessStore.announcedReadRequestedKeyPrefix(
                for: "HKQuantityTypeIdentifierDietaryWater"
            ) + token
            let cycleKey = HKReadinessStore.cycleRequestedKeyPrefix(for: "HKCategoryTypeIdentifierMenstrualFlow") + token
            #expect(h.defaults.bool(forKey: nutrientKey))
            #expect(h.defaults.bool(forKey: cycleKey))

            HKReadinessStore.clearPersisted(for: Self.user, in: h.defaults)

            #expect(!h.defaults.bool(forKey: nutrientKey))
            #expect(!h.defaults.bool(forKey: cycleKey))
        }

        @Test("without feature gates the store asks for the default sets alone")
        func noGatesNoExtras() async throws {
            let h = try Self.harness(connected: true, status: .shouldRequest)
            #expect(await h.store.pendingAnnouncedReadTypes() == Self.announcedAt147)
            await h.store.requestAuthorization()
            let request = try #require(h.service.requests.first)
            #expect(request.read.isEmpty)
        }

        // MARK: - No screen asks on its own

        @Test("the foreground starts the cycle import without asking; the opt-in switch asks once", .mockURLSession)
        func cycleForegroundDoesNotAsk() async throws {
            let defaults = try #require(UserDefaults(suiteName: "hl.tests.firstsheet.cycle.\(UUID().uuidString)"))
            let env = AppEnvironment(
                baseURL: URL(string: "https://test.healthlog.local") ?? URL(fileURLWithPath: "/"),
                bundleID: "dev.healthlog.app",
                appVersion: "1.7.0",
                buildNumber: "1"
            )
            let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
            let settings = SettingsStore(repo: SettingsRepository(api: api), defaults: defaults)
            let gate = CycleGate(settings: settings, moduleGate: ModuleGate(modules: ["cycle": true]))
            let writer = SpyCycleWriter()
            let store = try CycleStore(
                repository: CycleRepository(api: api, outbox: OutboxQueue(inMemory: true)),
                gate: gate,
                healthKit: writer
            )

            await store.refreshGateLifecycle()
            await store.refreshGateLifecycle()
            #expect(writer.authorizationRequests == 0, "a foreground opens no sheet")
            #expect(writer.importStarts == 1)

            await store.refreshGateLifecycle(requestingAuthorization: true)
            #expect(writer.authorizationRequests == 1)
            #expect(writer.importStops == 1, "the importer starts again on the answer")
            #expect(writer.importStarts == 2)

            await store.restartImporterAfterAuthorization()
            #expect(writer.authorizationRequests == 1)
            #expect(writer.importStarts == 3)
        }

        @Test("the workout distances are offered as one name, need no server, and are asked once (#377)")
        func workoutDistances() async throws {
            let distances = HealthKitWorkoutDistanceTypes.identifiers
            #expect(Set(WorkoutHealthKitMapping.distanceIdentifiers.map(\.rawValue)).isSuperset(of: distances))
            #expect(Self.identifiers(HealthKitService.defaultReadTypes).isSuperset(of: distances))
            #expect(HealthAccessTypeNaming.groupedDisplayNames(for: distances).count == 1)

            let h = try Self.harness(connected: true, status: .shouldRequest, flags: Flags())
            #expect(await Set(h.store.pendingAnnouncedReadTypes()).isSuperset(of: distances))
            #expect(await h.store.requestAnnouncedReadAuthorization())
            #expect(await h.store.pendingAnnouncedReadTypes().isEmpty)
        }
    }

    // MARK: - What the person reads

    extension HealthKitFirstSheetTests {
        @Test("the card sentence names a family of types once")
        func groupedNames() {
            let names = HealthAccessTypeNaming.groupedDisplayNames(
                for: NutrientCatalog.syncItems(includingMacros: true).map(\.hkIdentifier)
                    + HealthKitFirstSheetIdentifiers.cycleCore
                    + AppleHealthSymptomCatalog.identifiers
            )
            #expect(names.count == 3)
        }

        @Test("the transparency page lists what the sheet asks for, each with a name")
        func transparencyFollowsTheSheet() {
            let listed = SettingsHealthAccessScreen.readTypeIdentifiers(
                cycleIdentifiers: [],
                laterIdentifiers: SettingsHealthAccessScreen.firstSheetFeatureReadIdentifiers(includingCycle: false)
            )
            let asked = Self.identifiers(
                HealthKitService.defaultReadTypes.union(HealthKitFirstSheet.extraReadTypes(includingCycle: false))
            )
            #expect(Set(listed) == asked)
            #expect(listed.count == Set(listed).count)
            for identifier in NutrientCatalog.syncItems(includingMacros: true).map(\.hkIdentifier) {
                let name = HealthAccessTypeNaming.displayName(for: identifier)
                #expect(!name.contains("Dietary") && !name.hasPrefix("nutrients.names."), "unnamed: \(identifier)")
            }
        }
    }

    // MARK: - Doubles

    private final class SpyCycleWriter: AnyHealthKitWriter, @unchecked Sendable {
        private let lock = NSLock()
        private var _authorizationRequests = 0
        private var _importStarts = 0
        private var _importStops = 0

        var authorizationRequests: Int {
            lock.withLock { _authorizationRequests }
        }

        var importStarts: Int {
            lock.withLock { _importStarts }
        }

        var importStops: Int {
            lock.withLock { _importStops }
        }

        func requestCycleAuthorizationIfNeeded() async throws {
            lock.withLock { _authorizationRequests += 1 }
        }

        func startCycleImportIfEligible(repo _: CycleRepository, userID _: String?) async {
            lock.withLock { _importStarts += 1 }
        }

        func stopCycleImportObserver() async {
            lock.withLock { _importStops += 1 }
        }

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
        func stopWorkoutImportObserver() async {}
        func resetWorkoutImportObserver() async {}
    }
#endif
