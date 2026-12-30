// App-target symbols (the container, the stores) aren't in the SPM library;
// skip under the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    // swiftlint:disable force_unwrapping

    /// **Beta 328, image 08: a fresh install that signed in showed the old
    /// hero instead of the morning read.** The server's features
    /// (`/api/version` `features`) were read on the first foreground of a
    /// process only, which a signed-out app skips. They are now read right
    /// after a sign-in (and so after a server or account change), on a return
    /// to the foreground only when stale, and the surfaces that depend on
    /// them load again.
    @MainActor
    @Suite("Server features after sign-in", .serialized, .mockURLSession)
    struct ServerCapabilitiesAfterSignInTests {
        // MARK: Freshness

        private static func scratchDefaults() throws -> UserDefaults {
            let suite = "hl.tests.capabilityFreshness.\(UUID().uuidString)"
            return try #require(UserDefaults(suiteName: suite))
        }

        @Test("the first foreground of a process reads, a fresh read is kept for an hour, a server change starts over")
        func freshness() async throws {
            let freshness = try ServerCapabilityFreshness(defaults: Self.scratchDefaults())
            let now = Date(timeIntervalSince1970: 1_795_000_000)
            #expect(freshness.isStale(at: now), "no read yet in this process")
            #expect(freshness.isChange(["daily.morning"]), "nothing was applied yet: the first read is a change")
            await freshness.refreshIfStale(now: now, read: { ["daily.morning"] }, reload: {})
            #expect(!freshness.isStale(at: now.addingTimeInterval(59 * 60)))
            #expect(freshness.isStale(at: now.addingTimeInterval(ServerCapabilityFreshness.staleAfter)))
            #expect(freshness.isStale(at: now.addingTimeInterval(-60)), "a clock set back reads again")
            #expect(!freshness.isChange(["daily.morning"]), "the same keys are no change")
            #expect(freshness.isChange(["daily.morning", "push.device-diagnostics"]))
            await freshness.refreshAfterSignIn(now: now, read: { ["daily.morning", "push.device-diagnostics"] }, reload: {})
            #expect(!freshness.isChange(["push.device-diagnostics", "daily.morning"]), "the same keys in another order are no change")
            freshness.forget()
            #expect(freshness.isStale(at: now))
            #expect(freshness.readAt == nil)
            #expect(freshness.appliedFeatures == nil, "nothing applied belongs to the new server")
        }

        @Test("a reload that was cut short is still owed: the features count as applied only once the surfaces loaded")
        func interruptedReloadIsMadeUp() async throws {
            let defaults = try Self.scratchDefaults()
            let now = Date(timeIntervalSince1970: 1_795_000_000)
            let freshness = ServerCapabilityFreshness(defaults: defaults)

            // Cancelled while the surfaces load.
            await Task {
                await freshness.refreshAfterSignIn(now: now, read: { ["daily.morning"] }, reload: {
                    withUnsafeCurrentTask { $0?.cancel() }
                })
            }.value
            #expect(freshness.appliedFeatures == nil)
            #expect(freshness.isStale(at: now.addingTimeInterval(1)), "the next foreground asks again")

            let pass = Pass()
            pass.answer = ["daily.morning"]
            await freshness.refreshIfStale(now: now.addingTimeInterval(1), read: pass.read, reload: pass.reload)
            #expect(pass.reloads == 1)
            #expect(freshness.appliedFeatures == ["daily.morning"])
        }

        @Test("a server change while the surfaces load: the old server's features are not kept for the new one")
        func serverChangeDuringReload() async throws {
            let freshness = try ServerCapabilityFreshness(defaults: Self.scratchDefaults())
            let now = Date(timeIntervalSince1970: 1_795_000_000)
            await freshness.refreshIfStale(now: now, read: { ["daily.morning"] }, reload: { freshness.forget() })
            #expect(freshness.appliedFeatures == nil)
            #expect(freshness.isStale(at: now))
        }

        @Test("two foregrounds at once read once; when that read fails the later one asks itself")
        func overlappingForegroundsShareTheRead() async throws {
            let freshness = try ServerCapabilityFreshness(defaults: Self.scratchDefaults())
            let now = Date(timeIntervalSince1970: 1_795_000_000)
            let pass = Pass()
            pass.answer = ["daily.morning"]
            async let first: Void = freshness.refreshIfStale(now: now, read: pass.read, reload: pass.reload)
            async let second: Void = freshness.refreshIfStale(now: now, read: pass.read, reload: pass.reload)
            _ = await (first, second)
            #expect(pass.reads == 1)
            #expect(pass.reloads == 1)

            freshness.forget()
            pass.answer = nil
            async let third: Void = freshness.refreshIfStale(now: now, read: pass.read, reload: pass.reload)
            async let fourth: Void = freshness.refreshIfStale(now: now, read: pass.read, reload: pass.reload)
            _ = await (third, fourth)
            #expect(pass.reads == 3, "a failed read is not shared")
        }

        @Test("the foreground step that asked is cancelled with its account: the read ends with it and is still owed")
        func readEndsWithItsStep() async throws {
            let freshness = try ServerCapabilityFreshness(defaults: Self.scratchDefaults())
            let now = Date(timeIntervalSince1970: 1_795_000_000)
            let server = Phase09Gate()
            var reloads = 0
            let step = Task {
                await freshness.refreshIfStale(now: now, read: {
                    // Like a request: ends early when it is cancelled.
                    await server.wait()
                    return ["daily.morning"]
                }, reload: { reloads += 1 })
            }
            #expect(await phase09AwaitCondition { server.arrivalCount == 1 })
            step.cancel()
            let ended = Phase09Counter()
            let waiter = Task {
                await step.value
                ended.record("ended")
            }
            #expect(await phase09AwaitCondition(timeout: .seconds(10)) { ended.count == 1 }, "the read outlived its account")
            server.open()
            await waiter.value
            #expect(freshness.appliedFeatures == nil)
            #expect(freshness.isStale(at: now), "the next foreground asks again")
        }

        // MARK: Changed against what was applied, not against the process

        /// Counts what a pass did. `answer == nil` is a read that failed.
        @MainActor
        private final class Pass {
            var answer: [String]?
            var reads = 0
            var reloads = 0

            func read() async -> [String]? {
                reads += 1
                return answer
            }

            func reload() async {
                reloads += 1
            }
        }

        @Test("update path: the server gained a feature between two cold starts, the first foreground loads the surfaces again")
        func serverUpdateBetweenColdStarts() async throws {
            let defaults = try Self.scratchDefaults()
            let now = Date(timeIntervalSince1970: 1_795_000_000)
            let pass = Pass()

            // The process before: features read and applied.
            let before = ServerCapabilityFreshness(defaults: defaults)
            pass.answer = ["medication.resolved-slots"]
            await before.refreshIfStale(now: now, read: pass.read, reload: pass.reload)
            let reloadsBefore = pass.reloads

            // A cold start a day later against an updated server: a new process.
            let after = ServerCapabilityFreshness(defaults: defaults)
            pass.answer = ["medication.resolved-slots", "daily.morning"]
            await after.refreshIfStale(now: now.addingTimeInterval(86400), read: pass.read, reload: pass.reload)
            #expect(pass.reloads == reloadsBefore + 1, "the first read of a process is compared with what was applied")
            #expect(after.appliedFeatures == ["medication.resolved-slots", "daily.morning"])
        }

        @Test("a cold start against an unchanged server loads nothing again")
        func unchangedServerAcrossColdStarts() async throws {
            let defaults = try Self.scratchDefaults()
            let now = Date(timeIntervalSince1970: 1_795_000_000)
            let pass = Pass()
            pass.answer = ["daily.morning", "medication.resolved-slots"]
            await ServerCapabilityFreshness(defaults: defaults).refreshIfStale(now: now, read: pass.read, reload: pass.reload)
            let reloadsBefore = pass.reloads

            let next = ServerCapabilityFreshness(defaults: defaults)
            pass.answer = ["medication.resolved-slots", "daily.morning"]
            await next.refreshIfStale(now: now.addingTimeInterval(86400), read: pass.read, reload: pass.reload)
            #expect(pass.reads == 2, "the first foreground of a process always reads")
            #expect(pass.reloads == reloadsBefore, "nothing changed, nothing loads again")
        }

        @Test("fresh install: the read after the sign-in fails, the next foreground catches it up and loads the surfaces again")
        func failedReadAfterSignInIsCaughtUp() async throws {
            let freshness = try ServerCapabilityFreshness(defaults: Self.scratchDefaults())
            let now = Date(timeIntervalSince1970: 1_795_000_000)
            let pass = Pass()

            pass.answer = nil
            await freshness.refreshAfterSignIn(now: now, read: pass.read, reload: pass.reload)
            #expect(pass.reads == 1)
            #expect(pass.reloads == 0, "nothing was read, nothing to load with")
            #expect(freshness.isStale(at: now), "the next foreground reads, whatever the clock says")

            // Seconds later: still failing, still owed.
            await freshness.refreshIfStale(now: now.addingTimeInterval(5), read: pass.read, reload: pass.reload)
            #expect(pass.reads == 2)
            #expect(pass.reloads == 0)

            pass.answer = ["daily.morning"]
            await freshness.refreshIfStale(now: now.addingTimeInterval(30), read: pass.read, reload: pass.reload)
            #expect(pass.reads == 3)
            #expect(pass.reloads == 1, "the surfaces that loaded on no features load again")

            await freshness.refreshIfStale(now: now.addingTimeInterval(60), read: pass.read, reload: pass.reload)
            #expect(pass.reads == 3, "fresh now")
            #expect(pass.reloads == 1)
        }

        @Test("a sign-in that reads loads the surfaces again; a sign-in back into an unchanged server whose read fails owes no reload")
        func signInOnAKnownServer() async throws {
            let freshness = try ServerCapabilityFreshness(defaults: Self.scratchDefaults())
            let now = Date(timeIntervalSince1970: 1_795_000_000)
            let pass = Pass()
            pass.answer = ["daily.morning"]
            await freshness.refreshAfterSignIn(now: now, read: pass.read, reload: pass.reload)
            #expect(pass.reloads == 1, "a sign-in always loads again once it has the features")

            // Signed out and in again a minute later, offline at that moment.
            pass.answer = nil
            await freshness.refreshAfterSignIn(now: now.addingTimeInterval(60), read: pass.read, reload: pass.reload)
            #expect(freshness.isStale(at: now.addingTimeInterval(61)), "the sign-in's read is still owed")
            #expect(freshness.appliedFeatures == ["daily.morning"], "what the surfaces loaded with is remembered")

            pass.answer = ["daily.morning"]
            await freshness.refreshIfStale(now: now.addingTimeInterval(90), read: pass.read, reload: pass.reload)
            #expect(pass.reloads == 1, "the same features the surfaces loaded with")

            // The server changed meanwhile: that is a change against what was applied.
            pass.answer = nil
            await freshness.refreshAfterSignIn(now: now.addingTimeInterval(120), read: pass.read, reload: pass.reload)
            pass.answer = ["daily.morning", "push.live-activity-relay"]
            await freshness.refreshIfStale(now: now.addingTimeInterval(150), read: pass.read, reload: pass.reload)
            #expect(pass.reloads == 2)
        }

        @Test("a server change forgets what was applied, so the new server's first read loads the surfaces again")
        func serverChangeStartsOver() async throws {
            let freshness = try ServerCapabilityFreshness(defaults: Self.scratchDefaults())
            let now = Date(timeIntervalSince1970: 1_795_000_000)
            let pass = Pass()
            pass.answer = ["daily.morning"]
            await freshness.refreshIfStale(now: now, read: pass.read, reload: pass.reload)
            let reloadsBefore = pass.reloads

            freshness.forget()
            // The new server happens to offer the same features.
            await freshness.refreshIfStale(now: now.addingTimeInterval(1), read: pass.read, reload: pass.reload)
            #expect(pass.reloads == reloadsBefore + 1)
        }

        // MARK: The morning after the features arrive

        private final class Offer: @unchecked Sendable {
            var open = false
            var morningReads = 0
        }

        private nonisolated static func respond(_ request: URLRequest, body: String) -> (HTTPURLResponse, Data?) {
            (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!,
                Data(body.utf8)
            )
        }

        private func makeStore(_ offer: Offer) -> DailyDigestStore {
            let env = AppEnvironment(
                baseURL: URL(string: "https://test.healthlog.local")!,
                bundleID: "dev.healthlog.app",
                appVersion: "1.0",
                buildNumber: "1"
            )
            let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
            let store = DailyDigestStore(repo: DailyDigestRepository(api: api))
            store.morningOffered = { offer.open }
            MockURLProtocol.install { request in
                if request.url?.path == DailyDigestRepository.morningPath {
                    offer.morningReads += 1
                    return Self.respond(request, body: #"{"data":\#(DailyMorningTests.issueJSON),"error":null}"#)
                }
                return Self.respond(request, body: #"{"data":\#(DailyMorningTests.digestJSON),"error":null}"#)
            }
            return store
        }

        @Test("Home loaded before the features: once they name daily.morning the morning read replaces the hero")
        func morningAfterCapabilityChange() async {
            let offer = Offer()
            let store = makeStore(offer)
            await store.load()
            guard case .data = store.presentation else {
                Issue.record("without the key Home shows the digest's read")
                return
            }
            offer.open = true
            await store.reloadAfterCapabilityChange()
            guard case .morning = store.presentation else {
                Issue.record("the morning read stands once the key is known")
                return
            }
            #expect(offer.morningReads == 1)
        }

        @Test("features that arrive while Home's first read is in flight still bring the morning")
        func morningAfterCapabilityChangeInFlight() async {
            let offer = Offer()
            let store = makeStore(offer)
            let first = Task { await store.load() }
            await Task.yield()
            offer.open = true
            await store.reloadAfterCapabilityChange()
            await first.value
            guard case .morning = store.presentation else {
                Issue.record("the read that asked with the old features is followed by one with the new")
                return
            }
            // Whether the first read saw the old or the new key depends on
            // when its task ran; at most one more read follows it.
            #expect((1 ... 2).contains(offer.morningReads))
        }

        // MARK: Wiring

        private nonisolated static func source(_ relativePath: String, file: String = #filePath) throws -> String {
            let root = URL(fileURLWithPath: file)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
        }

        @Test("the sign-in hook reads the features, the foreground reads them only when stale, a server change forgets them")
        func wiring() throws {
            let hooks = try Self.source("HealthLog/Stores/AppContainer+LogoutHooks.swift")
            #expect(hooks.contains("await self?.refreshServerCapabilitiesAfterSignIn()"))
            let foreground = try Self.source("HealthLog/Stores/AppContainer+Foreground.swift")
            #expect(foreground.contains("async let slots: Void = refreshServerCapabilitiesIfStale()"))
            let lifecycle = try Self.source("HealthLog/Stores/AppContainer+HealthKitLifecycle.swift")
            #expect(lifecycle.contains("ServerCapabilityFreshness.shared.forget()"))
            let refresh = try Self.source("HealthLog/Stores/AppContainer+ServerCapabilities.swift")
            // Both entries go through the one freshness, with the one read and the one reload.
            #expect(refresh.contains("ServerCapabilityFreshness.shared.refreshAfterSignIn("))
            #expect(refresh.contains("ServerCapabilityFreshness.shared.refreshIfStale("))
            #expect(refresh.components(separatedBy: "read: { await self.refreshMedicationSlotGate() }").count == 3)
            #expect(refresh.components(separatedBy: "reload: { await self.reloadCapabilityDependents() }").count == 3)
            for dependent in [
                "serverStatsStores.dailyDigest.reloadAfterCapabilityChange()",
                "medicationsStore.load(force: true)",
                "pushRelay.refresh()",
                "notifications.registerForRemoteNotificationsIfAuthorized()"
            ] {
                #expect(refresh.contains(dependent), "\(dependent)")
            }
        }
    }

#endif
