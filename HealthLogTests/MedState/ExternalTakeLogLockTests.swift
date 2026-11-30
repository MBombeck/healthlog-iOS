import Foundation
@testable import HealthLog
import Testing

/// N6 (BUGHUNT-1-SYNC) — the app and the widget extension write the external
/// take log from two processes. Two takes recorded at the same moment must
/// both stay offered: a read-change-write without a lock let the later write
/// replace the earlier entry.
@Suite("External take log under concurrent writers (N6)")
struct ExternalTakeLogLockTests {
    @Test("eight takes recorded at once are all kept, every round")
    func concurrentRecordsKeepEveryEntry() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hl-take-log-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Date()
        for round in 0 ..< 20 {
            let url = dir.appendingPathComponent("takes-\(round).json")
            // Two handles on one file, as the app and the extension hold.
            let logs = [ExternalTakeLog(url: url), ExternalTakeLog(url: url)]
            DispatchQueue.concurrentPerform(iterations: ExternalTakeLog.capacity) { index in
                logs[index % 2].record(
                    medicationId: "med-\(index)",
                    scheduledFor: now.addingTimeInterval(Double(index) * 60),
                    source: .widget,
                    binding: ExternalTakeLog.Binding(rowID: "row-\(index)", idempotencyKey: "key-\(index)"),
                    now: now
                )
            }
            let kept = Set(ExternalTakeLog(url: url).read().map(\.medicationId))
            #expect(kept.count == ExternalTakeLog.capacity, "round \(round): \(kept.count) of 8 kept")
        }
    }
}
