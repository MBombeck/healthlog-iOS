import Foundation

/// M4 — the two row lists of "All measurements": the base page and, under a
/// source chip, the server-filtered page the list shows instead. An edit or
/// a delete must reach both, or the chip keeps the old row.
struct MeasurementListRows: Equatable {
    var measurements: [Measurement]
    var sourceFiltered: [Measurement]?

    /// Replaces the row with `edit`'s id in both lists.
    mutating func apply(edit: Measurement) {
        measurements = Self.replacing(edit, in: measurements)
        sourceFiltered = sourceFiltered.map { Self.replacing(edit, in: $0) }
    }

    /// Takes the rows with these ids out of both lists.
    mutating func remove(ids: Set<String>) {
        measurements.removeAll { ids.contains($0.id) }
        sourceFiltered = sourceFiltered.map { rows in rows.filter { !ids.contains($0.id) } }
    }

    private static func replacing(_ edit: Measurement, in rows: [Measurement]) -> [Measurement] {
        rows.map { $0.id == edit.id ? edit : $0 }
    }
}
