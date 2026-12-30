import Foundation

// #368 — what the dose widget shows once the person sets it: one
// medication instead of all, several doses of one time by their number, the
// count of today, and what comes after an empty moment.

public extension WidgetSnapshot {
    struct DoseDetail: Codable, Sendable, Equatable {
        /// A medication the widget can be set to, with its own count of today.
        public struct Choice: Codable, Sendable, Equatable, Identifiable {
            public let id: String
            public let name: String
            public let scheduled: Int
            public let taken: Int

            public init(id: String, name: String, scheduled: Int, taken: Int) {
                self.id = id
                self.name = name
                self.scheduled = scheduled
                self.taken = taken
            }

            /// The label in the place of the name, as for a dose
            /// (``WidgetSnapshot/NextDose``).
            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                id = try c.decode(String.self, forKey: .id)
                name = try decoder.hiddenMedicationLabel ?? c.decode(String.self, forKey: .name)
                scheduled = try c.decode(Int.self, forKey: .scheduled)
                taken = try c.decode(Int.self, forKey: .taken)
            }

            private enum CodingKeys: String, CodingKey {
                case id, name, scheduled, taken
            }
        }

        public let medications: [Choice]
        /// The dose of every medication that has one to name now, by the rule
        /// of ``WidgetSnapshot/nextDose``, soonest first.
        public let open: [NextDose]
        /// The open doses of medications without reminders. The widget names
        /// them only when it is set to one of these.
        public let quiet: [NextDose]
        /// The doses of today that are neither taken nor skipped, with and
        /// without reminders, also past the time in which one is named
        /// (``WidgetSnapshot/doseMoment(at:now:ledger:tap:calendar:)``).
        public let unresolved: [NextDose]

        public init(medications: [Choice], open: [NextDose], quiet: [NextDose], unresolved: [NextDose]) {
            self.medications = medications
            self.open = open
            self.quiet = quiet
            self.unresolved = unresolved
        }
    }

    /// Whether the account still has the medication a widget is set to.
    /// `true` while nobody can say.
    func hasMedication(_ id: String) -> Bool {
        doseDetail?.medications.contains { $0.id == id } ?? true
    }

    /// This snapshot as a widget set to one medication sees it.
    func showing(medicationID: String?) -> WidgetSnapshot {
        guard let medicationID else { return self }
        let mine: (NextDose) -> Bool = { $0.medicationId == medicationID }
        let quiet = (doseDetail?.quiet ?? []).filter(mine)
        let next = nextDose.flatMap { mine($0) ? $0 : nil } ?? doseDetail?.open.first(where: mine)
            ?? Self.surfacedDose(among: quiet, at: generatedAt)
        let medication = doseDetail?.medications.first { $0.id == medicationID }
        return WidgetSnapshot(
            nextDose: next,
            compliance: ComplianceSummary(scheduled: medication?.scheduled ?? 0, taken: medication?.taken ?? 0),
            timeFormatRaw: timeFormatRaw,
            upcomingDoses: (upcomingDoses.filter(mine) + quiet).filter { dose in next.map { !$0.isSameSlot(as: dose) } ?? true },
            doseDetail: doseDetail.map {
                DoseDetail(
                    medications: $0.medications, open: next.map { [$0] } ?? [], quiet: [], unresolved: $0.unresolved.filter(mine)
                )
            },
            generatedAt: generatedAt
        )
    }

    /// Every open dose at the time of `dose`, that one first.
    func dosesTogether(with dose: NextDose, settled: (NextDose) -> Bool = { _ in false }) -> [NextDose] {
        var together = [dose]
        for other in [nextDose].compactMap(\.self) + (doseDetail?.open ?? []) + upcomingDoses
            where abs(other.scheduledAt.timeIntervalSince(dose.scheduledAt)) < 60 && !settled(other)
            && !together.contains(where: { $0.medicationId == other.medicationId })
        {
            together.append(other)
        }
        return together
    }

    /// The first open dose still to come after `date`, for the moments in
    /// which none is due.
    func doseAhead(of date: Date, settled: (NextDose) -> Bool = { _ in false }) -> NextDose? {
        upcomingDoses.filter { $0.scheduledAt > date && !settled($0) }.min { $0.scheduledAt < $1.scheduledAt }
    }

    /// The count of the day of `date`, `nil` when this snapshot is of another
    /// one or the app has not written any.
    func doseCounts(on date: Date, calendar: Calendar = .current) -> ComplianceSummary? {
        calendar.isDate(generatedAt, inSameDayAs: date) ? compliance : nil
    }
}

extension WidgetSnapshot {
    /// The name a widget set to one medication shows. The settings keep the
    /// name that was chosen; what stands on the screen follows the switch that
    /// hides it.
    func shownName(
        ofMedication id: String?, chosen: String?, hidesName: Bool = LockScreenPrivacy.hideMedicationName()
    ) -> String? {
        doseDetail?.medications.first { $0.id == id }?.name ?? (hidesName ? nil : chosen)
    }
}

extension WidgetSnapshot.DoseDetail {
    static func make(
        medications: [Medication],
        countedIntakes: [MedicationIntake],
        intakes: [MedicationIntake],
        reminded: [WidgetSnapshot.NextDose],
        now: Date,
        calendar: Calendar
    ) -> WidgetSnapshot.DoseDetail {
        let offered = medications.filter { $0.countsAsActive && $0.tracksIntake }
        // Both lists by the one rule for open doses, those of ``open`` like
        // the ones of ``WidgetSnapshot/upcomingDoses``.
        let quiet = WidgetSnapshot.openDoses(
            medications: medications, intakes: intakes, withoutReminders: true, now: now, calendar: calendar
        )
        let open = offered.compactMap { medication in
            WidgetSnapshot.surfacedDose(among: reminded.filter { $0.medicationId == medication.id }, at: now)
        }
        let byID = Dictionary(offered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // By the Watch's rule: open is what is neither taken nor skipped.
        let unresolved = countedIntakes.compactMap { row -> WidgetSnapshot.NextDose? in
            let slot = row.doseState?.slotInstant ?? row.scheduledAt
            guard let medication = byID[row.medicationId], !MedicationLiveActivityPlan.isResolved(
                medicationId: row.medicationId, scheduledFor: slot, intakes: intakes, calendar: calendar
            ) else { return nil }
            return .init(medicationId: medication.id, medicationName: medication.name, doseText: medication.shownDose, scheduledAt: slot)
        }
        return WidgetSnapshot.DoseDetail(
            medications: offered
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                .map { medication in
                    let rows = countedIntakes.filter { $0.medicationId == medication.id }
                    return .init(
                        id: medication.id, name: medication.name, scheduled: rows.count,
                        taken: rows.count(where: { $0.status == .taken })
                    )
                },
            open: open.sorted { $0.scheduledAt < $1.scheduledAt },
            quiet: WidgetSnapshot.bounded(quiet, at: now),
            unresolved: unresolved.sorted { $0.scheduledAt < $1.scheduledAt }
        )
    }
}
