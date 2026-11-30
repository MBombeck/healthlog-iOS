import Foundation
@testable import HealthLog
import Testing

/// M2 — the filing date keeps the day the person picked in every zone, and
/// only a pick by the person writes.
@Suite("Document filing day")
struct DocumentFilingDayTests {
    /// What the picker does: it shows and sets days in its environment zone.
    private func pick(_ year: Int, _ month: Int, _ day: Int, over stored: Date) -> Date {
        var picker = Calendar(identifier: .gregorian)
        picker.timeZone = DocumentDetailScreen.filingPickerTimeZone
        var parts = picker.dateComponents([.hour, .minute, .second], from: stored)
        parts.year = year
        parts.month = month
        parts.day = day
        return picker.date(from: parts) ?? stored
    }

    /// The picker runs in its own zone, so the device zone plays no part.
    @Test("A winter document moved to a summer day saves that day")
    func daySurvivesDST() throws {
        let stored = try #require(DocumentDetailScreen.parseDay("2026-11-24"))
        let picked = pick(2026, 6, 12, over: stored)
        #expect(DocumentDetailScreen.formatDay(picked) == "2026-06-12")
        // The picker shows the stored day, wherever the device is.
        var picker = Calendar(identifier: .gregorian)
        picker.timeZone = DocumentDetailScreen.filingPickerTimeZone
        #expect(picker.component(.day, from: stored) == 24)
    }

    @Test("A dateless document shows the local today without writing it")
    func noStampOnOpen() throws {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        // 23:30 on 24 Nov in Los Angeles is already 25 Nov in UTC.
        let lateEvening = try #require(local.date(from: DateComponents(year: 2026, month: 11, day: 24, hour: 23, minute: 30)))
        let shown = DocumentDetailScreen.pickerDay(forLocal: lateEvening, calendar: local)
        let key = DocumentDetailScreen.formatDay(shown)
        #expect(key == "2026-11-24")
        #expect(!DocumentDetailScreen.shouldCommitDay(picked: key, stored: nil, synced: key))
        #expect(DocumentDetailScreen.shouldCommitDay(picked: "2026-11-20", stored: nil, synced: key))
        #expect(!DocumentDetailScreen.shouldCommitDay(picked: "2026-11-20", stored: "2026-11-20", synced: key))
    }
}
