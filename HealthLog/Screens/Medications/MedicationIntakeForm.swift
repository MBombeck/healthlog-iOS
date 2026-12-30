import SwiftUI

/// **The one intake form** (#191, server 1.49.0, web `intake-form.tsx`).
///
/// The free back-log page, the deviating-dose dialog and the post-save "attribute
/// to this slot?" question were three ways to log a dose with three field sets.
/// All of them are this form now, with these fields in this order:
///
///   Medication (a picker when not opened from one), Taken / Skipped (only for
///   a medication with dose times), Time, Dose (pre-filled with the planned
///   dose), and a line saying where the dose counts ("Counts for the 08:00
///   dose"), with a switch for a take more than an hour off its dose.
///
/// The rule is ``IntakeSlotAttribution``; the write is ``IntakeFormWrite`` on
/// `POST /api/medications/{id}/intake` through
/// `MedicationsStore.logIntakeFree` (idempotency + outbox), so an offline log
/// queues and replays exactly once. No `source` is sent (Issue #64).
struct MedicationIntakeForm: View {
    /// Where the form stands: pushed onto a sheet's stack (the Erfassen
    /// sheet), or as its own sheet (the card's long press on Taken).
    enum Presentation {
        case pushed
        case sheet
    }

    enum Outcome: Hashable {
        case taken
        case skipped
    }

    @Environment(MedicationsStore.self) private var store

    /// A medication the form is opened from. When nil the person picks from
    /// the active list.
    var preselectedMedicationID: String?
    var presentation: Presentation = .pushed
    /// Opened by a "Skipped" that asks first.
    var startsWithSkip = false
    /// The dose the form was opened from, on the card or the medication's page.
    var openedSlot: Date?
    /// Bubbled outcome so the host can close on `.success` / `.queued`; on
    /// `.failed` the form stays with its inline error.
    let onDone: (MedicationsStore.WriteOutcome) -> Void

    @State private var selectedMedicationID: String = ""
    @State private var outcome: Outcome = .taken
    @State private var hasSeeded = false
    @State private var takenAt: Date = .now
    @State private var openedAt: Date = .now
    /// The typed dose; nil while the field shows the configured dose.
    @State private var doseOverride: String?
    /// "Count it for the 08:00 dose", on by default.
    @State private var countNear = true
    @State private var isSaving = false
    @State private var saveError: HLError?
    @State private var saveTick = 0
    @State private var saveErrorTick = 0
    /// What the server said about the open slots (#191), and for which
    /// medication and day it said it.
    @State private var read: (key: String, day: IntakeSlotAttribution.DayRead)?

    /// The server caps `doseTaken` at 50 characters.
    static let doseMaxLength = 50

    // MARK: - State read off the fields

    /// Active meds only. v1.39.1: a medication kept as a record offers no
    /// intake, and v1.39.4 neither does one the server calls not actionable today.
    private var candidates: [Medication] {
        store.medications.filter { $0.countsAsActive && $0.offersIntakeActions }
    }

    private var medication: Medication? {
        candidates.first { $0.id == selectedMedicationID }
    }

    /// The calendar of the account's zone: the dose times are wall-clock
    /// times there, and the time picker writes in it.
    private var calendar: Calendar {
        MedicationDueRule.calendar(timeZone: store.profileTimeZone)
    }

    /// What the day's ledger is read for: the medication and the day.
    private var daySlotsKey: String {
        "\(selectedMedicationID)|\(calendar.startOfDay(for: takenAt).timeIntervalSince1970)"
    }

    /// The read of the chosen day; an answer for the day before it is none.
    private var day: IntakeSlotAttribution.DayRead {
        guard let read, read.key == daySlotsKey else { return .loading }
        return read.day
    }

    /// Which slots exist says the server (#191), the app never computes the
    /// cadence.
    private var chosen: IntakeFormDay {
        IntakeFormDay(
            medicationID: selectedMedicationID, takenAt: takenAt, read: day, calendar: calendar,
            named: openedSlot.flatMap { slot in
                preselectedMedicationID.map { .init(medicationID: $0, instant: slot, openedAt: openedAt) }
            }
        )
    }

    /// The person's choice. Only the person changes it: turned into a take
    /// because a day had no dose to skip, "Skipped" was saved as "Taken".
    private var isSkipped: Bool {
        outcome == .skipped
    }

    private var attribution: IntakeSlotAttribution {
        chosen.attribution(skipped: isSkipped, countNear: countNear)
    }

    private var configuredDose: String {
        guard let medication else { return "" }
        return IntakeSlotAttribution.configuredDose(for: medication, attribution: attribution)
    }

    private var doseBinding: Binding<String> {
        Binding(
            get: { doseOverride ?? configuredDose },
            set: { doseOverride = String($0.prefix(Self.doseMaxLength)) }
        )
    }

    /// The `takenAt` floor mirrors the server plausibility bound (5 years);
    /// the ceiling is now, a dose is not logged ahead.
    private var earliestAllowed: Date {
        Date.now.addingTimeInterval(-MedicationsStore.takenAtMaxAge)
    }

    private var isValid: Bool {
        medication != nil && chosen.canSave(skipped: isSkipped)
    }

    private var isDirty: Bool {
        outcome != (startsWithSkip ? .skipped : .taken) || doseOverride != nil || !countNear
    }

    /// Non-nil exactly when there is nothing to log against.
    private var emptyState: MedicationLoggingEmptyState? {
        guard candidates.isEmpty else { return nil }
        return MedicationLoggingEmptyState.resolve(
            hasLoadedMedications: store.hasLoadedMedications,
            hasActiveMedications: false
        )
    }

    /// The bar's action, spoken as the verb of the outcome ("Take" / "Skip").
    private var action: HLSheetAction {
        guard emptyState == nil else { return .none }
        let word: LocalizedStringKey = isSkipped ? "med.dose.action.skip" : "med.dose.action.take"
        return .confirm(word, isEnabled: isValid && !isSaving) { await save() }
    }

    // MARK: - Body

    var body: some View {
        switch presentation {
        case .pushed:
            content
                .navigationTitle(Text("med.dose.form.title"))
                .navigationBarTitleDisplayMode(.inline)
                // The page never goes back by itself: on success the host
                // closes the whole flow in `onDone`.
                .hlConfirmBar(action, identifier: "med.intake_form.save", isDirty: isDirty, isBusy: isSaving)
        case .sheet:
            HLSheetScaffold(
                "med.dose.form.title",
                action: action,
                isDirty: isDirty,
                confirmIdentifier: "med.intake_form.save"
            ) {
                content
            }
        }
    }

    private var content: some View {
        Group {
            if let emptyState {
                MedicationLoggingEmptyStateView(state: emptyState)
            } else {
                form
            }
        }
        .sensoryFeedback(.success, trigger: saveTick)
        .sensoryFeedback(.error, trigger: saveErrorTick)
        .onAppear(perform: seedSelection)
        .onChange(of: selectedMedicationID) { _, _ in
            // A medication switch starts its dose over.
            doseOverride = nil
        }
        .task(id: daySlotsKey) {
            guard let medication else { return }
            let key = daySlotsKey
            let answer = await store.dayRead(for: medication, day: takenAt)
            guard !Task.isCancelled else { return }
            read = (key, answer)
        }
    }

    private var form: some View {
        Form {
            medicationSection
            if chosen.offersSkip || isSkipped || startsWithSkip {
                outcomeSection
            }
            timeSection
            if !isSkipped {
                doseSection
                if let near = attribution.nearSlot {
                    countNearSection(near)
                }
            }
            if let saveError {
                Section {
                    HLFormErrorText(saveError.userFacingDescription)
                }
                .hlFormRowSurface()
            }
        }
        .hlPageMargins()
        .hlScrollEdgeSoft()
    }

    private var medicationSection: some View {
        Section {
            if let locked = preselectedMedicationID,
               let med = candidates.first(where: { $0.id == locked })
            {
                LabeledContent {
                    Text(verbatim: med.name).hlText(.rowSubtitle)
                } label: {
                    HLRowTitle("med.intake_form.medication")
                }
            } else {
                Picker(selection: $selectedMedicationID) {
                    ForEach(candidates) { med in
                        Text(verbatim: med.name).tag(med.id)
                    }
                } label: {
                    HLRowTitle("med.intake_form.medication")
                }
                .accessibilityIdentifier("med.intake_form.medication")
            }
            if let note = medication?.note {
                MedicationNoteLine(note: note)
            }
        }
        .hlFormRowSurface()
    }

    private var outcomeSection: some View {
        Section {
            HLAdaptiveSegmentedPicker(
                "med.intake_form.outcome",
                selection: $outcome,
                labels: ["med.dose.state.taken", "med.dose.state.skipped"]
            ) {
                Text("med.dose.state.taken").tag(Outcome.taken)
                Text("med.dose.state.skipped").tag(Outcome.skipped)
            }
            .accessibilityIdentifier("med.intake_form.outcome")
        }
        .hlFormRowSurface()
    }

    private var timeSection: some View {
        Section {
            HLDatePicker(
                selection: $takenAt,
                in: earliestAllowed ... Date.now,
                kind: .moment(stored: nil)
            ) {
                HLRowTitle("med.intake_form.time")
            }
            .accessibilityIdentifier("med.intake_form.time")
        } footer: {
            // A skip has no dose field, so its line stands here.
            if isSkipped, day != .loading {
                attributionLine(Self.line(
                    for: attribution, takenAt: takenAt, calendar: calendar, isDayKnown: day.slots != nil
                ))
            }
        }
        .hlFormRowSurface()
    }

    private var doseSection: some View {
        Section {
            HLFormField("med.intake_form.dose") {
                TextField(text: doseBinding, prompt: Text(verbatim: configuredDose)) {
                    Text("med.intake_form.dose")
                }
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
                .accessibilityIdentifier("med.intake_form.dose")
            }
        } footer: {
            VStack(alignment: .leading, spacing: HLSpace.xs) {
                Text("med.intake_form.dose_hint")
                    .hlText(.note)
                // Without the switch the line follows the last field.
                if attribution.nearSlot == nil, day != .loading {
                    attributionLine(Self.line(for: attribution, takenAt: takenAt, calendar: calendar))
                }
            }
        }
        .hlFormRowSurface()
    }

    private func countNearSection(_ near: IntakeSlotAttribution.Slot) -> some View {
        Section {
            // The title is already localised and carries the time; as a key
            // it finds no entry and is shown as it is.
            HLSettingsToggleRow(
                title: LocalizedStringKey(Self.countNearTitle(near, takenAt: takenAt, calendar: calendar)),
                description: nil,
                isOn: $countNear,
                accessibilityID: "med.intake_form.count_near"
            )
        } footer: {
            attributionLine(Self.line(for: attribution, takenAt: takenAt, calendar: calendar))
        }
        .hlFormRowSurface()
    }

    private func attributionLine(_ line: String) -> some View {
        Text(verbatim: line)
            .hlText(.note)
            .accessibilityIdentifier("med.intake_form.counts_for")
    }

    // MARK: - Actions

    private func seedSelection() {
        // Once: coming back to the page keeps what was chosen.
        if startsWithSkip, !hasSeeded { outcome = .skipped }
        hasSeeded = true
        if let preselectedMedicationID,
           candidates.contains(where: { $0.id == preselectedMedicationID })
        {
            selectedMedicationID = preselectedMedicationID
        } else if selectedMedicationID.isEmpty {
            selectedMedicationID = candidates.first?.id ?? ""
        }
    }

    /// Pushed, the host decides how the page goes away, so it answers
    /// `false`; as its own sheet it closes on success.
    private func save() async -> Bool {
        guard !isSaving, let medication else { return false }
        isSaving = true
        defer { isSaving = false }
        saveError = nil

        let write = IntakeFormWrite(
            attribution: attribution,
            takenAt: takenAt,
            skipped: isSkipped,
            dose: doseOverride ?? configuredDose,
            configuredDose: configuredDose
        )
        let result = await store.logIntakeFree(
            medicationId: medication.id,
            takenAt: write.takenAt,
            skipped: write.skipped,
            scheduledFor: write.scheduledFor,
            doseTaken: write.doseTaken,
            forceSlotInstant: write.forceSlotInstant,
            extraDose: write.extraDose
        )
        switch result {
        case .success, .queued:
            saveTick &+= 1
            onDone(result)
            return presentation == .sheet
        case let .failed(err):
            saveError = err
            saveErrorTick &+= 1
            return false
        }
    }
}

// MARK: - Words

extension MedicationIntakeForm {
    /// A dose time in the person's hour cycle.
    static func clock(_ slot: IntakeSlotAttribution.Slot) -> String {
        HLTimeFormat.clock(minutesAfterMidnight: slot.minutesAfterMidnight)
    }

    /// The dose by its time, and by its day too when that is not the day of
    /// `takenAt`: of a daily 23:30 the line read the same whether it meant last
    /// evening's or tonight's.
    private static func named(
        _ slot: IntakeSlotAttribution.Slot, takenAt: Date, calendar: Calendar, _ sameDay: String, otherDay: String
    ) -> String {
        guard !calendar.isDate(slot.instant, inSameDayAs: takenAt) else { return String(format: sameDay, clock(slot)) }
        let day = HLDateFormat.dayMonth(slot.instant, relativeTo: takenAt, calendar: calendar)
        return String(format: otherDay, "\(day), \(clock(slot))")
    }

    static func countNearTitle(_ slot: IntakeSlotAttribution.Slot, takenAt: Date, calendar: Calendar) -> String {
        named(
            slot, takenAt: takenAt, calendar: calendar,
            String(localized: "med.intake_form.count_near", defaultValue: "Count it for the %@ dose"),
            otherDay: String(localized: "med.intake_form.count_near_day", defaultValue: "Count it for the dose on %@")
        )
    }

    /// The attribution in words, under the fields. `isDayKnown`: the doses of
    /// the day were read, so none to skip means that there is none.
    static func line(
        for attribution: IntakeSlotAttribution, takenAt: Date, calendar: Calendar, isDayKnown: Bool = false
    ) -> String {
        switch attribution {
        case let .slot(slot):
            named(
                slot, takenAt: takenAt, calendar: calendar,
                String(localized: "med.intake_form.counts_for", defaultValue: "Counts for the %@ dose."),
                otherDay: String(localized: "med.intake_form.counts_for_day", defaultValue: "Counts for the dose on %@.")
            )
        case let .late(slot) where slot.instant > takenAt:
            named(
                slot, takenAt: takenAt, calendar: calendar,
                String(localized: "med.intake_form.counts_for_early", defaultValue: "Counts for the %@ dose, taken early."),
                otherDay: String(
                    localized: "med.intake_form.counts_for_early_day", defaultValue: "Counts for the dose on %@, taken early."
                )
            )
        case let .late(slot):
            named(
                slot, takenAt: takenAt, calendar: calendar,
                String(localized: "med.intake_form.counts_for_late", defaultValue: "Counts for the %@ dose, as late."),
                otherDay: String(localized: "med.intake_form.counts_for_late_day", defaultValue: "Counts for the dose on %@, as late.")
            )
        case let .skip(slot):
            named(
                slot, takenAt: takenAt, calendar: calendar,
                String(localized: "med.intake_form.skips", defaultValue: "Skips the %@ dose."),
                otherDay: String(localized: "med.intake_form.skips_day", defaultValue: "Skips the dose on %@.")
            )
        case let .extra(nearSlot?):
            // Server 1.49.0: said before the save, with the dose it leaves open.
            named(
                nearSlot, takenAt: takenAt, calendar: calendar,
                String(
                    localized: "med.intake_form.extra_dose_not_for",
                    defaultValue: "Counts as an extra dose, not for the %@ dose."
                ),
                otherDay: String(
                    localized: "med.intake_form.extra_dose_not_for_day",
                    defaultValue: "Counts as an extra dose, not for the dose on %@."
                )
            )
        case .extra:
            String(
                localized: "med.intake_form.extra_dose",
                defaultValue: "Recorded as an extra dose, outside the schedule."
            )
        case .noSlot where isDayKnown:
            String(
                localized: "med.intake_form.nothing_to_skip",
                defaultValue: "There is no open intake to skip at this time. Choose another day or time."
            )
        case .noSlot:
            String(
                localized: "med.intake_form.skip_unknown",
                defaultValue: "The doses for this day can't be loaded right now, so none can be skipped here."
            )
        case .unresolved:
            String(
                localized: "med.intake_form.unresolved",
                defaultValue: "Will be counted for the matching dose once it has been sent."
            )
        }
    }
}
