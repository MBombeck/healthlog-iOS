import Foundation
@testable import HealthLog
import Testing

/// #322: a lab report read from its table cells.
///
/// The fixtures are invented reports in the column orders German laboratories
/// print. Their cells are what Vision's document request returned for such a
/// page, misread letters included. No person's report is in here.
@Suite("LabReportTableParser: table cells to lab readings (#322)")
struct LabReportTableParserTests {
    struct Layout: CustomTestStringConvertible, Sendable {
        let testDescription: String
        let header: [String]?
        /// Builds a row in this layout's column order.
        let row: @Sendable (_ name: String, _ value: String, _ unit: String, _ range: String) -> [String]

        var table: LabReportTable {
            LabReportTable(rows: (header.map { [$0] } ?? []) + LabReportTableParserTests.panel.map { row($0[0], $0[1], $0[2], $0[3]) })
        }
    }

    static let panel: [[String]] = [
        ["Leukozyten", "7,4", "Mio /µl", "4,0 - 10,0"],
        ["Glukose nüchtern", "104 H", "mg/dI", "74 - 99"],
        ["HbA1c (DCCT)", "5,6", "%", "< 5,7"],
        ["GFR (CKD-EPI)", "> 90", "ml/min", "> 60"],
        ["LDL-Cholesterin", "131 +", "mg/dl", "< 116"],
        ["Vitamin D (25-OH)", "24,1 L", "ng/ml", "30,0 - 70,0"],
        ["HBs-Antigen", "negativ", "", "negativ"]
    ]

    static let layouts: [Layout] = [
        Layout(testDescription: "value, unit, range", header: ["Parameter", "Ergebnis", "Einheit", "Referenzbereich"]) { [$0, $1, $2, $3] },
        Layout(
            testDescription: "range before unit, previous result last",
            header: ["Untersuchung", "Wert", "Referenzwerte", "Einheit", "Vorwert"]
        ) { [$0, $1, $3, $2, "11,1"] },
        Layout(
            testDescription: "previous result first",
            header: ["Untersuchung", "Vorwert", "Ergebnis", "Einheit", "Normbereich"]
        ) { [$0, "11,1", $1, $2, $3] },
        Layout(testDescription: "Dutch header", header: ["Bepaling", "Uitslag", "Eenheid", "Referentiewaarde"]) { [$0, $1, $2, $3] },
        Layout(testDescription: "no header", header: nil) { [$0, $1, $2, $3] }
    ]

    @Test("Every column order gives the same readings", arguments: layouts)
    func everyLayout(layout: Layout) throws {
        let readings = LabReportTableParser.parse(table: layout.table)
        #expect(readings.map(\.analyte) == Self.panel.map { $0[0] })
        try #require(readings.count == Self.panel.count)
        #expect(readings.map(\.value) == [7.4, 104, 5.6, nil, 131, 24.1, nil])
        #expect(readings.map(\.unit) == ["Mio/µl", "mg/dl", "%", "ml/min", "mg/dl", "ng/ml", nil])
        #expect(readings[0].referenceLow == 4)
        #expect(readings[0].referenceHigh == 10)
        #expect(readings[2].referenceLow == nil)
        #expect(readings[2].referenceHigh == 5.7)
        #expect(readings[3].valueText == "> 90", "a bound stays text")
        #expect(readings[3].needsReview)
        #expect(readings[6].valueText == "negativ")
    }

    /// The page read cell by cell, one text line per cell, is what the text
    /// recogniser returns for wide columns. The line parser finds nothing there.
    @Test("The table path finds at least as many rows as the line parser", arguments: layouts)
    func comparedWithLines(layout: Layout) {
        let perCell = layout.table.rows.flatMap(\.self)
        let perRow = layout.table.rows.map { $0.joined(separator: " ") }
        let fromTable = LabReportTableParser.parse(table: layout.table).count
        #expect(LabReportParser.parse(lines: perCell).isEmpty)
        #expect(fromTable >= LabReportParser.parse(lines: perRow).count)
        #expect(LabReportTableParser.readings(tables: [layout.table], lines: perCell).count == fromTable)
    }

    @Test("Without a usable table the lines are read as before")
    func fallback() {
        let lines = ["Ferritin 87 µg/l 30 - 400", "Kreatinin 0,94 mg/dl"]
        let expected = LabReportParser.parse(lines: lines)
        #expect(expected.count == 2)
        #expect(LabReportTableParser.readings(tables: [], lines: lines) == expected)
        let address = LabReportTable(rows: [["Patient: Muster, Max", "Probenentnahme 12.03.2026"]])
        #expect(LabReportTableParser.readings(tables: [address], lines: lines) == expected)
        let halfRead = LabReportTable(rows: [["Ferritin", "87", "µg/l"]])
        #expect(LabReportTableParser.readings(tables: [halfRead], lines: lines) == expected, "the fuller reading wins")
    }

    @Test("The heading in force goes with a reading, inside the table and above it")
    func sectionHeadings() {
        let header = ["Parameter", "Ergebnis", "Einheit"]
        let inside = LabReportTable(rows: [
            header, ["Natrium", "140", "mmol/l"], ["Urinstatus", "", ""], ["pH", "6,0", ""], ["Glukose", "negativ", ""],
            ["Klinische Chemie", "", ""], ["Glukose", "95", "mg/dl"]
        ])
        #expect(LabReportTableParser.parse(table: inside).map(\.section) == [nil, "Urinstatus", "Urinstatus", nil])

        // The same name twice, each under its own heading above the table.
        let bare = LabReportTable(rows: [header, ["Glukose", "95", "mg/dl"], ["Glukose", "15", "mg/dl"]])
        let lines = ["Klinische Chemie", "Glukose", "95 mg/dl", "Urinstatus", "Glukose", "15 mg/dl"]
        #expect(LabReportTableParser.readings(tables: [bare], lines: lines).map(\.section) == [nil, "Urinstatus"])

        let read = LabReportParser.parse(lines: ["Material: Urin", "pH 6,0", "Material: Serum", "Glukose 95 mg/dl"])
        #expect(read.map(\.section) == ["Material: Urin", nil])
    }

    @Test("An empty result never takes the previous one")
    func previousIsNotCurrent() {
        let table = LabReportTable(rows: [["Parameter", "Ergebnis", "Einheit", "Vorwert"], ["Ferritin", "", "µg/l", "55"]])
        #expect(LabReportTableParser.parse(table: table).isEmpty)
    }

    @Test("A result cell holds one result", arguments: [
        ("7,4", LabReportTableParser.Reading.Result.number(7.4)),
        ("* 7,4", .number(7.4)), ("7,4*", .number(7.4)), ("7,4 ↑", .number(7.4)), ("7,4H", .number(7.4)), ("H 7,4", .number(7.4)),
        ("7,4 mg/dl", .number(7.4)), ("1.234,5", .number(1234.5)), ("<0,6", .bound("<0,6")), (
            "nicht nachweisbar",
            .word("nicht nachweisbar")
        )
    ])
    func reading(cell: String, result: LabReportTableParser.Reading.Result) {
        #expect(LabReportTableParser.Reading(cell: cell)?.result == result)
    }

    @Test("A range, a date, a remark or a misread number is no result", arguments: [
        "3,9 - 5,5", "3,9-5,5", "12.03.2026", "siehe Kommentar", "40ął", "", "-"
    ])
    func noReading(cell: String) {
        #expect(LabReportTableParser.Reading(cell: cell) == nil)
    }

    @Test("A unit cell is read whole", arguments: [
        ("Mio /µl", "Mio/µl"), ("10^9/l", "10^9/l"), ("ml/min/1,73m²", "ml/min/1,73m²"), ("[mg/dl]", "mg/dl"),
        ("mg/dI", "mg/dl"), ("mU/I", "mU/l"), ("%", "%")
    ])
    func unit(cell: String, unit: String) {
        #expect(LabReportTableParser.unit(from: cell) == unit)
    }

    @Test("What is no unit stays out", arguments: ["", "-", "7,4", "bis", "negativ", "siehe Kommentar"])
    func noUnit(cell: String) {
        #expect(LabReportTableParser.unit(from: cell) == nil)
    }

    @Test("A one-sided range in words")
    func rangeInWords() {
        let range = LabReportTableParser.range(from: "bis 5,0")
        #expect(range?.low == nil)
        #expect(range?.high == 5)
    }
}
