import SwiftUI

/// **The Today card of the medication page** (#191 point 5; server 1.50.0,
/// #205).
///
/// Every dose of this medication today as a row, the time with the state
/// the server resolved beside it, then Take and Skip of equal width for the
/// dose that waits, and "Remind me later (30 min)" as the quiet third choice.
/// The same store paths as the card run underneath, so the toast with its
/// Undo, the already-taken notice and the outbox behave exactly as on the
/// list. The rows are ``MedicationsStore/derivedTodayIntakes``, the server's
/// today list, later slots included.
///
/// The card also stands when nothing is open: the rows say what happened to
/// each dose, and one sentence says that no dose is left open or planned.
///
/// Absent for a medication without a schedule, one kept as a record, one
/// whose doses come from Apple Health or are recorded automatically, and a
/// paused one.
struct MedicationDetailDoseActions: View {
    let medication: Medication
    /// The compliance block of the page: its `currentDose` names the dose
    /// the actions act on (#191, final). `nil` before the compliance read.
    var complianceDisplay: ComplianceDisplay?
    @Environment(MedicationsStore.self) private var store
    @State private var takePulse = 0
    @State private var isWorking = false

    var body: some View {
        if Self.offersActions(medication) {
            let today = store.derivedTodayIntakes
            let rows = Self.todayDoses(medicationId: medication.id, todayIntakes: today)
            let dose = Self.currentOpenDose(
                medicationId: medication.id,
                todayIntakes: today,
                complianceDisplay: complianceDisplay,
                now: .now
            )
            // 1.7: until the store confirms today's doses the rows name the
            // time only, and the actions rest dimmed.
            let unconfirmed = store.isDoseStateUnconfirmed
            // F2: after the hold without an answer, the state's age instead
            // of a due or overdue word; the actions stay live.
            let asOf = store.doseStateAsOfLabel
            HLCard("med.detail.today.title") {
                VStack(alignment: .leading, spacing: HLSpace.md) {
                    if !rows.isEmpty {
                        HLFactGroup {
                            ForEach(rows) { row in
                                doseRow(row, unconfirmed: unconfirmed, asOf: asOf)
                            }
                        }
                    }
                    if let dose {
                        actions(for: dose, unconfirmed: unconfirmed, asOf: asOf)
                    } else if !unconfirmed, let sentence = Self.restingSentence(rows: rows, now: .now) {
                        Text(verbatim: sentence)
                            .hlText(.note)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("MedicationDetail.today.sentence")
                    }
                }
            }
            .accessibilityIdentifier("MedicationDetail.today")
        }
    }

    /// One dose of today: its time, and its state in the state's tone. A
    /// taken dose adds when it was taken.
    private func doseRow(_ dose: MedicationIntake, unconfirmed: Bool, asOf: String?) -> some View {
        let look = Self.look(for: dose, now: .now)
        let ages = asOf != nil && look.phase.isOpen
        return HLFactRow(
            label: Text(verbatim: HLTimeFormat.time(Self.slot(of: dose))),
            value: Text(verbatim: unconfirmed ? "" : (ages ? asOf : nil) ?? Self.stateText(for: dose, look: look))
                .foregroundStyle(ages ? HLText.secondary : Self.color(look.tone))
        )
        .accessibilityIdentifier("MedicationDetail.dose.state")
    }

    @ViewBuilder
    private func actions(for dose: MedicationIntake, unconfirmed: Bool, asOf: String?) -> some View {
        let look = Self.look(for: dose, now: .now)
        if !unconfirmed, asOf == nil, let note = Self.note(for: dose, look: look, now: .now) {
            Text(verbatim: note)
                .hlText(.note)
                .fixedSize(horizontal: false, vertical: true)
        }
        // Take and Skip share the row in equal halves (`HLTileActions`).
        HLTileActions([
            HLTileAction.Item("med.dose.action.take", icon: "checkmark", identifier: "MedicationDetail.dose.take") {
                takePulse &+= 1
                run(dose, .taken)
            },
            HLTileAction.Item("med.dose.action.skip", icon: "forward.end", identifier: "MedicationDetail.dose.skip") {
                run(dose, .skipped)
            }
        ], subject: nil)
            .sensoryFeedback(.success, trigger: takePulse)
            .disabled(isWorking || unconfirmed)
            .opacity(unconfirmed ? 0.5 : 1)
        if Self.canSnooze(dose) {
            HLLinkButton(Text(verbatim: MedicationDoseWords.snooze(minutes: MedicationSnooze.minutes))) {
                run(dose, .snoozed)
            }
            .disabled(isWorking || unconfirmed)
            .accessibilityIdentifier("MedicationDetail.dose.snooze")
        }
    }

    private func run(_ dose: MedicationIntake, _ status: IntakeStatus) {
        guard !isWorking else { return }
        isWorking = true
        Task {
            if status == .snoozed {
                _ = await store.markIntakeQuick(intakeId: dose.id, status: .snoozed)
            } else {
                _ = await store.markIntakeQuickUndoable(intakeId: dose.id, status: status)
            }
            isWorking = false
        }
    }

    // MARK: - Pure rules

    /// Whether this page offers dose actions at all.
    nonisolated static func offersActions(_ medication: Medication) -> Bool {
        medication.countsAsActive
            && medication.tracksIntake
            && medication.allowsManualDoseLogging
            && !medication.asNeeded
            && medication.autoMarkTaken != true
    }

    /// Today's doses of this medication, in the order of their slots.
    nonisolated static func todayDoses(medicationId: String, todayIntakes: [MedicationIntake]) -> [MedicationIntake] {
        todayIntakes
            .filter { $0.medicationId == medicationId }
            .sorted { slot(of: $0) < slot(of: $1) }
    }

    /// The slot a row stands for: the server's `slotInstant`, else the
    /// scheduled time.
    nonisolated static func slot(of dose: MedicationIntake) -> Date {
        dose.doseState?.slotInstant ?? dose.scheduledAt
    }

    /// The word beside a row's time; a taken dose adds when it was taken.
    nonisolated static func stateText(for dose: MedicationIntake, look: MedicationDoseLook) -> String {
        guard look.phase == .taken || look.phase == .takenLate, let takenAt = dose.takenAt else { return look.title }
        return "\(look.title) \(HLTimeFormat.time(takenAt))"
    }

    /// The card's sentence while no dose waits for an answer (the web's
    /// Today card): nothing planned today, or nothing left open. `nil` while
    /// a row is still open, where the rows speak for themselves.
    nonisolated static func restingSentence(rows: [MedicationIntake], now: Date) -> String? {
        if rows.isEmpty { return String(localized: "med.detail.today.noneToday") }
        let stillOpen = rows.contains { row in
            let phase = look(for: row, now: now).phase
            return phase.isOpen && phase != .missed
        }
        return stillOpen ? nil : String(localized: "med.detail.today.nothingOpen")
    }

    /// **#191 (final) — the dose the server names.** With
    /// ``MedicationCapability/currentDoseOpenSlot`` and a compliance block,
    /// `currentDose.targetAt` picks today's open row of that slot; a
    /// `targetAt` of null means there is no current dose. Otherwise (an older
    /// server, or before the compliance read) the rule below.
    nonisolated static func currentOpenDose(
        medicationId: String,
        todayIntakes: [MedicationIntake],
        complianceDisplay: ComplianceDisplay?,
        now: Date,
        serverNamesDose: Bool = MedicationCapabilities.isOpen(.currentDoseOpenSlot)
    ) -> MedicationIntake? {
        guard serverNamesDose, let complianceDisplay else {
            return openDose(medicationId: medicationId, todayIntakes: todayIntakes, now: now)
        }
        guard let target = complianceDisplay.currentDose?.targetAt else { return nil }
        return todayIntakes.first {
            $0.medicationId == medicationId && ($0.status == .pending || $0.status == .snoozed)
                && abs(($0.doseState?.slotInstant ?? $0.scheduledAt).timeIntervalSince(target)) < 60
        }
    }

    /// The dose the actions act on: the latest of today's open doses that is
    /// due already, else the next one (the card's rule, with a snoozed dose
    /// counted as open: the snooze only moved its reminder).
    nonisolated static func openDose(
        medicationId: String,
        todayIntakes: [MedicationIntake],
        now: Date
    ) -> MedicationIntake? {
        let open = todayIntakes.filter {
            $0.medicationId == medicationId && ($0.status == .pending || $0.status == .snoozed)
                && ($0.doseState.flatMap { MedicationDosePhase(wire: $0.state) }?.isOpen ?? true)
        }
        if let due = open.filter({ $0.scheduledAt <= now }).max(by: { $0.scheduledAt < $1.scheduledAt }) {
            return due
        }
        return open.min(by: { $0.scheduledAt < $1.scheduledAt })
    }

    /// The state beside the dose: the server's when it resolved one, else
    /// pending before the dose time and due after it.
    nonisolated static func look(
        for dose: MedicationIntake,
        now: Date,
        serverState: Bool = MedicationServerResolvedSlots.isAvailable()
    ) -> MedicationDoseLook {
        if serverState, let state = dose.doseState,
           let look = MedicationDoseLook(wire: state.state, takenLate: state.takenLate)
        {
            return look
        }
        // Without a resolved state the row's own status says what happened;
        // an open row is pending before its time and due after it.
        switch dose.status {
        case .taken: return MedicationDoseLook(phase: .taken)
        case .skipped: return MedicationDoseLook(phase: .skipped)
        case .missed: return MedicationDoseLook(phase: .missed)
        case .pending, .snoozed, .unknown: return MedicationDoseLook(phase: dose.scheduledAt > now ? .pending : .due)
        }
    }

    /// The line under the state: the snooze, or the missed hint.
    nonisolated static func note(for dose: MedicationIntake, look: MedicationDoseLook, now: Date) -> String? {
        if dose.status == .snoozed, let until = dose.snoozedUntil, until > now {
            return MedicationDoseWords.snoozedUntil(HLTimeFormat.time(until))
        }
        if look.phase == .missed { return MedicationDoseWords.missedStillCounts }
        return nil
    }

    /// A snooze needs a server row to hold it.
    nonisolated static func canSnooze(_ dose: MedicationIntake) -> Bool {
        !dose.isSynthesizedPlaceholder
    }

    static func color(_ tone: MedicationDoseTone) -> Color {
        switch tone {
        case .quiet, .muted: HLText.secondary
        case .due: HLText.primary
        case .warning, .late: HLColor.statusWarn
        case .critical: HLColor.statusBad
        case .success: HLColor.statusOK
        }
    }
}
