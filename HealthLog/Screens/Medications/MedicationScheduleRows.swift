import SwiftUI

/// **The schedule rows the one-cadence editor cannot express (H3).**
///
/// The web keeps several schedule rows per medication, each with its own
/// cadence, `label` and `dose` (`schedule-times-editor.tsx`). The iOS editor
/// edits ONE cadence over the union of every row's times, and `schedules` on
/// `PUT /api/medications/{id}` is a REPLACE that writes `label: null,
/// dose: null` for every key a rebuilt row omits
/// (`update-medication/schedule-normalise.ts`). Two rules follow:
///
/// - per dose time, the row's `label` and `dose` travel back on every rebuild
///   (``slotEchoes(from:)``), exactly like `doseWindows` and `unitsPerDose`;
/// - rows the editor cannot hold as one cadence are not edited at all
///   (``isEditableAsOne(_:)``): the editor shows them read-only and the PUT
///   omits `schedules`, so the server keeps them byte for byte.
enum MedicationScheduleRows {
    /// The per-row text a rebuilt row has to carry for one dose time.
    struct SlotEcho: Hashable {
        var label: String?
        var dose: String?
    }

    /// `label` and `dose` of the row each dose time belongs to, keyed by
    /// `HH:mm`. A row with neither contributes nothing, so a single-row
    /// medication without either still rebuilds the historical body.
    static func slotEchoes(from entries: [ScheduleEntry]) -> [String: SlotEcho] {
        var map: [String: SlotEcho] = [:]
        for entry in entries where entry.label != nil || entry.dose != nil {
            for time in entry.effectiveTimes {
                let key = MedicationFormLogic.formatTime(time)
                if map[key] == nil { map[key] = SlotEcho(label: entry.label, dose: entry.dose) }
            }
        }
        return map
    }

    /// `true` when every row shares one cadence and no dose time belongs to
    /// two rows. Only then can the editor's single cadence and its one row per
    /// time stand for what the server stores; otherwise a save would flatten
    /// a weekend row into the weekday plan or drop one of two rows that share
    /// a time.
    static func isEditableAsOne(_ entries: [ScheduleEntry]) -> Bool {
        guard let first = entries.first else { return true }
        guard entries.allSatisfy({ $0.cadence == first.cadence }) else { return false }
        let times = entries.flatMap { $0.effectiveTimes.map(MedicationFormLogic.formatTime) }
        return Set(times).count == times.count
    }

    /// One read-only line per server row for the locked editor: the row's
    /// label (or "Schedule N", the web's fallback), its plan and its dose.
    static func readOnlyLines(_ entries: [ScheduleEntry]) -> [String] {
        entries.enumerated().map { index, entry in
            let title = entry.label ?? String(
                format: String(localized: "med.schedule.row.fallbackLabel"),
                index + 1
            )
            let plan = MedicationPlanText.line(MedicationSchedule(entries: [entry]))
            return [title, plan, entry.dose].compactMap { $0 }.joined(separator: ", ")
        }
    }
}

extension MedicationScheduleDTO {
    /// This row with the served `label` and `dose` of its dose time put back.
    func echoing(_ echo: MedicationScheduleRows.SlotEcho?) -> MedicationScheduleDTO {
        guard let echo else { return self }
        return MedicationScheduleDTO(
            windowStart: windowStart,
            windowEnd: windowEnd,
            label: echo.label,
            dose: echo.dose,
            unitsPerDose: unitsPerDose,
            daysOfWeek: daysOfWeek,
            timesOfDay: timesOfDay,
            rrule: rrule,
            rollingIntervalDays: rollingIntervalDays,
            reminderGraceMinutes: reminderGraceMinutes,
            cyclicOnWeeks: cyclicOnWeeks,
            cyclicOffWeeks: cyclicOffWeeks,
            scheduleType: scheduleType,
            doseWindows: doseWindows
        )
    }
}

/// The schedule as served, one line per row, with the note that the rows stay
/// unchanged and are edited on the web. Shown instead of the cadence picker
/// and the times when ``MedicationScheduleRows/isEditableAsOne(_:)`` is false.
struct MedicationLockedScheduleSection: View {
    let entries: [ScheduleEntry]

    var body: some View {
        Section {
            ForEach(Array(MedicationScheduleRows.readOnlyLines(entries).enumerated()), id: \.offset) { _, line in
                Text(line)
                    .hlText(.rowSubtitle)
            }
        } header: {
            HLSectionHeader("med.schedule.cadence.section")
        } footer: {
            Text("med.schedule.locked.note")
        }
        .hlFormRowSurface()
    }
}
