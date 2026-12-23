// Hosts the real app root in the test scene; the SPM library build has no
// app scene and no hermetic fixtures.
#if !SWIFT_PACKAGE && canImport(UIKit) && DEBUG

    import Foundation
    @testable import HealthLog
    import SwiftUI
    import Testing

    /// **What a cold launch asks the server for, and what Insights adds
    /// (#204).**
    ///
    /// The real ``RootView`` on the ``ScreenBudgetRig``: the session
    /// bootstrap, the launch gates, the warm-ups `HealthLogApp` starts after
    /// the bootstrap (``AppContainer/warmCachesAfterLaunch()``) and Home as
    /// the first tab, against an empty cache. Then the Insights tab is opened
    /// for the first time.
    ///
    /// The production logs of an app open showed `mood/insights` three times
    /// and `auth/me`, `dashboard/snapshot` and `insights/comprehensive` twice
    /// each. The contract: every route at most once per event, with the
    /// exceptions named in ``allowedTwice``. The numbers are printed
    /// (`LAUNCH-BUDGET`), so a regression names the route that came back.
    @MainActor
    @Suite("A cold launch and the first Insights open stay inside their budget", .serialized, .mockURLSession)
    struct AppLaunchRequestBudgetTests {
        /// The most a cold launch on Home may ask for. Measured 30 (#204,
        /// 06.12.): 31 before, the medication list layout was read twice.
        /// 31 since #303: the medications store reads the reminder
        /// thresholds once, at most every six hours.
        static let launchBudget = 31
        /// The most the first Insights open after a launch may ask for.
        /// Measured 17: 20 before, the launch's targets, device events and
        /// list layout were read a second time.
        static let insightsAfterLaunchBudget = 17

        /// Routes one event may ask for twice, and why. Empty: none.
        static let allowedTwice: [String: String] = [:]

        /// The interface language the server does not know yet is written
        /// once (`PUT /api/auth/me/locale`). A write ends the shared
        /// `/api/auth/me` answer on purpose (``AuthMeSnapshot``), so `/me` is
        /// read again after it: that write and that one read are the
        /// exception, and only on a launch that sent the write.
        static let localeWrite = "PUT /api/auth/me/locale"

        @Test("a cold launch and the first Insights open ask for no route twice")
        func launchThenInsights() async throws {
            let lockWas = LockSetting()
            let rig = try await ScreenBudgetRig(bare: true, beforeHosting: { container in
                // The app lock would hold the shell behind a biometric
                // prompt nobody answers here.
                lockWas.value = container.settingsStore.biometricLockEnabled
                container.settingsStore.biometricLockEnabled = false
                await container.warmCachesAfterLaunch()
            }, screen: { RootView(initiallyLocked: false) })
            defer {
                rig.container.settingsStore.biometricLockEnabled = lockWas.value
                rig.tearDown()
            }
            let router = rig.container.appRouter

            // Home has loaded once its tiles' fan-out settled.
            let launch = try await rig.measureOpen("launch") { $0.container.dashboardStore.fanOutSettledAt != nil }
            #expect(
                launch.requests.contains { $0.hasPrefix("GET /api/dashboard") },
                "Home never loaded: the shell was not reached"
            )
            let insights = try await rig.measure("open Insights") { router.selectedTab = .insights }
            rig.printReport("LAUNCH-BUDGET")

            let wroteLocale = launch.requests.contains(Self.localeWrite)
            let launchCount = launch.requests.count - (wroteLocale ? 2 : 0)
            #expect(launchCount <= Self.launchBudget, "the launch asked \(launch.requests.count) times")
            #expect(
                insights.requests.count <= Self.insightsAfterLaunchBudget,
                "Insights after the launch asked \(insights.requests.count) times"
            )
            for (event, cost) in [("launch", launch), ("open Insights", insights)] {
                let twice = cost.repeated.filter { route in
                    Self.allowedTwice[route] == nil && !(wroteLocale && route == "GET /api/auth/me"
                        && cost.requests.count { $0 == route } == 2)
                }
                #expect(twice.isEmpty, "\(event) asked more than once for \(twice)")
            }
            // What the launch loaded, Insights does not ask for again.
            let reasked = Set(insights.requests).intersection(launch.requests)
                .filter { Self.allowedTwice[$0] == nil }
            #expect(reasked.isEmpty, "Insights asked again for what the launch loaded: \(reasked.sorted())")
        }
    }

    /// The app lock setting as the test host had it, restored afterwards.
    @MainActor
    private final class LockSetting {
        var value = false
    }

#endif
