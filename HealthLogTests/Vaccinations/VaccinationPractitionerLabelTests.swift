@testable import HealthLog
import Testing

/// How a practitioner reads in the vaccination form's picker and on the dose
/// page (HealthLog#2057): the doctor's name, the practice as a quieter second
/// line, only the practice when no name is kept. Two doctors of one practice
/// used to show the same practice twice in the picker.
@Suite("Vaccination practitioner label")
@MainActor
struct VaccinationPractitionerLabelTests {
    private static let practice = "Hausarztpraxis Lindenstraße"

    @Test("two doctors of one practice read apart, the practice under each name")
    func twoDoctorsOfOnePractice() throws {
        let first = try #require(VaccinationsPresentation.practitionerLines(name: "Dr. Brandt", practice: Self.practice))
        let second = try #require(VaccinationsPresentation.practitionerLines(name: "Dr. Yilmaz", practice: Self.practice))
        #expect(first.title == "Dr. Brandt")
        #expect(second.title == "Dr. Yilmaz")
        #expect(first.title != second.title)
        #expect(first.detail == Self.practice)
        #expect(second.detail == Self.practice)
    }

    @Test("without a name the practice stands alone")
    func practiceWithoutName() throws {
        for name in [nil, "", "  "] {
            let lines = try #require(VaccinationsPresentation.practitionerLines(name: name, practice: Self.practice))
            #expect(lines.title == Self.practice)
            #expect(lines.detail == nil)
        }
    }

    @Test("a name without a practice, or the same words twice, takes one line")
    func oneLine() throws {
        let alone = try #require(VaccinationsPresentation.practitionerLines(name: "Dr. Brandt", practice: nil))
        #expect(alone.title == "Dr. Brandt")
        #expect(alone.detail == nil)
        let twice = try #require(VaccinationsPresentation.practitionerLines(name: "Praxis Nord", practice: " Praxis Nord "))
        #expect(twice.detail == nil)
    }

    @Test("an entry with neither name nor practice has no label")
    func empty() {
        #expect(VaccinationsPresentation.practitionerLines(name: nil, practice: " ") == nil)
    }

    @Test("the dose's practitioner names the doctor first, like the address book")
    func displayNameLeadsWithTheName() {
        let both = Vaccination.Practitioner(id: "p1", name: "Dr. Brandt", practice: Self.practice)
        let practiceOnly = Vaccination.Practitioner(id: "p2", name: nil, practice: Self.practice)
        #expect(both.displayName == "Dr. Brandt")
        #expect(practiceOnly.displayName == Self.practice)
        #expect(both.displayName == SeriesPractitioner(id: "p1", name: "Dr. Brandt", specialty: nil, practice: Self.practice).displayName)
    }
}
