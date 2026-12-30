import Foundation

/// **A take that is taken back leaves every surface, by one ending.**
///
/// A dose marked on the card books its take under the optimistic row of the
/// slot (`synth:` id) and notes it in the shared ledger; a take from a
/// notification, the widget or a Live Activity notes it there as well. So a
/// take has three holders: the server's row, this device's optimistic row and
/// the ledger entry of the slot. Beta 328 cleared all three for a delete from
/// "All entries" only. The undo of an external take cleared no ledger entry
/// (the next read within the ledger's flight margin folded the dose back as
/// taken), the undo of an own mark cleared by write key and read nothing, and
/// a delete that went to the outbox cleared nothing at all.
///
/// Every way a take is taken back now ends in
/// ``finishIntakeTakenBack(_:landed:sessionLease:)``.
extension MedicationsStore {
    /// What was taken back, as far as the caller knows it. Whatever is
    /// missing is looked up; nothing here is required for the ending to run.
    struct IntakeTakenBack: Equatable {
        let medicationId: String
        /// The slot the take was booked for. Without it the slot of the row
        /// named by ``eventId`` or ``optimisticRowId`` counts.
        var slotAt: Date?
        /// The server's row that was deleted.
        var eventId: String?
        /// This device's optimistic row of the mark.
        var optimisticRowId: String?
        /// The idempotency key the take went out under.
        var writeKey: String?
    }

    /// The slot of a take that is taken back: the one the caller named, else
    /// the slot of the today row that holds the take.
    nonisolated static func slot(of takenBack: IntakeTakenBack, in rows: [MedicationIntake]) -> Date? {
        if let slotAt = takenBack.slotAt { return slotAt }
        let ids = [takenBack.eventId, takenBack.optimisticRowId].compactMap(\.self)
        guard let row = rows.first(where: { $0.medicationId == takenBack.medicationId && ids.contains($0.id) }) else {
            return nil
        }
        return row.doseState?.slotInstant ?? row.scheduledAt
    }

    /// The today rows a take took with it: the server's row, the optimistic
    /// row of the mark, and every optimistic take or skip of the same slot
    /// (``rowsSettledByDeletedIntake(eventId:medicationId:slotAt:in:)``).
    nonisolated static func rowsSettled(by takenBack: IntakeTakenBack, slotAt: Date?, in rows: [MedicationIntake]) -> Set<String> {
        var gone = rowsSettledByDeletedIntake(
            eventId: takenBack.eventId, medicationId: takenBack.medicationId, slotAt: slotAt, in: rows
        )
        if let optimistic = takenBack.optimisticRowId, rows.contains(where: { $0.id == optimistic }) {
            gone.insert(optimistic)
        }
        return gone
    }

    // `finishIntakeTakenBack(_:landed:sessionLease:)`, the one ending, lives
    // with the other session-fenced effects in
    // `MedicationsStore+SessionGuard.swift`.

    /// The undo of a mark on the slot's own row put it back to what it was.
    /// When that is open again the take is taken back like any other; the
    /// row itself stays, it is the dose.
    func finishReopenedRow(
        _ snapshot: MedicationIntake,
        outcome: WriteOutcome,
        writeKey: String?,
        sessionLease: AuthenticatedSessionLease
    ) async {
        guard outcome.didLand, snapshot.status != .taken, snapshot.status != .skipped else { return }
        let takenBack = IntakeTakenBack(
            medicationId: snapshot.medicationId,
            slotAt: snapshot.doseState?.slotInstant ?? snapshot.scheduledAt,
            writeKey: writeKey
        )
        await finishIntakeTakenBack(takenBack, landed: outcome == .success, sessionLease: sessionLease)
    }

    /// The ledger's part of the ending: whatever it holds for the slot of
    /// the take goes, whoever wrote it. The widget, the Live Activity and the
    /// next fold then no longer resolve the dose from it.
    func forgetTake(_ takenBack: IntakeTakenBack, slotAt: Date?) {
        forgetOwnWrite(takenBack.writeKey)
        guard let slotAt else { return }
        adoptStoredResolvedSlots() // the take may be older than this process
        noteReopenedSlot(takenBack, slotAt: slotAt)
        resolvedDoseLedger.forgetSlot(medicationId: takenBack.medicationId, slotAt: slotAt)
        reopenDayBefore(medicationId: takenBack.medicationId, slotAt: slotAt)
        beyondToday.slots.removeAll {
            $0.medicationId == takenBack.medicationId && abs($0.scheduledAt.timeIntervalSince(slotAt)) <= ResolvedReminderPlan
                .driftTolerance
        }
    }
}

extension MedicationsStore {
    /// The today rows a deleted intake took with it: the row with its id,
    /// and, with the slot it was booked for, this device's optimistic row of
    /// the same dose (taken or skipped, `synth:` id, its slot within
    /// ``ResolvedReminderPlan/driftTolerance``). A server row of another id
    /// stays: its state is the server's, and the read after the delete
    /// brings it.
    nonisolated static func rowsSettledByDeletedIntake(
        eventId: String?,
        medicationId: String,
        slotAt: Date?,
        in rows: [MedicationIntake]
    ) -> Set<String> {
        Set(rows.filter { row in
            if let eventId, row.id == eventId { return true }
            guard let slotAt, row.medicationId == medicationId, row.isSynthesizedPlaceholder,
                  row.status == .taken || row.status == .skipped else { return false }
            let slot = row.doseState?.slotInstant ?? row.scheduledAt
            return abs(slot.timeIntervalSince(slotAt)) <= ResolvedReminderPlan.driftTolerance
        }.map(\.id))
    }

    // `readTodayAfterDelete()` lives with the other session-fenced tasks in
    // `MedicationsStore+SessionGuard.swift`.
}
