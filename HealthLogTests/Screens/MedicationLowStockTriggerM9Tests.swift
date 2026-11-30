import Foundation
@testable import HealthLog
import Testing

/// **M9 (Bughunt 3) — the app warns when the web and the push warn.**
///
/// Trigger = `max(lowStockRunwayDays, reorderLeadDays + cadenceIntervalDays)`
/// (`supply-runway.ts`, `lowStockTriggerDays`). Defaults: floor 7, lead 10, so a
/// daily tablet warns at 11 days, a weekly injection at 17.
@Suite("M9 — reorder-lead-aware low-stock trigger")
struct MedicationLowStockTriggerM9Tests {
    static func medication(rrule: String, runwayDays: Int, reorderLeadDays: Int? = nil) throws -> Medication {
        let lead = reorderLeadDays.map(String.init) ?? "null"
        let json = """
        {"id":"med-ls","name":"Lisinopril","dose":"5 mg","treatmentClass":"GENERIC","dosesPerUnit":null,\
        "unitsPerDose":1,"active":true,"notificationsEnabled":true,"startsOn":null,"endsOn":null,\
        "oneShot":false,"asNeeded":false,"trackIntake":true,"createdAt":"2026-09-01T08:00:00.000Z",\
        "schedules":[{"id":"s1","medicationId":"med-ls","windowStart":"08:00","windowEnd":"08:00","label":null,\
        "dose":null,"unitsPerDose":null,"resolvedUnitsPerDose":1,"daysOfWeek":null,"timesOfDay":["08:00"],\
        "reminderGraceMinutes":null,"rrule":"\(rrule)","rollingIntervalDays":null,"scheduleType":"SCHEDULED",\
        "cyclicOnWeeks":null,"cyclicOffWeeks":null}],"category":"BLOOD_PRESSURE",\
        "stockDosesRemaining":\(runwayDays),"runwayDays":\(runwayDays),"reorderLeadDays":\(lead)}
        """
        return try JSONDecoder.hlDefault.decode(MedicationWireDTO.self, from: Data(json.utf8)).toDomain()
    }

    static func shown(_ medication: Medication, floor: Int? = 7, accountLead: Int? = nil) -> Int? {
        MedicationInventorySection.runwayWithinThreshold(
            medication.runwayDays,
            threshold: MedicationLowStockTrigger.triggerDays(for: medication, floor: floor, accountLeadDays: accountLead)
        )
    }

    @Test("daily tablet, default lead: 10 days left already warns, like the web")
    func dailyDefaultLead() throws {
        #expect(try Self.shown(Self.medication(rrule: "FREQ=DAILY", runwayDays: 10)) == 10)
        #expect(try Self.shown(Self.medication(rrule: "FREQ=DAILY", runwayDays: 11)) == 11)
        #expect(try Self.shown(Self.medication(rrule: "FREQ=DAILY", runwayDays: 12)) == nil)
        // #201: floor 7, no lead anywhere, so the server default 10 plus
        // one day: 11.
        let daily = try Self.medication(rrule: "FREQ=DAILY", runwayDays: 30)
        #expect(MedicationLowStockTrigger.triggerDays(for: daily, floor: 7, accountLeadDays: nil) == 11)
    }

    @Test("weekly injection: lead plus one interval of 7 days")
    func weekly() throws {
        let med = try Self.medication(rrule: "FREQ=WEEKLY;BYDAY=MO", runwayDays: 14)
        #expect(MedicationLowStockTrigger.cadenceIntervalDays(med.schedule.entries) == 7)
        #expect(Self.shown(med) == 14)
        #expect(MedicationLowStockTrigger.triggerDays(for: med, floor: 7, accountLeadDays: nil) == 17)
    }

    @Test("the medication's own lead beats the account lead, the floor is never narrowed")
    func overrides() throws {
        let own = try Self.medication(rrule: "FREQ=DAILY", runwayDays: 5, reorderLeadDays: 2)
        #expect(MedicationLowStockTrigger.triggerDays(for: own, floor: 7, accountLeadDays: 30) == 7)
        let account = try Self.medication(rrule: "FREQ=DAILY", runwayDays: 5)
        #expect(MedicationLowStockTrigger.triggerDays(for: account, floor: 7, accountLeadDays: 20) == 21)
        // The alert switched off stays off.
        #expect(MedicationLowStockTrigger.triggerDays(for: account, floor: nil, accountLeadDays: 20) == nil)
    }

    @Test("the account lead decodes from the notification prefs")
    func prefsDecode() throws {
        let json = #"{"medication":{"lowStockRunwayDays":7,"reorderLeadDays":14}}"#
        let prefs = try JSONDecoder().decode(AuthNotificationPrefsPayload.self, from: Data(json.utf8))
        #expect(prefs.medication?.reorderLeadDays == 14)
    }
}
