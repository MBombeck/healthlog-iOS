import Foundation
#if canImport(HealthKit)
    import HealthKit
#endif

#if canImport(HealthKit)

    /// **Types HealthKit only grants together with their parent (HealthLog #1741).**
    ///
    /// `requestAuthorization(toShare:read:)` validates every request
    /// (`-[HKHealthStoreImplementation _throwIfParentTypeNotRequestedForSharing:types:]`)
    /// and raises an Objective-C exception when a child type comes without
    /// its parent in the same set. Swift cannot catch it, the process aborts.
    /// That is how "Send routes" crashed in 1.5.0 (302) and 1.7.0 (328): the
    /// switch asked to read `workoutRoute` alone (TestFlight crash logs of
    /// 14 and 30 November 2026).
    ///
    /// Every type set handed to HealthKit therefore goes through
    /// ``closing(_:)``, which adds the parent of each child type it holds.
    enum HealthKitParentTypes {
        /// The parent HealthKit requires next to `type`, `nil` for a type
        /// without one.
        ///
        /// - A workout route belongs to a workout.
        /// - A heartbeat series belongs to a heart rate variability sample.
        ///   Nothing requests it today; it is listed so the first request that
        ///   does cannot crash the same way.
        static func parent(of type: HKObjectType) -> HKSampleType? {
            if type == HKSeriesType.workoutRoute() {
                return HKObjectType.workoutType()
            }
            if type == HKSeriesType.heartbeat() {
                return HKQuantityType(.heartRateVariabilitySDNN)
            }
            return nil
        }

        /// `types` plus the parent of every child type in it.
        static func closing<T: HKObjectType>(_ types: Set<T>) -> Set<T> {
            var closed = types
            for type in types {
                if let parent = parent(of: type) as? T {
                    closed.insert(parent)
                }
            }
            return closed
        }
    }

#endif
