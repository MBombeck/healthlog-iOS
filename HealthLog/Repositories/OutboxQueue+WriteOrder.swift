import Foundation
import Synchronization

// **Two changes of one record reach the server in the order they were made.**
//
// A dose set to 5 mg while the server was restarting waited in the queue. Set
// to 10 mg a minute later it went out directly and landed, and the next pass
// sent the 5 mg after it. The queue knew rows, not records.
//
// Every write that addresses an existing record names it (``targets``). A write
// first lets an earlier one of this process that is still on its way finish,
// and when an older row of the record waits in the queue it lines up behind it
// instead of going out ahead. The pass sends nothing for a record whose older
// row only waits for its turn.

extension OutboxQueue.Operation {
    /// The records this write changes, by route and id; empty for a write that
    /// adds one, and for the kinds whose order the server settles itself.
    ///
    /// Read from the payload, not stored: rows an older build queued have it
    /// too. A new kind has to say here what it changes.
    var targets: Set<String> {
        switch kind {
        case .updateMeasurement: one("measurement", Payloads.UpdateMeasurement.self) { [$0.id, $0.diastolicId].compactMap(\.self) }
        case .deleteMeasurement: one("measurement", Payloads.DeleteMeasurement.self) { [$0.id] }
        case .bulkDeleteMeasurements: one("measurement", Payloads.BulkDeleteMeasurements.self) { $0.ids }
        case .updateMood: one("mood", Payloads.UpdateMood.self) { [$0.id] }
        case .deleteMood: one("mood", Payloads.DeleteMood.self) { [$0.id] }
        case .updateMedication: one("medication", Payloads.UpdateMedication.self) { [$0.id] }
        case .deleteMedication: one("medication", Payloads.DeleteMedication.self) { [$0.id] }
        case .updateIntake: one("intake", Payloads.UpdateIntake.self) { [$0.eventId] }
        case .deleteIntake: one("intake", Payloads.DeleteIntake.self) { [$0.eventId] }
        case .undoUnansweredIntake: one("intake", UnansweredIntake.self) { [$0.rowId].compactMap(\.self) }
        case .deleteMedicationSideEffect: one("sideEffect", Payloads.DeleteMedicationSideEffect.self) { [$0.logId] }
        case .updateMedicationInventory: one("inventory", Payloads.UpdateMedicationInventory.self) { [$0.itemId] }
        case .deleteMedicationInventory: one("inventory", Payloads.DeleteMedicationInventory.self) { [$0.itemId] }
        // One settings row per account.
        case .updateThresholds: ["thresholds"]
        case .updateInsightsLayout: ["insightsLayout"]
        case .updateCycleDayLog: one("cycleDay", Payloads.UpdateCycleDayLog.self) { [$0.id] }
        case .deleteCycleDayLog: one("cycleDay", Payloads.DeleteCycleDayLog.self) { [$0.id] }
        // Start and end of a period close over one another.
        case .cyclePeriod: ["cyclePeriod"]
        case .updateLab, .deleteLab, .restoreLabs, .updateBiomarker, .deleteBiomarker: labTargets
        case .updateIllnessEpisode, .deleteIllnessEpisode, .restoreIllnessEpisode, .resolveIllnessEpisode,
             .upsertIllnessDayLog: illnessTargets
        case .updateAllergy, .deleteAllergy, .updateFamilyHistory, .deleteFamilyHistory: recordTargets
        case .updateCustomMetric, .deleteCustomMetric, .updateCustomMetricEntry, .deleteCustomMetricEntry: customMetricTargets
        case .tickVisitQuestion: one("visitQuestion", Payloads.TickVisitQuestion.self) { [$0.questionId] }
        // Adds a record; a later change of it is tied to it by `clientEntityId`.
        case .createMeasurement, .logMood, .createMedication, .createMedicationSideEffect, .createMedicationInventory,
             .createLab, .createBiomarker, .createIllnessEpisode, .createSymptomEvent, .createAllergy, .createFamilyHistory,
             .createMentalHealthAssessment, .createCustomMetric, .createCustomMetricEntry, .logNutrientWater,
             .addVisitQuestion,
             // The server decides by slot and keeps a take over a later skip.
             // Only an earlier undo or edit of the same dose goes ahead of them
             // (`changeWaits`).
             .takeMedication, .logMedicationIntake,
             // Last writer wins on the server, by the entry's `loggedAt`.
             .logCycleDayLog,
             // Folded by `externalId`, or an answer that is filed once.
             .syncHealthKitSample, .uploadWorkoutBatch, .deleteHealthKitSamples, .uploadAppleHealthSymptoms,
             .deleteAppleHealthRecords, .coachAboutMeAdopt, .coachAboutMeDismissQuestion,
             .unrecognized:
            []
        }
    }

    private typealias Payloads = OutboxQueue.Payloads

    private var labTargets: Set<String> {
        switch kind {
        case .updateLab: one("lab", Payloads.UpdateLab.self) { [$0.id] }
        case .deleteLab: one("lab", Payloads.DeleteLab.self) { [$0.id] }
        case .restoreLabs: one("lab", Payloads.RestoreLabs.self) { $0.ids }
        case .updateBiomarker: one("biomarker", Payloads.UpdateBiomarker.self) { [$0.id] }
        default: one("biomarker", Payloads.DeleteBiomarker.self) { [$0.id] }
        }
    }

    private var illnessTargets: Set<String> {
        switch kind {
        case .updateIllnessEpisode: one("episode", Payloads.UpdateIllnessEpisode.self) { [$0.id] }
        case .deleteIllnessEpisode: one("episode", Payloads.DeleteIllnessEpisode.self) { [$0.id] }
        case .restoreIllnessEpisode: one("episode", Payloads.RestoreIllnessEpisode.self) { [$0.id] }
        case .resolveIllnessEpisode: one("episode", Payloads.ResolveIllnessEpisode.self) { [$0.id] }
        default: one("episodeDay", Payloads.UpsertIllnessDayLog.self) { ["\($0.episodeId)|\($0.body.date)"] }
        }
    }

    private var recordTargets: Set<String> {
        switch kind {
        case .updateAllergy: one("allergy", Payloads.UpdateAllergy.self) { [$0.id] }
        case .deleteAllergy: one("allergy", Payloads.DeleteAllergy.self) { [$0.id] }
        case .updateFamilyHistory: one("familyHistory", Payloads.UpdateFamilyHistory.self) { [$0.id] }
        default: one("familyHistory", Payloads.DeleteFamilyHistory.self) { [$0.id] }
        }
    }

    private var customMetricTargets: Set<String> {
        switch kind {
        case .updateCustomMetric: one("customMetric", Payloads.UpdateCustomMetric.self) { [$0.id] }
        case .deleteCustomMetric: one("customMetric", Payloads.DeleteCustomMetric.self) { [$0.id] }
        case .updateCustomMetricEntry: one("customEntry", Payloads.UpdateCustomMetricEntry.self) { [$0.entryID] }
        default: one("customEntry", Payloads.DeleteCustomMetricEntry.self) { [$0.entryID] }
        }
    }

    private func one<Payload: Decodable>(_ route: String, _: Payload.Type, _ ids: (Payload) -> [String]) -> Set<String> {
        guard let payload = try? JSONDecoder.hlDefault.decode(Payload.self, from: payload) else { return [] }
        return Set(ids(payload).map { "\(route):\($0)" })
    }

    /// The fields a partial change sets; `nil` when the write replaces or
    /// removes the whole record.
    private var changedFields: Set<String>? {
        let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any]
        return (object?["patch"] as? [String: Any]).map { Set($0.keys) }
    }

    /// What a pass keeps in order: the records this write changes, the one it
    /// depends on (``clientEntityId``), the instant it stands for and the dose
    /// it takes or takes back (``doseOrderKeys``).
    var orderKeys: Set<String> {
        targets.union([clientEntityId, instantKey].compactMap(\.self)).union(doseOrderKeys)
    }

    /// Whether this write, sent after `newer` has landed, would take back
    /// something `newer` set.
    func wouldUndo(_ newer: OutboxQueue.Operation) -> Bool {
        guard id != newer.id, createdAt <= newer.createdAt, ownerUserID == newer.ownerUserID,
              !targets.isDisjoint(with: newer.targets) else { return false }
        guard let mine = changedFields, let theirs = newer.changedFields else { return true }
        return !mine.isDisjoint(with: theirs)
    }
}

extension OutboxQueue {
    /// The writes of this process that change a record and are on their way,
    /// in the order they were made, and who waits for one of them to end.
    struct LiveTargets {
        var sends: [(id: UUID, targets: Set<String>)] = []
        var waiters: [CheckedContinuation<Void, Never>] = []

        /// Whether an earlier write than `id` still changes one of `targets`.
        func hasEarlier(than id: UUID, touching targets: Set<String>) -> Bool {
            for send in sends {
                if send.id == id { return false }
                if !send.targets.isDisjoint(with: targets) { return true }
            }
            return false
        }
    }

    /// Returns once no earlier write of this process touches `targets` any
    /// more. Synchronous up to the first wait, like ``beginLiveSend(_:)``.
    private func waitForEarlierSends(than id: UUID, touching targets: Set<String>) async {
        while liveTargets.hasEarlier(than: id, touching: targets) {
            await withCheckedContinuation { liveTargets.waiters.append($0) }
        }
    }

    func beginLiveSend(_ op: Operation, targets: Set<String>) {
        liveSendIDs.insert(op.id)
        if !targets.isEmpty { liveTargets.sends.append((op.id, targets)) }
    }

    func endLiveSend(_ id: UUID) {
        liveSendIDs.remove(id)
        guard let index = liveTargets.sends.firstIndex(where: { $0.id == id }) else { return }
        liveTargets.sends.remove(at: index)
        let waiters = liveTargets.waiters
        liveTargets.waiters = []
        for waiter in waiters {
            waiter.resume()
        }
    }

    /// Whether an older change of the record waits in the queue, so this one
    /// may not go out ahead of it. A row nothing but a person moves (parked,
    /// out of attempts) holds nobody up; see ``dropOvertaken(by:)``.
    func mustWaitItsTurn(_ op: Operation, targets: Set<String>) async -> Bool {
        if Self.takeKinds.contains(op.kind) { return await changeWaits(on: op.doseOrderKeys) }
        guard !targets.isEmpty else { return false }
        await waitForEarlierSends(than: op.id, touching: targets)
        let user = op.ownerUserID ?? currentOwnerProvider()
        let rows = await rows(changing: targets)
        return rows.contains {
            // A later write of this process waits for this one, so it is live.
            $0.op.id != op.id && !$0.deadLettered && !liveSendIDs.contains($0.op.id) && $0.op.belongs(to: user)
                && $0.op.holdReason(maxAttempts: OutboxReplayService.defaultMaxAttempts) == nil
        }
    }

    /// A stored row that changes a record, set aside or not.
    private struct StoredChange {
        let op: Operation
        let deadLettered: Bool
    }

    /// The rows of the store that change one of `targets`, set-aside ones too.
    /// A store that cannot answer holds nobody up.
    private func rows(changing targets: Set<String>) async -> [StoredChange] {
        let kinds = Set(Operation.Kind.allCases.filter(\.changesRecord).map(\.rawValue))
        let snapshots = await (try? resolvedStore().rows(ofKinds: kinds)) ?? []
        return snapshots
            .map { StoredChange(op: Operation(from: $0), deadLettered: $0.deadLettered) }
            .filter { !$0.op.delivered && !$0.op.targets.isDisjoint(with: targets) }
    }

    /// **A newer change has landed: an older one that was given up goes.**
    /// Set aside, it could still be sent again by hand and would take the
    /// newer value back. One that sets other fields stays.
    func dropOvertaken(by landed: Operation) async {
        let targets = landed.targets
        guard !targets.isEmpty else { return }
        var newer = landed
        newer.ownerUserID = landed.ownerUserID ?? currentOwnerProvider()
        for row in await rows(changing: targets) {
            let givenUp = row.deadLettered || row.op.holdReason(maxAttempts: OutboxReplayService.defaultMaxAttempts) != nil
            guard givenUp, row.op.wouldUndo(newer) else { continue }
            try? await remove(id: row.op.id)
        }
    }

    /// What starts a replay pass, set by the app. The widget process has none:
    /// its rows go out with the app's next pass.
    nonisolated func setReplayTrigger(_ trigger: @escaping @Sendable () -> Void) {
        replayTrigger.withLock { $0 = trigger }
    }

    func requestReplay() {
        replayTrigger.withLock { $0 }?()
    }
}

extension OutboxQueue.Operation.Kind {
    /// Whether a write of this kind changes an existing record
    /// (``OutboxQueue/Operation/targets``).
    var changesRecord: Bool {
        OutboxQueue.resendSafeAtAnyAge.contains(self) && !Self.ordersItself.contains(self)
    }

    /// Safe to send again, and in any order: the server folds or orders them.
    static let ordersItself: Set<Self> = [
        .takeMedication, .logMedicationIntake, .logCycleDayLog, .coachAboutMeAdopt, .coachAboutMeDismissQuestion,
        .syncHealthKitSample, .uploadWorkoutBatch, .deleteHealthKitSamples, .uploadAppleHealthSymptoms, .deleteAppleHealthRecords
    ]
}
