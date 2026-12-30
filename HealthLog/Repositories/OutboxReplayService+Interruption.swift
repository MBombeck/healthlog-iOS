import Foundation

// Answers the replay used to delete although they are not a refusal.
//
// Until C4 every error that was neither `shouldPersistToOutbox` nor a decode
// failure of our own payload reached `onNonRetriable`, and that removed the
// row. Three classes of answer got there without the server ever saying "no":
//
//   * **Cancellation.** `URLError.cancelled` (mapped to `HLError.canceled`) or
//     a raw `CancellationError` out of `APIClient`'s back-off sleep — what a
//     `BGTask` expiration, the end of a background window or an app suspend
//     produces while a row is on the wire. The queued medication intake, blood
//     pressure or mood entry was deleted, and the footer called it a server
//     rejection. A HealthKit page went the same way, after its importer had
//     already moved the anchor past it.
//   * **An unreadable 2xx** (`HLError.decoding`): the write may well have
//     landed, or a captive portal answered in its place. Deleting it lost the
//     second case; sending it again blindly would duplicate the first.
//   * **A refusal the server names** (a 4xx): the row was removed, so the data
//     of a refused create or edit was gone, only a count was left.
//
// Now:
//
//   * a cancellation leaves the row exactly as it was — no attempt counted, no
//     stamp — and ends the pass; the next trigger carries on;
//   * an unreadable 2xx is "sent, unconfirmed": the row stays and goes out
//     again under the SAME idempotency key, which the server answers with the
//     first response for 24 h (`src/lib/idempotency.ts`, v1.39.0). Once that
//     window has run out it is never sent again but dead-lettered — retained,
//     counted, recoverable;
//   * a named refusal dead-letters the row instead of deleting it, unless the
//     row carries nothing to lose (a delete) or its readings are already in
//     the skip register (a refused HealthKit page).

extension OutboxReplayService {
    /// How long after the first unconfirmed send a re-send is still answered
    /// from the server's idempotency cache: its TTL is 24 h, one hour stays
    /// free for clock skew and time on the wire.
    static let unconfirmedResendWindow: TimeInterval = 23 * 3600

    /// `lastError` of an unconfirmed row: this prefix plus the epoch second of
    /// the first unreadable answer.
    static let unconfirmedPrefix = "unconfirmed:since="

    /// Kinds whose server side folds a repeat by `externalId` (measurement and
    /// workout batches upsert, A5: a delete by `externalId` touches a row once),
    /// so a re-send is harmless at any age and the window does not apply.
    static let externalIdDedupedKinds: Set<OutboxQueue.Operation.Kind> = [
        .syncHealthKitSample, .uploadWorkoutBatch, .deleteHealthKitSamples,
        .uploadAppleHealthSymptoms, .deleteAppleHealthRecords
    ]

    /// Kinds whose undo has to know whether the server may have the write. The
    /// row says so before every send, so a crash or a suspend cannot lose it.
    static let sendNotedKinds: Set<OutboxQueue.Operation.Kind> = OutboxQueue.takeKinds.union([.updateMedication, .deleteMedication])

    /// Edits and deletes that can be queued on a reading or mood before it lands.
    static let instantKeyedDependentKinds: Set<OutboxQueue.Operation.Kind> = [
        .updateMeasurement, .deleteMeasurement, .updateMood, .deleteMood
    ]

    /// Kinds that carry nothing a refusal could lose: the record is either gone
    /// already or still on the server.
    static let deleteKinds: Set<OutboxQueue.Operation.Kind> = [
        .deleteMeasurement, .bulkDeleteMeasurements, .deleteMood, .deleteMedication, .deleteIntake, .undoUnansweredIntake,
        .deleteMedicationSideEffect, .deleteMedicationInventory, .deleteCycleDayLog, .deleteLab,
        .deleteBiomarker, .deleteIllnessEpisode, .deleteAllergy, .deleteFamilyHistory,
        .deleteCustomMetric, .deleteCustomMetricEntry, .deleteHealthKitSamples, .deleteAppleHealthRecords
    ]

    // MARK: - Cancellation

    /// `true` when the failure says "stopped", not "no": the task was
    /// cancelled, the request was cancelled on the wire, or there is no server
    /// to send to at all. None of it is the write's fault.
    static func isInterruption(_ error: Error) -> Bool {
        if Task.isCancelled || error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        switch error as? HLError {
        // `APIClient` reports a write cut off on the wire (task still
        // running) as `.network(.writeCancelled)`; for the replay it is the same
        // interruption as `.canceled`.
        case .canceled?, .serverNotConfigured?, .network(.writeCancelled)?: return true
        default: return false
        }
    }

    /// The pass stops here and the row stays exactly as it was.
    func onInterrupted(_ op: OutboxQueue.Operation) {
        // Kind is a finite operator-grade enum; no id, no payload.
        // swiftlint:disable:next hllog_public_privacy_interpolation
        HLLog.outbox.info("Op \(op.kind.rawValue, privacy: .public) interrupted — row untouched, pass ends")
    }

    /// `onNonRetriable`, plus the entity key the pass must hold back: the row's
    /// own, while it stays live (unconfirmed or parked), so a dependent update
    /// or delete cannot overtake its create.
    func holdingDependents(_ op: OutboxQueue.Operation, afterNonRetriable error: Error, now: Date) async -> Set<String> {
        await onNonRetriable(op, error: error, now: now) ? op.orderKeys : []
    }

    /// Whether a row this pass does not send goes out later by itself: its
    /// first send is running, or it sits in a back-off or the server's
    /// rate-limit hold. Later changes of the same record then wait behind it.
    /// A row that is gone, delivered, set aside or out of attempts holds
    /// nobody up.
    func stillHasItsTurn(_ op: OutboxQueue.Operation, now: Date) async -> Bool {
        if await outbox.isSending(op.id) { return true }
        guard !isDelivered(op), op.holdReason(maxAttempts: maxAttempts) == nil, isOnHoldThisPass(op, now: now) else { return false }
        return await outbox.isReplayable(op.id)
    }

    // MARK: - Sent, unconfirmed

    /// The row's first unconfirmed answer, read from its `lastError` marker.
    static func unconfirmedSince(_ lastError: String?) -> Date? {
        guard let lastError, lastError.hasPrefix(unconfirmedPrefix),
              let seconds = TimeInterval(lastError.dropFirst(unconfirmedPrefix.count)) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// The pre-send gate of the pass. A delivered row only owes its local
    /// delete (audit B-2) and is finished here. A row whose unconfirmed window
    /// has run out is dead-lettered here, before it could go out a second time
    /// as a new record. A kind the server folds or that changes an existing
    /// record (a dose, an edit, a delete) is never held to it: a dose that
    /// timed out for a day would otherwise stand as not taken. Everything else defers to ``isOnHoldThisPass(_:now:)``.
    func holdsThisPass(_ op: OutboxQueue.Operation, now: Date) async -> Bool {
        // A row whose first send is still running belongs to that send, and a
        // row that has gone since the snapshot was taken is nobody's.
        guard await outbox.isReplayable(op.id) else { return true }
        if isDelivered(op) {
            await completeDelivery(op)
            return true
        }
        if !OutboxQueue.resendSafeAtAnyAge.contains(op.kind),
           let since = Self.unconfirmedSince(op.lastError),
           now.timeIntervalSince(since) >= Self.unconfirmedResendWindow
        {
            await retainAsDeadLetter(op, reason: .responseUnreadable, lastError: op.lastError, now: now)
            return true
        }
        return isOnHoldThisPass(op, now: now)
    }

    /// An unreadable 2xx: keep the row, count the attempt, and remember when
    /// the first such answer came so the window above holds across passes.
    func onUnconfirmed(_ op: OutboxQueue.Operation, now: Date) async {
        try? await outbox.incrementAttempts(id: op.id, lastError: Self.unconfirmedMarker(op, now: now))
        // Kind is a finite operator-grade enum; no id, no payload.
        // swiftlint:disable:next hllog_public_privacy_interpolation
        HLLog.outbox.warning("Op \(op.kind.rawValue, privacy: .public) sent, unconfirmed — kept for a re-send under its key")
    }

    /// Before the send of a ``sendNotedKinds`` row. A send that surely never
    /// left the device writes its own reason over it.
    func noteSend(_ op: OutboxQueue.Operation, now: Date) async {
        guard Self.sendNotedKinds.contains(op.kind), Self.unconfirmedSince(op.lastError) == nil else { return }
        await outbox.setLastError(Self.unconfirmedMarker(op, now: now), id: op.id)
    }

    /// The marker of an unconfirmed row: the first unconfirmed answer it got,
    /// or `now` when this is the first.
    static func unconfirmedMarker(_ op: OutboxQueue.Operation, now: Date) -> String {
        let since = unconfirmedSince(op.lastError) ?? now
        return "\(unconfirmedPrefix)\(Int(since.timeIntervalSince1970))"
    }

    /// 1.4 (S3) — a failure after which the write may be on the server: the
    /// request went out and its answer never came (a timeout, a connection
    /// lost on the wire). No connection at all, or no name resolution, means
    /// nothing was sent. Kinds the server folds by `externalId` do not need
    /// the window (see ``holdsThisPass(_:now:)``) and keep their plain retry.
    static func mayHaveLanded(_ error: HLError, kind: OutboxQueue.Operation.Kind) -> Bool {
        guard !externalIdDedupedKinds.contains(kind) else { return false }
        // The server commits an intake or a changed medication first and does
        // the rest of its work after; a 502 comes from the proxy in between.
        if sendNotedKinds.contains(kind), case let .server(status, _, _) = error, (500 ... 599).contains(status) { return true }
        return error == .network(.timeout) || error == .network(.connectionLost)
    }

    /// The `lastError` a counted retriable failure writes: its own text, unless
    /// the row is unconfirmed — then the marker stays, or a later timeout would
    /// restart the window and let a re-send out past the server's cache.
    static func lastErrorKeepingUnconfirmed(_ op: OutboxQueue.Operation, _ sanitized: String) -> String {
        unconfirmedSince(op.lastError) != nil ? (op.lastError ?? sanitized) : sanitized
    }

    // MARK: - Refusals

    /// Whether dropping the row after a refusal loses nothing: a delete, or a
    /// HealthKit page whose refused readings `dispatchHealthKitBatch` has
    /// already written into the skip register.
    static func refusalLosesNothing(_ op: OutboxQueue.Operation, error: Error) -> Bool {
        if deleteKinds.contains(op.kind) { return true }
        // The dose says something newer, and no repeat of this key changes that.
        if doseKinds.contains(op.kind), let err = error as? HLError, IntakeUndoPrecondition.isChangedSinceSeen(err) { return true }
        // The question is gone or its visit is over: nothing to tick any more.
        if op.kind == .tickVisitQuestion, case .server = error as? HLError { return true }
        if op.kind == .syncHealthKitSample, case .refused = HealthKitBatchRejection.classify(error) { return true }
        return false
    }

    /// Out of the live queue, never sent again, still on disk and counted —
    /// the same lane `onUndecodablePayload` uses.
    func retainAsDeadLetter(
        _ op: OutboxQueue.Operation,
        reason: OutboxDiscardNotice.Reason,
        lastError: String?,
        now: Date
    ) async {
        // Kind and reason are finite operator-grade vocabulary.
        // swiftlint:disable:next hllog_public_privacy_interpolation
        HLLog.outbox.error("Op \(op.kind.rawValue, privacy: .public) dead-lettered (\(reason.rawValue, privacy: .public)) — retained")
        do {
            try await outbox.markDeadLetter(id: op.id, lastError: lastError, now: now)
        } catch {
            // The row stays live and meets the same answer next pass — the
            // safe direction.
            HLLog.outbox.error("Outbox dead-letter mark failed: \(LogSanitizer.redact(String(describing: error)))")
        }
        await settleOwnDose(op, landed: false)
        await tellDoseUnsaved(op)
        await publishDiscard(.init(kind: op.kind.rawValue, reason: reason))
    }
}
