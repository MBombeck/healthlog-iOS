import Foundation

/// **Loads that run to their end although their view went away (#204).**
///
/// SwiftUI cancels a `.task` when its view leaves the screen. A person who
/// looked into Insights for a second and went back threw away every request
/// on the wire, and the next look sent them all again. Such a load runs here
/// instead, in a task of its own (`hlFreshTask(outlivesView:)`), and so does
/// the work of a foreground pass that asks the server
/// (``ForegroundPassPlan/WorkOwner/ownTask``).
///
/// What the view's end no longer stops, the account's end must. Every sign-out,
/// server switch, record switch and data reset calls ``cancelAll()`` before it
/// drops a cache or clears a store, and ``settle(within:)`` after the caches
/// are gone, so a load of the old account neither starts another request nor
/// writes into a store that was just emptied.
@MainActor
final class OutlivingLoads {
    static let shared = OutlivingLoads()

    /// The load the current task belongs to. A withdrawn share found inside
    /// one empties the caches from within it (`SharingRecoveryEvent`), and
    /// that must not wait for itself, only for the others. A 401 does not
    /// come this way: its sign-out runs apart (``UnauthorizedHandlerRef``)
    /// and waits for this load too.
    @TaskLocal static var current: UUID?

    private var running: [UUID: Task<Void, Never>] = [:]

    var isIdle: Bool {
        running.isEmpty
    }

    func start(_ load: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let id = UUID()
        let task = Task {
            await Self.$current.withValue(id) { await load() }
            running[id] = nil
        }
        running[id] = task
        return task
    }

    func cancelAll() {
        for task in running.values {
            task.cancel()
        }
    }

    /// Waits until the cancelled loads have ended, `limit` at the most: a
    /// sign-out must never hang on a request that ignores its cancellation.
    func settle(within limit: Duration = .seconds(1)) async {
        let own = Self.current
        let deadline = ContinuousClock.now + limit
        while running.keys.contains(where: { $0 != own }), ContinuousClock.now < deadline {
            // Unaffected by the caller's own cancellation, unlike a bare sleep.
            await Task.detached { try? await Task.sleep(for: .milliseconds(5)) }.value
        }
    }
}
