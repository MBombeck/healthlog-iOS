import Foundation

/// **What the medication editor sends, as a value.**
///
/// The edit sheet's `save()` used to assemble its `MedicationPatch` inline from
/// two dozen `@State` values, so the one question that matters for a server
/// write — which keys does an edit name? — could not be asked without a view
/// host. The sheet now copies its state into this draft and the draft builds
/// the patch; a test can open a draft on a served medication, change one field
/// and read the exact body.
///
/// Read-modify-write rules carried over unchanged: `schedules` (and the course
/// fields) only when the schedule was touched, `unitsPerDose` only when it
/// changed, `trackIntake` per ``MedicationTrackIntakeWrite``.
///
/// **New (server v1.39.4 #1041, still open on v1.39.6):** `category` and
/// `treatmentClass` are named only when the person changed that row. The old
/// editor always sent `category`, and opened any category it had no row for on
/// "Other" — so editing the dose time of a diabetes, antibiotic or mental
/// health medication stored OTHER. Whatever a later server adds is now kept the
/// same way: an unknown category opens as itself (`category == nil`) and is
/// never written back as something else.
struct MedicationEditDraft: Equatable {
    var name: String
    var dose: String
    /// #174 — the note as edited, and as it opened. Sent only when changed.
    var note: String
    var noteBaseline: String
    var times: [TimeOfDay]
    /// `nil` = the stored category is one this build has no row for.
    var category: MedicationCategoryOption?
    var categoryBaseline: MedicationCategoryOption?
    /// The chosen value when it is none of the app's own list: one of the
    /// person's categories, or the stored one this build cannot name.
    var unlistedCategory: String?
    var treatmentClass: MedicationTreatmentClassOption
    var treatmentClassBaseline: MedicationTreatmentClassOption
    var dosesPerUnitText: String
    /// M5 — the pack size as it opened; emptying a stored one clears it.
    var dosesPerUnitTextBaseline: String
    var unitsPerDose: MedicationUnitsPerDose
    var unitsPerDoseBaseline: MedicationUnitsPerDose
    var notificationsEnabled: Bool
    var deliveryForm: MedicationDeliveryFormOption
    var trackInjectionSites: Bool
    var allowedInjectionSites: Set<InjectionSite>
    var cadenceKind: CadenceKind
    var cadenceSub: CadenceSubControls
    var startsOn: Date?
    var endsOn: Date?
    /// Read from the cadence picker, the one handle for "one-time" (H1).
    var isOneShot: Bool {
        cadenceKind == .oneShot
    }

    /// `nil` when the grace switch is off.
    var graceMinutes: Int?
    /// The resolved raw per-slot doses (baseline merged with the edits).
    var slotUnitsPerDose: [String: Double]
    var intake: MedicationTrackIntakeFormValue
    /// MED-PLUS (v1.42.2) — the "record doses automatically" switch.
    var autoMarkTaken: MedicationAutoMarkTakenFormValue
    var scheduleBaseline: MedicationCadenceLogic.ScheduleSnapshot?
    /// The delivery booleans the PUT carries (`nil` = leave the server value).
    var liveActivityEnabled: Bool?
    var criticalAlarmEnabled: Bool?

    /// A draft exactly as the editor opens on `state`: every baseline equals
    /// its value, so an untouched save names nothing it does not have to.
    init(prefill state: EditMedicationFormState) {
        name = state.name
        dose = state.dose
        note = state.note
        noteBaseline = state.note
        times = state.times
        category = state.category
        categoryBaseline = state.category
        treatmentClass = state.treatmentClass
        treatmentClassBaseline = state.treatmentClass
        dosesPerUnitText = state.dosesPerUnitText
        dosesPerUnitTextBaseline = state.dosesPerUnitText
        unitsPerDose = state.unitsPerDose
        unitsPerDoseBaseline = state.unitsPerDose
        notificationsEnabled = state.notificationsEnabled
        deliveryForm = state.deliveryForm
        trackInjectionSites = state.trackInjectionSites
        allowedInjectionSites = state.allowedInjectionSites
        cadenceKind = state.cadenceKind
        cadenceSub = state.cadenceSub
        startsOn = state.startsOn
        endsOn = state.endsOn
        graceMinutes = state.graceMinutes
        slotUnitsPerDose = state.slotUnitsPerDose
        intake = MedicationTrackIntakeFormValue(tracked: state.trackIntake, server: state.serverTrackIntake)
        autoMarkTaken = state.autoMarkTaken
        scheduleBaseline = Self.snapshot(of: state)
        liveActivityEnabled = nil
        criticalAlarmEnabled = nil
    }

    static func snapshot(of state: EditMedicationFormState) -> MedicationCadenceLogic.ScheduleSnapshot {
        MedicationCadenceLogic.ScheduleSnapshot(
            cadenceKind: state.cadenceKind,
            cadenceSub: state.cadenceSub,
            times: state.times,
            startsOn: state.startsOn,
            endsOn: state.endsOn,
            isOneShot: state.cadenceKind == .oneShot,
            graceMinutes: state.graceMinutes,
            slotUnitsPerDose: state.slotUnitsPerDose
        )
    }

    private var scheduleTimes: [TimeOfDay] {
        cadenceKind == .asNeeded ? [] : times
    }

    /// Did the person touch any schedule-shaping field since prefill? When
    /// false the PUT omits `schedules`, so the server keeps its decoded
    /// rrule/rolling/asNeeded/cyclic untouched (RMW-safety, R1 risk 5).
    var scheduleDidChange: Bool {
        MedicationCadenceLogic.scheduleDidChange(
            baseline: scheduleBaseline,
            current: MedicationCadenceLogic.ScheduleSnapshot(
                cadenceKind: cadenceKind,
                cadenceSub: cadenceSub,
                times: times,
                startsOn: startsOn,
                endsOn: endsOn,
                isOneShot: isOneShot,
                graceMinutes: graceMinutes,
                slotUnitsPerDose: slotUnitsPerDose
            )
        )
    }

    /// The category the PUT names, `nil` when the row was left alone.
    private func categoryWrite(stored: String?) -> String? {
        if let category { return category != categoryBaseline ? category.wireValue : nil }
        guard let unlistedCategory, !unlistedCategory.isEmpty, unlistedCategory != stored else { return nil }
        return unlistedCategory
    }

    /// The `PUT /api/medications/{id}` body for this draft.
    func patch(for medication: Medication) -> MedicationsRepository.MedicationPatch {
        let value = MedicationCadenceLogic.encode(cadenceKind, cadenceSub)
        // H3 — rows the one-cadence editor cannot hold are never rebuilt; a
        // course edit still travels, the rows stay as the server has them.
        let entries = medication.displaySchedule.entries
        let courseChanged = scheduleDidChange
        let scheduleChanged = courseChanged && MedicationScheduleRows.isEditableAsOne(entries)
        // A rebuild echoes the decoded per-dose windows and raw per-slot doses
        // for every surviving dose time (a `schedules` REPLACE resets omitted
        // ones), and carries `asNeeded` with `schedules` as one value (the
        // route 422s either half without the other).
        let write = scheduleChanged
            ? MedicationCadenceLogic.scheduleWrite(
                value: value,
                times: scheduleTimes,
                graceMinutes: graceMinutes,
                existingDoseWindows: entries.compactMap(\.doseWindows).flatMap { $0 },
                slotUnitsPerDose: slotUnitsPerDose,
                slotEchoes: MedicationScheduleRows.slotEchoes(from: entries)
            )
            : nil
        var patch = MedicationsRepository.MedicationPatch(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            dose: dose.trimmingCharacters(in: .whitespacesAndNewlines),
            treatmentClass: treatmentClass != treatmentClassBaseline ? treatmentClass.wireValue : nil,
            dosesPerUnit: MedicationFormLogic.parseDosesPerUnit(dosesPerUnitText),
            unitsPerDose: unitsPerDose != unitsPerDoseBaseline ? unitsPerDose.decimalValue : nil,
            category: categoryWrite(stored: medication.category),
            active: medication.active,
            notificationsEnabled: notificationsEnabled,
            schedules: write?.schedules,
            oneShot: scheduleChanged ? value.oneShot : nil,
            startsOn: courseChanged ? startsOn.map { MedicationCadenceLogic.courseDay($0) } : nil,
            endsOn: courseChanged && !value.oneShot ? endsOn.map { MedicationCadenceLogic.courseDay($0) } : nil,
            deliveryForm: deliveryForm.wireValue,
            liveActivityEnabled: liveActivityEnabled,
            criticalAlarmEnabled: criticalAlarmEnabled,
            // Injection-site fields only for an INJECTION med (RMW-safe otherwise).
            trackInjectionSites: deliveryForm == .injection ? trackInjectionSites : nil,
            allowedInjectionSites: deliveryForm == .injection && trackInjectionSites
                ? allowedInjectionSites.compactMap(\.serverRawValue).sorted()
                : nil,
            // A real boolean whenever the schedule was rebuilt, never nil: an
            // omitted key would leave a once-PRN medication PRN forever.
            asNeeded: write?.asNeeded,
            trackIntake: MedicationTrackIntakeWrite.value(intake, scheduleChanged: scheduleChanged)
        )
        // M5 — "No end date" and an emptied pack size are a `null`, not an
        // omitted key: the server keeps the stored value for an absent one.
        patch.clearsEndsOn = scheduleChanged && !value.oneShot && endsOn == nil && scheduleBaseline?.endsOn != nil
        patch.clearsDosesPerUnit = MedicationFormLogic.isDosesPerUnitCleared(
            dosesPerUnitText, baseline: dosesPerUnitTextBaseline
        )
        patch.autoMarkTaken = autoMarkTaken.write
        patch.note = MedicationNoteWrite.value(edited: note, baseline: noteBaseline)
        return patch
    }
}
