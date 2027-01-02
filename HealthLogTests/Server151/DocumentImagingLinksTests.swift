import Foundation
@testable import HealthLog
import Testing

/// Server 1.51 (#227, HealthLog PR #1980): the document detail names the
/// imaging exams it is filed against (`imagingLinks`). Absent before 1.51,
/// `null` under a grant without the labs section.
@Suite("1.51 documents — imaging links on the detail")
struct DocumentImagingLinksTests {
    private static let documentFields = #"""
    "id":"d1","kind":"IMAGING","title":"MRT Knie","filename":"mrt.pdf","mimeType":"application/pdf",
    "byteSize":10,"status":"STORED","conditionLinks":[],"servingClass":"inline",
    "createdAt":"2026-02-01T09:00:00.000Z","updatedAt":"2026-02-01T09:00:00.000Z","facts":[]
    """#

    private static func detail(_ tail: String) throws -> InboundDocumentDetail {
        let json = "{\(documentFields)\(tail)}"
        return try JSONDecoder.hlDefault.decode(InboundDocumentDetail.self, from: Data(json.utf8))
    }

    @Test("A server before 1.51 sends no field: no links")
    func absent() throws {
        #expect(try Self.detail("").imagingLinks == nil)
    }

    @Test("null under a grant without labs: no links")
    func null() throws {
        #expect(try Self.detail(#","imagingLinks":null"#).imagingLinks == nil)
    }

    @Test("The links decode in the order sent, a broken row drops alone")
    func decodesInOrder() throws {
        let links = try #require(try Self.detail(#"""
        ,"imagingLinks":[
          {"examId":"e1","modality":"X_RAY","bodyPart":"Knie","side":"LEFT","performedAt":"2024-05-02T00:00:00.000Z"},
          {"modality":"CT","performedAt":"2025-01-01T00:00:00.000Z"},
          {"examId":"e2","modality":"MRI","bodyPart":"  ","side":null,"performedAt":"2026-01-10T00:00:00.000Z"}
        ]
        """#).imagingLinks)
        #expect(links.map(\.examId) == ["e1", "e2"])
        #expect(links[0].modality == .xRay)
        #expect(links[0].side == .left)
        #expect(links[0].bodyPart == "Knie")
        #expect(links[1].bodyPart == nil, "a blank body part reads as none")
        #expect(links[1].side == nil)
    }

    @Test("An unknown modality or side reads neutrally")
    func unknownWordsAreNeutral() throws {
        let links = try #require(try Self.detail(#"""
        ,"imagingLinks":[{"examId":"e9","modality":"PET_CT","bodyPart":"Thorax","side":"MIDDLE","performedAt":"2026-01-10T00:00:00.000Z"}]
        """#).imagingLinks)
        let link = try #require(links.first)
        #expect(link.modality == .unrecognized("PET_CT"))
        #expect(link.side == nil)
        #expect(link.title == "\(ImagingModality.other.label), Thorax")
    }

    @Test("The title is built like the exam's own")
    func titleMatchesExam() {
        let link = DocumentImagingLink(
            examId: "e1", modality: .mri, bodyPart: "Knie", side: .right, performedAt: "2026-01-10T00:00:00.000Z"
        )
        let exam = ImagingExam(id: "e1", modality: .mri, performedAt: link.performedAt, side: .right, bodyPart: "Knie")
        #expect(link.title == exam.title)
        let bare = DocumentImagingLink(examId: "e2", modality: .ct, performedAt: link.performedAt)
        #expect(bare.title == ImagingModality.ct.label)
    }

    @Test("The exam day is the day it states west of UTC, as on the exam page")
    func dayInWestZone() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let defaults = try #require(UserDefaults(suiteName: "s151.imagingLinks"))
        defer { defaults.removePersistentDomain(forName: "s151.imagingLinks") }
        let day = "2026-01-10T00:00:00.000Z"
        let link = DocumentImagingLink(examId: "e1", modality: .ct, performedAt: day)
        let exam = ImagingExam(id: "e1", modality: .ct, performedAt: day)
        #expect(
            ImagingPresentation.day(link, calendar: calendar, defaults: defaults)
                == ImagingPresentation.day(exam, calendar: calendar, defaults: defaults)
        )
        #expect(ImagingPresentation.day(link, calendar: calendar, defaults: defaults).contains("10"))
    }
}
