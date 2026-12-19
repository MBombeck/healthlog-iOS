// App-target symbols (`HealthKitService` type sets); the SPM test build skips
// the file.
#if !SWIFT_PACKAGE && canImport(HealthKit)

    import HealthKit
    @testable import HealthLog
    import Testing

    /// **HealthLog #1741 — no child type reaches HealthKit without its parent.**
    ///
    /// HealthKit aborts the process (`_throwIfParentTypeNotRequestedForSharing`)
    /// when a request holds a child type without its parent. "Send routes"
    /// asked for the workout route alone and crashed on every tap in 302 and
    /// 328. These checks hold every type set the app hands to
    /// `requestAuthorization(toShare:read:)` to the parent rule.
    @Suite("#1741 — HealthKit child types travel with their parent")
    struct HealthKitParentTypesTests {
        private static func missingParents(in types: Set<some HKObjectType>) -> [String] {
            types.compactMap { type in
                guard let parent = HealthKitParentTypes.parent(of: type) else { return nil }
                return types.contains { ($0 as HKObjectType) == (parent as HKObjectType) } ? nil : type.identifier
            }
        }

        @Test("the route switch asks for the workout type next to the route")
        func routeSetCarriesWorkout() {
            let set = HealthKitService.workoutRouteReadTypes
            #expect(set.contains(HKSeriesType.workoutRoute()))
            #expect(set.contains(HKObjectType.workoutType()))
            #expect(Self.missingParents(in: set).isEmpty)
        }

        @Test("every shipped type set holds the parent of each child type in it")
        func shippedSetsAreClosed() {
            #expect(Self.missingParents(in: HealthKitService.defaultReadTypes).isEmpty)
            #expect(Self.missingParents(in: HealthKitService.defaultWriteTypes).isEmpty)
            #expect(Self.missingParents(in: HealthKitService.eventReadTypes).isEmpty)
            #expect(Self.missingParents(in: HealthKitService.workoutRouteReadTypes).isEmpty)
        }

        @Test("closing adds the parents to share and read sets, and leaves other types alone")
        func closingAddsParents() {
            let route = HKSeriesType.workoutRoute()
            let heartbeat = HKSeriesType.heartbeat()
            let read = HealthKitParentTypes.closing(Set<HKObjectType>([route, heartbeat]))
            #expect(read.contains(HKObjectType.workoutType()))
            #expect(read.contains(HKQuantityType(.heartRateVariabilitySDNN)))
            #expect(Self.missingParents(in: read).isEmpty)

            let share = HealthKitParentTypes.closing(Set<HKSampleType>([route]))
            #expect(share == [route, HKObjectType.workoutType()])

            let plain = Set<HKObjectType>([HKQuantityType(.bodyMass), HKObjectType.workoutType()])
            #expect(HealthKitParentTypes.closing(plain) == plain)
        }
    }

#endif
