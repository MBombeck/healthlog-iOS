import Foundation

// **A dose never stands open longer than until the server's answer.**
//
// While a write waits, every surface shows what the person asked for. When it
// ends any other way than asked (the server had a take already, refused the
// delete, found the row changed, gave the edit up), that picture is wrong, and
// an undo that ends so leaves a taken dose standing as open. So whenever a
// write that changes a dose has left the queue, however it ended, today is
// read again once, after the pass.

extension OutboxReplayService {
    typealias DosesSettledNotifier = @Sendable () async -> Void

    /// Every kind that changes what a dose shows: take, skip, "later", free
    /// intake, edit, delete and undo.
    static let doseChangingKinds: Set<OutboxQueue.Operation.Kind> = OutboxQueue.takeKinds
        .union([.updateIntake, .deleteIntake, .undoUnansweredIntake])

    /// Composition-root wiring, filled inside the init tick like
    /// ``setAlreadyTakenNotifier(_:)``.
    nonisolated func setDosesSettledNotifier(_ notifier: DosesSettledNotifier?) {
        dosesSettledSlot.withLock { $0 = notifier }
    }

    func noteDoseSettled(_ op: OutboxQueue.Operation) {
        if Self.doseChangingKinds.contains(op.kind) { hasSettledDoses = true }
    }

    /// Outside the pass and its guard: a slow read holds no write up.
    func publishSettledDoses() async {
        guard hasSettledDoses, let notifier = dosesSettledSlot.withLock({ $0 }) else { return }
        hasSettledDoses = false
        await notifier()
    }
}
