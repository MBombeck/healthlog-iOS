import Foundation

extension MedicationsStore {
    /// The day before's doses that are open and can still be taken. Each comes
    /// under the id that names its slot: its row is not in today's list, and a
    /// mark by this id books that slot (as from the watch).
    ///
    /// `isMeant`: only those a tap without a time still means. The person's
    /// longer grace keeps a dose on show past the moment it counts as missed.
    func openDosesOverMidnight(now: Date = .now, isMeant: Bool = false) -> [MedicationIntake] {
        openDosesOfDayBefore(now: now).map(\.intake).filter { row in
            guard let medication = medications.first(where: { $0.id == row.medicationId }), medication.countsAsActive,
                  medication.offersIntakeActions, now <= (
                      isMeant ? MedicationLiveActivityPlan.missedAfter : WatchSnapshot.takeableUntil
                  )(row, medication, now, profileTimeZone) else { return false }
            // Before today's list is there, the old one still says what is done.
            return !todayIntakes.contains {
                ($0.status == .taken || $0.status == .skipped) && $0.isDose(of: row.medicationId, at: row.slotAt)
            }
        }.map {
            MedicationIntake(
                id: MedicationIntake.synthesizedPlaceholderID(medicationId: $0.medicationId, scheduledAt: $0.slotAt),
                medicationId: $0.medicationId, scheduledAt: $0.slotAt, status: .pending
            )
        }
    }

    /// When the medication was last taken, as far as this phone knows: what it
    /// recorded itself, sent or not, and the list. What was taken back since
    /// the list was read does not count.
    func lastTake(of medicationId: String, now: Date = .now) -> Date? {
        let own = settledDoses(now: now).filter { $0.medicationId == medicationId && $0.wasTaken }.compactMap(\.takenAt)
            + ledgerDoses.filter { $0.medicationId == medicationId }.compactMap(\.tappedAt)
        let listed = medications.first { $0.id == medicationId }?.lastTakenAt
        let isTakenBack = listed == contract.lastTakeAtUndo[medicationId]
            || contract.waitingDeletes.contains { $0.medicationId == medicationId }
        return (own + (isTakenBack ? [] : [listed].compactMap(\.self))).max()
    }

    /// ``tapDose(for:now:)`` for a take without a card, from Siri. Launched for
    /// it, the app reads today's list first, for as long as the system waits.
    func spokenTapDose(medicationId: String) async -> MedicationTapDose {
        if !hasListOfToday {
            let load = Task { await self.load(force: true) }
            _ = await MedicationFreshnessDeadline.run(seconds: MedicationFreshnessDeadline.seconds) {
                await OwnedReloadWait.untilDoneOrCancelled(load)
            }
        }
        guard hasListOfToday, let medication = medications.first(where: { $0.id == medicationId }),
              !medication.asNeeded else { return .none }
        return tapDose(for: medication)
    }

    /// The dose a tap without a time means (``MedicationTapDose``).
    func tapDose(for medication: Medication, now: Date = .now) -> MedicationTapDose {
        let today = derivedTodayIntakes
        let reopened = reopenedSlots(of: medication, now: now)
            .filter { slot in !today.contains { $0.isDose(of: medication.id, at: slot) } }
            .map {
                MedicationIntake(
                    id: MedicationIntake.synthesizedPlaceholderID(medicationId: medication.id, scheduledAt: $0),
                    medicationId: medication.id, scheduledAt: $0, status: .pending
                )
            }
        let tomorrow = MedicationTapDose.comingAfterToday(
            medication, doses: today, settled: settledDoses(now: now), timeZone: profileTimeZone, now: now
        )
        return MedicationTapDose.resolve(
            medicationId: medication.id,
            rows: openDosesOverMidnight(now: now, isMeant: true) + today + reopened + [tomorrow].compactMap(\.self),
            lastTakenAt: lastTake(of: medication.id, now: now), now: now
        )
    }
}
