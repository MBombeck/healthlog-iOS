import Foundation
import Observation
import os
import SwiftUI

/// A count of every cache invalidation in this process (a write, a sync that
/// brought new rows, a data-changed push, a sign-out).
///
/// A view that just loaded may skip its load when it comes back on screen
/// (``LoadFreshness``), but never across a change: the count moved, so the
/// next appearance loads again.
public enum DataChangeEpoch {
    private static let counter = OSAllocatedUnfairLock(initialState: 0)

    /// The bumps of the load running on this task (``LoadFreshness/run``),
    /// so it can tell its own invalidations from those of others.
    @TaskLocal static var ownBumps: OwnBumps?

    public static var current: Int {
        counter.withLock { $0 }
    }

    public static func bump() {
        counter.withLock { $0 &+= 1 }
        ownBumps?.add()
    }

    /// How often a load moved the count itself: the pre-load of a cumulative
    /// chart invalidates the series it is about to read again. Counted up the
    /// chain, so an outer load hears the bumps of a load it awaits.
    final class OwnBumps: Sendable {
        private let count = OSAllocatedUnfairLock(initialState: 0)
        private let parent: OwnBumps?

        init(parent: OwnBumps?) {
            self.parent = parent
        }

        var value: Int {
            count.withLock { $0 }
        }

        func add() {
            count.withLock { $0 &+= 1 }
            parent?.add()
        }
    }
}

/// Every return of the network in this process, and whether the interface
/// is up right now (fed by `BackendAvailability`).
///
/// A load that failed is asked again once the network is back, and a stamp
/// taken while the phone was offline (the cache answered, not the server)
/// does not outlive the return (``LoadFreshness``). Observable, so a view
/// that stays on screen hears of the return (`hlFreshTask`).
@MainActor
@Observable
public final class NetworkReturn {
    public static let shared = NetworkReturn()

    public init() {}

    /// How often the interface came back up.
    public private(set) var count = 0
    @ObservationIgnored public private(set) var isOnline = true

    /// Notes the interface state; a change from down to up is a return.
    public func note(online: Bool) {
        let returned = online && !isOnline
        isOnline = online
        if returned { count &+= 1 }
    }
}

/// **A load that just arrived is not run again because its view came back.**
///
/// SwiftUI restarts a `.task` every time its view appears: on a return to
/// the tab, after a pushed page is popped, when a covered screen shows
/// again. A screen with a dozen reads then asks the server a dozen times for
/// what it loaded seconds ago (#204). This ledger remembers when a load
/// last arrived; a new appearance within ``returnInterval`` skips it unless
/// data changed in between (``DataChangeEpoch``).
///
/// Only a load that arrived is remembered. One that failed, was cut off or
/// was cancelled leaves no stamp, so the next appearance asks again, and so
/// does the return of the network (``NetworkReturn``).
///
/// A pull to refresh, a retry and a changed key do not go through it: they
/// call the load directly.
@MainActor
public final class LoadFreshness {
    /// How long a finished load stands for a view that comes back.
    public nonisolated static let returnInterval: TimeInterval = 5 * 60

    private struct Stamp {
        let finishedAt: Date
        let epoch: Int
        /// Set on a stamp that stands only until the network returns: one
        /// taken offline, or the brake after a failure.
        let networkEpoch: Int?
    }

    private var stamps: [String: Stamp] = [:]
    /// Keys whose last run ended without arriving.
    private var open: Set<String> = []
    private let now: () -> Date
    private let network: NetworkReturn
    private let loads: OutlivingLoads

    public convenience init(now: @escaping () -> Date = { Date() }, network: NetworkReturn = .shared) {
        self.init(now: now, network: network, loads: .shared)
    }

    /// `loads`: who ends the loads that go on without their view; a test
    /// brings its own, so no other suite's sign-out ends its load.
    init(now: @escaping () -> Date = { Date() }, network: NetworkReturn, loads: OutlivingLoads) {
        self.now = now
        self.network = network
        self.loads = loads
    }

    /// Whether `key` arrived within `interval`, with no data change since.
    public func isFresh(_ key: String, within interval: TimeInterval = LoadFreshness.returnInterval) -> Bool {
        guard let stamp = stamps[key], stamp.epoch == DataChangeEpoch.current else { return false }
        if let networkEpoch = stamp.networkEpoch, networkEpoch != network.count { return false }
        let age = now().timeIntervalSince(stamp.finishedAt)
        return age >= 0 && age < interval
    }

    /// Whether the last run of `key` ended without arriving.
    public func isOpen(_ key: String) -> Bool {
        open.contains(key)
    }

    /// Notes that `key` arrived now. A stamp taken while the phone is
    /// offline stands only until the network returns, and so does one taken
    /// with `untilNetworkReturns` (the brake after a failed read).
    public func stamp(_ key: String, untilNetworkReturns: Bool = false) {
        stamp(key, epoch: DataChangeEpoch.current, untilNetworkReturns: untilNetworkReturns)
    }

    /// `epoch` is the count the load's data stands for. A load stamps the
    /// count from its start plus its own bumps, never the count at its end:
    /// a change of someone else that landed while it read was not in what
    /// it read, so the next appearance loads again.
    private func stamp(_ key: String, epoch: Int, untilNetworkReturns: Bool = false) {
        let provisional = untilNetworkReturns || !network.isOnline
        stamps[key] = Stamp(
            finishedAt: now(),
            epoch: epoch,
            networkEpoch: provisional ? network.count : nil
        )
        open.remove(key)
    }

    public func forget(_ key: String) {
        stamps[key] = nil
        open.remove(key)
    }

    /// Drops every stamp but that of `key`.
    public func keepOnly(_ key: String) {
        stamps = stamps.filter { $0.key == key }
        open = open.filter { $0 == key }
    }

    public func forgetAll() {
        stamps.removeAll()
        open.removeAll()
    }

    /// Runs `load` unless `key` is fresh, and stamps it only when the load
    /// arrived: `load` returns whether it did. A load that failed, came back
    /// without an answer or was cancelled (the view went away mid-read) is
    /// not stamped, so the next appearance asks again.
    ///
    /// A load that failed while the network came back is run once more right
    /// away: its requests were sent into the gap.
    public func run(
        _ key: String,
        within interval: TimeInterval = LoadFreshness.returnInterval,
        _ load: () async -> Bool
    ) async {
        guard !isFresh(key, within: interval) else { return }
        var networkEpoch: Int
        repeat {
            networkEpoch = network.count
            let startEpoch = DataChangeEpoch.current
            let own = DataChangeEpoch.OwnBumps(parent: DataChangeEpoch.ownBumps)
            let arrived = await DataChangeEpoch.$ownBumps.withValue(own) { await load() }
            guard !Task.isCancelled else { return }
            if arrived {
                stamp(key, epoch: startEpoch &+ own.value)
                return
            }
            open.insert(key)
        } while networkEpoch != network.count
    }

    /// The load that goes on without its view (``runOutlivingView(_:within:_:)``).
    private var outliving: (key: String, task: Task<Void, Never>)?

    /// ``run(_:within:_:)`` in a task the caller's cancellation does not
    /// reach. A caller that comes back while the load of `key` still runs
    /// waits for that one; one with another key cancels it, as a changed
    /// `.task(id:)` does.
    public func runOutlivingView(
        _ key: String,
        within interval: TimeInterval = LoadFreshness.returnInterval,
        _ load: @escaping @MainActor () async -> Bool
    ) async {
        if let outliving {
            if outliving.key == key, !outliving.task.isCancelled {
                await outliving.task.value
                return
            }
            outliving.task.cancel()
        }
        let task = loads.start { [self] in await run(key, within: interval, load) }
        outliving = (key, task)
        await task.value
        if outliving?.task == task { outliving = nil }
    }

    /// Whether a load that ended with these errors arrived. No error is an
    /// arrival, and so is a definite answer of the server (a refusal, a
    /// module that is off, a body that does not decode): asking again on the
    /// next appearance would get the same answer. A request that never got
    /// one (offline, timeout, cancelled, 5xx, rate limit) did not arrive.
    public nonisolated static func arrived(_ errors: HLError?...) -> Bool {
        errors.allSatisfy { $0?.leavesLoadOpen != true }
    }

    /// ``arrived(_:)`` for a thrown error of any type.
    public nonisolated static func arrived(despite error: any Error) -> Bool {
        if let error = error as? HLError { return !error.leavesLoadOpen }
        return false
    }
}

public extension HLError {
    /// Whether this failure left the question open: the request never got an
    /// answer, so the same load may well succeed a moment later.
    var leavesLoadOpen: Bool {
        switch self {
        case .network, .offline, .canceled, .rateLimited, .idempotencyReplayInFlight, .unknown:
            true
        case let .server(status, _, _):
            status >= 500
        default:
            false
        }
    }
}

private struct HLFreshTask<ID: Equatable>: ViewModifier {
    let id: ID
    let interval: TimeInterval
    let outlivesView: Bool
    /// Returns whether the load arrived; one that did not stays unstamped.
    let action: @MainActor () async -> Bool

    /// A reference, so a stamp never invalidates the view.
    @State private var freshness = LoadFreshness()
    /// Bumped when the network returns to a load that did not arrive.
    @State private var networkRetry = 0

    private struct Run: Equatable {
        let id: ID
        let networkRetry: Int
    }

    private var key: String {
        String(describing: id)
    }

    func body(content: Content) -> some View {
        content
            .task(id: Run(id: id, networkRetry: networkRetry)) {
                // Only the load of the current key stands: a key that changed
                // away and back loads again.
                freshness.keepOnly(key)
                if outlivesView {
                    await freshness.runOutlivingView(key, within: interval, action)
                } else {
                    await freshness.run(key, within: interval, action)
                }
            }
            // The view stays on screen, so no new appearance would ask again.
            .onChange(of: NetworkReturn.shared.count) { _, _ in
                guard freshness.isOpen(key) else { return }
                networkRetry &+= 1
            }
    }
}

public extension View {
    /// `.task(id:)` for a load: runs on the first appearance and whenever
    /// `id` changes, but not again because the view came back on screen
    /// shortly after the load arrived (``LoadFreshness``).
    ///
    /// `action` returns whether the load arrived (``LoadFreshness/arrived(_:)``
    /// reads it off a store's error). One that did not is asked again on the
    /// next appearance, and at once when the network returns.
    ///
    /// `outlivesView`: the load runs to its end when the view leaves the
    /// screen (``OutlivingLoads``). Only for a load that fills stores the view
    /// does not own.
    func hlFreshTask(
        id: some Equatable,
        within interval: TimeInterval = LoadFreshness.returnInterval,
        outlivesView: Bool = false,
        _ action: @escaping @MainActor () async -> Bool
    ) -> some View {
        modifier(HLFreshTask(id: id, interval: interval, outlivesView: outlivesView, action: action))
    }

    /// ``hlFreshTask(id:within:outlivesView:_:)`` for a load without a key.
    func hlFreshTask(
        within interval: TimeInterval = LoadFreshness.returnInterval,
        outlivesView: Bool = false,
        _ action: @escaping @MainActor () async -> Bool
    ) -> some View {
        modifier(HLFreshTask(id: 0, interval: interval, outlivesView: outlivesView, action: action))
    }
}
