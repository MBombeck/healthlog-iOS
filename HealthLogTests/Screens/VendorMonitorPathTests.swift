#if !SWIFT_PACKAGE
    import Foundation
    @testable import HealthLog
    import Testing

    /// **#317 — the vendor app to Apple Health path for any cuff.**
    ///
    /// The devices screen offers the path wherever the app reads Apple Health,
    /// and a measurement list's empty state names it for blood pressure only.
    @Suite("Vendor monitor path (#317)")
    struct VendorMonitorPathTests {
        @Test("offered where the app reads Apple Health, not on the iPad")
        func offeredWhereAppleHealthIsRead() {
            #expect(VendorMonitorPath.isOffered(readsAppleHealth: HealthKitAvailabilityPolicy(idiom: .phone).offersAuthorization))
            #expect(!VendorMonitorPath.isOffered(readsAppleHealth: HealthKitAvailabilityPolicy(idiom: .pad).offersAuthorization))
        }

        @Test("the empty-state hint is for blood pressure only", arguments: [MetricKind.bloodPressure, .weight, .pulse, .glucose])
        func hintOnlyForBloodPressure(kind: MetricKind) {
            #expect(VendorMonitorPath.showsEmptyStateHint(kind: kind, readsAppleHealth: true) == (kind == .bloodPressure))
            #expect(!VendorMonitorPath.showsEmptyStateHint(kind: kind, readsAppleHealth: false))
        }

        @Test("three steps, in order: measure, write, pick up")
        func threeSteps() {
            #expect(VendorMonitorPath.steps == [
                "devices.vendorApp.step.measure",
                "devices.vendorApp.step.write",
                "devices.vendorApp.step.pickUp"
            ])
        }
    }
#endif
