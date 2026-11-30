// A foreground on the sign-in screen touches no server.
//
// Device finding (1.7): every foreground on the sign-in screen sent
// `GET /api/mood-entries` and took a 401, every 15 to 35 seconds. The pass
// admitted `.moodRevalidate` on the coarse throttle alone, without the
// authentication gate its neighbours carry. The rule this suite pins is the
// general one, not the single member: a signed-out plan holds only members
// that work on the device, and running it sends nothing.

// swiftlint:disable force_unwrapping

#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    @Suite("Foreground pass while signed out", .serialized, .mockURLSession)
    struct ForegroundPassSignedOutTests {
        /// What a signed-out foreground may run: device-local work only.
        private static let deviceLocalMembers: Set<ForegroundMember> = [
            .focusFilter,
            .healthKitReadiness,
            .cycleGate,
            .swrCacheSweep,
            .doctorReportSweep
        ]

        private final class Wire: @unchecked Sendable {
            private let lock = NSLock()
            private var armed = false
            private var storage: [String] = []

            func arm() {
                lock.lock()
                armed = true
                lock.unlock()
            }

            func record(_ request: URLRequest) {
                lock.lock()
                defer { lock.unlock() }
                // The container's reachability probe (`/api/health`, no
                // credential, armed by `Reachability`) is infrastructure, not a
                // pass member, and may land at any time.
                guard armed, request.url?.path != "/api/health" else { return }
                storage.append("\(request.httpMethod ?? "?") \(request.url?.path ?? "?")")
            }

            var requests: [String] {
                lock.lock()
                defer { lock.unlock() }
                return storage
            }
        }

        @Test("Abgemeldet: der Plan enthält nur Schritte ohne Netz")
        @MainActor
        func signedOutPlanHoldsOnlyDeviceLocalMembers() {
            let container = Self.makeContainer()
            #expect(!container.authStore.phase.isAuthenticatedAccount)

            let plan = Self.makePlan(container)

            #expect(!plan.members.isEmpty, "the cheap window is open, so the plan is not empty")
            let networked = Set(plan.members).subtracting(Self.deviceLocalMembers)
            #expect(networked.isEmpty, "signed-out plan admits networked members: \(networked)")
            #expect(!plan.members.contains(.moodRevalidate))
        }

        @Test("Abgemeldet: ein ganzer Vordergrund-Pass sendet keine Anfrage")
        @MainActor
        func signedOutPassSendsNoRequest() async {
            let wire = Wire()
            MockURLProtocol.install { request in
                wire.record(request)
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"data":null,"error":"Unauthorized"}"#.utf8)
                )
            }
            let container = Self.makeContainer()
            let coordinator = ForegroundCoordinator(clock: Phase09ForegroundClock())

            wire.arm()
            let report = await coordinator.begin(Self.makePlan(container)).value

            #expect(report != nil, "the pass ran")
            #expect(wire.requests.isEmpty, "signed-out foreground sent \(wire.requests)")
        }

        @Test("Angemeldet: die Stimmungskarte wird weiter aufgefrischt")
        @MainActor
        func signedInPlanStillRevalidatesMood() {
            let container = Self.makeContainer()
            container.authStore.setPhaseForTesting(.authenticated(
                User(id: "owner-a", email: nil, username: nil, displayName: nil, createdAt: .now)
            ))

            #expect(Self.makePlan(container).members.contains(.moodRevalidate))
        }

        // MARK: - Harness

        @MainActor
        private static func makePlan(_ container: AppContainer) -> ForegroundPlan {
            ForegroundPassPlan.make(
                container: container,
                authStore: container.authStore,
                settings: container.settingsStore,
                hkReadiness: container.hkReadinessStore
            )
        }

        @MainActor
        private static func makeContainer() -> AppContainer {
            AppContainer(
                environment: AppEnvironment(
                    baseURL: URL(string: "https://signed-out.healthlog.local"),
                    bundleID: "dev.healthlog.app.tests",
                    appVersion: "0.0.0-test",
                    buildNumber: "0"
                ),
                keychain: InMemoryKeychain(),
                passkey: TestPasskeyService(),
                healthKit: MockHealthKitWriter(),
                apiSessionConfiguration: .mock()
            )
        }
    }

#endif
