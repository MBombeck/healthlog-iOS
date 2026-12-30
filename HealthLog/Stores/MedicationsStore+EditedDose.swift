import Foundation

// #366 — a dose marked in the history, and a mark that was never saved:
// both change what the watch, the widget and the Live Activity may name.

/// A dose the person marked as taken or skipped in the history.
struct EditedDose {
    let medicationId: String
    let eventId: String
    let slotAt: Date
    let status: IntakeStatus
    let takenAt: Date?

    /// `nil` for a patch that marks nothing (a corrected time, a pin).
    init?(medicationId: String, eventId: String, slotAt: Date, patch: MedicationsRepository.IntakePatch) {
        guard let skipped = patch.skipped else { return nil }
        self.medicationId = medicationId
        self.eventId = eventId
        self.slotAt = slotAt
        status = skipped ? .skipped : .taken
        if case let .value(instant) = patch.takenAt { takenAt = instant } else { takenAt = nil }
    }
}

extension MedicationsStore {
    /// The mark landed, or waits in the outbox. Today's row is patched
    /// already; a dose of the day before has none, so its slot is noted like
    /// every other write of this phone, and given up with the write.
    func settleEdited(_ dose: EditedDose, writeKey: String, awaitsUpload: Bool) {
        // Only what a surface could still name: an old entry changes nothing.
        guard Date.now.timeIntervalSince(dose.slotAt) <= ResolvedDoseLedger.maxAge else { return }
        let row = MedicationIntake(id: dose.eventId, medicationId: dose.medicationId, scheduledAt: dose.slotAt, status: dose.status)
        noteOwnMark(row, status: dose.status, takenAt: dose.takenAt ?? .now, writeKey: writeKey, awaitsUpload: awaitsUpload)
        if !awaitsUpload {
            // A take turned into a skip and back: the ledger only closes open rows.
            let word = ResolvedDose(
                medicationId: dose.medicationId, slotAt: dose.slotAt, takenAt: dose.takenAt, source: "IOS",
                outcome: dose.status == .taken ? .taken : .skipped
            )
            let rows = contract.dayBefore?.rows ?? []
            contract.dayBefore?.rows = rows.map {
                $0.isDose(of: dose.medicationId, at: dose.slotAt) ? Self.resolved($0, by: word) : $0
            }
        }
        onIntakesDidChange?()
    }

    /// The mark was refused. **#387** — with a take there (`already`) the
    /// dose is done, so no surface goes on offering it.
    func settleRefusedEdit(_ dose: EditedDose?, original: MedicationIntake?, already: MedicationAlreadyTaken?) async {
        guard let already else { return restoreIntakeSnapshot(original) }
        if let original { settleRefusedMark(intakeId: original.id, original: original, already: already) }
        guard let dose, Date.now.timeIntervalSince(dose.slotAt) <= ResolvedDoseLedger.maxAge else { return }
        await repo.noteTakeHeld(already, medicationId: dose.medicationId, slotAt: dose.slotAt)
    }

    /// **A corrected time or a released pin moved the take to another dose.**
    /// The server says so with the row it answers. The dose it left is open
    /// again, so nothing here goes on calling it done; the dose it is on now
    /// is done. Today is read again, and the day before is asked about, for
    /// another take may be on the dose it left. A take that stays where it
    /// was changes nothing.
    func settleMoved(_ updated: MedicationIntake, from slotBefore: Date) {
        guard !updated.isDose(of: updated.medicationId, at: slotBefore) else { return }
        forgetTake(IntakeTakenBack(medicationId: updated.medicationId), slotAt: slotBefore)
        for row in contract.dayBefore?.rows ?? [] where row.isDose(of: updated.medicationId, at: slotBefore) {
            // As if read before its time: nobody vouches for it.
            contract.dayBefore?.checked[row.id] = row.slotAt.addingTimeInterval(-1)
        }
        if updated.status == .taken, updated.slotAt >= Date.now.addingTimeInterval(-Self.resolvedWindowLookBack) {
            noteResolvedSlot(medicationId: updated.medicationId, slotAt: updated.slotAt)
        }
        onIntakesDidChange?()
        refreshResolvedSlotsAfterWrite(medicationId: updated.medicationId)
        readTodayAfterDelete()
    }

    /// **#388** — the same for an edit that waited in the outbox: what the
    /// server answers then counts like an answer that came at once. An edit an
    /// older build queued names no dose; its row says which one it was.
    func settleReplayedEdit(of eventId: String, _ updated: MedicationIntake, from slotBefore: Date?) {
        let known = (todayIntakes + (contract.dayBefore?.rows ?? [])).first { $0.id == eventId }
        if let idx = todayIntakes.firstIndex(where: { $0.id == eventId }) {
            bumpMutationGeneration() // An answer read before does not know it.
            todayIntakes[idx] = updated
        }
        guard let slotBefore = slotBefore ?? known?.slotAt else { return }
        settleMoved(updated, from: slotBefore)
    }

    /// This phone marked the row as taken and the write still waits. The
    /// history shows it as open until then, so a skip of it is the person's
    /// later word, not one that comes too late.
    func waitingTake(ofRow eventId: String) -> SeenIntake? {
        resolvedDoseLedger.read().last { $0.wasTaken && $0.isAwaitingUpload && $0.intakeId == eventId }
            .map { SeenIntake(takenAt: $0.takenAt, skipped: false, syncVersion: nil) }
    }

    /// **A dose any surface of this phone recorded is done here too.**
    ///
    /// The widget, the control, the Live Activity, Siri, the alarm and a
    /// banner write past this store, into the shared ledger. The reminder, the
    /// critical alarm, the badge and the widget all follow
    /// `onIntakesDidChange`, and with the app in memory nothing ran it: a dose
    /// taken at 07:45 on the Lock Screen still rang at 08:00.
    ///
    /// A mark of the store itself passes here as well, on a row it has
    /// already settled; that one tells everybody on its own (`false`). Not so
    /// for a dose of tomorrow: only the slot noted here says it is done, and
    /// the mark was told before the write.
    @discardableResult
    func settleOwnDose(_ dose: OwnDoseWrite.Dose) -> Bool {
        let isOwnMark = todayIntakes.contains { row in
            runningMarks[row.id] != nil && dose.slots.contains { row.isDose(of: dose.medicationId, at: $0) }
        }
        showHeldTake(dose)
        foldResolvedDoseLedger()
        foldDayBefore()
        // A dose without a row in today's list, one taken for tomorrow. Its
        // own optimistic row does not count: no list of today shows it.
        let today = MedicationDueRule.calendar(timeZone: profileTimeZone)
        var notesSlot = false
        for slotAt in dose.slots.prefix(1) where !todayIntakes.contains(where: {
            $0.isDose(of: dose.medicationId, at: slotAt) && ($0.slotAt < .now || today.isDate($0.slotAt, inSameDayAs: .now))
        }) {
            let slot = MedicationReminderCompletion.ResolvedSlot(
                medicationId: dose.medicationId, scheduledAt: slotAt, wasTaken: dose.taken, notedAt: .now
            )
            beyondToday.notedAt[slot] = slot.notedAt
            if !beyondToday.slots.contains(slot) {
                beyondToday.slots.append(slot)
                notesSlot = true
            }
        }
        guard !isOwnMark || notesSlot else { return false }
        onIntakesDidChange?()
        return true
    }

    /// A skip that waited was refused, and the ledger holds the take it was
    /// refused for: a row that still says skipped shows the take at once.
    private func showHeldTake(_ dose: OwnDoseWrite.Dose) {
        guard dose.taken, (todayIntakes + (contract.dayBefore?.rows ?? [])).contains(where: { $0.status == .skipped }) else { return }
        let entries = ledgerDoses.filter { !$0.isAwaitingUpload }
        let shown: (MedicationIntake) -> MedicationIntake = { row in
            guard row.status == .skipped, dose.slots.contains(where: { row.isDose(of: dose.medicationId, at: $0) }),
                  let take = entries.last(where: { $0.isSameSlot(medicationId: row.medicationId, slotAt: row.slotAt) }),
                  take.wasTaken else { return row }
            return Self.alreadyTakenRow(row, MedicationAlreadyTaken(takenAt: take.takenAt, source: take.source))
        }
        let rows = todayIntakes.map(shown)
        if rows != todayIntakes {
            bumpMutationGeneration() // An answer read before does not know it.
            todayIntakes = rows
        }
        if let before = contract.dayBefore { contract.dayBefore?.rows = before.rows.map(shown) }
    }

    /// The outbox gave a mark up: it was never saved, and its row must not go
    /// on saying so until a reload that may fail, or past midnight. An open
    /// dose is open again. One whose take was to become a skip
    /// (`replacedTake`) is taken as before.
    func reopenGivenUp(_ dose: OwnDoseWrite.Dose, replacedTake: Bool) {
        let given: IntakeStatus = dose.taken ? .taken : .skipped
        let restored: (MedicationIntake) -> MedicationIntake = { row in
            guard row.status == given, dose.slots.contains(where: { row.isDose(of: dose.medicationId, at: $0) }),
                  // A take the server named from elsewhere is not this write's.
                  !dose.taken || row.takenVia == nil || row.takenVia == "IOS" else { return row }
            return replacedTake ? Self.alreadyTakenRow(row, MedicationAlreadyTaken(takenAt: nil, source: nil)) : Self.reopenedRow(
                row,
                now: .now
            )
        }
        let rows = todayIntakes.map(restored)
        if rows != todayIntakes {
            bumpMutationGeneration() // An answer read before does not know it.
            todayIntakes = rows
        }
        if let before = contract.dayBefore { contract.dayBefore?.rows = before.rows.map(restored) }
        if !replacedTake {
            adoptStoredResolvedSlots() // the write may be older than this process
            // Only what ``settleOwnDose(_:)`` noted, never a slot a read named.
            beyondToday.slots.removeAll { slot in
                beyondToday.notedAt[slot] != nil && slot.medicationId == dose.medicationId && dose.slots.contains(slot.scheduledAt)
            }
        }
        onIntakesDidChange?()
    }
}
