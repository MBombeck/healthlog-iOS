import Foundation

/// **What every surface reads about the next dose** (``MedicationNextDose``).
///
/// The list keeps the server's `nextDueAt` as it was read, and a take in the
/// queue does not change it. The card, the medication's page, Home, the
/// widgets, the watch, the Live Activity, the reminders and the alarms
/// therefore read their medications here and never from the list itself.
extension MedicationsStore {
    /// Every dose known to be taken or skipped: today's rows, the day
    /// before's, the slots of other days and what only the ledger holds.
    func settledDoses(now: Date = .now) -> [MedicationSettledDose] {
        let today = derivedTodayIntakes
        // A mark on another day's slot, two days late or for tomorrow, stands
        // in the list until the next answer; only it knows when that was.
        let marked = todayIntakes.filter { row in !today.contains { $0.id == row.id } }
        let rows = today + dosesOfDayBefore(now: now).map(\.intake) + marked
        return rows.compactMap(MedicationSettledDose.init(row:))
            + beyondToday.slots.map {
                MedicationSettledDose(medicationId: $0.medicationId, slotAt: $0.scheduledAt, wasTaken: $0.wasTaken ?? true)
            }
            + ledgerOnlyResolvedDoses.map {
                MedicationSettledDose(medicationId: $0.medicationId, slotAt: $0.slotAt, takenAt: $0.takenAt, wasTaken: $0.wasTaken)
            }
            + contract.takesWithoutSlot.map {
                MedicationSettledDose(medicationId: $0.medicationId, slotAt: $0.takenAt, takenAt: $0.takenAt, isExtra: true)
            }
    }

    /// The whole list with the next dose of each medication settled.
    var dueMedications: [Medication] {
        settlingNextDose(of: medications)
    }

    func settlingNextDose(of medications: [Medication], now: Date = .now) -> [Medication] {
        let doses = settledDoses(now: now)
        return medications.map { medication in
            MedicationNextDose.settling(
                medication, doses: doses, openSlots: openSlots(of: medication, now: now),
                reopened: reopenedSlots(of: medication, now: now),
                timeZone: profileTimeZone, now: now
            )
        }
    }

    func settlingNextDose(of medication: Medication) -> Medication {
        settlingNextDose(of: [medication]).first ?? medication
    }

    /// The slots known to be open: the server's rows of today (a placeholder
    /// of the app is the plan's word only) and those taken back here.
    private func openSlots(of medication: Medication, now: Date) -> [Date] {
        todayIntakes.filter {
            $0.medicationId == medication.id && ($0.status == .pending || $0.status == .snoozed) && !$0.isSynthesizedPlaceholder
        }.map(\.slotAt) + reopenedSlots(of: medication, now: now)
    }
}

/// A slot whose take was taken back while the medication list still counts it.
struct ReopenedSlot: Equatable {
    let medicationId: String
    let slotAt: Date
    /// The server had bound the take to this slot; otherwise the plan has to
    /// have it, for an extra dose leaves no slot open.
    let isBound: Bool
    /// `nextDueAt` of the list at that moment. Another one is a newer answer,
    /// and the server's word counts again.
    let listedDue: Date?
}

/// **A take that is deleted leaves today's list, and with it went the only
/// sign that its slot is open.** The list had moved on to tomorrow and the
/// card said so, for as long as the delete waited in the queue.
extension MedicationsStore {
    func noteReopenedSlot(_ takenBack: IntakeTakenBack, slotAt: Date) {
        let row = todayIntakes.first { $0.isDose(of: takenBack.medicationId, at: slotAt) }
        contract.reopenedSlots.removeAll { $0.medicationId == takenBack.medicationId && $0.slotAt == slotAt }
        contract.reopenedSlots.append(ReopenedSlot(
            medicationId: takenBack.medicationId, slotAt: slotAt, isBound: row?.doseState?.slotInstant != nil,
            listedDue: medications.first { $0.id == takenBack.medicationId }?.nextDueAt
        ))
    }

    /// The medication list was read: what it answers anew is no longer noted.
    func dropAnsweredReopenings() {
        contract.reopenedSlots.removeAll { note in
            medications.first { $0.id == note.medicationId }.map { $0.nextDueAt != note.listedDue } ?? true
        }
    }

    /// The noted slots of today or later (of a rolling plan while the dose can
    /// still be taken) that stand in the plan and that
    /// nobody took since, and those whose delete waits in the queue.
    func reopenedSlots(of medication: Medication, now: Date = .now) -> [Date] {
        let list = medications.first { $0.id == medication.id }
        let listed = list?.nextDueAt
        let notes = contract.reopenedSlots.filter { $0.medicationId == medication.id && $0.listedDue == listed }
            + contract.waitingDeletes.filter { $0.medicationId == medication.id }
            .map { ReopenedSlot(medicationId: $0.medicationId, slotAt: $0.slotAt, isBound: false, listedDue: listed) }
        guard !notes.isEmpty else { return [] }
        let doses = settledDoses(now: now)
        // A take the list does not know yet moves a rolling plan on.
        let isCountedOn = doses.contains { dose in
            guard dose.medicationId == medication.id, dose.wasTaken, let takenAt = dose.takenAt else { return false }
            return list?.lastTakenAt.map { takenAt.timeIntervalSince($0) >= 60 } ?? true
        }
        let today = MedicationDueRule.calendar(timeZone: profileTimeZone).startOfDay(for: now)
        let open = notes.filter { note in
            (note.slotAt >= today || MedicationNextDose.isStillOwed(note.slotAt, of: medication, timeZone: profileTimeZone, now: now))
                && MedicationLiveActivityPlan.isOwed(fire: note.slotAt, medication: medication)
                && (note.isBound || MedicationNextDose.isPlanned(note.slotAt, of: medication, timeZone: profileTimeZone, now: now)
                    || (MedicationNextDose.isOnRollingClock(note.slotAt, of: medication, timeZone: profileTimeZone) && !isCountedOn))
                && !MedicationNextDose.isSettled(note.slotAt, of: medication, by: doses, timeZone: profileTimeZone, now: now)
        }
        return Set(open.map(\.slotAt)).sorted()
    }
}
