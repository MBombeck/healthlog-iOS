import Foundation
import Synchronization

// MARK: - Who owns a member's work

extension ForegroundPassPlan {
    /// Whose task a member's work runs in once the pass's deadline fires.
    enum WorkOwner: Sendable {
        /// Ends on the device within the budget. The deadline may cut it.
        case pass
        /// Only starts work that already has an owner of its own (a store, a
        /// runner, the repository) and returns.
        case handsOff
        /// Asks the server or `healthd`. It runs in a task of its own: the
        /// deadline ends the wait, never the work. The end of the account
        /// does end it (``OutlivingLoads``): what it reads is that account's.
        case ownTask
        /// The same, but the end of the account does not cancel it either,
        /// because the work decides itself whose it is:
        /// - `webDeletionReconcile` *is* the end of the account. It runs the
        ///   sign-out, which would cancel it in the middle of its own wipe.
        /// - `outboxDrain` asks for every row whose it is and sends nothing
        ///   for an account that left. A cancelled pass would end the row on
        ///   the wire unanswered, and the pass it runs next for a sign-in it
        ///   turned away would start cancelled.
        case ownTaskBeyondAccount
    }

    /// **The deadline bounds the wait, not the work.** An answer that took
    /// longer than 250 ms used to be thrown away with the member that asked
    /// for it, on every foreground again: after a server update the features
    /// of `GET /api/version` never arrived over a slow connection, and the
    /// writes made offline were not sent. Members were moved into tasks of
    /// their own one report at a time (#188, M2, V1); now every member says
    /// here which kind it is. No `default`: a new member does not build
    /// without an answer.
    static func workOwner(of member: ForegroundMember) -> WorkOwner {
        switch member {
        case .focusFilter, .badgeRefresh, .swrCacheSweep, .doctorReportSweep:
            .pass
        case .medicationLoad, .healthKitStats, .relayReceipts:
            .handsOff
        case .networkRevalidate, .healthKitReadiness, .moodReminder, .moodRevalidate, .cycleGate,
             .dashboardSummary, .insightsWarm:
            .ownTask
        case .webDeletionReconcile, .outboxDrain:
            .ownTaskBeyondAccount
        }
    }

    /// The step the pass runs for `member`: its work, in the task
    /// ``workOwner(of:)`` gives it.
    ///
    /// - Parameter loads: who ends the work with the account; `nil` is
    ///   ``OutlivingLoads/shared``, the one every sign-out ends.
    static func step(
        _ member: ForegroundMember,
        endingWith loads: OutlivingLoads? = nil,
        _ work: @escaping ForegroundWork
    ) -> ForegroundStep {
        let owner = workOwner(of: member)
        return switch owner {
        case .pass, .handsOff: ForegroundStep(member, work)
        case .ownTask, .ownTaskBeyondAccount:
            ForegroundStep(member, inOwnTask(work, endsWithAccount: owner == .ownTask, loads: loads))
        }
    }

    /// `work` in a task the deadline does not reach.
    private static func inOwnTask(
        _ work: @escaping ForegroundWork,
        endsWithAccount: Bool,
        loads: OutlivingLoads?
    ) -> ForegroundWork {
        { session in
            let failure = StepFailure()
            let run = endsWithAccount
                ? await startEndingWithAccount(work, session: session, loads: loads, failure: failure)
                : _Concurrency.Task { await failure.catching { try await work(session) } }
            await OwnedReloadWait.untilDoneOrCancelled(run)
            guard !_Concurrency.Task.isCancelled else { return }
            try failure.rethrow()
        }
    }

    /// Registered on the main actor, where the end of the account cancels what
    /// is registered. It may have come first: then nothing starts.
    @MainActor
    private static func startEndingWithAccount(
        _ work: @escaping ForegroundWork,
        session: ForegroundSession,
        loads: OutlivingLoads?,
        failure: StepFailure
    ) -> _Concurrency.Task<Void, Never> {
        (loads ?? .shared).start {
            guard session.ownsAccount else { return }
            await failure.catching { try await work(session) }
        }
    }

    /// Carries the error of a step out of its own task: a load has nobody to
    /// throw to, the pass does.
    private final class StepFailure: Sendable {
        private let error = Mutex<(any Error)?>(nil)

        func catching(_ work: @Sendable () async throws -> Void) async {
            do {
                try await work()
            } catch {
                self.error.withLock { $0 = error }
            }
        }

        func rethrow() throws {
            if let error = error.withLock({ $0 }) { throw error }
        }
    }
}
