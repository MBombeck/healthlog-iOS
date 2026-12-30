import Foundation
@testable import HealthLog
import Testing

/// #362: a stored dose is worded for reading and never changed for writing.
@Suite("Dose units are worded for reading, kept for writing")
struct MedicationDoseTextTests {
    private static let german = Locale(identifier: "de_DE")

    @Test("one amount and one known unit is worded; the raw word is gone")
    func knownUnits() {
        for unit in MedicationDoseUnit.allCases {
            let one = MedicationDoseText.shown("1 \(unit.rawValue)", locale: Self.german)
            let two = MedicationDoseText.shown("2 \(unit.rawValue)", locale: Self.german)
            #expect(one == "1\u{00A0}\(unit.label(isOne: true))")
            #expect(two == "2\u{00A0}\(unit.label(isOne: false))")
        }
    }

    @Test("the amount keeps its digits and takes the reader's separator; half of one reads as one")
    func amounts() {
        let tablet = MedicationDoseUnit.tablets.label(isOne: true)
        #expect(MedicationDoseText.shown("0.5 tablets", locale: Self.german) == "0,5\u{00A0}\(tablet)")
        #expect(MedicationDoseText.shown("0,5 tablets", locale: Locale(identifier: "en_US")) == "0.5\u{00A0}\(tablet)")
        #expect(MedicationDoseText
            .shown("1.5 tablets", locale: Self.german) == "1,5\u{00A0}\(MedicationDoseUnit.tablets.label(isOne: false))")
    }

    @Test(
        "everything else stays exactly as stored",
        arguments: ["500 mg", "1000 IE", "", "2", "tablets", "2 tablets morning", "one tablets", "2 vials", "2-3 drops", " 5 mg "]
    )
    func untouched(stored: String) {
        #expect(MedicationDoseText.shown(stored) == stored)
    }

    private static let stored = "2 tablets"
    private static let worded = MedicationDoseText.shown(stored)
    private static let medication = Medication(
        id: "m", name: "Test", dose: stored,
        schedule: MedicationSchedule(times: [TimeOfDay(hour: 8, minute: 0)])
    )

    @Test("the reminders on this device say the dose in the reader's language")
    @MainActor
    func reminders() {
        #expect(Self.worded != Self.stored)
        #expect(MedicationsSchedulerModule.localizedInstructions(for: Self.medication) == String.LocalizationValue(Self.worded))
        guard !LockScreenPrivacy.hideMedicationName() else { return }
        let slot = MedicationReminderReopen.Slot(medicationId: "m", scheduledAt: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(MedicationReminderReopen.content(for: Self.medication, slot: slot).body == Self.worded)
    }

    @Test("the doctor's report carries the dose as stored, for its FHIR file")
    func doctorReport() throws {
        let block = try #require(DoctorReportSpecBuilder.makeMedicationsBlock(medications: [Self.medication]))
        let row = try #require((block.active + block.archived).first)
        #expect(row.dose == Self.stored)
    }

    @Test("a dose on the timeline and at a chart mark is worded too")
    func timelineAndChart() {
        let item = TimelineItem(id: "i", kind: .doseChange, start: "2026-12-01", label: "Test", sub: Self.stored)
        #expect(TimelineWording(read: nil, units: UnitPreferences()).words(item) == "Test \(Self.worded)")
        let mark = ChartContextMedicationMark(
            id: "c", medicationId: "m", kind: .doseChange, date: "2026-12-01", name: "Test", dose: Self.stored, href: "/medications/m"
        )
        #expect(ChartContextWording.text(.medication(mark)) == String(localized: "chartContext.doseChange \("Test") \(Self.worded)"))
    }

    @Test("editing a medication with a unit this build does not know sends the dose unchanged")
    func unknownUnitSurvivesAnEdit() {
        for stored in ["2 vials", "1 sachets", "3 pumps"] {
            let medication = Medication(
                id: "m", name: "Test", dose: stored,
                schedule: MedicationSchedule(times: [TimeOfDay(hour: 8, minute: 0)])
            )
            var draft = MedicationEditDraft(prefill: EditMedicationFormState(from: medication))
            draft.name = "Other name"
            #expect(draft.patch(for: medication).dose == stored)
        }
    }
}
