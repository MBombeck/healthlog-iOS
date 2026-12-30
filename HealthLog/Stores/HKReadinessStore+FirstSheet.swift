import Foundation
#if canImport(HealthKit)
    import HealthKit
#endif

// MARK: - The one Apple Health sheet and its catch-up for existing installs

#if canImport(HealthKit)
    extension HKReadinessStore {
        /// What the one sheet asks for: the default sets plus the feature
        /// types (``HealthKitFirstSheet``). iOS lists only what is still
        /// unanswered, so an installation that answered the default sets
        /// before sees just the types that joined since.
        func firstSheetTypes(
            for service: any HealthKitServiceProtocol
        ) -> (read: Set<HKObjectType>, write: Set<HKSampleType>) {
            guard let featureGates else {
                return (service.defaultReadTypes(), service.defaultWriteTypes())
            }
            let includingCycle = featureGates.includesCycle()
            return (
                service.defaultReadTypes().union(HealthKitFirstSheet.extraReadTypes(includingCycle: includingCycle)),
                service.defaultWriteTypes().union(HealthKitFirstSheet.extraWriteTypes(includingCycle: includingCycle))
            )
        }

        /// The feature types an existing installation may still owe an answer
        /// for: the nutrient types while the module is on, the cycle types
        /// while cycle tracking is available, height while the profile has
        /// none, waist for writing (#374), the workout distances
        /// (#377), and ECG and mood, which joined the first sheet after
        /// many had answered it. They join the announced types,
        /// so the dashboard card explains them and one sheet asks for all of
        /// them together; no screen asks for its own.
        ///
        /// A feature that is off is left alone: switching it on is the
        /// person's own act and asks there.
        func featureLateReadTypes() -> [LateReadType] {
            guard let featureGates else { return [] }
            var entries = [LateReadType(
                type: HKQuantityType(.waistCircumference),
                flagPrefix: Self.waistWriteRequestedKeyPrefix,
                serverAccepts: true,
                announced: true
            )]
            entries += HealthKitWorkoutDistanceTypes.identifiers.map { identifier in
                LateReadType(
                    type: HKObjectType.quantityType(forIdentifier: HKQuantityTypeIdentifier(rawValue: identifier)),
                    flagPrefix: Self.announcedReadRequestedKeyPrefix(for: identifier),
                    serverAccepts: true,
                    announced: true
                )
            }
            entries += [
                (HKObjectType.electrocardiogramType() as HKObjectType, true),
                (HKObjectType.stateOfMindType(), featureGates.moodEnabled())
            ].map { type, isOn in
                LateReadType(
                    type: type,
                    flagPrefix: Self.announcedReadRequestedKeyPrefix(for: type.identifier),
                    serverAccepts: isOn,
                    announced: true
                )
            }
            if featureGates.nutrientsEnabled() {
                let macrosAccepted = AppleHealthIngestCapability.isAvailable(.nutrientMacros, defaults: defaults)
                entries += HealthKitFirstSheetIdentifiers.nutrients.map { identifier in
                    LateReadType(
                        type: HKObjectType.quantityType(forIdentifier: HKQuantityTypeIdentifier(rawValue: identifier)),
                        flagPrefix: Self.announcedReadRequestedKeyPrefix(for: identifier),
                        serverAccepts: macrosAccepted || !HealthKitFirstSheetIdentifiers.nutrientMacros.contains(identifier),
                        announced: true
                    )
                }
            }
            if featureGates.includesCycle() {
                entries += CycleHealthKitImporter.readCategoryTypes().map { type in
                    LateReadType(
                        type: type,
                        flagPrefix: Self.cycleRequestedKeyPrefix(for: type.identifier),
                        serverAccepts: true,
                        announced: true
                    )
                }
            }
            if featureGates.profileHeightOpen() {
                entries.append(LateReadType(
                    type: HKQuantityType(.height),
                    flagPrefix: Self.announcedReadRequestedKeyPrefix(for: ProfileHeight.identifier),
                    serverAccepts: true,
                    announced: true
                ))
            }
            return entries
        }

        /// The share type asked together with a late read type: the cycle
        /// types, waist and mood are written as well as read. `nil` for
        /// everything else.
        func lateShareType(for flag: String, type: HKObjectType) -> HKSampleType? {
            guard flag.hasPrefix(Self.cycleRequestedKeyPrefix(for: type.identifier))
                || flag.hasPrefix(Self.waistWriteRequestedKeyPrefix)
                || type.identifier == HealthKitServer144Types.stateOfMindRuntimeIdentifier else { return nil }
            return type as? HKSampleType
        }

        /// Whether iOS lets HealthLog write this type now.
        func mayWrite(_ identifier: String) async -> Bool {
            guard let service = healthKit as? any HealthKitServiceProtocol else { return false }
            return await Self.readWriteStatuses(of: service)[identifier] == .sharingAuthorized
        }

        /// Waist was asked for reading in 1.4 under its own flag; sharing it is
        /// a second, later question.
        nonisolated static let waistWriteRequestedKeyPrefix = "hl.healthkit.lateRead2.waistWrite."

        /// The cycle flags have their own prefix: eleven cycle symptoms are
        /// also symptom-diary types, asked read-only under the announced key.
        nonisolated static func cycleRequestedKeyPrefix(for identifier: String) -> String {
            "hl.healthkit.lateRead2.cycle." + identifier + "."
        }

        /// The feature flags go with the user, like the announced ones.
        nonisolated static func clearFeatureReadFlags(for userId: String?, in defaults: UserDefaults) {
            let token = partitionToken(for: userId)
            for identifier in HealthKitFirstSheetIdentifiers.nutrients + [ProfileHeight.identifier]
                + HealthKitWorkoutDistanceTypes.identifiers
                + [ecgIdentifier, HealthKitServer144Types.stateOfMindRuntimeIdentifier]
            {
                defaults.removeObject(forKey: announcedReadRequestedKeyPrefix(for: identifier) + token)
            }
            defaults.removeObject(forKey: waistWriteRequestedKeyPrefix + token)
            for type in CycleHealthKitImporter.readCategoryTypes() {
                defaults.removeObject(forKey: cycleRequestedKeyPrefix(for: type.identifier) + token)
            }
        }
    }
#endif
