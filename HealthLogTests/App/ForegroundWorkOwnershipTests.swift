// App-target symbols (`ForegroundCoordinator`, `ForegroundPassPlan`) aren't in
// the SPM library; skip under the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// **The deadline bounds the wait, never the work.**
    ///
    /// A server answer that took longer than the 250 ms of a foreground pass
    /// was thrown away with the step that asked for it, on every foreground
    /// again. After a server update the new features of `GET /api/version`
    /// never arrived over a slow connection, and writes made offline were not
    /// sent. The rule is held once, in ``ForegroundPassPlan/step(_:_:)``.
    @MainActor
    @Suite("Foreground pass: late work is kept", .serialized)
    struct ForegroundWorkOwnershipTests {
        private nonisolated static let ownTaskMembers = ForegroundMember.allCases.filter {
            [.ownTask, .ownTaskBeyondAccount].contains(ForegroundPassPlan.workOwner(of: $0))
        }

        /// Ends the late work with the account. Its own per test: the shared
        /// one is cancelled by every sign-out of a suite that runs beside this.
        private let loads = OutlivingLoads()

        /// Runs `work` as `member` in a real pass and lets the deadline fire
        /// while it waits at `gate`. The gate is still shut on return; like a
        /// request, it ends early when its task is cancelled.
        private func passCutShort(
            _ member: ForegroundMember,
            at gate: Phase09Gate,
            lease: AuthenticatedSessionLease? = nil,
            endingWith ownLoads: OutlivingLoads? = nil,
            work: @escaping ForegroundWork
        ) async -> ForegroundPassReport? {
            let clock = Phase09ForegroundClock()
            let coordinator = ForegroundCoordinator(clock: clock)
            let pass = coordinator.begin(
                ForegroundPlan(legs: [
                    ForegroundLeg([ForegroundPassPlan.step(member, endingWith: ownLoads ?? loads, work)])
                ]),
                lease: lease
            )
            #expect(await phase09AwaitCondition { gate.arrivalCount > 0 })
            #expect(await phase09AwaitCondition {
                clock.requested.contains(ForegroundCoordinator.Budget.standard.deadline)
            })
            clock.fire(ForegroundCoordinator.Budget.standard.deadline)
            // Looked at rather than awaited: a pass that waits for the answer
            // fails here instead of hanging the suite.
            let ended = Phase09Counter()
            _Concurrency.Task {
                _ = await pass.value
                ended.record("ended")
            }
            if await !phase09AwaitCondition(timeout: .seconds(10), { !ended.invocations.isEmpty }) {
                Issue.record("\(member.rawValue) held the pass open past its deadline")
                gate.open()
            }
            return await pass.value
        }

        @Test("every step that asks the server or healthd outlives the deadline", arguments: ownTaskMembers)
        func lateAnswerIsKept(member: ForegroundMember) async {
            let answer = Phase09Gate()
            let kept = Phase09Counter()

            let report = await passCutShort(member, at: answer) { _ in
                await answer.wait()
                kept.record(_Concurrency.Task.isCancelled ? "cancelled" : "kept")
            }
            #expect(report?.outcome == .deadlineExpired, "the pass ended at its deadline")
            #expect(report?.stillInFlight.isEmpty == true)
            #expect(kept.count(of: "kept") == 0, "the server has not answered yet")

            answer.open()
            #expect(await phase09AwaitCondition { kept.count(of: "kept") == 1 }, "\(member.rawValue) lost its answer")
            #expect(kept.count(of: "cancelled") == 0)
        }

        // MARK: The end of the account

        @Test("the end of the account ends the late work, except where the work decides itself whose it is", arguments: ownTaskMembers)
        func endOfTheAccount(member: ForegroundMember) async {
            let answer = Phase09Gate()
            let ended = Phase09Counter()
            _ = await passCutShort(member, at: answer) { _ in
                await answer.wait()
                ended.record(_Concurrency.Task.isCancelled ? "cancelled" : "kept")
            }

            // The order of `endReadsAndPurgeCaches()`.
            loads.cancelAll()
            await loads.settle()
            #expect(loads.isIdle, "\(member.rawValue) runs on after the account")

            if [.webDeletionReconcile, .outboxDrain].contains(member) {
                #expect(ended.invocations.isEmpty, "\(member.rawValue) was cut in the middle")
                answer.open()
                #expect(await phase09AwaitCondition { ended.count(of: "kept") == 1 })
            } else {
                #expect(ended.invocations == ["cancelled"])
            }
        }

        @Test("production work is ended by the one place every sign-out goes through")
        func theContainerEndsIt() async {
            let container = AppContainer(
                environment: AppEnvironment(
                    baseURL: URL(string: "https://example.invalid"),
                    bundleID: "dev.healthlog.app.tests",
                    appVersion: "0.0.0-test",
                    buildNumber: "0"
                ),
                keychain: InMemoryKeychain(),
                passkey: TestPasskeyService(),
                healthKit: MockHealthKitWriter()
            )
            let answer = Phase09Gate()
            let ended = Phase09Counter()
            _ = await passCutShort(.insightsWarm, at: answer, endingWith: .shared) { _ in
                await answer.wait()
                ended.record("ended")
            }
            await container.endReadsAndPurgeCaches()
            #expect(ended.count == 1, "the step outlived the account")
        }

        @Test("an account that left before the work started starts none")
        func accountGoneBeforeTheStart() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let session = ForegroundSession(generation: 1, lease: registry.activate(ownerID: "a")) { _ in true }
            registry.invalidate()
            let started = Phase09Counter()
            for member in Self.ownTaskMembers {
                try await ForegroundPassPlan.step(member, endingWith: loads) { _ in
                    started.record(member.rawValue)
                }.work(session)
            }
            #expect(Set(started.invocations) == ["webDeletionReconcile", "outboxDrain"])
        }

        @Test("update path: features that answer after the deadline are applied and the surfaces load once")
        func lateFeaturesAreApplied() async throws {
            let defaults = try #require(UserDefaults(suiteName: "hl.tests.lateFeatures.\(UUID().uuidString)"))
            defaults.set(["medication.resolved-slots"], forKey: ServerCapabilityFreshness.appliedFeaturesKey)
            let freshness = ServerCapabilityFreshness(defaults: defaults)
            let answer = Phase09Gate()
            let reloads = Phase09Counter()
            let now = Date(timeIntervalSince1970: 1_795_000_000)

            _ = await passCutShort(.networkRevalidate, at: answer) { _ in
                await freshness.refreshIfStale(
                    now: now,
                    read: {
                        await answer.wait()
                        return _Concurrency.Task.isCancelled ? nil : ["medication.resolved-slots", "daily.morning"]
                    },
                    reload: { reloads.record("reload") }
                )
            }
            #expect(freshness.appliedFeatures == ["medication.resolved-slots"])

            answer.open()
            #expect(await phase09AwaitCondition { reloads.count(of: "reload") == 1 })
            // Waits for the read that is still finishing; asks nothing itself.
            await freshness.refreshIfStale(now: now, read: { nil }, reload: {})
            #expect(freshness.appliedFeatures == ["medication.resolved-slots", "daily.morning"])
        }

        @Test("an answer that comes after the account left knows it")
        func lateAnswerOfAnotherAccount() async {
            let registry = AuthenticatedSessionLeaseRegistry()
            let lease = registry.activate(ownerID: "a")
            let answer = Phase09Gate()
            let owned = Phase09Counter()
            _ = await passCutShort(.moodReminder, at: answer, lease: lease) { session in
                await answer.wait()
                owned.record(session.ownsAccount ? "owned" : "left")
            }
            registry.activate(ownerID: "b")
            answer.open()
            #expect(await phase09AwaitCondition { owned.count(of: "left") == 1 })
            #expect(owned.count(of: "owned") == 0)
        }

        @Test("a step that fails inside its own task still fails the pass")
        func failureReachesThePass() async {
            struct Refused: Error {}
            for member in [ForegroundMember.outboxDrain, .networkRevalidate] {
                let coordinator = ForegroundCoordinator(clock: Phase09ForegroundClock())
                let step = ForegroundPassPlan.step(member, endingWith: loads) { _ in throw Refused() }
                let report = await coordinator.begin(ForegroundPlan(legs: [ForegroundLeg([step])])).value
                #expect(report?.outcome == .failed, "\(member.rawValue)")
            }
        }

        @Test("the production plan builds every step through the one rule")
        func productionPlanUsesTheRule() throws {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let plan = try ["ForegroundPassPlan.swift", "ForegroundPassPlan+WorkOwner.swift"].map {
                try String(contentsOf: root.appendingPathComponent("HealthLog/App/\($0)"), encoding: .utf8)
            }.joined()
            #expect(plan.contains("return ForegroundPassPlan.step(member, work)"))
            // The two arms of `step(_:_:)` and nothing else make a step.
            #expect(plan.components(separatedBy: "ForegroundStep(member, ").count == 3)
        }
    }

#endif
