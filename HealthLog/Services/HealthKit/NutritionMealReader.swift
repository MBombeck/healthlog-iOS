import Foundation
#if canImport(HealthKit)
    import HealthKit
#endif

#if canImport(HealthKit)

    /// Reads meals from Apple Health: food correlations and the dietary
    /// samples that sit in no correlation.
    ///
    /// Asks for nothing: HealthKit refuses an authorization request for a
    /// correlation type, and the dietary read types are the ones the nutrient
    /// day totals already asked for (first sheet, or "allow new data types").
    /// A correlation comes back with the members HealthLog may read. A fresh
    /// `HKHealthStore` per call keeps the reader free of non-`Sendable` state.
    struct NutritionMealReader: NutritionMealReading {
        private static let correlationLabel = "nutrition.mealCorrelation"
        private static let looseLabel = "nutrition.mealLoose"

        /// HealthLog's own writes are never someone's meal.
        let ownBundlePrefix = Bundle.main.bundleIdentifier ?? "dev.healthlog.app"

        private var foodType: HKCorrelationType {
            HKCorrelationType(.food)
        }

        private static var dietaryTypes: [HKQuantityType] {
            NutritionMealMapping.catalogByIdentifier.keys.sorted().map {
                HKQuantityType(HKQuantityTypeIdentifier(rawValue: $0))
            }
        }

        func correlationChanges(after anchor: Data?, limit: Int) async throws -> FoodCorrelationPage {
            let start = HealthKitAnchorArchive.decodeAnchor(anchor, label: Self.correlationLabel)
            let descriptor = HKQueryDescriptor(sampleType: foodType, predicate: nil)
            let read = try await anchored([descriptor], anchor: start, limit: limit)
            return FoodCorrelationPage(
                correlations: read.samples.compactMap { ($0 as? HKCorrelation).flatMap(record(from:)) },
                deleted: read.deleted.map(\.uuid),
                anchor: HealthKitAnchorArchive.encodeAnchor(read.anchor, label: Self.correlationLabel) ?? anchor,
                read: read.samples.count + read.deleted.count
            )
        }

        func correlations(withIDs ids: [UUID]) async throws -> [FoodCorrelationRecord] {
            guard !ids.isEmpty else { return [] }
            let descriptor = HKQueryDescriptor(sampleType: foodType, predicate: HKQuery.predicateForObjects(with: Set(ids)))
            return try await samples([descriptor]).compactMap { ($0 as? HKCorrelation).flatMap(record(from:)) }
        }

        func looseChanges(after anchor: Data?, since: Date, limit: Int) async throws -> LooseSamplePage {
            let start = HealthKitAnchorArchive.decodeAnchor(anchor, label: Self.looseLabel)
            let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                HKQuery.predicateForObjectsWithNoCorrelation(),
                HKQuery.predicateForSamples(withStart: since, end: nil, options: .strictStartDate)
            ])
            let descriptors = Self.dietaryTypes.map { HKQueryDescriptor(sampleType: $0, predicate: predicate) }
            let read = try await anchored(descriptors, anchor: start, limit: limit)
            return LooseSamplePage(
                samples: read.samples.compactMap(dietarySample(from:)),
                deleted: read.deleted.map(\.uuid),
                anchor: HealthKitAnchorArchive.encodeAnchor(read.anchor, label: Self.looseLabel) ?? anchor,
                read: read.samples.count + read.deleted.count
            )
        }

        func looseSamples(from: Date, to: Date) async throws -> [DietaryMealSample] {
            let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                HKQuery.predicateForObjectsWithNoCorrelation(),
                HKQuery.predicateForSamples(withStart: from, end: to, options: [.strictStartDate, .strictEndDate])
            ])
            let descriptors = Self.dietaryTypes.map { HKQueryDescriptor(sampleType: $0, predicate: predicate) }
            return try await samples(descriptors).compactMap(dietarySample(from:))
        }

        // MARK: - Mapping

        private func record(from correlation: HKCorrelation) -> FoodCorrelationRecord? {
            guard !isOwn(correlation) else { return nil }
            return FoodCorrelationRecord(
                id: correlation.uuid,
                start: correlation.startDate,
                end: correlation.endDate,
                foodType: correlation.metadata?[HKMetadataKeyFoodType] as? String,
                mealType: Self.mealWord(correlation.metadata),
                members: correlation.objects.compactMap(dietarySample(from:))
            )
        }

        private func dietarySample(from sample: HKSample) -> DietaryMealSample? {
            guard let quantity = sample as? HKQuantitySample, !isOwn(sample),
                  let item = NutritionMealMapping.catalogByIdentifier[quantity.quantityType.identifier],
                  let unit = HealthKitStatisticsService.hkUnit(forWireUnit: item.unit),
                  quantity.quantity.is(compatibleWith: unit) else { return nil }
            return DietaryMealSample(
                id: quantity.uuid,
                code: item.code,
                amount: quantity.quantity.doubleValue(for: unit),
                start: quantity.startDate,
                end: quantity.endDate,
                sourceBundle: quantity.sourceRevision.source.bundleIdentifier,
                foodType: quantity.metadata?[HKMetadataKeyFoodType] as? String,
                mealType: Self.mealWord(quantity.metadata)
            )
        }

        private func isOwn(_ sample: HKSample) -> Bool {
            sample.sourceRevision.source.bundleIdentifier.hasPrefix(ownBundlePrefix)
        }

        private static func mealWord(_ metadata: [String: Any]?) -> String? {
            guard let metadata else { return nil }
            return NutritionMealMapping.mealTypeMetadataKeys.lazy.compactMap { metadata[$0] as? String }.first
        }

        // MARK: - Queries

        private struct AnchoredRead {
            let samples: [HKSample]
            let deleted: [HKDeletedObject]
            let anchor: HKQueryAnchor?
        }

        private func anchored(
            _ descriptors: [HKQueryDescriptor],
            anchor: HKQueryAnchor?,
            limit: Int
        ) async throws -> AnchoredRead {
            let store = HKHealthStore()
            return try await withCheckedThrowingContinuation { continuation in
                let query = HKAnchoredObjectQuery(
                    queryDescriptors: descriptors,
                    anchor: anchor,
                    limit: limit
                ) { _, samples, deleted, newAnchor, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: AnchoredRead(samples: samples ?? [], deleted: deleted ?? [], anchor: newAnchor))
                    }
                }
                store.execute(query)
            }
        }

        private func samples(_ descriptors: [HKQueryDescriptor]) async throws -> [HKSample] {
            let store = HKHealthStore()
            return try await withCheckedThrowingContinuation { continuation in
                let query = HKSampleQuery(queryDescriptors: descriptors, limit: HKObjectQueryNoLimit) { _, samples, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: samples ?? [])
                    }
                }
                store.execute(query)
            }
        }
    }

#endif
