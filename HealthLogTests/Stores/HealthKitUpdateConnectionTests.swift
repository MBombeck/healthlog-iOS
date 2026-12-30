#if canImport(HealthKit) && !SWIFT_PACKAGE
    import Foundation
    import HealthKit
    @testable import HealthLog
    import Testing

    /// An update that adds an Apple Health type must not turn "Connected" into
    /// "Not connected".
    ///
    /// Waist for writing (#374) and the workout distances (#377)
    /// joined the default sets. Everyone who had answered the sheet before was
    /// missing them, iOS said "would still ask", and the settings drew "Not
    /// connected" with a connect button over data that kept arriving.
    @MainActor
    @Suite("Apple Health stays connected over an update that adds types")
    struct HealthKitUpdateConnectionTests {
        private static let user = "usr_updated"
        private static let waist = HKQuantityTypeIdentifier.waistCircumference.rawValue
        private static let mood = HKObjectType.stateOfMindType().identifier
        private static let weight = HKQuantityTypeIdentifier.bodyMass.rawValue
        private static let lateDistances = Set(HealthKitWorkoutDistanceTypes.identifiers)

        /// A cold start after the update: `open` are the types iOS was never
        /// asked about, `denied` the write types answered with no.
        private static func store(
            open: Set<String>,
            denied: Set<String> = [],
            requested: Bool = true,
            synced: Bool = true
        ) async throws -> HKReadinessStore {
            let defaults = try #require(UserDefaults(suiteName: "hl.tests.hkupdate.\(UUID().uuidString)"))
            let keychain = InMemoryKeychain()
            try keychain.setString(user, forKey: KeychainKey.userID)
            if requested { defaults.set(true, forKey: HKReadinessStore.requestedKey(for: user)) }
            if synced { defaults.set(1_760_000_000.0, forKey: HKReadinessStore.lastSyncedKey(for: user)) }
            let store = HKReadinessStore(
                healthKit: UpdatedInstallService(open: open, denied: denied),
                backgroundSync: StubBackgroundSyncCoordinator(),
                keychain: keychain,
                defaults: defaults
            )
            await store.refresh()
            return store
        }

        private static func shown(_ store: HKReadinessStore) async -> HKReadinessStore.SurfaceStatus {
            let action = await store.connectionAction(sheetAnswered: store.authorizationSheetAnswered())
            return AppleHealthIntegrationDetailScreen.shownStatus(store.surfaceStatus, action: action)
        }

        @Test("everything granted before: connected, no connect button, whatever joined since")
        func fullyGrantedStaysConnected() async throws {
            for open in [Set([Self.waist]), Self.lateDistances, Self.lateDistances.union([Self.waist, Self.mood])] {
                let store = try await Self.store(open: open)
                #expect(store.state == .fullyGranted)
                #expect(await store.authorizationSheetAnswered() == true)
                #expect(await store.connectionAction(sheetAnswered: store.authorizationSheetAnswered()) == .none)
                #expect(await Self.shown(store) == .receiving)
            }
        }

        @Test("partly granted before, sheet answered: still the write notice, not the connect button")
        func partlyGrantedKeepsItsNotice() async throws {
            let store = try await Self.store(open: [Self.waist], denied: [Self.weight])
            #expect(store.state == .partiallyGranted(missing: [Self.weight]))
            #expect(await store.connectionAction(sheetAnswered: store.authorizationSheetAnswered()) == .reviewWriteAccess)
            #expect(await Self.shown(store) == .receiving)
        }

        @Test("a no to waist is a no: it counts like every other answered type")
        func answeredLateTypeCounts() async throws {
            let store = try await Self.store(open: [], denied: [Self.waist])
            #expect(store.state == .partiallyGranted(missing: [Self.waist]))
        }

        @Test("everything declined before: declined stays declined")
        func declinedStaysDeclined() async throws {
            let all = Set(HealthKitService.defaultWriteTypes.map(\.identifier))
            let store = try await Self.store(open: [Self.waist], denied: all.subtracting([Self.waist]), synced: false)
            #expect(store.state == .denied)
            #expect(!store.isConnected)
            #expect(store.shouldShowDashboardBanner)
            #expect(await store.connectionAction(sheetAnswered: store.authorizationSheetAnswered()) == .openHealthApp)
        }

        @Test("a sheet never answered at all still asks to connect")
        func neverAnsweredStillConnects() async throws {
            let everything = Set(HealthKitService.defaultReadTypes.map(\.identifier))
                .union(HealthKitService.defaultWriteTypes.map(\.identifier))
            let fresh = try await Self.store(open: everything, requested: false, synced: false)
            #expect(await fresh.authorizationSheetAnswered() == false)
            #expect(await Self.shown(fresh) == .notConnected)
            // Asked once, nothing answered: the older types are open as well.
            let latched = try await Self.store(open: everything, synced: false)
            #expect(await Self.shown(latched) == .notConnected)
        }

        /// The next type that joins the default sets through the card has to be
        /// in these lists too, or the update breaks the status again.
        @Test("every type the card can offer is left out of the connection question")
        func lateListsCoverTheCard() async throws {
            let store = try await Self.store(open: [])
            store.featureGates = HealthKitFeatureGates(includesCycle: { true }, nutrientsEnabled: { true }, profileHeightOpen: { true })
            let read = Set(HealthKitService.defaultReadTypes.map(\.identifier))
            let write = Set(HealthKitService.defaultWriteTypes.map(\.identifier))
            for entry in store.lateReadTypes() {
                guard let type = entry.type else { continue }
                if read.contains(type.identifier) {
                    #expect(HKReadinessStore.lateReadIdentifiers.contains(type.identifier))
                }
                if let share = store.lateShareType(for: entry.flagPrefix, type: type), write.contains(share.identifier) {
                    #expect(HKReadinessStore.lateShareIdentifiers.contains(share.identifier))
                }
            }
            #expect(write.isSuperset(of: HKReadinessStore.lateShareIdentifiers))
        }
    }

    /// iOS as an existing installation meets it: every type of the shipped
    /// default sets answered, except `open`.
    private final class UpdatedInstallService: HealthKitServiceProtocol, @unchecked Sendable {
        private let open: Set<String>
        private let denied: Set<String>

        init(open: Set<String>, denied: Set<String>) {
            self.open = open
            self.denied = denied
        }

        func isAvailable() -> Bool {
            true
        }

        func authorizationStatus(for _: HKObjectType) -> HKAuthorizationStatus {
            .notDetermined
        }

        func authorizationStatuses(for types: Set<HKSampleType>) -> [String: HKReadinessStore.AuthStatus] {
            Dictionary(uniqueKeysWithValues: types.map { type in
                let id = type.identifier
                return (id, open.contains(id) ? .notDetermined : denied.contains(id) ? .sharingDenied : .sharingAuthorized)
            })
        }

        func authorizationRequestStatus(
            toShare share: Set<HKSampleType>,
            read: Set<HKObjectType>
        ) async -> HKAuthorizationRequestStatus {
            let asked = Set(share.map(\.identifier)).union(read.map(\.identifier))
            return asked.isDisjoint(with: open) ? .unnecessary : .shouldRequest
        }

        func requestAuthorization(read _: Set<HKObjectType>, write _: Set<HKSampleType>) async throws {}
        func resetAuthDisabledTypes() async {}

        func defaultReadTypes() -> Set<HKObjectType> {
            HealthKitService.defaultReadTypes
        }

        func defaultWriteTypes() -> Set<HKSampleType> {
            HealthKitService.defaultWriteTypes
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
