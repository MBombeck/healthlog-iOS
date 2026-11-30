import Foundation

#if canImport(HealthKit)
    extension AppContainer {
        /// Tells the readiness store which feature types ride the one Apple
        /// Health sheet for this person: the cycle types where the cycle gate
        /// is open, and, for an installation that answered the sheet before,
        /// the nutrient types while the module is known to be on.
        func wireHealthKitFeatureGates() {
            hkReadinessStore.featureGates = HealthKitFeatureGates(
                includesCycle: { [weak self] in
                    self?.cycleGate.isCycleTrackingAvailable ?? false
                },
                // The module map fails open elsewhere; a question to the
                // person waits for the server's own "on".
                nutrientsEnabled: { [weak self] in
                    self?.moduleGate.modules?[ModuleKey.nutrients.wireKey] == true
                },
                afterCollectedRequest: { [weak self] in
                    await self?.cycleStore.restartImporterAfterAuthorization()
                    await self?.nutrientDailySync?.triggerNutrientSync()
                }
            )
        }
    }
#endif
