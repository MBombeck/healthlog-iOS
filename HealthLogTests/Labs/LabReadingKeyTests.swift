import Foundation
@testable import HealthLog
import Testing

/// One rule for "this lab value is kept already", asked by the scan review and
/// the document review (#291).
@Suite("Lab values: the same reading")
struct LabReadingKeyTests {
    private func key(_ name: String, marker: String? = nil, day: String = "2026-10-21") -> LabReadingKey {
        LabReadingKey(markerId: marker, name: name, day: day)
    }

    private func stored(_ takenAt: String) -> LabResultDTO {
        LabResultDTO(
            id: "l1", biomarkerId: "bm", panel: nil, analyte: "CRP", value: 3, unit: "mg/L",
            referenceLow: nil, referenceHigh: nil, takenAt: takenAt, source: "OCR", hasNote: false,
            rangeStatus: .unknown, createdAt: takenAt, updatedAt: takenAt
        )
    }

    @Test("Markers decide where both sides have one, the name where one has none")
    func markerBeforeName() {
        #expect(key("CRP hs", marker: "bm-crp").isSameReading(as: key("CRP", marker: "bm-crp")))
        #expect(!key("Glucose", marker: "bm-blood").isSameReading(as: key("Glucose", marker: "bm-urine")))
        #expect(key("Hämoglobin").isSameReading(as: key("hamoglobin", marker: "bm-hb")))
        #expect(!key("Hb").isSameReading(as: key("Hb", day: "2026-10-22")))
        #expect(!key("").isSameReading(as: key("")))
    }

    @Test("A stored day keeps its date in every zone, an instant is read in the person's", arguments: [
        ("2026-10-21T12:00:00.000Z", "Pacific/Auckland", "2026-10-21"),
        ("2026-10-21T00:00:00Z", "America/Los_Angeles", "2026-10-21"),
        ("2026-10-20T22:30:00Z", "Europe/Berlin", "2026-10-21"),
        ("2026-10-21", "America/Los_Angeles", "2026-10-21")
    ])
    func storedDay(takenAt: String, zone: String, day: String) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        #expect(LabReadingKey(stored(takenAt), calendar: calendar)?.day == day)
    }
}
