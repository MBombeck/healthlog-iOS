#if canImport(HealthKit) && canImport(SpeziHealthKit)
    import Foundation
    @testable import HealthLog
    import Testing

    /// H3 (BUGHUNT-1-SYNC) — anchors a restore carries to another iPhone point
    /// into a Health database that is not there. A device marker that never
    /// leaves the device (Keychain, `ThisDeviceOnly`) is compared with the one
    /// beside the anchors; a restore is the case where the defaults carry a
    /// marker and the Keychain does not.
    @Suite("HealthKit anchors are bound to the device (H3)", .serialized)
    struct HealthKitAnchorDeviceBindingTests {
        private static let workoutAnchor = "hl.workout.hk.anchor.token-a"

        private func defaults() throws -> UserDefaults {
            try #require(UserDefaults(suiteName: "hl.test.anchor-device.\(UUID().uuidString)"))
        }

        private func key() throws -> HealthSyncCursorKey {
            try #require(HealthSyncCursorKey(
                ownerID: "account-a",
                source: .speziSamples,
                typeIdentifier: "HKQuantityTypeIdentifierBodyMass"
            ))
        }

        /// A device with one committed sample cursor and a workout anchor, as
        /// 1.5 and 1.7 leave it (no marker yet).
        private func seedAnchors(_ defaults: UserDefaults) async throws -> DurableHealthCursorStore {
            let store = DurableHealthCursorStore(storage: .userDefaults(defaults))
            let registry = AuthenticatedSessionLeaseRegistry()
            let lease = try CollectorFixture.makeLease(registry: registry)
            try await store.save(anchor: Data("anchor-of-device-a".utf8), for: key(), requiring: lease)
            defaults.set(Data("workout-anchor".utf8), forKey: Self.workoutAnchor)
            return store
        }

        @Test("update path: anchors without a marker are kept and stamped, then the same device keeps them")
        func updatePathAdoptsTheAnchors() async throws {
            let defaults = try defaults()
            let keychain = InMemoryKeychain()
            let store = try await seedAnchors(defaults)

            #expect(HealthKitAnchorDeviceBinding.reconcile(defaults: defaults, keychain: keychain) == .stamped)
            #expect(HealthKitAnchorDeviceBinding.reconcile(defaults: defaults, keychain: keychain) == .sameDevice)

            #expect(try await store.anchor(for: key()) == Data("anchor-of-device-a".utf8))
            #expect(defaults.data(forKey: Self.workoutAnchor) != nil)
        }

        @Test("restore on a new iPhone: the foreign anchors are dropped, the partitions stay collectable")
        func restoreDropsForeignAnchors() async throws {
            let defaults = try defaults()
            let store = try await seedAnchors(defaults)
            // Device A stamps its anchors.
            #expect(HealthKitAnchorDeviceBinding.reconcile(defaults: defaults, keychain: InMemoryKeychain()) == .stamped)

            // The backup brings the defaults to device B; its Keychain is new.
            let deviceB = InMemoryKeychain()
            let outcome = HealthKitAnchorDeviceBinding.reconcile(defaults: defaults, keychain: deviceB)

            guard case let .foreignAnchorsDropped(count) = outcome else {
                Issue.record("expected the foreign anchors to be dropped, got \(outcome)")
                return
            }
            #expect(count >= 2)
            #expect(try await store.anchor(for: key()) == nil, "no resume from device A's position")
            #expect(try await store.permitsCollection(for: key()), "the partition reads again from its start")
            #expect(defaults.object(forKey: Self.workoutAnchor) == nil)
            // Device B now owns the anchors it writes.
            #expect(HealthKitAnchorDeviceBinding.reconcile(defaults: defaults, keychain: deviceB) == .sameDevice)
        }

        @Test("a Keychain that cannot answer (before the first unlock) decides nothing")
        func lockedKeychainDecidesNothing() async throws {
            let defaults = try defaults()
            _ = try await seedAnchors(defaults)
            defaults.set("marker-of-a", forKey: HealthKitAnchorDeviceBinding.defaultsKey)

            #expect(HealthKitAnchorDeviceBinding.reconcile(defaults: defaults, keychain: LockedKeychain()) == .unknown)
            #expect(defaults.data(forKey: Self.workoutAnchor) != nil)
        }

        private struct LockedKeychain: KeychainStoring {
            func setString(_: String, forKey _: String) throws {
                throw HLError.unknown("locked")
            }

            func getString(forKey _: String) -> String? {
                nil
            }

            func setData(_: Data, forKey _: String) throws {
                throw HLError.unknown("locked")
            }

            func getData(forKey _: String) -> Data? {
                nil
            }

            func remove(forKey _: String) throws {}
            func removeAll() throws {}
            func readData(forKey _: String) -> KeychainRead {
                .unavailable(-25308)
            }
        }
    }
#endif
