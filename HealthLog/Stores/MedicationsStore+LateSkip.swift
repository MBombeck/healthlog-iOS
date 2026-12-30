import Foundation

// #366 — a skip or "later" must not take back a dose that was taken since,
// whichever surface or device recorded the take. The write itself is guarded
// in `MedicationsRepository+LateSkip.swift`; here is what the phone knows, and
// what it asks before it acts on a tap of the wrist.

extension MedicationsStore {
    /// Whether this phone knows the dose as taken, whichever day it is of and
    /// wherever it was noted. A slot known as done without saying how counts:
    /// a take must never be written over.
    func knowsTake(medicationId: String, slotAt: Date, isSkip: Bool = false, now: Date = .now) -> Bool {
        knownTake(medicationId: medicationId, slotAt: slotAt, isSkip: isSkip, now: now) != nil
    }

    func knownTake(of row: MedicationIntake, isSkip: Bool) -> MedicationAlreadyTaken? {
        knownTake(medicationId: row.medicationId, slotAt: row.slotAt, isSkip: isSkip)
    }

    /// `isSkip`: a take the server recorded on its own does not stand against
    /// a skip, where the server refuses the skip on a real one by itself
    /// (``slotOfGuardedSkip(_:)``). Never for "later".
    private func knownTake(medicationId: String, slotAt: Date, isSkip: Bool, now: Date = .now) -> MedicationAlreadyTaken? {
        adoptStoredResolvedSlots(now: now)
        let isAutomatic = isSkip && todayIntakes.contains { row in
            row.isDose(of: medicationId, at: slotAt) && row.status == .taken && runningMarks[row.id]?.status != .taken
                && MedicationTakenVia(wire: row.takenVia) == .auto && slotOfGuardedSkip(row) != nil
        }
        let rows = isAutomatic ? [] : todayIntakes + dosesOfDayBefore(now: now).map(\.intake)
        if let row = rows.first(where: { row in
            row.isDose(of: medicationId, at: slotAt) && (row.status == .taken || runningMarks[row.id]?.status == .taken)
        }) {
            return MedicationAlreadyTaken(takenAt: row.takenAt, source: row.takenVia)
        }
        if let dose = resolvedDoseLedger.read().last(where: {
            $0.wasTaken && $0.isSameSlot(medicationId: medicationId, slotAt: slotAt)
                && !(isAutomatic && MedicationTakenVia(wire: $0.source) == .auto)
        }) {
            return MedicationAlreadyTaken(takenAt: dose.takenAt, source: dose.source)
        }
        guard !isAutomatic else { return nil }
        let isDoneOnAnotherDay = beyondToday.slots.contains { slot in
            slot.wasTaken != false && slot.medicationId == medicationId
                && abs(slot.scheduledAt.timeIntervalSince(slotAt)) <= ResolvedReminderPlan.driftTolerance
        }
        return isDoneOnAnotherDay ? MedicationAlreadyTaken(takenAt: nil, source: nil) : nil
    }

    /// **A skip or "later" from the wrist, before anything is written.** The
    /// tap can be hours old, and the list on hand older still. Only a server
    /// answer from after the tap, and no older than
    /// ``doseConfirmationWindow``, says that the dose is untaken: today's
    /// list for a dose of today, the slot itself for any other. Without one
    /// the answer is `false`, and nothing is queued.
    func confirmsUntaken(
        medicationId: String,
        slotAt: Date,
        tappedAt: Date,
        isInToday: Bool,
        isSkip: Bool = false,
        within wait: TimeInterval
    ) async -> Bool {
        guard let sessionLease = captureAuthenticatedSessionLease(),
              !knowsTake(medicationId: medicationId, slotAt: slotAt, isSkip: isSkip) else { return false }
        if isInToday {
            if !hasList(from: tappedAt) {
                let load = Task { await self.load(force: true) }
                _ = await MedicationFreshnessDeadline.run(seconds: wait) { await OwnedReloadWait.untilDoneOrCancelled(load) }
            }
            guard hasList(from: tappedAt) else { return false }
        } else {
            let answers = await MedicationFreshnessDeadline.run(seconds: wait) {
                await self.slotAnswers(
                    for: [medicationId],
                    from: slotAt.addingTimeInterval(-Self.slotReach),
                    to: slotAt.addingTimeInterval(Self.slotReach)
                )
            }
            let answer = answers?.first {
                $0.medicationId == medicationId && abs($0.slotAt.timeIntervalSince(slotAt)) <= ResolvedReminderPlan.driftTolerance
            }
            guard let answer, answer.outcome != .taken else { return false }
        }
        return authenticatedEffectIsCurrent(sessionLease) && !knowsTake(medicationId: medicationId, slotAt: slotAt, isSkip: isSkip)
    }

    /// How far around a slot its history is read: far enough to hold a take
    /// recorded hours after it.
    private static let slotReach: TimeInterval = 24 * 60 * 60

    /// The rows on hand are a server answer from `instant` or later: one that
    /// came, and was not dropped. A list from the cache does not count.
    private func hasList(from instant: Date, now: Date = .now) -> Bool {
        guard hasListOfToday, let answered = lastFreshTodayIntakesAt, answered >= instant,
              let asOf = doseConfirmation.asOf, asOf >= instant else { return false }
        return DoseStateConfirmation.isCurrent(asOf: asOf, now: now, window: Self.doseConfirmationWindow)
    }

    /// The slot a skip of `row` goes out under, where the server refuses it on
    /// a take by itself. Only a slot the server named: one it does not know
    /// it would move to the next dose. `nil` writes to the row.
    func slotOfGuardedSkip(_ row: MedicationIntake) -> Date? {
        bulkAnswersAlreadyTaken ? row.doseState?.slotInstant : nil
    }

    /// A take or skip of an open row, written by its slot.
    func recordBySlot(
        _ slotAt: Date,
        _ row: MedicationIntake,
        _ status: IntakeStatus,
        takenAt: Date,
        site: InjectionSite?,
        writeKey: IdempotencyKey
    ) async throws -> MedicationIntake {
        let receipt = try await repo.recordFromReminderReturningReceipt(
            medicationId: row.medicationId, scheduledFor: slotAt, status: status, takenAt: takenAt, injectionSite: site,
            idempotencyKey: writeKey
        )
        return MedicationIntake(
            id: receipt?.rowID ?? row.id,
            medicationId: row.medicationId,
            scheduledAt: row.scheduledAt,
            takenAt: status == .taken ? takenAt : nil,
            status: status,
            syncVersion: receipt?.syncVersion,
            idempotencyKey: writeKey.raw,
            doseState: row.doseState.map {
                ServerDoseState(state: status.rawValue, dueAt: $0.dueAt, slotInstant: $0.slotInstant, missedAfter: $0.missedAfter)
            }
        )
    }
}
