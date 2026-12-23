import Foundation
@testable import HealthLog
import Testing

/// Server 1.51 (#221 point 2): the scan review reads a server row printed
/// in another unit than its marker's against the marker's further units
/// (`markerUnits` on `POST /api/labs/ocr/extract`).
@Suite("#221 scan review: a row in a further unit of its marker")
struct LabScanMarkerUnitsTests {
    private static let mil = BiomarkerUnitFactor(unit: "mil/mm3", factor: 1000)

    private static func proposed(
        unit: String? = "mil/mm3",
        value: Double? = 5,
        valueText: String? = nil,
        markerUnits: [BiomarkerUnitFactor]? = [mil]
    ) -> LabsOCRRow {
        LabsOCRRow(
            analyte: "Erythrozyten",
            value: value,
            valueText: valueText,
            unit: unit,
            biomarkerId: "bm_rbc",
            markerUnit: "10^3/µL",
            markerUnits: markerUnits
        )
    }

    private static func row(_ proposed: LabsOCRRow, biomarkerId: String? = "bm_rbc") -> LabScanRow {
        LabScanRow(server: proposed, biomarkerId: biomarkerId)
    }

    @Test("markerUnits decode from a 1.51 read and are absent from an older one")
    func decoding() throws {
        let new = try JSONDecoder().decode(LabsOCRRow.self, from: Data(#"""
        {"analyte":"Erythrozyten","value":5,"unit":"mil/mm3","biomarkerId":"bm_rbc","markerUnit":"10^3/µL",
         "markerUnits":[{"unit":"mil/mm3","factor":1000}]}
        """#.utf8))
        #expect(new.markerUnits == [Self.mil])
        let fresh = try JSONDecoder().decode(
            LabsOCRRow.self,
            from: Data(#"{"analyte":"Neu","value":5,"unit":"mg/dL","markerUnits":[]}"#.utf8)
        )
        #expect(fresh.markerUnits == [])
        let old = try JSONDecoder().decode(
            LabsOCRRow.self,
            from: Data(#"{"analyte":"Erythrozyten","value":5,"unit":"mil/mm3","markerUnit":"10^3/µL"}"#.utf8)
        )
        #expect(old.markerUnits == nil)
        #expect(Self.row(old).unitReading == nil, "a 1.50 read shows nothing new")
    }

    @Test("A unit the marker takes shows its factor and the value Save stores")
    func converts() {
        #expect(Self.row(Self.proposed()).unitReading == .converts(Self.mil, stored: 5000))
        // Case and spaces aside, as the server compares.
        #expect(Self.row(Self.proposed(unit: "MIL/mm3")).unitReading == .converts(Self.mil, stored: 5000))
        // No number yet: the factor still shows, the stored value waits.
        #expect(Self.row(Self.proposed(value: nil)).unitReading == .converts(Self.mil, stored: nil))
    }

    @Test("A unit the marker has no factor for offers adding it")
    func notTaken() {
        #expect(Self.row(Self.proposed(unit: "G/L")).unitReading == .notTaken("G/L"))
        #expect(Self.row(Self.proposed(unit: "G/L", markerUnits: [])).unitReading == .notTaken("G/L"))
    }

    @Test("Nothing to say: the marker's own unit, no unit, a qualitative or unlinked row")
    func nothingToSay() {
        #expect(Self.row(Self.proposed(unit: "10^3/µL")).unitReading == nil)
        #expect(Self.row(Self.proposed(unit: nil)).unitReading == nil)
        #expect(Self.row(Self.proposed(value: nil, valueText: "positiv")).unitReading == nil)
        #expect(Self.row(Self.proposed(), biomarkerId: nil).unitReading == nil)
    }

    @Test("The stored value reads in the locale with the raised unit")
    func storedText() {
        let text = LabScanRow.storedText(5000, unit: "10^3/µL", locale: Locale(identifier: "de_DE"))
        #expect(text == "5.000 10³/µL")
    }
}
