import Foundation

extension ActiveMedicationsSection {
    /// **`scheduledFor` for an ad-hoc Genommen/Übersprungen tap.**
    ///
    /// When ``MedicationTapDose`` finds no pending today-row, the tap falls
    /// through to the ad-hoc synth POST. A medication that doses today marks
    /// the slot a tap on a row would mean, over midnight too
    /// (``MedicationTapDose``). One
    /// that is not due yet the caller asks about instead of booking it.
    ///
    /// **D3 #3 — a day without a slot books `now`.** This used to look back up
    /// to 60 days for the last due slot. On the Saturday before a Sunday
    /// GLP-1 dose the tap sent last Sunday 09:00 as `scheduledFor`, and the
    /// synth path clamped `takenAt` onto it: the server either answered
    /// "already taken" and stored nothing, or filled last week's slot with the
    /// wrong time. Sunday's slot stayed open, reminder and alarm came, and a
    /// second injection was a tap away. Without a slot today the tap now sends
    /// `now` for both, and the server binds the take by its time (a Saturday
    /// lies inside a weekly dose's band around Sunday).
    ///
    /// "Today" is the server's: `daySlots` are the open slots of today's
    /// `dose-history` and those in reach over midnight
    /// (``MedicationsStore/adHocDaySlots(for:now:)``, the
    /// read the intake form uses), so every cadence counts as the server
    /// counts it. Only when that read failed (`nil`) does the local engine
    /// decide, and only for today.
    ///
    /// `nonisolated static` so it shares the engine with ``MedicationTapDose``
    /// and the unit suite can drive it off the MainActor. Lives in its own file
    /// to keep `ActiveMedicationRow.swift` under the file-length budget.
    nonisolated static func resolveAdHocScheduledFor(
        medication: Medication,
        now: Date,
        timeZone: TimeZone = .person,
        daySlots: [IntakeSlotAttribution.DaySlot]? = nil
    ) -> Date {
        // PRN / no-schedule (asNeeded or empty entries): the act IS the slot.
        let entries = medication.schedule.entries
        guard !entries.isEmpty,
              entries.contains(where: { $0.cadence != .asNeeded }) else { return now }
        if let daySlots {
            let instants = daySlots.map(\.instant)
            return meant(instants, medication: medication, now: now, timeZone: timeZone) ?? now
        }
        let context = MedicationRecurrenceEngine.Context(
            medication: medication,
            timeZone: timeZone,
            now: now
        )
        return meant(
            todaySlots(entries: entries, context: context, now: now, timeZone: timeZone), medication: medication, now: now,
            timeZone: timeZone
        ) ?? now
    }

    /// Today's slots for an ad-hoc tap (profile day, DST-safe calendar bounds).
    /// Empty when the medication has no occurrence today.
    nonisolated static func todaySlots(
        entries: [ScheduleEntry],
        context: MedicationRecurrenceEngine.Context,
        now: Date,
        timeZone: TimeZone
    ) -> [Date] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let startOfToday = calendar.startOfDay(for: now)
        guard let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) else { return [] }
        return entries.filter { $0.cadence != .asNeeded }.flatMap { entry in
            MedicationRecurrenceEngine.occurrences(
                in: startOfToday ... startOfTomorrow.addingTimeInterval(-1),
                entry: entry,
                context: context
            ).map(\.at)
        }
    }

    /// ``MedicationTapDose`` for slots without a row.
    private nonisolated static func meant(
        _ slots: [Date], medication: Medication, now: Date, timeZone: TimeZone
    ) -> Date? {
        let today = MedicationDueRule.calendar(timeZone: timeZone).startOfDay(for: now)
        let rows = slots.map {
            MedicationIntake(
                id: MedicationIntake.synthesizedPlaceholderID(medicationId: medication.id, scheduledAt: $0),
                medicationId: medication.id, scheduledAt: $0, status: .pending
            )
        }.filter {
            // None from before the medication was added: the tap cannot say so.
            MedicationLiveActivityPlan.isOwed(fire: $0.slotAt, medication: medication)
        }.filter {
            // Last evening's only until it counts as missed.
            $0.slotAt >= today || now <= MedicationLiveActivityPlan.missedAfter($0, medication: medication, now: now, timeZone: timeZone)
        }
        return MedicationTapDose.resolve(medicationId: medication.id, rows: rows, now: now).named?.slotAt
    }
}
