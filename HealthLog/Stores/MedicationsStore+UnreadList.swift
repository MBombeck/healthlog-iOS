import Foundation

/// **One medication is not the list.** A medication created, edited, paused,
/// restored or ended before the list was read stood alone in memory and was
/// stored as the list. Every planner takes the list for the whole plan and
/// cancels what is not in it, so the reminders and the critical alarms of all
/// other medications were gone, and again after each start without a network.
extension MedicationsStore {
    /// The planners may replace what is armed: the medications are the whole
    /// list. An empty one nobody has read is not "no medication". A device that
    /// does not plan clears everything, whatever it holds.
    var mayReplacePlans: Bool {
        let hasList = hasLoadedMedications || contract.hasStoredList || !medications.isEmpty
        return (hasList && !contract.listIsPartial) || localPlanningGate?() == false
    }

    /// The ground a change of one medication is made on: the list in memory,
    /// else the one stored by an earlier start. Without either the change
    /// stands alone. Returns whether the list still has to be read.
    func groundForChange(sessionLease: AuthenticatedSessionLease) async throws -> Bool {
        guard !hasLoadedMedications, medications.isEmpty || contract.listIsPartial else { return false }
        let stored = await swr?.peek(.medicationsList, as: [Medication].self)
        try sessionLease.requireCurrent()
        // A load may have published while the row was read; it wins.
        guard !hasLoadedMedications else { return false }
        if let stored {
            let changed = medications
            medications = changed.filter { own in !stored.value.contains { $0.id == own.id } }
                + stored.value.map { row in changed.first { $0.id == row.id } ?? row }
        }
        contract.listIsPartial = stored == nil
        return true
    }

    /// Stores the list after a change. A partial one is not stored: the next
    /// start would take it for the plan. What was asked before the change does
    /// not land either.
    func storeList() async {
        guard let swr else { return }
        guard !contract.listIsPartial else { return await swr.invalidate([.medicationsList]) }
        await swr.writeThrough(.medicationsList, value: medications)
    }

    /// Reads the list after a change beside an unread one. Whoever made the
    /// change does not wait for it.
    func readListAfterChange() {
        guard swr != nil, let sessionLease = captureAuthenticatedSessionLease() else { return }
        contract.listRead?.cancel()
        contract.listRead = _Concurrency.Task { @MainActor [weak self] in
            guard let self, authenticatedEffectIsCurrent(sessionLease) else { return }
            await load(force: true)
        }
    }
}
