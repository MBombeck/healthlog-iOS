@testable import HealthLog
import Testing

/// The chronological labs list shares the history of the list by type: which
/// marker a reading selects, and which reading is marked beside a history.
@Suite("Lab reading markers")
struct LabReadingMarkersTests {
    private static func row(_ id: String, _ analyte: String, biomarkerId: String? = nil) -> LabResultDTO {
        LabResultDTO(
            id: id, biomarkerId: biomarkerId, panel: nil, analyte: analyte, value: 1, unit: "x",
            referenceLow: nil, referenceHigh: nil, takenAt: "2026-12-01T08:00:00Z", source: "MANUAL",
            hasNote: false, rangeStatus: .inRange, createdAt: "", updatedAt: ""
        )
    }

    private static func entry(_ id: String, _ analyte: String, biomarkerId: String? = nil) -> LabsStore.MarkerIndexEntry {
        LabsStore.MarkerIndexEntry(
            id: id, analyte: analyte, name: analyte, biomarkerId: biomarkerId,
            latest: row("latest-\(id)", analyte, biomarkerId: biomarkerId), count: 1
        )
    }

    private let markers = LabReadingMarkers(entries: [
        Self.entry("bm:1", "INR", biomarkerId: "1"),
        Self.entry("analyte:inr", "inr"),
        Self.entry("bm:2", "Ferritin", biomarkerId: "2")
    ])

    @Test("a linked reading selects its catalog marker, whatever its spelling")
    func linked() {
        #expect(markers.entryID(for: Self.row("a", "Quick INR", biomarkerId: "1")) == "bm:1")
    }

    @Test("an unlinked reading selects the unlinked marker of its analyte before a linked one")
    func unlinked() {
        #expect(markers.entryID(for: Self.row("a", "INR")) == "analyte:inr")
        #expect(markers.entryID(for: Self.row("b", "FERRITIN")) == "bm:2")
    }

    @Test("a reading without an analyte or of an unlisted marker selects nothing, so it opens its own page")
    func noMarker() {
        #expect(markers.entryID(for: Self.row("a", "")) == nil)
        #expect(markers.entryID(for: Self.row("b", "Sodium", biomarkerId: "9")) == nil)
    }

    @Test("the tapped reading is marked while the history is its marker's, else the newest of the marker")
    func highlighted() {
        let rows = [
            Self.row("f2", "Ferritin", biomarkerId: "2"),
            Self.row("i2", "INR", biomarkerId: "1"),
            Self.row("f1", "Ferritin", biomarkerId: "2")
        ]
        #expect(markers.highlightedReading(tapped: "f1", markerID: "bm:2", rows: rows) == "f1")
        // Another marker was chosen in the list by type since.
        #expect(markers.highlightedReading(tapped: "f1", markerID: "bm:1", rows: rows) == "i2")
        // Nothing tapped yet, or the tapped reading was deleted.
        #expect(markers.highlightedReading(tapped: nil, markerID: "bm:2", rows: rows) == "f2")
        #expect(markers.highlightedReading(tapped: "gone", markerID: "bm:2", rows: rows) == "f2")
        // No history beside the list: no mark.
        #expect(markers.highlightedReading(tapped: "f1", markerID: nil, rows: rows) == nil)
    }
}
