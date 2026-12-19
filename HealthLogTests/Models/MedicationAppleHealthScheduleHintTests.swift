import Foundation
@testable import HealthLog
import Testing

/// **HealthLog #1865.** HealthKit gives a third-party app the medication, its
/// doses and whether it is taken as needed, never the schedule. A mirrored
/// medication that is not as needed and has no plan in HealthLog gets a quiet
/// note on its card and its page, and the page offers the editor at the plan.
@Suite("Medication — Apple Health schedule hint (#1865)")
struct MedicationAppleHealthScheduleHintTests {
    private func med(
        externalSource: String? = "APPLE_HEALTH",
        times: [TimeOfDay] = [],
        oneShot: Bool = false,
        asNeeded: Bool = false,
        trackIntake: Bool? = nil
    ) -> Medication {
        Medication(
            id: "m1",
            name: "Vitamin D",
            dose: "1000 IE",
            schedule: MedicationSchedule(times: times),
            oneShot: oneShot,
            asNeeded: asNeeded,
            trackIntake: trackIntake,
            externalSource: externalSource,
            externalId: "concept-1"
        )
    }

    @Test("A mirrored medication, not as needed, without a plan needs one")
    func mirroredWithoutPlanNeedsSchedule() {
        #expect(med().needsScheduleFromAppleHealth)
    }

    @Test("The decoded wire shape of the reporter's account needs one too")
    func wireWithEmptySchedulesNeedsSchedule() {
        let domain = MedicationWireDTO(
            id: "m2",
            name: "Magnesium",
            dose: "300 mg",
            asNeeded: false,
            externalSource: "APPLE_HEALTH",
            externalId: "concept-2"
        ).toDomain()
        #expect(domain.schedule.entries.isEmpty)
        #expect(domain.needsScheduleFromAppleHealth)
    }

    @Test("No note where it would be wrong")
    func noNoteWhereItWouldBeWrong() {
        #expect(!med(asNeeded: true).needsScheduleFromAppleHealth)
        #expect(!med(times: [TimeOfDay(hour: 8, minute: 0)]).needsScheduleFromAppleHealth)
        #expect(!med(externalSource: nil).needsScheduleFromAppleHealth)
        #expect(!med(trackIntake: false).needsScheduleFromAppleHealth)
        #expect(!med(oneShot: true).needsScheduleFromAppleHealth)
    }

    @Test("The page's way opens the editor at the plan")
    func setUpOpensEditorAtSchedule() {
        let request = MedicationEditRequest.setUpSchedule(med())
        #expect(request.landing == .schedule)
        #expect(request.landing.scrollAnchor == EditMedicationSheet.Landing.scheduleAnchor)
        #expect(EditMedicationSheet.Landing.top.scrollAnchor == nil)
        #expect(EditMedicationSheet.Landing.dose.scrollAnchor == EditMedicationSheet.Landing.packagingAnchor)
    }

    @Test("Both texts stand in every catalog language")
    func stringsInEveryLanguage() throws {
        let catalogURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Models
            .deletingLastPathComponent() // HealthLogTests
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("HealthLog/Resources/Localizable.xcstrings")
        let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: catalogURL)) as? [String: Any])
        let strings = try #require(root["strings"] as? [String: Any])
        func value(_ key: String, _ language: String) -> (value: String?, state: String?) {
            let localizations = (strings[key] as? [String: Any])?["localizations"] as? [String: Any]
            let unit = (localizations?[language] as? [String: Any])?["stringUnit"] as? [String: Any]
            return (unit?["value"] as? String, unit?["state"] as? String)
        }
        for key in ["medications.appleHealth.scheduleHint", "medications.appleHealth.scheduleHint.setUp"] {
            for language in ["de", "en", "es", "nl", "ko"] {
                let unit = value(key, language)
                #expect(unit.value?.isEmpty == false, "\(key) has no \(language) value")
                #expect(unit.state == "translated", "\(key) \(language) is not translated")
            }
        }
        #expect(value("medications.appleHealth.scheduleHint", "en").value
            == "Apple Health doesn't share the schedule. Set it up once in HealthLog to track adherence.")
    }
}
