import Foundation
@testable import HealthLog
import Testing

/// The allergy onset is a day: on an older server it goes as noon UTC of that
/// day, the instant whose date is the same everywhere (local midnight was the
/// day before west of UTC).
@Suite("Records onset date encoding (M1)")
struct RecordsDateFormatTests {
    @Test("onsetInstant anchors a picked day at noon UTC, no day smear")
    func onsetInstantNoonAnchored() throws {
        let day = try #require(CalendarDay("2026-06-10"))
        #expect(RecordsDateFormat.onsetInstant(for: day) == "2026-06-10T12:00:00Z")
    }
}
