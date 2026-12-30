import Foundation

/// **A plan with several rhythms, written as a whole** (#283).
///
/// The write replaces every row, so it is only made over the rows the person
/// saw: they are read once more right before it, and a plan changed meanwhile
/// (the web, another device) is not overwritten. It is never queued; see
/// ``MedicationPlanRows``.
extension MedicationsStore {
    func planRows(id: String) async throws -> MedicationPlanRows {
        guard let sessionLease = captureAuthenticatedSessionLease() else { throw HLError.canceled }
        let rows = try await repo.planRows(id: id)
        try sessionLease.requireCurrent()
        return rows
    }

    /// Writes `next` in place of `opened` and answers with the rows as stored.
    /// Throws ``HLError/writeConflictUnresolved(_:)`` when the plan is no
    /// longer the one that was opened.
    func replacePlan(_ next: MedicationPlanRows, over opened: MedicationPlanRows) async throws -> MedicationPlanRows {
        guard let sessionLease = captureAuthenticatedSessionLease() else { throw HLError.canceled }
        let stored = try await repo.planRows(id: opened.medicationID)
        try sessionLease.requireCurrent()
        guard stored == opened else { throw HLError.writeConflictUnresolved("medications.plan") }
        let answer = try await repo.replacePlan(next)
        try sessionLease.requireCurrent()
        try await adoptUpdated(answer.medication, sessionLease: sessionLease)
        // The server dropped the open doses of the old times that lie ahead.
        // Whoever opened the editor, today's list must not offer them on.
        await swr?.invalidate([todayIntakesKey])
        try sessionLease.requireCurrent()
        readTodayAfterDelete()
        return answer.plan
    }
}
