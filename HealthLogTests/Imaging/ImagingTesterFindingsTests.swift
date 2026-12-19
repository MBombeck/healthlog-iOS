import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// The tester's findings on imaging (server discussion #1672), as far as
/// the app is concerned: the list groups a long history by year, a file
/// uploaded in a discarded exam sheet goes to the trash (a duplicate's
/// existing document never), and the local FHIR report carries only the
/// exams of its window.
@Suite("Imaging tester findings", .serialized, .mockURLSession)
@MainActor
struct ImagingTesterFindingsTests {
    private func exam(_ id: String, _ day: String) -> ImagingExam {
        ImagingExam(id: id, modality: .mri, performedAt: "\(day)T12:00:00.000Z")
    }

    private nonisolated static func reply(_ request: URLRequest, _ json: String, status: Int = 200) -> (HTTPURLResponse, Data?) {
        (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
    }

    private func makeAPI() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.0",
            buildNumber: "1"
        )
        let keychain = InMemoryKeychain()
        try? keychain.setString("token", forKey: KeychainKey.authToken)
        return APIClient(environment: env, keychain: keychain, sessionConfiguration: .mock())
    }

    private func makeDocumentsStore() -> DocumentsStore {
        let lease = DocumentAIConsentLease(ownerUserID: "test-user", bearerToken: "token", scope: .serverManaged)
        let repository = DocumentsRepository(
            api: makeAPI(),
            externalAIConsent: DocumentAIConsentLeaseProvider { lease }
        )
        return DocumentsStore(repository: repository)
    }

    // MARK: - List by year

    @Test("The list groups by year in the store's order; an unreadable day stands last under the plain heading")
    func yearGroups() {
        let unreadable = ImagingExam(id: "x", modality: .ct, performedAt: "not a day")
        let exams = ImagingStore.sorted([
            exam("a", "2026-11-02"), exam("b", "2025-12-31"), exam("c", "2025-01-01"),
            exam("d", "2019-06-15"), unreadable
        ])
        let groups = ImagingPresentation.yearGroups(exams)
        #expect(groups.map(\.year) == ["2026", "2025", "2019", ImagingYearGroup.undated])
        #expect(groups.map { $0.exams.map(\.id) } == [["a"], ["b", "c"], ["d"], ["x"]])
        #expect(groups[1].title == "2025")
        #expect(groups[3].title == String(localized: "imaging.examsHeading"))
        #expect(ImagingPresentation.yearGroups([]).isEmpty, "no exams, no heading")
    }

    // MARK: - Uploads in a discarded sheet

    @Test("Only a file this sheet created is left behind; a duplicate's existing document never")
    func uploadsLeftBehind() {
        var uploads = ImagingSheetUploads()
        #expect(uploads.isEmpty)
        uploads.note(DocumentStoredFile(id: "new-1", isNew: true))
        uploads.note(DocumentStoredFile(id: "old", isNew: false))
        uploads.note(DocumentStoredFile(id: "new-2", isNew: true))
        uploads.note(DocumentStoredFile(id: "new-1", isNew: false))
        #expect(!uploads.isEmpty)
        #expect(uploads.leftBehind(keeping: []) == ["new-1", "new-2"], "discarded: every own upload goes")
        #expect(uploads.leftBehind(keeping: ["new-1", "old"]) == ["new-2"], "saved: only the unlinked one goes")
        var duplicatesOnly = ImagingSheetUploads()
        duplicatesOnly.note(DocumentStoredFile(id: "old", isNew: false))
        #expect(duplicatesOnly.isEmpty, "a sheet that only found existing files has nothing to clean up")
    }

    @Test("The clean-up soft-deletes each left-behind file; a failed delete leaves that one")
    func trashLeftBehind() async {
        let deleted = ImagingPathLog()
        MockURLProtocol.install { request in
            let path = request.url?.path ?? ""
            guard request.httpMethod == "DELETE" else { return Self.reply(request, #"{"data":null,"error":"x"}"#, status: 500) }
            deleted.append(path)
            if path.hasSuffix("/new-2") { return Self.reply(request, #"{"data":null,"error":"boom"}"#, status: 500) }
            return Self.reply(request, #"{"data":{"discarded":true},"error":null}"#)
        }
        let repository = DocumentsRepository(api: makeAPI())
        let trashed = await ImagingSheetUploads.trash(["new-1", "new-2"], using: repository)
        #expect(trashed == ["new-1"])
        // The client may retry the 500; each file is asked for, nothing else.
        #expect(Set(deleted.paths) == ["/api/documents/inbound/new-1", "/api/documents/inbound/new-2"])
    }

    @Test("The vault says whether an upload made the document: 201 new, a same-bytes 200 and a 409 not")
    func uploadTellsNew() async {
        let mode = ImagingPathLog()
        MockURLProtocol.install { request in
            if request.url?.path == "/api/documents/inbound/usage" {
                return Self.reply(
                    request,
                    #"{"data":{"usedBytes":0,"quotaBytes":100000,"maxFileBytes":50000,"acceptedExtensions":[".pdf"],"linkedEpisodes":[]},"error":null}"#
                )
            }
            guard request.httpMethod == "POST" else {
                return Self.reply(request, #"{"data":{"documents":[],"nextCursor":null},"error":null}"#)
            }
            let row = #"{"id":"doc-1","kind":"IMAGING","title":null,"filename":"a.pdf","mimeType":"application/pdf","#
                + #""byteSize":3,"status":"STORED","providerType":null,"reportDate":null,"documentDate":"2026-11-02","#
                + #""errorReason":null,"factCount":0,"pendingCount":0,"conditionLinks":[],"servingClass":"inline","#
                + #""createdAt":"2026-11-02T10:00:00.000Z","updatedAt":"2026-11-02T10:00:00.000Z"}"#
            switch mode.paths.last {
            case "same":
                return Self.reply(request, #"{"data":\#(row),"meta":{"duplicate":true},"error":null}"#)
            case "exists":
                return Self.reply(
                    request,
                    #"{"data":null,"error":"Duplicate","meta":{"reason":"duplicateExists","existingId":"doc-old"}}"#,
                    status: 409
                )
            default:
                return Self.reply(request, #"{"data":\#(row),"error":null}"#, status: 201)
            }
        }
        let store = makeDocumentsStore()
        let draft = DocumentUploadPreset.imaging(day: "2026-11-02").draft(
            data: Data("pdf".utf8), filename: "a.pdf", mimeType: "application/pdf"
        )
        let created = await store.uploadReturningId(draft)
        #expect((try? created.get()) == DocumentStoredFile(id: "doc-1", isNew: true))
        mode.append("same")
        let same = await store.uploadReturningId(draft)
        #expect((try? same.get()) == DocumentStoredFile(id: "doc-1", isNew: false))
        mode.append("exists")
        let exists = await store.uploadReturningId(draft)
        #expect((try? exists.get()) == DocumentStoredFile(id: "doc-old", isNew: false))
    }

    // MARK: - Report window

    @Test("The report keeps only the exams of its window, ends included; none left means no imaging section")
    func reportWindow() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let block = DoctorReportSpec.ImagingBlock(exams: [
            exam("old", "2019-03-01"), exam("first", "2024-02-18"), exam("in", "2024-05-10"),
            exam("last", "2024-05-18"), exam("after", "2024-05-19")
        ])
        let start = try #require(calendar.date(from: DateComponents(year: 2024, month: 2, day: 18, hour: 0, minute: 30)))
        let end = try #require(calendar.date(from: DateComponents(year: 2024, month: 5, day: 18, hour: 23)))
        #expect(block.within(start: start, end: end, calendar: calendar)?.exams.map(\.id) == ["first", "in", "last"])
        let empty = DoctorReportSpec.ImagingBlock(exams: [exam("old", "2019-03-01")])
        #expect(empty.within(start: start, end: end, calendar: calendar) == nil)
    }

    @Test("The local FHIR bundle carries the exams of its window only")
    func localBundleWindow() async throws {
        let now = Date(timeIntervalSince1970: 1_716_000_000) // 2024-05-18
        let snapshot = DoctorReportSpecBuilder.Snapshot(
            patientName: "Test Patient", appVersion: "1.7.0 (1)", measurements: [], medications: [], moodEntries: []
        )
        let block = DoctorReportSpec.ImagingBlock(exams: [exam("old", "2019-03-01"), exam("in", "2024-05-10")])
        let json = try #require(await ExportStore.makeLocalBundleJSON(
            periodDays: 90, snapshot: snapshot, generatedAt: now, labs: nil, illnesses: nil, imaging: block
        ))
        let text = String(bytes: json, encoding: .utf8) ?? ""
        #expect(text.contains("2024-05-10"))
        #expect(!text.contains("2019-03-01"))
        let outside = DoctorReportSpec.ImagingBlock(exams: [exam("old", "2019-03-01")])
        let none = try #require(await ExportStore.makeLocalBundleJSON(
            periodDays: 90, snapshot: snapshot, generatedAt: now, labs: nil, illnesses: nil, imaging: outside
        ))
        #expect(!(String(bytes: none, encoding: .utf8) ?? "").contains("18748-4"), "no exam in the window, no imaging section")
    }
}

/// Paths seen by the stub, readable from the test.
private final class ImagingPathLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []

    func append(_ path: String) {
        lock.withLock { stored.append(path) }
    }

    var paths: [String] {
        lock.withLock { stored }
    }
}
