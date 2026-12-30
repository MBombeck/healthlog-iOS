// swiftlint:disable force_unwrapping

// App-target symbols (`AppContainer`) aren't in the SPM library; skip under the
// SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Synchronization
    import Testing

    /// **A 401 starts the sign-out and never waits for it.**
    ///
    /// The sign-out cancels the loads of the leaving account and waits for
    /// their end. When one of those loads met the final 401 first, each waited
    /// for the other: nothing was cleared, the sign-in page never came, and
    /// the latch dropped every later 401.
    @MainActor
    @Suite("A 401 signs out from inside any load", .serialized, .mockURLSession)
    struct UnauthorizedSignOutTests {
        // MARK: The whole path, from the request to the sign-in page

        /// The retained loads of the measurements store, which the sign-out
        /// drains without a limit.
        enum OwnedLoad: String, CaseIterable, Sendable {
            case historicalBackfill
            case seriesHydration
            case latestPageMirror
        }

        @Test("the session ends although an owned load met the 401 first", arguments: OwnedLoad.allCases)
        func ownedLoadMeetsTheRefusal(load: OwnedLoad) async throws {
            let keychain = InMemoryKeychain()
            try keychain.setString("bearer-a", forKey: KeychainKey.authToken)
            try keychain.setString("refresh-a", forKey: KeychainKey.refreshToken)
            try keychain.setString("owner-a", forKey: KeychainKey.userID)
            try keychain.setString("device-a", forKey: KeychainKey.deviceID)
            MockURLProtocol.install { request in
                (
                    HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"data":null,"error":"Invalid token","meta":{"errorCode":"auth.refresh.invalid"}}"#.utf8)
                )
            }
            let container = AppContainer(
                environment: AppEnvironment(
                    baseURL: URL(string: "https://signed-out-elsewhere.healthlog.local"),
                    bundleID: "dev.healthlog.app.tests",
                    appVersion: "0.0.0-test",
                    buildNumber: "0"
                ),
                keychain: keychain,
                passkey: TestPasskeyService(),
                healthKit: MockHealthKitWriter(),
                apiSessionConfiguration: .mock()
            )
            #expect(container.unauthorizedRef.backgroundLease is UIKitBackgroundExecutionLease)
            container.authStore.setPhaseForTesting(.authenticated(
                User(id: "owner-a", email: nil, username: nil, displayName: nil, createdAt: .now)
            ))

            let api = container.api
            let owned = Task {
                let page: APIRequest<EmptyPayload> = .get("/api/measurements")
                _ = try? await api.send(page)
            }
            switch load {
            case .historicalBackfill: container.measurementsStore.historicalBackfillTask = owned
            case .seriesHydration: container.measurementsStore.seriesHydrationTask = owned
            case .latestPageMirror: container.measurementsStore.latestPageMirrorTask = owned
            }

            // Looked at, never awaited: two tasks that wait for each other
            // fail here instead of hanging the suite.
            let authStore = container.authStore
            #expect(
                await phase09AwaitCondition(timeout: .seconds(10)) { await MainActor.run { authStore.phase == .unauthenticated } },
                "the sign-out waits for the load that started it"
            )
            #expect(keychain.getString(forKey: KeychainKey.authToken) == nil)
        }

        // MARK: The latch

        @Test("the caller goes on while the sign-out runs, and further 401s start no second one")
        func announceDoesNotWait() async throws {
            let ref = UnauthorizedHandlerRef()
            let gate = Phase09Gate()
            let signOuts = Phase09Counter()
            ref.set {
                signOuts.record("start")
                await gate.wait()
            }

            let signOut = try #require(await ref.announce())
            #expect(await ref.announce() == nil, "one is running")
            gate.open()
            await signOut.value
            #expect(signOuts.count == 1)

            await ref.invoke()
            #expect(signOuts.count == 2, "the next session can end as well")
        }

        @Test("a declined 401 (a mistyped password) does not shut the latch for the session after it")
        func declinedRefusalKeepsTheLatchOpen() async {
            let ref = UnauthorizedHandlerRef()
            let signedIn = SignedIn()
            let signOuts = Phase09Counter()
            ref.set(endsSession: { signedIn.value.withLock { $0 } }, { signOuts.record("signOut") })

            #expect(await ref.announce() == nil, "nobody is signed in")
            signedIn.value.withLock { $0 = true }
            await ref.invoke()
            #expect(signOuts.count == 1)
        }

        private final class SignedIn: Sendable {
            let value = Mutex(false)
        }

        @Test("the sign-out inherits neither the load's cancellation nor its identity")
        func signOutRunsApart() async {
            let ref = UnauthorizedHandlerRef()
            let seen = Phase09Counter()
            ref.set {
                seen.record(Task.isCancelled ? "cancelled" : "alive")
                await seen.record(MainActor.run { OutlivingLoads.current == nil } ? "apart" : "inside")
            }
            let loads = OutlivingLoads()
            await loads.start {
                withUnsafeCurrentTask { $0?.cancel() }
                await ref.invoke()
            }.value
            #expect(seen.invocations == ["alive", "apart"])
        }

        // MARK: Background time

        /// The background assertion of a sign-out. iOS answers late here, so a
        /// request that does not wait for the answer is seen.
        private struct Assertion: BackgroundExecutionLeasing {
            enum Answer: Sendable {
                case granted
                case refused
                /// Granted, and taken back while the sign-out runs.
                case expired
            }

            let answer: Answer
            let log: Phase09Counter

            func withLease<T: Sendable>(
                named _: String,
                _ body: @escaping @Sendable () async throws -> T
            ) async throws -> T? {
                await Task.detached { try? await Task.sleep(for: .milliseconds(50)) }.value
                guard answer != .refused else {
                    log.record("refused")
                    return nil
                }
                log.record("taken")
                defer { log.record("ended") }
                let work = Task { try await body() }
                if answer == .expired { work.cancel() }
                return try await work.value
            }
        }

        @Test("the request returns with the background time held, and the time ends after the sign-out")
        func backgroundTimeCoversTheSignOut() async throws {
            let log = Phase09Counter()
            let gate = Phase09Gate()
            let ref = UnauthorizedHandlerRef(backgroundLease: Assertion(answer: .granted, log: log))
            ref.set {
                await gate.wait()
                log.record("signedOut")
            }

            // Two requests of two wakes, the first of a load that was cancelled.
            let cancelled = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                let signOut = await ref.announce()
                return (signOut, log.invocations)
            }
            let other = Task {
                let signOut = await ref.announce()
                return (signOut, log.invocations)
            }
            let answers = await [cancelled.value, other.value]
            #expect(answers.map(\.1) == [["taken"], ["taken"]], "a wake may end before the time is held")
            let signOuts = answers.compactMap(\.0)
            #expect(signOuts.count == 1)

            gate.open()
            try await #require(signOuts.first).value
            #expect(await phase09AwaitCondition { log.count == 3 })
            #expect(log.invocations == ["taken", "signedOut", "ended"])
        }

        @Test("refused time still signs out, and so does time that runs out")
        func signOutNeedsNoBackgroundTime() async throws {
            for answer in [Assertion.Answer.refused, .expired] {
                let log = Phase09Counter()
                let gate = Phase09Gate()
                let ref = UnauthorizedHandlerRef(backgroundLease: Assertion(answer: answer, log: log))
                ref.set {
                    await gate.wait()
                    log.record(Task.isCancelled ? "cancelled" : "signedOut")
                }
                let signOut = try #require(await ref.announce())
                gate.open()
                await signOut.value
                #expect(log.count(of: "signedOut") == 1, "\(answer)")
                #expect(log.count(of: "cancelled") == 0, "\(answer)")
            }
        }
    }

#endif

// swiftlint:enable force_unwrapping
