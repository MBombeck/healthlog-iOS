import Foundation

/// Mutable Sendable cell that lets the `APIClient` close over an unauthorized-handler
/// reference *before* the `AuthStore` exists. Parallel 401 answers start the
/// sign-out only once (audit finding #4): while it runs, the others are dropped.
///
/// **Two halves, and only the first is waited for.** Whether a 401 ends the
/// session is decided before the request that met it returns, while the
/// account boundary still says whose it is. The sign-out itself runs in a
/// task of its own: it cancels the loads of the leaving account and waits for
/// their end, and the request may be sent by one of them. Waiting for the
/// sign-out there made both wait for each other, and the app stayed signed in
/// and empty until it was started again.
///
/// **The sign-out holds background time of its own.** A session usually ends
/// in the background: a silent push or a HealthKit delivery meets the 401.
/// The request returns, the wake is reported done, and iOS may suspend the
/// app in the middle of the sign-out, before the token is gone and before the
/// notice that the reminders went with the session. The assertion is taken
/// before the request returns, so there is no gap between the two.
///
/// **The latch opens by itself** when the sign-out ends, or when the 401 was
/// declined. It used to stay shut until the next sign-out had run; a declined
/// 401 (a mistyped password, a late answer on the sign-in screen) runs none,
/// and from then on no 401 could end the session.
public final class UnauthorizedHandlerRef: @unchecked Sendable {
    private struct Handler {
        let endsSession: @Sendable () async -> Bool
        let signOut: @Sendable () async -> Void
    }

    /// The name of the background assertion; a fixed literal, never data.
    static let leaseName = "auth.signOut"

    private let lock = NSLock()
    let backgroundLease: any BackgroundExecutionLeasing
    private var handler: Handler?
    /// The start of the sign-out under way, `nil` while there is none.
    private var underWay: Task<Task<Void, Never>?, Never>?

    /// - Parameter backgroundLease: holds the app awake for the sign-out. The
    ///   app passes the UIKit one.
    public init(backgroundLease: any BackgroundExecutionLeasing = UnconditionalBackgroundExecutionLease()) {
        self.backgroundLease = backgroundLease
    }

    /// - Parameters:
    ///   - endsSession: whether this 401 ends a session at all. Waited for,
    ///     so it must not wait for a request itself.
    ///   - signOut: the sign-out, run in a task of its own.
    public func set(
        endsSession: @escaping @Sendable () async -> Bool = { true },
        _ signOut: @escaping @Sendable () async -> Void
    ) {
        // `withLock` keeps the entire critical section sync — required since Swift 6
        // hides NSLock.lock()/unlock() from async contexts (suspending while holding
        // a lock can deadlock the cooperative thread pool).
        lock.withLock { handler = Handler(endsSession: endsSession, signOut: signOut) }
    }

    /// What a request does with its 401: decide, start the sign-out, go on.
    /// Detached, so the sign-out inherits neither the cancellation of the load
    /// it comes from nor its identity (``OutlivingLoads/current``).
    ///
    /// A 401 that meets a sign-out under way starts none, but waits for the
    /// start of that one: the wake it belongs to may end next, and by then the
    /// background time must be held.
    ///
    /// - Returns: the sign-out, `nil` when this 401 starts none. A request
    ///   never waits for it.
    @discardableResult
    public func announce() async -> Task<Void, Never>? {
        let (start, isOwn) = lock.withLock { () -> (Task<Task<Void, Never>?, Never>?, Bool) in
            if let underWay { return (underWay, false) }
            guard let handler else { return (nil, false) }
            let start = Task.detached(priority: .userInitiated) { await self.start(handler) }
            underWay = start
            return (start, true)
        }
        let signOut = await start?.value
        return isOwn ? signOut : nil
    }

    private func start(_ handler: Handler) async -> Task<Void, Never>? {
        guard await handler.endsSession() else {
            release()
            return nil
        }
        let signOut = Task.detached(priority: .userInitiated) {
            await handler.signOut()
            self.release()
        }
        await holdBackgroundTime(for: signOut)
        return signOut
    }

    /// Returns once the assertion is taken, or refused; it ends with `signOut`.
    ///
    /// The lease holds a task that only waits for the sign-out. Refused time
    /// therefore still signs out, and time that runs out cancels the wait and
    /// not the sign-out, which goes on when the app does.
    private func holdBackgroundTime(for signOut: Task<Void, Never>) async {
        let (answered, answer) = AsyncStream<Void>.makeStream()
        let lease = backgroundLease
        Task.detached(priority: .userInitiated) {
            _ = try? await lease.withLease(named: Self.leaseName) {
                answer.finish()
                await signOut.value
            }
            // Refused: the body never ran.
            answer.finish()
        }
        for await _ in answered {}
    }

    /// ``announce()`` and the whole sign-out, for a caller the sign-out does
    /// not wait for.
    public func invoke() async {
        await announce()?.value
    }

    private func release() {
        lock.withLock { underWay = nil }
    }
}
