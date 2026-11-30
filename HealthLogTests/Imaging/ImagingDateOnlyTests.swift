import Foundation
@testable import HealthLog
import Testing

/// `performedAt` of `POST`/`PATCH /api/imaging` behind
/// `records.date-only-input` (server 1.50.0, #203, server PR #1697): the
/// server reads a plain `YYYY-MM-DD` in the owner's zone and stores 12:00
/// UTC. Without the key the body keeps the UTC-midnight instant.
@Suite("Imaging exam day (records.date-only-input)")
@MainActor
struct ImagingDateOnlyTests {
    private static func encoded(_ patch: ImagingExamPatch) throws -> [String: Any] {
        let data = try JSONEncoder.hlDefault.encode(patch)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test(
        "records.date-only-input: performedAt goes as the picked day on create and edit; without the key as before",
        arguments: ["America/Los_Angeles", "Pacific/Auckland"]
    )
    func dateOnlyPerformedAt(zone: String) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        let exam = try ImagingExamTests.exams()[0]
        var draft = ImagingExamDraft(exam: exam, calendar: calendar)
        let picked = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 5, hour: 12)))
        draft.day = picked

        let created = try #require(draft.createBody(calendar: calendar, dateOnly: true))
        #expect(created.performedAt == "2026-11-05")
        let createdJSON = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder.hlDefault.encode(created)) as? [String: Any]
        )
        #expect(createdJSON["performedAt"] as? String == "2026-11-05")
        let patched = try Self.encoded(#require(draft.patch(for: exam, calendar: calendar, dateOnly: true)))
        #expect(patched["performedAt"] as? String == "2026-11-05")

        // Without the key (a 1.49 server) the body is what it always was.
        let oldCreate = try #require(draft.createBody(calendar: calendar, dateOnly: false))
        #expect(oldCreate.performedAt == "2026-11-05T00:00:00.000Z")
        let oldPatch = try Self.encoded(#require(draft.patch(for: exam, calendar: calendar, dateOnly: false)))
        #expect(oldPatch["performedAt"] as? String == "2026-11-05T00:00:00.000Z")

        // An exam the server stored from a plain day sits at 12:00 UTC; an
        // untouched edit of it still sends no day.
        let stored = ImagingExam(id: "ex3", modality: .mri, performedAt: "2026-11-05T12:00:00.000Z")
        let untouched = ImagingExamDraft(exam: stored, calendar: calendar)
        #expect(untouched.dayKey(calendar: calendar) == "2026-11-05")
        #expect(untouched.patch(for: stored, calendar: calendar, dateOnly: true)?.isEmpty == true)
    }
}
