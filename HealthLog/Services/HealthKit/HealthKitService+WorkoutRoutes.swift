import Foundation
#if canImport(HealthKit)
    import HealthKit
#endif

#if canImport(HealthKit)

    /// **The workout-route read permission.**
    ///
    /// Asked in exactly one place: the moment the person turns "Send routes"
    /// on under Settings, Apple Health, Advanced. Never in the first sheet
    /// (``HealthKitService/workoutRouteReadTypes`` stays out of
    /// ``HealthKitService/defaultReadTypes``), never by the late-read pass
    /// after an update, never in the background. Read-only.
    public extension HealthKitService {
        func requestWorkoutRouteAuthorization() async throws {
            // The demonstration asks Apple Health for nothing.
            guard !DemoMode.isActive else { return }
            try await store.requestAuthorization(
                toShare: [],
                read: HealthKitParentTypes.closing(Self.workoutRouteReadTypes)
            )
        }
    }

#endif
