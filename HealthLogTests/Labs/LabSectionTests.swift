import Foundation
@testable import HealthLog
import Testing

/// The headings of a scanned report (#362): a heading may move the values
/// under it to another sample, so it has to name that sample alone, and the
/// part has to end where the report goes on with blood.
@Suite("Lab scan: which sample a heading stands for")
struct LabSectionTests {
    private static let blood = ["Glukose 95 mg/dl", "Kreatinin 0,9 mg/dl", "TSH 1,8 mU/l"]

    private static func read(_ lines: [String]) -> [(specimen: LabSpecimen?, reading: LabScanCandidate)] {
        LabReportParser.parse(lines: lines).map {
            (LabSpecimen.of(name: $0.analyte, line: $0.rawLine, section: $0.section), $0)
        }
    }

    @Test("a line that lists the tubes of the whole report opens no urine part", arguments: [
        "Material: Serum, Urin", "Untersuchungsmaterial: Serum, Urin", "Material: Blut, Urin", "Blut- und Urinwerte",
        "Specimen: Serum, Urine", "Serum, EDTA-Blut, Urin", "Material: Serum, EDTA-Blut, Urin", "Blood and urine tests",
        "糖尿病"
    ])
    func mixedHeading(line: String) {
        let rows = Self.read([line] + Self.blood)
        #expect(rows.count == 3)
        #expect(rows.allSatisfy { $0.specimen == nil && !$0.reading.needsReview })
    }

    @Test("a line that names urine alone opens one", arguments: [
        "Material: Urin", "Material: Urin, Entnahme morgens", "Untersuchungen im Urin", "Urinstatus", "Urinchemie", "尿液分析"
    ])
    func urineHeading(line: String) {
        #expect(Self.read([line] + Self.blood).allSatisfy { $0.specimen == .urine })
    }

    @Test("a part measured in blood ends the urine part", arguments: [
        "Diabetes", "Entzündung", "Eisenstoffwechsel", "Herz", "Leber", "Untersuchungen im Serum", "Material: Serum",
        "Klinische Chemie", "Kleines Blutbild"
    ])
    func bloodPartEndsUrine(heading: String) {
        let rows = Self.read(["Urinstatus", "Glukose 15 mg/dl", heading, "HbA1c 5,6 %"])
        #expect(rows.map(\.specimen) == [.urine, nil])
        #expect(rows.last?.reading.needsReview == false)
    }

    @Test("an unknown heading ends it too, and the values under it ask for a look", arguments: [
        "Allergiediagnostik", "Material: Serum, Urin"
    ])
    func unknownHeadingIsUnsure(heading: String) {
        let rows = Self.read(["Urinstatus", "Glukose 15 mg/dl", heading, "HbA1c 5,6 %", "Klinische Chemie", "TSH 1,8 mU/l"])
        #expect(rows.map(\.specimen) == [.urine, nil, nil])
        #expect(rows.map(\.reading.needsReview) == [false, true, false])
    }

    @Test("what a scan reads on a line of its own is no heading", arguments: [
        "Sediment", "Nitrit", "Ery/µl", "mg/dl", "negativ", "Seite 2 von 3", "Ergebnis Einheit", "Blut", "Blut (Hb)",
        "Dr. Herzog", "Kreatinin im Urin", "Blut im Urin"
    ])
    func noHeading(line: String) {
        #expect(LabSection(heading: "Urinstatus").after(line) == LabSection(heading: "Urinstatus"))
        #expect(LabSection.blood.after(line) == .blood)
    }

    @Test("a reading that names blood is not drawn into the urine part; blood on the strip is")
    func bloodNamedUnderUrine() {
        let rows = Self.read([
            "Urinstatus", "Blutzucker 95 mg/dl", "Kalium Serum 4,1 mmol/l", "Kalium Vollblut 4,1 mmol/l", "Blut negativ"
        ])
        #expect(rows.map(\.specimen) == [nil, nil, nil, .urine])
    }

    @Test("the same inside a table and for the headings above one")
    func tables() {
        let table = LabReportTable(rows: [
            ["Parameter", "Ergebnis", "Einheit"], ["Untersuchungsmaterial", "Serum, Urin", ""], ["Glukose", "95", "mg/dl"],
            ["Urinstatus", "", ""], ["Glukose", "15", "mg/dl"], ["Allergie", "", ""], ["CRP", "1", "mg/l"]
        ])
        let read = LabReportTableParser.parse(table: table)
        #expect(read.map(\.section) == [nil, "Urinstatus", nil])
        #expect(read.map(\.needsReview) == [false, false, true])

        let lines = ["Urinstatus", "Nitrit", "negativ", "Allergie", "CRP", "1"]
        #expect(LabReportParser.sections(of: ["Nitrit", "CRP"], in: lines) == [LabSection(heading: "Urinstatus"), .unsure])
    }

    @Test("a panel that names blood as well stands for no other sample")
    func panels() {
        #expect(LabSpecimen.ofPanel("Urinstatus") == .urine)
        #expect(LabSpecimen.ofPanel("Blut- und Urinwerte") == nil)
    }
}
