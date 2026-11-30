import Foundation
@testable import HealthLog
import Testing

/// Bughunt 5, forms (M6, M7, M13, N12).
@MainActor
@Suite("Form fixes")
struct FormFixTests {
    private func lab(_ id: String, _ value: Double) -> LabResultDTO {
        LabResultDTO(
            id: id, biomarkerId: nil, panel: nil, analyte: "INR", value: value, unit: "",
            referenceLow: nil, referenceHigh: nil, takenAt: "2026-10-21T08:00:00Z", source: "MANUAL",
            hasNote: false, rangeStatus: .inRange, createdAt: "", updatedAt: ""
        )
    }

    @Test("M6: after an edit the sheet starts from the store's row, not the page's first summary")
    func labEditFollowsStore() {
        let opened = lab("r1", 1.2)
        let saved = lab("r1", 2.4)
        let base = LabResultDetailScreen.editBase(summary: opened, labs: [lab("r0", 9), saved], id: "r1")
        #expect(base.value == 2.4)
        // A row the store does not hold (yet): the summary.
        #expect(LabResultDetailScreen.editBase(summary: opened, labs: [], id: "r1").value == 1.2)
    }

    @Test("M7: an emptied mood note goes out as null, survives the outbox and old payloads keep theirs")
    func moodNoteClear() throws {
        #expect(EditMoodSheet.clearsNote(edited: "", stored: "tired"))
        #expect(!EditMoodSheet.clearsNote(edited: "", stored: nil))
        #expect(!EditMoodSheet.clearsNote(edited: "new", stored: "tired"))

        let patch = MoodEntryPatch(score: 3, note: nil, clearsNote: true)
        let data = try JSONEncoder.hlDefault.encode(patch)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(json.contains("\"note\":null"))
        let replayed = try JSONDecoder.hlDefault.decode(MoodEntryPatch.self, from: data)
        #expect(replayed.clearsNote)

        let untouched = try JSONEncoder.hlDefault.encode(MoodEntryPatch(score: 3))
        #expect(!(String(data: untouched, encoding: .utf8) ?? "").contains("note"))
        let legacy = try JSONDecoder.hlDefault.decode(MoodEntryPatch.self, from: Data(#"{"note":"kept"}"#.utf8))
        #expect(legacy.note == "kept")
        #expect(!legacy.clearsNote)
    }

    @Test("N3: the baseline after a save is the server's profile; the typed fields are a separate state")
    func profileBaselineFromServer() {
        let saved = UserProfile(
            username: "anna", displayName: "Anna", dateOfBirth: nil,
            gender: nil, heightCm: 170, locale: nil, timezone: nil
        )
        let baseline = EditProfileScreen.formState(from: saved)
        #expect(baseline.displayName == "Anna")
        #expect(baseline.heightCm == "170")
        // What was typed during the request ("Anna B") differs from the new
        // baseline, so it is still a change the next commit sends.
        var typed = baseline
        typed.displayName = "Anna B"
        #expect(typed != baseline)
    }

    @Test("N4: untouched number fields read back as the stored value, not a rounded one")
    func untouchedNumbersKeepPrecision() {
        let locale = Locale(identifier: "de_DE")
        for stored in [0.0005, 159.6147, 1234.5, 7.5] {
            let prefilled = EditLabResultSheet.editableValueText(stored, locale: locale)
            #expect(LocaleDecimalParser.parse(prefilled, locale: locale) == stored)
        }
        // The marker editor and the custom metric editor seed through it.
        #expect(CustomMetricEditorSheet.initialText(0.0005) == EditLabResultSheet.editableValueText(0.0005))
        // A custom entry shown as "8" for a stored 7,5 saves 7,5 when untouched.
        #expect(CustomMetricEntrySheet.valueToSave(typed: "8", prefilled: "8", stored: 7.5, parsed: 8) == 7.5)
        #expect(CustomMetricEntrySheet.valueToSave(typed: "9", prefilled: "8", stored: 7.5, parsed: 9) == 9)
        #expect(CustomMetricEntrySheet.valueToSave(typed: "4", prefilled: "", stored: nil, parsed: 4) == 4)
        // The target band row is dirty only against its seeded text.
        let seeded = InsightsTargetBandEditorSheet.Draft(min: "149,9", max: "159,61")
        #expect(!InsightsTargetBandEditorSheet.rowIsDirty(draft: seeded, seeded: seeded))
        #expect(InsightsTargetBandEditorSheet.rowIsDirty(
            draft: InsightsTargetBandEditorSheet.Draft(min: "150", max: "159,61"), seeded: seeded
        ))
    }

    @Test("M13: a measure field is named by its title and unit, not by the example value")
    func numericFieldName() {
        #expect(HLNumericField.accessibilityName(title: "Systolisch", unit: "mmHg") == "Systolisch, mmHg")
        #expect(HLNumericField.accessibilityName(title: "Gewicht", unit: nil) == "Gewicht")
        #expect(!HLNumericField.accessibilityName(title: "Systolisch", unit: "mmHg").contains("120"))
    }

    @Test("N12: a transposed blood pressure does not save, and the example follows kPa")
    func bloodPressureOrderAndPlaceholder() {
        #expect(!MeasureEntryValidation.bloodPressureOrderIsValid(systolic: "80", diastolic: "120"))
        #expect(!MeasureEntryValidation.bloodPressureOrderIsValid(systolic: "90", diastolic: "90"))
        #expect(MeasureEntryValidation.bloodPressureOrderIsValid(systolic: "120", diastolic: "80"))
        // Half typed: no verdict yet.
        #expect(MeasureEntryValidation.bloodPressureOrderIsValid(systolic: "80", diastolic: ""))
        #expect(MeasureEntryValidation.bloodPressureOrderError(systolic: "80", diastolic: "120") != nil)

        let kPa = MeasureEntryValidation.bloodPressurePlaceholders(units: UnitPreferences(bloodPressure: .kPa))
        #expect(kPa.systolic != "120")
        #expect(kPa.systolic == HLValueFormat.number(16, fractionDigits: 0 ... 1, grouping: .never))
        let mmHg = MeasureEntryValidation.bloodPressurePlaceholders(units: UnitPreferences())
        #expect(mmHg.systolic == "120")
        #expect(mmHg.diastolic == "80")
    }
}
