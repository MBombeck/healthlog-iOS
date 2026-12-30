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
                profileHeightOpen: { [weak self] in
                    self?.settingsStore.profileHeightIsOpen ?? false
                },
                moodEnabled: { [weak self] in
                    self?.moduleGate.isEnabled(.mood) ?? false
                },
                afterCollectedRequest: { [weak self] asked in
                    await self?.fillEmptyProfileHeight()
                    await self?.mirrorWaistHistory()
                    await self?.adoptCollectedSyncs(asked)
                    await self?.cycleStore.restartImporterAfterAuthorization()
                    await self?.nutrientDailySync?.triggerNutrientSync()
                }
            )
        }

        /// ECG and mood asked from the card start as they do after the first
        /// sheet (``FirstSheetSyncAdoption``); a type that was not in this
        /// request leaves its switch alone.
        private func adoptCollectedSyncs(_ asked: Set<String>) async {
            // The request needs a signed-in account, so an ECG has somewhere to go.
            let plan = FirstSheetSyncAdoption.plan(hasAuthenticatedServer: true)
            if plan.mood, asked.contains(HealthKitServer144Types.stateOfMindRuntimeIdentifier) {
                await moodHealthSyncStore.adoptFirstSheetGrant()
            }
            if plan.ecg, asked.contains(HKReadinessStore.ecgIdentifier) {
                await ecgHealthSyncStore.adoptFirstSheetGrant()
            }
        }

        /// #374: the waist values from before HealthLog was allowed to
        /// write them, once per account. Asks nothing and shows nothing.
        func mirrorWaistHistory() async {
            guard let healthKit, !DemoMode.isActive,
                  measurementsStore.lateMirrorHistoryIsDue(kind: .waistCircumference),
                  await hkReadinessStore.mayWrite(HKReadinessStore.waistIdentifier) else { return }
            measurementsStore.runLateMirrorHistoryIfNeeded(kind: .waistCircumference, healthKit: healthKit)
        }

        /// #297: an account without a height takes the newest one from
        /// Apple Health. Asks nothing and shows nothing.
        func fillEmptyProfileHeight() async {
            guard healthKit != nil, !DemoMode.isActive, hkReadinessStore.isConnected else { return }
            await settingsStore.fillEmptyHeight(from: ProfileHeight.latestInAppleHealth)
        }
    }
#endif
