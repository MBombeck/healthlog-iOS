#if canImport(HealthKit)
    import Foundation
    import HealthKit
    @testable import HealthLog
    import Synchronization
    import Testing

    /// #300 through the real collector: nothing is lost and nothing a known
    /// connection delivers is sent, whatever happens in between.
    @Suite("Direct connections: collection (#300)")
    struct HealthKitDirectCollectionTests {
        private static let scale = "com.withings.wiscaleng"
        private static let type = SplitFixture.sleepType

        /// Every third row comes from the scale's app.
        private static func isScale(_ anchor: Int) -> Bool {
            anchor.isMultiple(of: 3)
        }

        /// A stretch covers a reading by its end; every row here lasts a minute.
        private static func end(_ row: SimulatedHealthStore.Row) -> Date {
            row.start.addingTimeInterval(60)
        }

        private struct World {
            let store: SimulatedHealthStore
            let consumer: RowRecordingConsumer
            let cursors: DurableHealthCursorStore
            let collector: AnchoredHealthSampleCollector
            let lease: HealthSyncAuthenticatedLease
            let key: HealthSyncCursorKey
            let time: SettableTime

            func pass() async {
                await collector.collect(
                    typeIdentifiers: [HealthKitDirectCollectionTests.type],
                    trigger: .manual,
                    notBefore: .distantPast,
                    requiring: lease
                )
                await collector.collectDirectGaps(
                    typeIdentifiers: [HealthKitDirectCollectionTests.type],
                    requiring: lease,
                    allowance: HealthSampleHistoryBudget(pagesPerType: 2, timeBudget: 60)
                )
            }

            /// One pass, and the scale's rows it handed over although `listed`
            /// covers them.
            func passDoubling(_ listed: [HealthKitDirectWindow]) async -> [Int] {
                let before = consumer.rows.count
                await pass()
                let ends = Dictionary(uniqueKeysWithValues: store.allRows.map { ($0.anchor, HealthKitDirectCollectionTests.end($0)) })
                return consumer.rows.dropFirst(before).filter { row in
                    HealthKitDirectCollectionTests.isScale(row) && ends[row]
                        .map { end in listed.contains { $0.contains(end) } } == true
                }
            }

            func connect(since: Date, until: Date? = nil) async {
                await connect([HealthKitDirectWindow(since: since, until: until)])
            }

            func connect(_ windows: [HealthKitDirectWindow]) async {
                await apply(HealthKitDirectSourceList(sources: windows.map {
                    HealthKitDirectSource(
                        bundleID: "com.withings.wiScaleNG",
                        types: [HealthKitDirectCollectionTests.type],
                        since: $0.since,
                        until: $0.until
                    )
                }))
            }

            func apply(_ list: HealthKitDirectSourceList) async {
                await collector.applyDirectSources(
                    list,
                    typeIdentifiers: [HealthKitDirectCollectionTests.type],
                    requiring: lease
                )
            }

            var all: Set<Int> {
                Set(store.allRows.map(\.anchor))
            }

            var sent: Set<Int> {
                Set(consumer.rows)
            }
        }

        private static func world(
            _ registry: AuthenticatedSessionLeaseRegistry,
            historyDays: Int = 40,
            pageLimit: Int = 7,
            refusing: @escaping @Sendable (Int) -> Bool = { _ in false }
        ) async throws -> World {
            let lease = try CollectorFixture.makeLease(registry: registry)
            let time = SettableTime()
            let cursors = DurableHealthCursorStore(storage: CollectorCursorBacking().storage, clock: { time.now })
            let key = try await SplitFixture.replayingKey(cursors, type: type, lease: lease)
            let store = SimulatedHealthStore(typeIdentifier: type, rows: SplitFixture.rows(historyDays: historyDays))
            let consumer = RowRecordingConsumer(refusing: refusing)
            let collector = AnchoredHealthSampleCollector(
                cursors: cursors,
                query: store,
                consumer: consumer,
                history: store,
                pageLimit: pageLimit,
                clock: SplitFixture.clock(),
                partitionLocks: { _, _ in },
                appKey: { isScale(SimulatedHealthStore.anchor(of: $0)) ? scale : "com.example.other" }
            )
            return World(store: store, consumer: consumer, cursors: cursors, collector: collector, lease: lease, key: key, time: time)
        }

        @Test("without a list every reading goes out, and no record is written")
        func unchanged() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let world = try await Self.world(registry)
            for _ in 0 ..< 12 {
                await world.pass()
            }
            #expect(world.sent == world.all)
            #expect(await world.cursors.directSources(for: world.key) == nil)
        }

        @Test("connected: the app's readings stay out from that day on, the older ones and every other app go out")
        func connected() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let world = try await Self.world(registry)
            let since = SplitFixture.now.addingTimeInterval(-20 * 86400)
            await world.connect(since: since)
            for _ in 0 ..< 12 {
                await world.pass()
            }
            let expected = Set(world.store.allRows.filter { !Self.isScale($0.anchor) || Self.end($0) < since }.map(\.anchor))
            #expect(world.sent == expected)
            #expect(expected.count < world.all.count)
        }

        @Test("the feature gone from the server: what the last week left out arrives, and nothing older again")
        func unsupported() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let world = try await Self.world(registry)
            await world.connect(since: SplitFixture.now.addingTimeInterval(-20 * 86400))
            for _ in 0 ..< 12 {
                await world.pass()
            }
            let before = world.consumer.rows.count
            let recent = SplitFixture.now.addingTimeInterval(-HealthKitDirectSourceState.handoverMargin)
            let owed = Set(world.store.allRows.filter { Self.isScale($0.anchor) && $0.start >= recent }.map(\.anchor))
            await world.apply(.unsupported)
            for _ in 0 ..< 12 {
                await world.pass()
            }
            #expect(!owed.isEmpty)
            #expect(Set(world.consumer.rows.dropFirst(before)) == owed)
            #expect(await world.cursors.directSources(for: world.key)?.isEmpty == true)
        }

        @Test("the entry gone from the list: everything was deleted, so all that was left out arrives")
        func entryGone() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let world = try await Self.world(registry)
            await world.connect(since: SplitFixture.now.addingTimeInterval(-20 * 86400))
            for _ in 0 ..< 12 {
                await world.pass()
            }
            #expect(world.sent != world.all)
            await world.connect([])
            for _ in 0 ..< 30 {
                await world.pass()
            }
            #expect(world.sent == world.all)
        }

        @Test("stopped and connected again: only the days between the two arrive")
        func twoStretches() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let world = try await Self.world(registry)
            func day(_ ago: Double) -> Date {
                SplitFixture.now.addingTimeInterval(-ago * 86400)
            }
            await world.connect(since: day(30))
            for _ in 0 ..< 12 {
                await world.pass()
            }
            // The phone hears of the end and of the new beginning at once.
            let stretches = [HealthKitDirectWindow(since: day(30), until: day(20)), HealthKitDirectWindow(since: day(8), until: nil)]
            await world.connect(stretches)
            for _ in 0 ..< 30 {
                await world.pass()
            }
            let covered = world.store.allRows
                .filter { row in Self.isScale(row.anchor) && stretches.contains { $0.contains(Self.end(row)) } }
            #expect(!covered.isEmpty)
            #expect(world.sent == world.all.subtracting(covered.map(\.anchor)))
            #expect(await world.cursors.directSources(for: world.key)?.gaps.isEmpty == true)
        }

        @Test("a reset sends everything from before it, although the server still names the old day")
        func reset() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let world = try await Self.world(registry)
            let since = SplitFixture.now.addingTimeInterval(-20 * 86400)
            await world.connect(since: since)
            for _ in 0 ..< 12 {
                await world.pass()
            }
            #expect(world.sent != world.all)

            let defaults = SplitFixture.scratchDefaults()
            HealthDataResetResync.arm(ownerID: world.lease.ownerID, defaults: defaults)
            await HealthDataResetResync.apply(
                store: world.cursors,
                typeIdentifiers: [Self.type],
                requiring: world.lease,
                defaults: defaults
            )
            await world.connect(since: since)
            let before = world.consumer.rows.count
            for _ in 0 ..< 12 {
                await world.pass()
            }
            #expect(Set(world.consumer.rows.dropFirst(before)) == world.all)

            // What the connection brings from here on stays out again.
            world.time.advance(3600)
            let new = (0 ..< 3).map { _ in world.store.insert(start: SplitFixture.now.addingTimeInterval(1800)).anchor }
            await world.pass()
            #expect(world.sent.intersection(new) == Set(new.filter { !Self.isScale($0) }))
        }

        @Test("stopped: only what came after the last delivery is sent")
        func stopped() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let world = try await Self.world(registry)
            let since = SplitFixture.now.addingTimeInterval(-20 * 86400)
            let until = SplitFixture.now.addingTimeInterval(-10 * 86400)
            await world.connect(since: since)
            for _ in 0 ..< 12 {
                await world.pass()
            }
            await world.connect(since: since, until: until)
            for _ in 0 ..< 12 {
                await world.pass()
            }
            let direct = world.store.allRows.filter { Self.isScale($0.anchor) && Self.end($0) >= since && Self.end($0) <= until }
            #expect(!direct.isEmpty)
            #expect(world.sent == world.all.subtracting(direct.map(\.anchor)))
        }

        @Test("a page the server does not take keeps the span owed")
        func refusedPage() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let refusing = Mutex(false)
            let world = try await Self.world(registry, refusing: { _ in refusing.withLock { $0 } })
            await world.connect(since: .distantPast)
            for _ in 0 ..< 12 {
                await world.pass()
            }
            await world.connect([])
            let sentBefore = world.sent
            let owed = await world.cursors.directSources(for: world.key)
            refusing.withLock { $0 = true }
            await world.pass()
            #expect(await world.cursors.directSources(for: world.key) == owed)
            refusing.withLock { $0 = false }
            for _ in 0 ..< 12 {
                await world.pass()
            }
            #expect(world.sent.count > sentBefore.count)
            #expect(await world.cursors.directSources(for: world.key)?.isEmpty == true)
        }

        #if canImport(SpeziHealthKit)
            @Test("the list is asked for every quarter of an hour, on sync now and for another account at once")
            func asking() {
                let now = SplitFixture.now
                func asks(_ minutes: Double?, _ trigger: HealthSyncTrigger = .foreground, owner: String = "a") -> Bool {
                    AppOwnedHealthCollectionCoordinator.shouldAsk(
                        last: minutes.map { ("a", now.addingTimeInterval(-$0 * 60)) },
                        ownerID: owner,
                        trigger: trigger,
                        now: now
                    )
                }
                #expect(asks(nil))
                #expect(!asks(14))
                #expect(asks(15))
                #expect(asks(-5), "a clock set back asks again")
                #expect(asks(1, .manual))
                #expect(asks(1, owner: "b"))
            }
        #endif

        /// Readings arrive, passes run or fail, time goes by, the connection
        /// comes, goes and moves, in any order. Two things hold in every one:
        /// no reading a known connection covers is ever handed over, and at the
        /// end, when the whole list is gone, every reading is on the server.
        @Test("any order of events: nothing twice while connected, nothing missing at the end", arguments: 0 ..< 40)
        func anyOrder(seed: Int) async throws {
            var random = SeededGenerator(seed: UInt64(seed) &* 7919 &+ 17)
            let registry = AuthenticatedSessionLeaseRegistry()
            let refusing = Mutex(false)
            let world = try await Self.world(
                registry,
                historyDays: Int.random(in: 0 ... 30, using: &random),
                pageLimit: Int.random(in: 2 ... 9, using: &random),
                refusing: { _ in refusing.withLock { $0 } }
            )
            var listed: [HealthKitDirectWindow] = []
            func answer(_ windows: [HealthKitDirectWindow]) async {
                listed = windows
                await world.connect(windows)
            }
            func pass() async {
                #expect(await world.passDoubling(listed).isEmpty)
            }
            for _ in 0 ..< 60 {
                switch Int.random(in: 0 ..< 12, using: &random) {
                case 0 ... 2:
                    let age = Double.random(in: 0 ... 40 * 86400, using: &random)
                    world.store.insert(start: world.time.now.addingTimeInterval(-age.rounded()))
                case 3:
                    refusing.withLock { $0.toggle() }
                case 4:
                    await answer([])
                case 5, 6:
                    let now = world.time.now
                    let windows = (0 ..< Int.random(in: 1 ... 3, using: &random)).map { _ in
                        let since = Double.random(in: 0 ... 40 * 86400, using: &random)
                        let until = Bool.random(using: &random) ? Double.random(in: 0 ... since, using: &random) : nil
                        return HealthKitDirectWindow(
                            since: now.addingTimeInterval(-since),
                            until: until.map { now.addingTimeInterval(-$0) }
                        )
                    }
                    await answer(windows)
                case 7:
                    // The same answer again.
                    await answer(listed)
                case 8:
                    world.time.advance(Double.random(in: 0 ... 9 * 86400, using: &random))
                default:
                    await pass()
                }
            }
            refusing.withLock { $0 = false }
            await answer([])
            for _ in 0 ..< 200 {
                await pass()
            }
            #expect(world.sent == world.all)
            #expect(await world.cursors.directSources(for: world.key)?.gaps.isEmpty != false)
        }
    }

    /// The wall clock of the cursor store, moved by a test.
    final class SettableTime: Sendable {
        private let value = Mutex(SplitFixture.now)

        var now: Date {
            value.withLock { $0 }
        }

        func advance(_ seconds: TimeInterval) {
            value.withLock { $0 += seconds }
        }
    }

    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64

        init(seed: UInt64) {
            state = seed == 0 ? 1 : seed
        }

        mutating func next() -> UInt64 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state
        }
    }
#endif
