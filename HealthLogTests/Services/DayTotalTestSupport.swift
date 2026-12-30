import Foundation
@testable import HealthLog

extension DayTotalLedger {
    /// The ledger of one phone: a folder of its own and a marker.
    static func onDevice(
        _ marker: String? = "phone-a",
        directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("day-totals-\(UUID().uuidString)")
    ) -> DayTotalLedger {
        DayTotalLedger(directory: directory, deviceMark: { marker })
    }
}

extension NutrientDayTotals {
    /// Remembers `entries` as if the server had stored every one of them.
    func rememberStored(_ entries: [NutrientIntakeEntryDTO], now: Date) {
        remember(entries, answer: .init(
            processed: entries.count, inserted: 0, updated: entries.count, skipped: [],
            entries: entries.indices.map { .init(index: $0, status: .updated) }
        ), now: now)
    }
}
