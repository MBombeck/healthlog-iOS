import Foundation
#if canImport(HealthKit)
    import HealthKit
#endif

#if canImport(HealthKit)

    /// **GH #48 / server v1.28: nutrient read authorization.**
    ///
    /// The dietary types (24 vitamins and minerals, water, caffeine, energy
    /// and the macros) are part of the one Apple Health sheet
    /// (``HealthKitFirstSheet``), so someone who connected in 1.7 or later has
    /// answered them already and this opens nothing. It stays for the moment
    /// somebody switches the `nutrients` module on with an installation from
    /// before: their own act, one sheet.
    ///
    /// Read-only: dietary samples are never written back.
    public extension HealthKitService {
        /// Request read authorization for the full nutrient catalog, macros
        /// included whether or not the server takes them yet, so a later
        /// server update asks nobody a second time.
        func requestNutrientAuthorization() async throws {
            // The demonstration asks Apple Health for nothing.
            guard !DemoMode.isActive else { return }
            let readTypes = Set(HealthKitFirstSheetIdentifiers.nutrients.compactMap { identifier -> HKObjectType? in
                HKObjectType.quantityType(forIdentifier: HKQuantityTypeIdentifier(rawValue: identifier))
            })
            guard !readTypes.isEmpty else { return }
            try await store.requestAuthorization(toShare: [], read: HealthKitParentTypes.closing(readTypes))
        }
    }

#endif
