import Foundation
@testable import HealthLog
import Testing

/// #283: the server's weight comparison under the current GLP-1 dose.
@Suite("Weight under the current GLP-1 dose")
struct Glp1PlateauTests {
    private static let json = #"""
    {"plateau":{"drug":"Trulicity","doseValue":7.5,"doseUnit":"mg","doseSince":"2026-11-12","daysOnDose":41,
    "weightDeltaKg":-0.2,"readingsCount":8},"windowDays":21}
    """#

    private static func medication(_ id: String, _ name: String, treatmentClass: String = "GLP1", active: Bool = true) -> Medication {
        Medication(
            id: id, name: name, dose: "7.5 mg", treatmentClass: treatmentClass,
            schedule: MedicationSchedule(times: [TimeOfDay(hour: 8, minute: 0)]), active: active
        )
    }

    @Test("decodes the comparison, and null for none")
    func decodes() throws {
        let answer = try JSONDecoder().decode(Glp1Plateau.Answer.self, from: Data(Self.json.utf8))
        #expect(answer.windowDays == 21)
        #expect(answer.plateau?.weightDeltaKg == -0.2)
        #expect(answer.plateau?.doseSince == "2026-11-12")
        let none = try JSONDecoder().decode(Glp1Plateau.Answer.self, from: Data(#"{"plateau":null,"windowDays":21}"#.utf8))
        #expect(none.plateau == nil)
    }

    @Test("shown only on the page it is about, and on none when two could be meant")
    func belongs() throws {
        let plateau = try #require(JSONDecoder().decode(Glp1Plateau.Answer.self, from: Data(Self.json.utf8)).plateau)
        let mine = Self.medication("1", " Trulicity KwikPen")
        let other = Self.medication("2", "Ozempic")
        #expect(plateau.belongs(to: mine, among: [mine, other]))
        #expect(!plateau.belongs(to: other, among: [mine, other]))
        #expect(!plateau.belongs(to: mine, among: [mine, Self.medication("3", "Trulicity_alt")]))
        #expect(plateau.belongs(to: mine, among: [mine, Self.medication("3", "Trulicity alt", active: false)]))
        #expect(!plateau.belongs(to: Self.medication("4", "Trulicity", treatmentClass: "GENERIC"), among: []))
    }
}
