#if canImport(HealthKit)
    import Foundation
    import HealthKit

    extension HealthKitSampleDetails {
        /// Every row made from one sample passes here on its way out: the
        /// reading's zone (#181), its origin (#295) and, on glucose, the
        /// time around a meal (#296). Each field only while the server
        /// names its capability, so an older server gets the row it always got.
        static func stamp(
            _ entries: [HealthKitBatchEntryDTO],
            from sample: HKSample,
            defaults: UserDefaults = .standard
        ) -> [HealthKitBatchEntryDTO] {
            let rows = HealthKitReadingTimeZone.stamp(entries, from: sample, defaults: defaults)
            guard !rows.isEmpty else { return rows }
            let sendsOrigin = KnownServerVersion.hasCapability(originCapability, defaults: defaults)
            let mealTime = KnownServerVersion.hasCapability(mealTimeCapability, defaults: defaults) ? mealTime(of: sample) : nil
            guard sendsOrigin || mealTime != nil else { return rows }
            return rows.map { row in
                var row = row
                if sendsOrigin { setOrigin(of: sample, on: &row) }
                row.glucoseMealTime = mealTime
                return row
            }
        }

        static func stamp(
            _ entry: HealthKitBatchEntryDTO?,
            from sample: HKSample,
            defaults: UserDefaults = .standard
        ) -> HealthKitBatchEntryDTO? {
            guard let entry else { return nil }
            return stamp([entry], from: sample, defaults: defaults).first
        }

        private static func setOrigin(of sample: HKSample, on row: inout HealthKitBatchEntryDTO) {
            row.sourceBundleId = bundleID(sample.sourceRevision.source.bundleIdentifier)
            row.deviceManufacturer = deviceText(sample.device?.manufacturer)
            row.deviceModel = deviceText(sample.device?.model)
            row.recordingMethod = recordingMethod(
                typeIdentifier: sample.sampleType.identifier,
                wasUserEntered: sample.metadata?[HKMetadataKeyWasUserEntered] as? Bool,
                hasDevice: sample.device != nil
            )
        }

        private static func mealTime(of sample: HKSample) -> HealthKitGlucoseMealTime? {
            guard sample.sampleType.identifier == HKQuantityTypeIdentifier.bloodGlucose.rawValue else { return nil }
            return mealTime(rawValue: (sample.metadata?[HKMetadataKeyBloodGlucoseMealTime] as? NSNumber)?.intValue)
        }

        /// The metadata of a glucose value written to Apple Health: the two
        /// contexts it has a word for, nothing for any other time of day.
        static func mealTimeMetadata(for context: GlucoseContext?) -> [String: Any] {
            switch context {
            case .fasting: [HKMetadataKeyBloodGlucoseMealTime: HKBloodGlucoseMealTime.preprandial.rawValue]
            case .afterMeal: [HKMetadataKeyBloodGlucoseMealTime: HKBloodGlucoseMealTime.postprandial.rawValue]
            case .random, .bedtime, nil: [:]
            }
        }
    }
#endif
