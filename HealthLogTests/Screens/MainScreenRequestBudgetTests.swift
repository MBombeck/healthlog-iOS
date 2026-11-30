// Hosts real screens in the test scene; the SPM library build has no app
// scene and no hermetic fixtures.
#if !SWIFT_PACKAGE && canImport(UIKit) && DEBUG

    import Foundation
    @testable import HealthLog
    import SwiftUI
    import Testing

    /// **The request budget of every main screen (#204).**
    ///
    /// The class of fault, not one screen: a screen that asks the server
    /// again for what it loaded seconds ago because it came back on screen,
    /// and a screen that asks for the same route several times at once. Each
    /// main screen is opened on the ``ScreenBudgetRig``, left and returned
    /// to, sent to the background and brought forward, and held to:
    ///
    /// - no single request more than ``routeCap`` times per event,
    /// - a bounded number of requests to open,
    /// - on a return and on a foreground, only the routes the screen is
    ///   meant to renew (today's doses, for one), each at most once.
    ///
    /// A new screen that reloads on appearance, or a new read without a
    /// cache in front of it, fails here with the route's name.
    @MainActor
    @Suite("Main screens stay inside their request budget", .serialized, .mockURLSession)
    struct MainScreenRequestBudgetTests {
        /// The most identical requests one event may send.
        static let routeCap = 2

        struct Screen: Sendable, CustomTestStringConvertible {
            let name: String
            /// The most the first opening may ask for, cold.
            let openBudget: Int
            /// Route prefixes a return or a foreground may renew, once each.
            let renewedOnReturn: [String]
            let build: @MainActor @Sendable () -> AnyView

            var testDescription: String {
                name
            }
        }

        nonisolated static let screens: [Screen] = [
            Screen(name: "home", openBudget: 30, renewedOnReturn: []) { AnyView(DashboardScreen()) },
            Screen(
                name: "medications",
                openBudget: 8,
                // Today's doses are confirmed against the server on every
                // appearance and foreground, on purpose (dose truth, 1.7).
                renewedOnReturn: ["GET /api/medications"]
            ) { AnyView(MedicationsScreen()) },
            Screen(name: "more", openBudget: 3, renewedOnReturn: []) { AnyView(MoreScreen()) },
            Screen(name: "settings", openBudget: 7, renewedOnReturn: []) {
                AnyView(NavigationStack { SettingsScreen() })
            },
            Screen(name: "timeline", openBudget: 3, renewedOnReturn: []) {
                AnyView(NavigationStack { TimelineScreen() })
            },
            Screen(name: "measurements", openBudget: 4, renewedOnReturn: []) {
                AnyView(NavigationStack { MeasurementListScreen(kind: .weight) })
            },
            Screen(name: "checkups", openBudget: 6, renewedOnReturn: []) {
                AnyView(NavigationStack { MeasurementRemindersScreen() })
            }
        ]

        @Test("open, return and foreground", arguments: screens)
        func budget(_ screen: Screen) async throws {
            let rig = try await ScreenBudgetRig { screen.build() }
            defer { rig.tearDown() }
            let walk = try await rig.walkTab()
            rig.printReport("SCREEN-BUDGET \(screen.name)")

            #expect(
                walk.open.requests.count <= screen.openBudget,
                "\(screen.name) asked \(walk.open.requests.count) times to open"
            )
            for (event, cost) in [("open", walk.open), ("return", walk.tabReturn), ("foreground", walk.foreground)] {
                let over = cost.grouped.filter { $0.1 > Self.routeCap }.map(\.0)
                #expect(over.isEmpty, "\(screen.name), \(event): more than \(Self.routeCap) times \(over)")
            }
            for (event, cost) in [("return", walk.tabReturn), ("foreground", walk.foreground)] {
                let unexpected = cost.requests.filter { request in
                    !screen.renewedOnReturn.contains { request.hasPrefix($0) }
                }
                #expect(unexpected.isEmpty, "\(screen.name), \(event) reloaded \(Set(unexpected).sorted())")
            }
        }

        /// #204: the first opening started two loads (the appearance and
        /// the forced dose check), and each read the list layout.
        @Test("Medications reads its list layout once per appearance")
        func medicationsLayoutOncePerAppearance() async throws {
            let rig = try await ScreenBudgetRig { MedicationsScreen() }
            defer { rig.tearDown() }
            let walk = try await rig.walkTab()
            rig.printReport("SCREEN-BUDGET medications layout")
            #expect(walk.open.requests.contains("GET /api/medications/layout"), "the layout was never read")
            for (event, cost) in [("open", walk.open), ("return", walk.tabReturn), ("foreground", walk.foreground)] {
                let reads = cost.requests.count { $0 == "GET /api/medications/layout" }
                #expect(reads <= 1, "\(event): \(reads) layout reads")
            }
        }

        /// #204: Home writes its widget layout only where the defaults
        /// migration changes it, once per device, never on a plain opening.
        @Test("Opening Home writes the widget layout only for a real change")
        func homeWritesLayoutOnlyOnChange() async throws {
            let key = DashboardLayoutStore.defaultsMigrationKey
            let previous = UserDefaults.standard.object(forKey: key)
            defer {
                if let previous { UserDefaults.standard.set(previous, forKey: key) } else {
                    UserDefaults.standard.removeObject(forKey: key)
                }
            }
            UserDefaults.standard.set(false, forKey: key)
            let write = "PUT /api/dashboard/widgets"

            let first = try await ScreenBudgetRig { DashboardScreen() }
            let walk = try await first.walkTab()
            first.printReport("SCREEN-BUDGET home layout first")
            first.tearDown()
            #expect(walk.open.requests.count { $0 == write } <= 1, "the first opening wrote the layout more than once")
            #expect(!walk.tabReturn.requests.contains(write), "a return wrote the layout")
            #expect(!walk.foreground.requests.contains(write), "a foreground wrote the layout")

            let second = try await ScreenBudgetRig { DashboardScreen() }
            defer { second.tearDown() }
            let reopen = try await second.measureOpen()
            second.printReport("SCREEN-BUDGET home layout second")
            #expect(!reopen.requests.contains(write), "a second opening wrote the unchanged layout")
        }

        /// Server 1.50 (`measurements.series-kinds`): the tiles' series of
        /// one window go out together instead of one request per tile.
        @Test("Home sends its tile series in one request where the server offers it")
        func homeBatchesSeries() async throws {
            let single = try await seriesRequestsToOpenHome(features: [])
            let batched = try await seriesRequestsToOpenHome(features: [ServerFeatureKey.seriesKinds.rawValue])
            #expect(batched.contains { $0.contains("kinds=") }, "no batched request went out: \(batched)")
            #expect(batched.count < single.count, "batching sent \(batched.count) series requests, single \(single.count)")
            #expect(batched.count <= 3, "Home asked for series \(batched.count) times: \(batched)")
        }

        private func seriesRequestsToOpenHome(features: [String]) async throws -> [String] {
            let rig = try await ScreenBudgetRig(features: features) { DashboardScreen() }
            defer { rig.tearDown() }
            let open = try await rig.measureOpen()
            rig.printReport("SCREEN-BUDGET home series \(features.isEmpty ? "single" : "batched")")
            return open.requests.filter { $0.contains("/api/measurements/series") }
        }
    }

#endif
