@testable import HealthLog
import Testing

/// The medication's class next to its name (detail badge, doctor report).
/// Build 328 showed the server's raw `treatmentClass` as a "GENERIC" badge.
@Suite("Medication treatment class: visible name")
struct MedicationTreatmentClassVisibleNameTests {
    @Test("The default class shows nothing", arguments: ["GENERIC", "generic", "Generic"])
    func genericShowsNothing(raw: String) {
        #expect(MedicationTreatmentClassOption.visibleName(forWireValue: raw) == nil)
    }

    @Test("GLP-1 reads by its name, never by the wire value", arguments: ["GLP1", "glp1"])
    func glp1ReadsByName(raw: String) {
        #expect(MedicationTreatmentClassOption.visibleName(forWireValue: raw) == "GLP-1")
    }

    @Test("A missing or unknown class shows nothing, never the raw value", arguments: [
        nil, "", "SGLT2", "BETA_BLOCKER", "GLP-1", " GENERIC ",
    ] as [String?])
    func unknownShowsNothing(raw: String?) {
        #expect(MedicationTreatmentClassOption.visibleName(forWireValue: raw) == nil)
    }

    @Test("No visible name ever equals a wire value")
    func neverTheWireValue() {
        for option in MedicationTreatmentClassOption.allCases {
            let name = MedicationTreatmentClassOption.visibleName(forWireValue: option.wireValue)
            #expect(name != option.wireValue)
        }
    }
}
