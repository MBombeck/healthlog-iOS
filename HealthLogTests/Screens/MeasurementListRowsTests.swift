import Foundation
@testable import HealthLog
import Testing

/// M4 — under a source chip the list shows the server-filtered page; an
/// edit or a single delete must reach it as well as the base page.
@Suite("Measurement list rows")
struct MeasurementListRowsTests {
    private func row(_ id: String, value: Double, note: String? = nil) -> HealthLog.Measurement {
        HealthLog.Measurement(
            id: id,
            kind: .weight,
            recordedAt: Date(timeIntervalSince1970: 1_800_000_000),
            value: .scalar(value),
            note: note,
            source: .manual
        )
    }

    @Test("An edit replaces the row in the base page and in the chip's page")
    func editReachesBothLists() {
        var rows = MeasurementListRows(
            measurements: [row("a", value: 80), row("b", value: 81)],
            sourceFiltered: [row("a", value: 80)]
        )
        rows.apply(edit: row("a", value: 79, note: "after"))
        #expect(rows.measurements.first { $0.id == "a" }?.note == "after")
        #expect(rows.sourceFiltered?.first?.note == "after")
        #expect(rows.sourceFiltered?.first?.value == .scalar(79))
    }

    @Test("A delete takes the row out of both lists, without a chip only out of the base page")
    func deleteReachesBothLists() {
        var rows = MeasurementListRows(
            measurements: [row("a", value: 80), row("b", value: 81)],
            sourceFiltered: [row("a", value: 80)]
        )
        rows.remove(ids: ["a"])
        #expect(rows.measurements.map(\.id) == ["b"])
        #expect(rows.sourceFiltered?.isEmpty == true)

        var plain = MeasurementListRows(measurements: [row("a", value: 80)], sourceFiltered: nil)
        plain.remove(ids: ["a"])
        #expect(plain.measurements.isEmpty)
        #expect(plain.sourceFiltered == nil)
    }
}
