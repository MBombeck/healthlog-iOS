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
    /// What a tap asks first, as on the card: the injection site, or the
    /// intake form for a dose hours ahead.
    @State private var asked: MedicationQuickInterstitial?

    var body: some View {
        if Self.offersActions(medication) {
            // Last evening's dose stands here while it can be taken.
            let today = store.openDosesOverMidnight() + store.derivedTodayIntakes
            let rows = Self.todayDoses(medicationId: medication.id, todayIntakes: today)
            let dose = Self.currentOpenDose(
                medicationId: medication.id,
                todayIntakes: store.openDosesOverMidnight(isMeant: true) + store.derivedTodayIntakes,
                complianceDisplay: complianceDisplay,
                tap: store.tapDose(for: medication),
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
                    HLZoneNote()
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
            .sheet(item: $asked) { target in
                switch target {
                case let .injectionSite(capture):
                    IntakeSiteCaptureSheet(
                        medication: capture.medication,
                        onConfirm: { site in
                            asked = nil
                            record(capture.intakeId, .taken, site: site)
                        },
                        onCancel: { asked = nil }
                    )
                case let .deviatingDose(dose):
                    MedicationIntakeForm(
                        preselectedMedicationID: dose.medicationID, presentation: .sheet, startsWithSkip: dose.isSkip,
                        openedSlot: dose.slot, onDone: { _ in }
                    )
                }
            }
        }
    }

    /// One dose of today: its time, and its state in the state's tone. A
    /// taken dose adds when it was taken.
    private func doseRow(_ dose: MedicationIntake, unconfirmed: Bool, asOf: String?) -> some View {
        let look = Self.look(for: dose, now: .now)
        let ages = asOf != nil && look.phase.isOpen
        return HLFactRow(
            label: Text(verbatim: Self.slotLabel(dose, now: .now)),
            value: Text(verbatim: unconfirmed ? "" : (ages ? asOf : nil) ?? Self.stateText(for: dose, look: look))
                .foregroundStyle(ages ? HLText.secondary : Self.color(look.tone))
        )
        .accessibilityIdentifier("MedicationDetail.dose.state")
    }

    @ViewBuilder
    private func actions(for dose: MedicationIntake, unconfirmed: Bool, asOf: String?) -> some View {
        let look = Self.look(for: dose, now: .now)
        // What the two buttons below are about.
        Text(verbatim: MedicationTapDose.words(for: Self.slot(of: dose), now: .now))
            .hlText(.note)
            .accessibilityIdentifier("MedicationDetail.dose.named")
        if !unconfirmed, asOf == nil, let note = Self.note(for: dose, look: look, now: .now) {
            Text(verbatim: note)
                .hlText(.note)
                .fixedSize(horizontal: false, vertical: true)
        }
        // Take and Skip share the row in equal halves (`HLTileActions`).
        HLTileActions([
            HLTileAction.Item("med.dose.action.take", icon: "checkmark", identifier: "MedicationDetail.dose.take") {
                run(dose, .taken)
            },
            HLTileAction.Item("med.dose.action.skip", icon: "forward.end", identifier: "MedicationDetail.dose.skip") {
                run(dose, .skipped)
            }
        ], subject: MedicationTapDose.words(for: Self.slot(of: dose), now: .now))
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
        if let first = MedicationQuickInterstitial.before(
            status, of: dose, medication: medication, lastTakenAt: store.lastTake(of: medication.id), now: .now
        ) {
            asked = first
        } else {
            record(dose.id, status)
        }
    }

    private func record(_ intakeId: String, _ status: IntakeStatus, site: InjectionSite? = nil) {
        guard !isWorking else { return }
        if status == .taken { takePulse &+= 1 }
        isWorking = true
        Task {
            if status == .snoozed {
                _ = await store.markIntakeQuick(intakeId: intakeId, status: .snoozed)
            } else {
                _ = await store.markIntakeQuickUndoable(intakeId: intakeId, status: status, injectionSite: site)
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

    /// The time of a dose, with the day for one of last evening.
    nonisolated static func slotLabel(_ dose: MedicationIntake, now: Date) -> String {
        let slot = slot(of: dose)
        return Calendar.person.isDate(slot, inSameDayAs: now) ? HLTimeFormat.time(slot) : MedicationCard.relativeDateTime(slot, now: now)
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
        tap: MedicationTapDose? = nil,
        now: Date,
        serverNamesDose: Bool = MedicationCapabilities.isOpen(.currentDoseOpenSlot)
    ) -> MedicationIntake? {
        // The card's own choice first: past midnight the block may already
        // speak of tonight.
        if let recorded = tap?.recorded { return recorded }
        guard serverNamesDose, let complianceDisplay else {
            return openDose(medicationId: medicationId, todayIntakes: todayIntakes, now: now)
        }
        guard let target = complianceDisplay.currentDose?.targetAt else { return nil }
        let named = todayIntakes.filter {
            $0.medicationId == medicationId && abs(($0.doseState?.slotInstant ?? $0.scheduledAt).timeIntervalSince(target)) < 60
        }
        // Taken or skipped since the block was read: the next open one.
        if named.contains(where: { $0.status == .taken || $0.status == .skipped }) {
            return openDose(medicationId: medicationId, todayIntakes: todayIntakes, now: now)
        }
        return named.first { $0.status == .pending || $0.status == .snoozed }
    }

    /// The dose the actions act on without a word of the server
    /// (``MedicationTapDose``, a snoozed dose counted as open: the snooze only
    /// moved its reminder).
    nonisolated static func openDose(
        medicationId: String,
        todayIntakes: [MedicationIntake],
        now: Date
    ) -> MedicationIntake? {
        MedicationTapDose.resolve(medicationId: medicationId, rows: todayIntakes, now: now).named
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
