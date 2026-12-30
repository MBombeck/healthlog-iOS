import Foundation
#if canImport(HealthKit)
    import HealthKit
#endif

/// The feature types of the one Apple Health sheet, by identifier and without
/// HealthKit, so the naming and the transparency page can use them too.
///
/// Until 1.7 the app asked for these where a feature started: the nutrient
/// types when the Nutrition screen opened, the cycle types on a foreground
/// with cycle tracking on, the symptom diary types on a dashboard card after
/// the server took them. Now the first sheet (onboarding, or the first
/// connect) asks for all of them once, and no screen asks on its own.
enum HealthKitFirstSheetIdentifiers {
    /// Every dietary type the nutrient sync reads: the micronutrients, water,
    /// caffeine, energy and the macros.
    static let nutrients: [String] = NutrientCatalog.syncItems(includingMacros: true).map(\.hkIdentifier)

    /// The macros alone. A server before 1.48 does not take them, so an
    /// existing installation is asked for them only once it does.
    static let nutrientMacros: Set<String> = Set(NutrientCatalog.macros.map(\.hkIdentifier))

    /// The reproductive types cycle tracking reads and writes, without the
    /// eleven symptoms it shares with the symptom diary.
    static let cycleCore: [String] = [
        "HKCategoryTypeIdentifierMenstrualFlow",
        "HKCategoryTypeIdentifierIntermenstrualBleeding",
        "HKCategoryTypeIdentifierCervicalMucusQuality",
        "HKCategoryTypeIdentifierOvulationTestResult",
        "HKCategoryTypeIdentifierSexualActivity",
        "HKCategoryTypeIdentifierPregnancyTestResult",
        "HKCategoryTypeIdentifierProgesteroneTestResult",
        "HKCategoryTypeIdentifierContraceptive"
    ]

    /// Read types that only make sense with cycle tracking on. Like the
    /// reproductive set they stay out of the sheet of someone the cycle gate
    /// does not include.
    static let cycleOnlyReads: Set<String> = [
        AppleHealthIngestTypes.menopausalState,
        AppleHealthIngestTypes.bleedingAfterMenopause,
        CycleBasalTemperature.identifier
    ]

    /// The later read types that join the first sheet whether or not the
    /// server takes them yet: nothing is collected or sent before it does,
    /// and nobody is asked a second time when it starts to.
    static func laterReads(includingCycle: Bool) -> [String] {
        AppleHealthIngestTypes.allIdentifiers.filter { includingCycle || !cycleOnlyReads.contains($0) }
    }
}

#if canImport(HealthKit)

    /// The type sets of the one Apple Health sheet beyond
    /// ``HealthKitService/defaultReadTypes`` and
    /// ``HealthKitService/defaultWriteTypes``.
    ///
    /// Kept beside the default sets rather than inside them: the connection
    /// state is derived from the default write types, and the cycle types are
    /// asked only where the cycle gate is open.
    ///
    /// Not here, each for its own reason: workout routes (location data, asked
    /// by the "Send routes" switch), medications (per-object authorization,
    /// its own sheet) and clinical records (their own system dialog behind the
    /// lab card's consent).
    enum HealthKitFirstSheet {
        static func extraReadTypes(includingCycle: Bool) -> Set<HKObjectType> {
            var set = Set<HKObjectType>()
            for identifier in HealthKitFirstSheetIdentifiers.nutrients {
                if let type = HKObjectType.quantityType(forIdentifier: HKQuantityTypeIdentifier(rawValue: identifier)) {
                    set.insert(type)
                }
            }
            for identifier in HealthKitFirstSheetIdentifiers.laterReads(includingCycle: includingCycle) {
                if let type = AppleHealthIngestHKTypes.sampleType(for: identifier) {
                    set.insert(type)
                }
            }
            // Not a measurement: it fills an empty profile height (#297).
            set.insert(HKQuantityType(.height))
            if includingCycle {
                set.formUnion(CycleHealthKitImporter.readCategoryTypes().map { $0 as HKObjectType })
            }
            return set
        }

        /// Cycle tracking mirrors a manual day-log into Apple Health, so its
        /// types are asked for sharing as well.
        static func extraWriteTypes(includingCycle: Bool) -> Set<HKSampleType> {
            includingCycle ? Set(CycleHealthKitImporter.readCategoryTypes().map { $0 as HKSampleType }) : []
        }
    }

    /// What the composition root tells ``HKReadinessStore`` about the features
    /// whose types ride the one sheet. Without it (tests, previews) the store
    /// asks for the default sets alone.
    struct HealthKitFeatureGates {
        /// Whether cycle tracking is available to this person.
        var includesCycle: @MainActor () -> Bool
        /// Whether the server-side `nutrients` module is known to be on.
        var nutrientsEnabled: @MainActor () -> Bool
        /// Whether the profile has no height, the one case height is read for.
        var profileHeightOpen: @MainActor () -> Bool = { false }
        /// Whether the mood diary is on; without it the mood type is not asked.
        var moodEnabled: @MainActor () -> Bool = { true }
        /// Runs after a collected sheet was answered, with the identifiers it
        /// asked for, so the feature importers pick up what was just allowed.
        var afterCollectedRequest: @MainActor (Set<String>) async -> Void = { _ in }
    }

#endif
