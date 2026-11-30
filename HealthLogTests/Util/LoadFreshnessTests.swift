import Foundation
@testable import HealthLog
import Testing

/// #204: a load that just arrived is not run again because its view
/// came back on screen, but is after the interval, after a data change, when
/// it was cut off, when it failed, and when the network returns to a failure.
@MainActor
@Suite("LoadFreshness", .serialized)
struct LoadFreshnessTests {
    private final class Clock: @unchecked Sendable {
        var value = Date(timeIntervalSince1970: 1_790_000_000)
    }

    @Test("a load that arrived stands for the interval, then runs again")
    func standsForTheInterval() async {
        let clock = Clock()
        let freshness = LoadFreshness(now: { clock.value })
        var runs = 0
        for step in [0.0, 0, 299, 2] {
            clock.value += step
            await freshness.run("page", within: 300) {
                runs += 1
                return true
            }
            // The first run loads; the fourth is past the interval.
            #expect(runs == (step == 2 ? 2 : 1))
        }
    }

    @Test("a data change opens every load again")
    func dataChangeReopens() async {
        let freshness = LoadFreshness()
        var runs = 0
        await freshness.run("page") {
            runs += 1
            return true
        }
        DataChangeEpoch.bump()
        await freshness.run("page") {
            runs += 1
            return true
        }
        #expect(runs == 2)
    }

    @Test("a cancelled load is not counted as done")
    func cancelledLoadRunsAgain() async {
        let freshness = LoadFreshness()
        var runs = 0
        let task = Task { @MainActor in
            await freshness.run("page") {
                runs += 1
                withUnsafeCurrentTask { $0?.cancel() }
                return true
            }
        }
        await task.value
        await freshness.run("page") {
            runs += 1
            return true
        }
        #expect(runs == 2)
    }

    // MARK: - Finding 4: a failed load is not stamped

    @Test("a load that failed is not stamped: the next appearance asks again")
    func failedLoadRunsAgain() async {
        let freshness = LoadFreshness()
        var runs = 0
        await freshness.run("home") {
            runs += 1
            return false
        }
        #expect(!freshness.isFresh("home"), "a failed load must not count as loaded for five minutes")
        #expect(freshness.isOpen("home"))
        await freshness.run("home") {
            runs += 1
            return true
        }
        #expect(freshness.isFresh("home"))
        #expect(!freshness.isOpen("home"))
        await freshness.run("home") {
            runs += 1
            return true
        }
        #expect(runs == 2)
    }

    @Test("what counts as arrived: an answer of the server does, a request without one does not")
    func arrivedClassification() {
        #expect(LoadFreshness.arrived(nil))
        #expect(LoadFreshness.arrived(nil, nil))
        // Asking again would get the same answer.
        #expect(LoadFreshness.arrived(.server(status: 404, code: nil, message: "")))
        #expect(LoadFreshness.arrived(.moduleDisabled("timeline")))
        #expect(LoadFreshness.arrived(.decoding("x")))
        // The request never got an answer.
        #expect(!LoadFreshness.arrived(.offline))
        #expect(!LoadFreshness.arrived(.network(.timeout)))
        #expect(!LoadFreshness.arrived(.canceled))
        #expect(!LoadFreshness.arrived(.server(status: 503, code: nil, message: "")))
        #expect(!LoadFreshness.arrived(nil, .offline), "one open read keeps the whole load open")
        #expect(!LoadFreshness.arrived(despite: CancellationError()))
        #expect(LoadFreshness.arrived(despite: HLError.server(status: 403, code: nil, message: "")))
    }

    @Test("the network coming back opens what was stamped offline and the brake after a failure")
    func networkReturnReopens() {
        // A signal of its own: the app's shared one stays untouched.
        let network = NetworkReturn()
        let freshness = LoadFreshness(network: network)
        // Loaded while online: stands across a return of the network.
        freshness.stamp("online")
        // The brake after a failed read (`HealthScoreStore`).
        freshness.stamp("failed", untilNetworkReturns: true)
        network.note(online: false)
        // The cache answered while the phone was offline.
        freshness.stamp("offline")
        #expect(freshness.isFresh("online") && freshness.isFresh("failed") && freshness.isFresh("offline"))

        let before = network.count
        network.note(online: true)
        #expect(network.count == before + 1)
        #expect(freshness.isFresh("online"))
        #expect(!freshness.isFresh("failed"))
        #expect(!freshness.isFresh("offline"))
        // Staying online is not a return.
        network.note(online: true)
        #expect(network.count == before + 1)
    }

    @Test("a load that failed while the network came back runs once more at once")
    func loadAcrossTheReturnRunsAgain() async {
        let network = NetworkReturn()
        network.note(online: false)
        let freshness = LoadFreshness(network: network)
        var runs = 0
        await freshness.run("home") {
            runs += 1
            if runs == 1 {
                // The request went out into the gap; the network is back
                // by the time it fails.
                network.note(online: true)
                return false
            }
            return true
        }
        #expect(runs == 2)
        #expect(freshness.isFresh("home"))
    }

    @Test("the app's network observation reports the return: down then up counts once")
    func backendAvailabilityFeedsTheReturn() async {
        let network = NetworkReturn()
        let availability = BackendAvailability(authStore: nil, networkReturn: network)
        availability.start(reachability: SequenceReach(states: [true, false, true]))
        // The consumer loop runs on the main actor; let it drain the stream.
        for _ in 0 ..< 2000 where network.count < 1 {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(network.count == 1)
        #expect(network.isOnline)
        #expect(availability.isOnline)
    }

    private final class SequenceReach: ReachabilityProviding, @unchecked Sendable {
        let states: [Bool]
        init(states: [Bool]) {
            self.states = states
        }

        var isOnlineStream: AsyncStream<Bool> {
            get async {
                AsyncStream { continuation in
                    for state in states {
                        continuation.yield(state)
                    }
                    continuation.finish()
                }
            }
        }

        func isCurrentlyOnline() async -> Bool {
            states.last ?? true
        }
    }

    @Test("keys stand on their own, and keepOnly drops the others")
    func keys() {
        let freshness = LoadFreshness()
        freshness.stamp("a")
        freshness.stamp("b")
        #expect(freshness.isFresh("a") && freshness.isFresh("b"))
        freshness.keepOnly("b")
        #expect(!freshness.isFresh("a") && freshness.isFresh("b"))
    }

    @Test("an invalidation in the cache counts as a data change")
    func invalidationBumpsTheEpoch() async throws {
        let before = DataChangeEpoch.current
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        let coordinator = SWRCoordinator(cache: cache, reachability: StubReach(online: true))
        await coordinator.invalidate([.insightsComprehensive])
        #expect(DataChangeEpoch.current != before)
    }

    private final class StubReach: ReachabilityProviding, @unchecked Sendable {
        let online: Bool
        init(online: Bool) {
            self.online = online
        }

        var isOnlineStream: AsyncStream<Bool> {
            get async { AsyncStream { c in c.yield(online)
                c.finish()
            } }
        }

        func isCurrentlyOnline() async -> Bool {
            online
        }
    }
}
