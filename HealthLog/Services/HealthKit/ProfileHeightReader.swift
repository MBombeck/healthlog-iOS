import Foundation
#if canImport(HealthKit)
    import HealthKit
#endif

/// The body height for the profile, from Apple Health.
///
/// Height is a profile value, not a measurement: the server keeps the type
/// off the batch route (``HealthKitAcceptedTypes/deferredIdentifiers``), so
/// it is read here once, for an account without a height, and never sent as
/// a reading.
enum ProfileHeight {
    static let identifier = "HKQuantityTypeIdentifierHeight"

    /// What `profileSchema.heightCm` takes.
    static let range: ClosedRange<Double> = 50 ... 300

    /// Whole centimetres, the way the profile form stores a height. `nil` for
    /// a value the server would refuse.
    static func wholeCentimetres(_ centimetres: Double?) -> Int? {
        guard let centimetres, centimetres.isFinite, range.contains(centimetres) else { return nil }
        return Int(centimetres.rounded())
    }
}

#if canImport(HealthKit)
    extension ProfileHeight {
        /// The newest height in Apple Health in centimetres. `nil` without
        /// one and without read access; iOS does not say which of the two.
        static let latestInAppleHealth: @Sendable () async -> Double? = {
            await withCheckedContinuation { continuation in
                let query = HKSampleQuery(
                    sampleType: HKQuantityType(.height),
                    predicate: nil,
                    limit: 1,
                    sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)]
                ) { _, samples, _ in
                    let height = (samples?.first as? HKQuantitySample)?.quantity
                    continuation.resume(returning: height?.doubleValue(for: .meterUnit(with: .centi)))
                }
                HKHealthStore().execute(query)
            }
        }
    }
#endif
