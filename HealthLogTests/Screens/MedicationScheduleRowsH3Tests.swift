import Foundation
@testable import HealthLog
import Testing

/// **H3 (Bughunt 3) — editing a medication with several schedule rows.**
///
/// The web keeps several rows per medication, each with its own cadence,
/// `label` and `dose`. `schedules` on `PUT /api/medications/{id}` is a REPLACE
/// that stores `label: null, dose: null` for a row that omits them
/// (`update-medication/schedule-normalise.ts`). The update path is the test
/// case: a medication the server already holds with two rows, opened and
/// saved from the iPhone.
@Suite("H3 — several schedule rows survive an edit")
struct MedicationScheduleRowsH3Tests {
    static func row(_ time: String, rrule: String, label: String?, dose: String?) -> String {
        let label = label.map { "\"\($0)\"" } ?? "null"
        let dose = dose.map { "\"\($0)\"" } ?? "null"
        return """
        {"id":"sch-\(time)","medicationId":"med-multi","windowStart":"\(time)","windowEnd":"\(time)","label":\(label),\
        "dose":\(dose),"unitsPerDose":null,"resolvedUnitsPerDose":1,"daysOfWeek":null,"timesOfDay":["\(time)"],\
        "reminderGraceMinutes":null,"rrule":"\(rrule)","rollingIntervalDays":null,"scheduleType":"SCHEDULED",\
        "cyclicOnWeeks":null,"cyclicOffWeeks":null}
        """
    }

    static func medication(_ rows: [String]) throws -> Medication {
        let json = """
        {"id":"med-multi","name":"Levothyroxin","dose":"50 µg","treatmentClass":"GENERIC","dosesPerUnit":null,\
        "unitsPerDose":1,"active":true,"notificationsEnabled":true,"liveActivityEnabled":false,\
        "criticalAlarmEnabled":false,"pausedAt":null,"snoozedUntil":null,"nextDueAt":null,"nextDueOverdue":false,\
        "startsOn":null,"endsOn":null,"oneShot":false,"asNeeded":false,"trackIntake":true,\
        "courseStatus":"CURRENT","intakeActionable":true,"createdAt":"2026-09-01T08:00:00.000Z",\
        "schedules":[\(rows.joined(separator: ","))],"category":"THYROID",\
        "externalSource":null,"lastTakenAt":null,"todayEventCount":0,"stockDosesRemaining":null,"runwayDays":null}
        """
        return try JSONDecoder.hlDefault.decode(MedicationWireDTO.self, from: Data(json.utf8)).toDomain()
    }

    @Test("same cadence, two rows: a time edit keeps each row's label and dose")
    func sameCadenceKeepsLabelAndDose() throws {
        let served = try Self.medication([
            Self.row("08:00", rrule: "FREQ=DAILY", label: "Morgens", dose: "1 Tablette"),
            Self.row("20:00", rrule: "FREQ=DAILY", label: "Abends", dose: "0.5 Tablette")
        ])
        var draft = MedicationEditDraft(prefill: EditMedicationFormState(from: served))
        draft.times = [TimeOfDay(hour: 8, minute: 0), TimeOfDay(hour: 12, minute: 0), TimeOfDay(hour: 20, minute: 0)]

        let schedules = try #require(draft.patch(for: served).schedules)
        let byTime = Dictionary(uniqueKeysWithValues: schedules.map { ($0.windowStart, $0) })
        #expect(byTime["08:00"]?.label == "Morgens")
        #expect(byTime["08:00"]?.dose == "1 Tablette")
        #expect(byTime["20:00"]?.label == "Abends")
        #expect(byTime["20:00"]?.dose == "0.5 Tablette")
        // The new time has no row of its own on the server and carries nothing.
        let added = try #require(schedules.first { $0.timesOfDay?.contains("12:00") == true })
        #expect(added.label == nil)
        #expect(added.dose == nil)
        // Every row keeps the one cadence the rows share.
        #expect(schedules.allSatisfy { $0.rrule == "FREQ=DAILY" })
        // And the wire body names them (the encoder keeps both keys).
        let wire = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(schedules)) as? [[String: Any]]
        )
        #expect(wire.contains { $0["label"] as? String == "Abends" && $0["dose"] as? String == "0.5 Tablette" })
    }

    @Test("weekday and weekend rows: an edit never rebuilds them into one cadence")
    func mixedCadenceIsNotRebuilt() throws {
        let served = try Self.medication([
            Self.row("08:00", rrule: "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR", label: "Werktags", dose: "1 Tablette"),
            Self.row("10:00", rrule: "FREQ=WEEKLY;BYDAY=SA,SU", label: "Wochenende", dose: "0.5 Tablette")
        ])
        var draft = MedicationEditDraft(prefill: EditMedicationFormState(from: served))
        draft.times = [TimeOfDay(hour: 8, minute: 30), TimeOfDay(hour: 10, minute: 0)]
        draft.graceMinutes = 45

        let patch = draft.patch(for: served)
        #expect(patch.schedules == nil)
        #expect(patch.asNeeded == nil)
        #expect(patch.oneShot == nil)
        // Fields outside the schedule still save.
        #expect(patch.name == "Levothyroxin")
    }

    @Test("mixed rows: a course edit still travels, without the rows")
    func mixedCadenceCourseEdit() throws {
        let served = try Self.medication([
            Self.row("08:00", rrule: "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR", label: nil, dose: nil),
            Self.row("10:00", rrule: "FREQ=WEEKLY;BYDAY=SA,SU", label: nil, dose: nil)
        ])
        var draft = MedicationEditDraft(prefill: EditMedicationFormState(from: served))
        draft.endsOn = Date(timeIntervalSince1970: 1_798_675_200) // 2026-12-31 UTC
        let patch = draft.patch(for: served)
        #expect(patch.schedules == nil)
        #expect(patch.endsOn == "2026-12-31")
    }

    @Test("editability: one shared cadence is editable, two cadences or a shared time are not")
    func editability() throws {
        let same = try Self.medication([
            Self.row("08:00", rrule: "FREQ=DAILY", label: nil, dose: nil),
            Self.row("20:00", rrule: "FREQ=DAILY", label: nil, dose: nil)
        ])
        let mixed = try Self.medication([
            Self.row("08:00", rrule: "FREQ=WEEKLY;BYDAY=MO", label: nil, dose: nil),
            Self.row("10:00", rrule: "FREQ=WEEKLY;BYDAY=SA", label: nil, dose: nil)
        ])
        let sharedTime = try Self.medication([
            Self.row("08:00", rrule: "FREQ=DAILY", label: "A", dose: nil),
            Self.row("08:00", rrule: "FREQ=DAILY", label: "B", dose: nil)
        ])
        #expect(MedicationScheduleRows.isEditableAsOne(same.displaySchedule.entries))
        #expect(!MedicationScheduleRows.isEditableAsOne(mixed.displaySchedule.entries))
        #expect(!MedicationScheduleRows.isEditableAsOne(sharedTime.displaySchedule.entries))
        // One row, but with a day the picker cannot hold: a new time would
        // write "the 1st and the 15th" back as "the 1st".
        let twiceAMonth = try Self.medication([
            Self.row("08:00", rrule: "FREQ=MONTHLY;BYMONTHDAY=1,15", label: nil, dose: nil)
        ])
        #expect(!MedicationScheduleRows.isEditableAsOne(twiceAMonth.displaySchedule.entries))
        var draft = MedicationEditDraft(prefill: EditMedicationFormState(from: twiceAMonth))
        draft.times = [TimeOfDay(hour: 9, minute: 0)]
        #expect(draft.patch(for: twiceAMonth).schedules == nil)
        let details = mixed.displaySchedule.entries.compactMap(MedicationScheduleRows.detail)
        #expect(Set(details).count == 2, "each row reads with its own rhythm")
    }
}
