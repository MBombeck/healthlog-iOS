// App-target symbols (`AppRouter`, `RootLaunchSequence`) aren't in the SPM
// library; skip under the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// **A tap that starts the app opens its destination first.** It used to
    /// wait at the end of the chain that loads the profile, the module map and
    /// the launch gates, so with an unreachable server the dose card opened
    /// after half a minute.
    @MainActor
    @Suite("What was asked for opens before the app loads")
    struct RootLaunchSequenceTests {
        private static let user = User(id: "owner-a", email: nil, username: nil, displayName: nil, createdAt: .now)

        @Test("the dose card opens while the server stays silent, and never before the unlock")
        func parkedRouteOpensBeforeTheLoads() async {
            let router = AppRouter()
            router.apply(.medicationDue(id: "med_1", slot: nil), isAuthenticated: false)
            #expect(router.pendingRoute != nil, "parked until the session is known")

            let faceID = Phase09Gate()
            let server = Phase09Gate()
            let steps = Phase09Counter()
            let launch = Task {
                await RootLaunchSequence.run(
                    unlock: { await faceID.wait() },
                    openRequested: {
                        router.consumePendingRoute()
                        steps.record("opened")
                    },
                    load: { await server.wait() }
                )
            }

            #expect(await phase09AwaitCondition { faceID.arrivalCount == 1 })
            #expect(steps.invocations.isEmpty, "nothing opens behind the lock")
            #expect(router.pendingMedicationLanding == nil)

            faceID.open()
            #expect(await phase09AwaitCondition { server.arrivalCount == 1 }, "the loads have begun")
            #expect(!server.isOpen, "and the server has not answered")
            #expect(router.selectedTab == .meds)
            #expect(router.pendingMedicationLanding?.medicationId == "med_1")

            server.open()
            await launch.value
            #expect(steps.count == 1)
        }

        // MARK: The module map before `/api/auth/me`

        @Test("before the first load the last known map decides, afterwards the loaded one")
        func lastKnownMapDecides() {
            let off = ["mood": false]
            #expect(!ModuleSurfaceChange.isEnabled(.mood, loaded: nil, lastKnown: off))
            #expect(ModuleSurfaceChange.isEnabled(.mood, loaded: ["mood": true], lastKnown: off))
            #expect(!ModuleSurfaceChange.isEnabled(.mood, loaded: off, lastKnown: nil))
            #expect(ModuleSurfaceChange.isEnabled(.mood, loaded: nil, lastKnown: nil), "nothing known: on, as ever")
        }

        @Test("a mood link to a switched-off module lands on Today with the notice, not in the entry sheet")
        func switchedOffModuleStaysShut() {
            let router = AppRouter()
            router.isModuleEnabled = {
                ModuleSurfaceChange.isEnabled($0, loaded: nil, lastKnown: ["mood": false])
            }
            router.apply(.mood, isAuthenticated: false)
            router.consumePendingRoute()
            #expect(router.selectedTab == .home)
            #expect(router.consumeShellRequests().isEmpty)
        }

        @Test("a sign-out before the first load still tells whoever keeps the last known map")
        func signOutReachesTheKeepersOfTheMap() {
            let gate = ModuleGate()
            var kept: [String: Bool]? = ["mood": false]
            gate.observeModules { _, new in kept = new }
            gate.clearOnLogout()
            #expect(kept == nil, "the next account is not gated by this one's map")
        }

        // MARK: The capture marker

        private static func makeStore() -> CaptureRequestStore {
            CaptureRequestStore(
                url: FileManager.default.temporaryDirectory
                    .appendingPathComponent("root-launch-\(UUID().uuidString).json")
            )
        }

        @Test("the first .active of a cold start leaves the marker, the sign-in takes it once")
        func markerOutlivesTheUnknownPhase() throws {
            let store = Self.makeStore()
            try store.write(CaptureRequestStore.Request(requestedAt: .now, surface: .mood))

            #expect(RootLaunchSequence.captureRequest(phase: .unknown, store: store) == nil)
            #expect(RootLaunchSequence.captureRequest(phase: .authenticated(Self.user), store: store)?.surface == .mood)
            #expect(RootLaunchSequence.captureRequest(phase: .authenticated(Self.user), store: store) == nil)
        }

        @Test("a marker written while nobody is signed in is dropped")
        func markerWithoutASessionIsDropped() throws {
            let store = Self.makeStore()
            try store.write(CaptureRequestStore.Request(requestedAt: .now, surface: .capture))

            #expect(RootLaunchSequence.captureRequest(phase: .unauthenticated, store: store) == nil)
            #expect(RootLaunchSequence.captureRequest(phase: .authenticated(Self.user), store: store) == nil)
        }

        // MARK: Wiring

        @Test("the root opens what was asked for nowhere else than ahead of the loads")
        func rootUsesTheSequence() throws {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let source = try String(
                contentsOf: root.appendingPathComponent("HealthLog/App/RootView.swift"),
                encoding: .utf8
            )
            let calls = source.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0 == "consumePendingDeepLinkIfAuthenticated()" }
            #expect(calls.count == 1)
            let run = try #require(source.range(of: "await RootLaunchSequence.run("))
            let open = try #require(source.range(of: "openRequested: {", range: run.upperBound ..< source.endIndex))
            let call = try #require(source.range(of: "consumePendingDeepLinkIfAuthenticated()", range: open.upperBound ..< source.endIndex))
            let load = try #require(source.range(of: "load: {", range: open.upperBound ..< source.endIndex))
            #expect(call.lowerBound < load.lowerBound)
        }
    }

#endif
