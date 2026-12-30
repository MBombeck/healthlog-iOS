import Foundation

extension OutboxReplayService {
    /// Told once per dose the replay stops sending; `nil` for one an older
    /// build queued without its medication.
    typealias DoseUnsavedNotifier = @Sendable (_ medicationId: String?, _ at: Date?) async -> Void

    /// Composition-root wiring, filled inside the init tick like
    /// ``setAlreadyTakenNotifier(_:)``.
    nonisolated func setDoseUnsavedNotifier(_ notifier: DoseUnsavedNotifier?) {
        doseUnsavedSlot.withLock { $0 = notifier }
    }

    /// A dose the person sends again can be days old and taken since, here, on
    /// the web or by a pill box. The server is asked before every send, or an
    /// older one would write the old time over the new. Without an answer
    /// nothing goes out; a take that is there ends the row as delivered.
    func askBeforeResend(_ op: OutboxQueue.Operation) async throws {
        struct Resend: Decodable { let asksFirst: Bool? }
        guard OutboxQueue.takeKinds.contains(op.kind),
              (try? decoder.decode(Resend.self, from: op.payload))?.asksFirst == true,
              let mark = op.intakeMark, !mark.skipped, let slotAt = mark.slotAt else { return }
        try await medicationsRepo.requireNoTake(medicationId: mark.medicationId, slotAt: slotAt)
    }

    /// The row's last counted try has failed: nothing sends it from here on, so
    /// the dose must not stand as taken until the sweep a week later.
    func onDoseRetriesSpent(_ op: OutboxQueue.Operation) async {
        guard OutboxQueue.takeKinds.contains(op.kind), op.attempts + 1 >= maxAttempts else { return }
        await settleOwnDose(op, landed: false)
        await tellDoseUnsaved(op)
    }

    /// Doses an older build ran out of retries for still stand as taken in the
    /// ledger. Once per launch they are opened again; Home names them.
    func reopenSpentDosesOnce() async {
        guard !hasReopenedSpentDoses else { return }
        hasReopenedSpentDoses = true
        let user = currentUserProvider()
        for op in await outbox.snapshot
            where OutboxQueue.takeKinds.contains(op.kind) && op.belongs(to: user) && op.holdReason(maxAttempts: maxAttempts) != nil
        {
            await settleOwnDose(op, landed: false)
        }
    }

    /// A dose is never given up in silence.
    func tellDoseUnsaved(_ op: OutboxQueue.Operation) async {
        guard OutboxQueue.takeKinds.contains(op.kind), let notifier = doseUnsavedSlot.withLock({ $0 }) else { return }
        if case let .dose(medicationId, at) = op.unsentContent {
            await notifier(medicationId, at)
        } else {
            await notifier(nil, nil)
        }
    }
}
