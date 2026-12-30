import Foundation
@testable import HealthLog
import Testing

/// **A load whose view left runs to its end, and never past the account.**
///
/// #204: a short look into Insights used to throw its requests away. The
/// load now belongs to ``OutlivingLoads``; these tests hold both halves of
/// that, the load that goes on and the sign-out that ends it.
@Suite("Loads that outlive their view (#204)", .serialized)
@MainActor
struct OutlivingLoadsTests {
    /// Holds a load until the test lets it go; ignores cancellation unless
    /// told otherwise, as a request that is already answered does.
    @MainActor
    private final class Gate {
        private(set) var entered = 0
        private var isOpen = false

        func open() {
            isOpen = true
        }

        func pass(honoursCancellation: Bool = true) async {
            entered += 1
            while !isOpen {
                if honoursCancellation, Task.isCancelled { return }
                await Task.yield()
            }
        }
    }

    private func until(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition(), ContinuousClock.now < deadline {
            await Task.yield()
        }
        #expect(condition(), "never came true")
    }

    @Test("the view leaves mid-load: the load arrives and the way back asks for nothing")
    func leavingDoesNotThrowTheLoadAway() async {
        // The change count belongs to the process, and a suite that runs beside
        // this one may move it mid-load; the load then rightly counts as old.
        // Such a round says nothing and is run again.
        for _ in 0 ..< 200 {
            let epoch = DataChangeEpoch.current
            let freshness = LoadFreshness(network: NetworkReturn())
            let gate = Gate()
            var loads = 0
            let load: @MainActor () async -> Bool = {
                loads += 1
                await gate.pass()
                return !Task.isCancelled
            }
            let view = Task { await freshness.runOutlivingView("k", load) }
            await until { gate.entered == 1 }
            view.cancel()
            gate.open()
            await view.value
            let arrived = freshness.isFresh("k")
            await freshness.runOutlivingView("k", load)
            guard epoch == DataChangeEpoch.current else { continue }
            #expect(arrived, "the load ran to its end and is stamped")
            #expect(loads == 1, "the way back loaded again")
            return
        }
        Issue.record("the change count never stood still for one round")
    }

    @Test("coming back while the load still runs waits for it")
    func comingBackJoins() async {
        let freshness = LoadFreshness(network: NetworkReturn())
        let gate = Gate()
        var loads = 0
        let load: @MainActor () async -> Bool = {
            loads += 1
            await gate.pass()
            return true
        }
        let first = Task { await freshness.runOutlivingView("k", load) }
        await until { gate.entered == 1 }
        first.cancel()
        let second = Task { await freshness.runOutlivingView("k", load) }
        for _ in 0 ..< 50 {
            await Task.yield()
        }
        gate.open()
        await second.value
        await first.value
        #expect(loads == 1)
    }

    @Test("another key cancels the load that ran")
    func anotherKeyCancels() async {
        let freshness = LoadFreshness(network: NetworkReturn())
        let gate = Gate()
        var cancelled = false
        let first = Task {
            await freshness.runOutlivingView("month") {
                await gate.pass()
                cancelled = Task.isCancelled
                return true
            }
        }
        await until { gate.entered == 1 }
        await freshness.runOutlivingView("year") { true }
        await first.value
        #expect(cancelled)
        #expect(!freshness.isFresh("month"), "a cancelled load is never stamped")
    }

    @Test("a sign-out ends the load before the stores are cleared, and it leaves no stamp")
    func signOutEndsTheLoad() async {
        let loads = OutlivingLoads.shared
        let freshness = LoadFreshness(network: NetworkReturn())
        let gate = Gate()
        var store = "old account"
        let view = Task {
            await freshness.runOutlivingView("k") {
                await gate.pass()
                guard !Task.isCancelled else { return false }
                store = "old account, late"
                return true
            }
        }
        await until { gate.entered == 1 }
        view.cancel()

        // The order of `performFullLocalLogout`.
        loads.cancelAll()
        await loads.settle()
        #expect(loads.isIdle, "nothing of the old account is left running")
        store = ""

        gate.open()
        await view.value
        #expect(store.isEmpty, "a load of the old account wrote after the clear")
        #expect(!freshness.isFresh("k"))
    }

    @Test("a load that ignores its cancellation cannot hang the sign-out")
    func settleIsBounded() async {
        let loads = OutlivingLoads()
        let gate = Gate()
        let task = loads.start { await gate.pass(honoursCancellation: false) }
        await until { gate.entered == 1 }
        loads.cancelAll()
        await loads.settle(within: .milliseconds(50))
        #expect(!loads.isIdle)
        gate.open()
        await task.value
        #expect(loads.isIdle)
    }

    @Test("a withdrawn share inside such a load empties the caches without waiting for itself")
    func cleanupFromWithinALoad() async {
        let loads = OutlivingLoads()
        var waited: Duration = .zero
        let task = loads.start {
            let start = ContinuousClock.now
            loads.cancelAll()
            await loads.settle(within: .seconds(20))
            waited = ContinuousClock.now - start
        }
        await task.value
        #expect(waited < .seconds(10), "the load waited for its own end")
    }

    @Test("a withdrawn share inside such a load still waits for every other load")
    func cleanupFromWithinWaitsForTheOthers() async {
        let loads = OutlivingLoads()
        let gate = Gate()
        var otherEnded = false
        let other = loads.start {
            await gate.pass(honoursCancellation: false)
            otherEnded = true
        }
        await until { gate.entered == 1 }
        var endedBeforeTheClear = false
        let task = loads.start {
            loads.cancelAll()
            Task { gate.open() }
            await loads.settle(within: .seconds(20))
            endedBeforeTheClear = otherEnded
        }
        await task.value
        await other.value
        #expect(endedBeforeTheClear, "the stores were cleared with another load still running")
    }
}
