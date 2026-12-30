#if canImport(HealthKit) && canImport(SpeziHealthKit)
    import Foundation
    import HealthKit
    @testable import HealthLog
    import Synchronization
    import Testing

    /// #300 the way the app runs it: through the coordinator, on an account
    /// that has never seen the list.
    @Suite("Direct connections: the first pass (#300)")
    struct HealthKitDirectFirstPassTests {
        private static let type = SplitFixture.sleepType
        private static let since = SplitFixture.now.addingTimeInterval(-20 * 86400)

        private static func isScale(_ anchor: Int) -> Bool {
            anchor.isMultiple(of: 3)
        }

        private static let connected = HealthKitDirectSourceList(sources: [
            HealthKitDirectSource(bundleID: "com.withings.wiScaleNG", types: [type], since: since)
        ])

        /// The connection's last reading.
        private static let until = SplitFixture.now.addingTimeInterval(-10 * 86400)
        private static let ended = HealthKitDirectSourceList(sources: [
            HealthKitDirectSource(bundleID: "com.withings.wiScaleNG", types: [type], since: since, until: until)
        ])

        /// A new installation, signed in to a server that has the feature.
        private final class App: Sendable {
            let store = SimulatedHealthStore(typeIdentifier: type, rows: SplitFixture.rows(historyDays: 40))
            let consumer = RowRecordingConsumer()
            let observer = RecordingObserver()
            let time = SettableTime()
            let coordinator: AppOwnedHealthCollectionCoordinator

            init(
                _ registry: AuthenticatedSessionLeaseRegistry,
                features: [String] = [HealthKitDirectSource.capability],
                limit: Duration = .seconds(5),
                answer: @escaping @Sendable () async -> HealthKitDirectSourceList?
            ) throws {
                let lease = try CollectorFixture.makeLease(registry: registry)
                // A scratch suite owned by this test alone.
                nonisolated(unsafe) let defaults = SplitFixture.scratchDefaults()
                KnownServerVersion.record(ServerVersionInfo(version: "1.51.0", features: features), defaults: defaults)
                let time = time
                let cursors = DurableHealthCursorStore(storage: CollectorCursorBacking().storage, clock: { time.now })
                coordinator = AppOwnedHealthCollectionCoordinator(
                    collector: AnchoredHealthSampleCollector(
                        cursors: cursors,
                        query: store,
                        consumer: consumer,
                        observer: observer,
                        history: store,
                        pageLimit: 100,
                        clock: SplitFixture.clock(),
                        partitionLocks: { _, _ in },
                        appKey: { isScale(SimulatedHealthStore.anchor(of: $0)) ? "com.withings.wiscaleng" : "com.example.other" }
                    ),
                    cursors: cursors,
                    admission: { lease },
                    cutoff: { .distantPast },
                    defaultsProvider: { defaults },
                    directSources: answer,
                    directSourcesLimit: limit
                )
            }

            var sent: Set<Int> {
                Set(consumer.rows)
            }

            var all: Set<Int> {
                Set(store.allRows.map(\.anchor))
            }

            /// Every reading the connection does not bring.
            var expected: Set<Int> {
                Set(store.allRows.filter { !isScale($0.anchor) || $0.start < since }.map(\.anchor))
            }

            /// Older than the two days the live stream starts with.
            var history: Set<Int> {
                let liveStart = SplitFixture.now.addingTimeInterval(-HealthSampleSplitPolicy.liveLookback)
                return Set(store.allRows.filter { $0.start < liveStart }.map(\.anchor))
            }
        }

        @Test("a new account asks before it reads: nothing the connection brings goes out")
        func firstPass() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let app = try App(registry) { Self.connected }
            await app.coordinator.run(.postAuthentication)
            #expect(app.sent == app.expected)
            #expect(app.expected.count < app.all.count)
        }

        @Test("a delivery before the first pass asks as well")
        func firstDelivery() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let app = try App(registry) { Self.connected }
            #expect(await app.coordinator.armAtLaunch())
            await app.observer.deliver(Self.type)
            #expect(!app.sent.isEmpty)
            #expect(app.sent.isSubset(of: app.expected))
        }

        @Test("without an answer the history waits, and goes by the list once it comes")
        func waits() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let answers = Answers(reachable: false)
            let app = try App(registry) { answers.next(Self.connected) }
            await app.coordinator.run(.foreground)
            #expect(!app.sent.isEmpty, "the live stream does not wait")
            #expect(app.sent.isDisjoint(with: app.history))
            answers.reachable.withLock { $0 = true }
            await app.coordinator.run(.foreground)
            #expect(app.sent.intersection(app.history) == app.expected.intersection(app.history))
        }

        @Test("a slow answer holds the pass up for its limit, no longer")
        func slow() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let abandoned = Mutex(false)
            let app = try App(registry, limit: .milliseconds(20)) {
                do {
                    try await Task.sleep(for: .seconds(3600))
                } catch {
                    abandoned.withLock { $0 = true }
                }
                return Self.connected
            }
            await app.coordinator.run(.foreground)
            #expect(abandoned.withLock { $0 })
            #expect(!app.sent.isEmpty)
            #expect(app.sent.isDisjoint(with: app.history))
        }

        @Test("a server that never answers keeps the history back for a day, not for good")
        func patience() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let app = try App(registry) { nil }
            await app.coordinator.run(.foreground)
            app.time.advance(HealthKitDirectAnswerRecord.patience - 60)
            await app.coordinator.run(.foreground)
            #expect(app.sent.isDisjoint(with: app.history))
            app.time.advance(60)
            await app.coordinator.run(.foreground)
            #expect(app.sent == app.all)
        }

        @Test("a server without the feature: everything in the first pass, as before")
        func withoutFeature() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let app = try App(registry, features: []) { nil }
            await app.coordinator.run(.foreground)
            #expect(app.sent == app.all)
        }

        @Test("sync everything now asks first, sends what came after a connection's end, and all of it once the server deleted its part")
        func fullCatchUp() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let answers = Answers(reachable: true)
            let app = try App(registry) { answers.next(answers.ended.withLock { $0 } ? Self.ended : Self.connected) }
            #expect(await app.coordinator.runFullCatchUp { _ in } == .finished)
            #expect(app.sent == app.expected)

            answers.ended.withLock { $0 = true }
            #expect(await app.coordinator.runFullCatchUp { _ in } == .finished)
            // A reading, a minute long here, counts by its end.
            let owed = app.store.allRows.filter { Self.isScale($0.anchor) && $0.start.addingTimeInterval(60) > Self.until }.map(\.anchor)
            #expect(!owed.isEmpty)
            #expect(app.sent == app.expected.union(owed))
            #expect(app.sent.count < app.all.count, "what the connection brought stays out")

            // The entry itself goes only with "Delete all data".
            answers.deleted.withLock { $0 = true }
            #expect(await app.coordinator.runFullCatchUp { _ in } == .finished)
            #expect(app.sent == app.all)
        }

        /// What the server says, changed by a test between two passes.
        private final class Answers: Sendable {
            let reachable: Mutex<Bool>
            let ended = Mutex(false)
            let deleted = Mutex(false)

            init(reachable: Bool) {
                self.reachable = Mutex(reachable)
            }

            func next(_ list: HealthKitDirectSourceList) -> HealthKitDirectSourceList? {
                guard reachable.withLock({ $0 }) else { return nil }
                return deleted.withLock { $0 } ? HealthKitDirectSourceList(sources: []) : list
            }
        }
    }
#endif
