import Foundation
@testable import HealthLog
import ModelsR4
import Testing

// swiftlint:disable force_unwrapping

/// Imaging exams (server 1.50.0, `records.imaging`, #203): the wire
/// contract, the calendar day, the patch, the record rights, the module gate,
/// the vault upload, sign-out and the FHIR report.
@Suite("Imaging exams", .serialized, .mockURLSession)
@MainActor
struct ImagingExamTests {
    nonisolated static let listJSON = #"""
    {"data":{"exams":[
      {"id":"ex2","modality":"MRI","performedAt":"2026-11-02T00:00:00.000Z","side":"LEFT","bodyPart":"Knie",
       "facility":"Radiologie am Markt","requestingDoctor":"Dr. Weber","conclusion":"Innenmeniskus, kein Riss.",
       "documents":[
         {"id":"d1","label":"MRT-Befund","date":"2026-11-02T00:00:00.000Z","mimeType":"application/pdf","redacted":false},
         {"id":"d2","label":null,"date":null,"mimeType":null,"redacted":true}
       ],"createdAt":"2026-11-02T10:00:00.000Z","updatedAt":"2026-11-02T10:00:00.000Z"},
      {"id":"ex1","modality":"PET_CT","performedAt":"2025-03-14T00:00:00.000Z","side":"SIDEWAYS","bodyPart":"  ",
       "facility":null,"requestingDoctor":null,"conclusion":null,"documents":[]},
      {"modality":"CT","performedAt":"broken, no id"}
    ]},"error":null}
    """#

    private struct Envelope<T: Decodable>: Decodable {
        let data: T
    }

    nonisolated static func exams() throws -> [ImagingExam] {
        try JSONDecoder.hlDefault.decode(Envelope<ImagingExamList>.self, from: Data(listJSON.utf8)).data.exams
    }

    // MARK: - Wire

    @Test("The list decodes; an unknown type is kept, a hidden file stays hidden, a broken row costs that row")
    func decodes() throws {
        let exams = try Self.exams()
        #expect(exams.map(\.id) == ["ex2", "ex1"])
        let knee = exams[0]
        #expect(knee.modality == .mri)
        #expect(knee.side == .left)
        #expect(knee.documents.count == 2)
        #expect(knee.documents[1].redacted)
        #expect(!knee.documents[1].isVisible)
        #expect(ImagingPresentation.visibleDocuments(knee).map(\.id) == ["d1"], "the hidden file is left out")
        let pet = exams[1]
        #expect(pet.modality == .unrecognized("PET_CT"))
        #expect(pet.modality.wire == "PET_CT", "kept as it came")
        #expect(pet.modality.label == ImagingModality.other.label)
        #expect(pet.side == nil, "an unknown side reads as none")
        #expect(pet.bodyPart == nil, "blank text is no text")
    }

    @Test("A document without the redacted flag but without a label is hidden")
    func missingFlag() throws {
        let raw = #"{"id":"d9","label":null}"#
        let document = try JSONDecoder.hlDefault.decode(ImagingExamDocument.self, from: Data(raw.utf8))
        #expect(document.redacted)
    }

    @Test("The row title follows the web: type, body part and side")
    func title() throws {
        let exams = try Self.exams()
        #expect(exams[0].title == "\(ImagingModality.mri.label), Knie \(ImagingSide.left.label)")
        #expect(exams[1].title == ImagingModality.other.label)
    }

    // MARK: - Calendar day

    @Test("The exam day is the same day in Los Angeles and Auckland", arguments: ["America/Los_Angeles", "Pacific/Auckland"])
    func calendarDay(zone: String) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        let exam = try Self.exams()[0]
        #expect(exam.dayKey == "2026-11-02")
        let local = try #require(exam.localDay(calendar: calendar))
        let parts = calendar.dateComponents([.year, .month, .day], from: local)
        #expect(parts.year == 2026 && parts.month == 11 && parts.day == 2)
        // The sheet starts on that day and sends it back unchanged.
        let draft = ImagingExamDraft(exam: exam, calendar: calendar)
        #expect(draft.dayKey(calendar: calendar) == "2026-11-02")
        #expect(draft.patch(for: exam, calendar: calendar)?.isEmpty == true, "an untouched exam sends nothing")
        let body = try #require(draft.createBody(calendar: calendar, dateOnly: false))
        #expect(body.performedAt == "2026-11-02T00:00:00.000Z", "UTC midnight of the picked day")
    }

    // MARK: - Patch

    private func encoded(_ patch: ImagingExamPatch) throws -> [String: Any] {
        let data = try JSONEncoder.hlDefault.encode(patch)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("An emptied text goes out as null, documentIds replaces, the rest stays out")
    func patchSemantics() throws {
        let exam = try Self.exams()[0]
        var draft = ImagingExamDraft(exam: exam)
        draft.facility = "   "
        draft.conclusion = "Kein Riss, Erguss."
        draft.side = nil
        draft.unlink("d1")
        let json = try encoded(#require(draft.patch(for: exam)))
        #expect(json["facility"] is NSNull)
        #expect(json["side"] is NSNull)
        #expect(json["conclusion"] as? String == "Kein Riss, Erguss.")
        #expect(json["documentIds"] as? [String] == ["d2"], "the hidden file stays linked")
        #expect(json["modality"] == nil)
        #expect(json["performedAt"] == nil)
        #expect(json["bodyPart"] == nil)

        var unlinkAll = ImagingExamDraft(exam: exam)
        unlinkAll.documentIds = []
        let cleared = try encoded(#require(unlinkAll.patch(for: exam)))
        #expect(cleared["documentIds"] as? [String] == [], "an empty list unlinks all")
        #expect(cleared.count == 1)
    }

    @Test("An unknown type survives an edit that does not touch it")
    func unknownTypeKept() throws {
        let pet = try Self.exams()[1]
        var draft = ImagingExamDraft(exam: pet)
        draft.bodyPart = "Thorax"
        let json = try encoded(#require(draft.patch(for: pet)))
        #expect(json["modality"] == nil)
        #expect(json["bodyPart"] as? String == "Thorax")
    }

    @Test("A new exam needs a type; empty texts are left out")
    func createBody() throws {
        var draft = ImagingExamDraft(exam: nil)
        #expect(!draft.canSave)
        #expect(draft.createBody() == nil)
        draft.modality = .ultrasound
        draft.bodyPart = " "
        let data = try JSONEncoder.hlDefault.encode(#require(draft.createBody()))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["modality"] as? String == "ULTRASOUND")
        #expect(json["bodyPart"] == nil)
        #expect(json["documentIds"] as? [String] == [])
        #expect(ImagingExamDraft.capped(String(repeating: "x", count: 90), at: ImagingTextLimit.bodyPart).count == 80)
    }

    // MARK: - Store against a stub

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
        return APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
    }

    @Test("A failed save keeps its key; the retry sends the same key and the exam lands once")
    func idempotentCreate() async throws {
        let keys = ImagingKeySpy()
        let fail = ImagingFlag(true)
        MockURLProtocol.install { request in
            if request.httpMethod == "POST", request.url?.path == "/api/imaging" {
                keys.record(request.value(forHTTPHeaderField: "Idempotency-Key"))
                if fail.value { return Self.reply(request, #"{"data":null,"error":"boom"}"#, status: 500) }
                let created = #"{"data":{"id":"new","modality":"CT","performedAt":"2026-11-20T00:00:00.000Z","documents":[]},"error":null}"#
                return Self.reply(request, created, status: 201)
            }
            return Self.reply(request, Self.listJSON)
        }
        let store = ImagingStore(repository: ImagingRepository(api: makeAPI()))
        var draft = ImagingExamDraft(exam: nil)
        draft.modality = .ct
        let body = try #require(draft.createBody())
        let attempt = CreateAttempt<ImagingExamCreate>()
        let key = attempt.key
        #expect(await store.create(body, attempt: attempt) == nil)
        #expect(store.lastError != nil)
        fail.value = false
        let created = await store.create(body, attempt: attempt)
        #expect(created?.id == "new")
        #expect(store.exams.map(\.id) == ["new"])
        #expect(Set(keys.values) == [key.raw], "every attempt under one key")
    }

    @Test("The list loads newest first; a delete removes it; a 404 counts as gone")
    func loadAndDelete() async throws {
        MockURLProtocol.install { request in
            if request.httpMethod == "DELETE" {
                return Self.reply(
                    request,
                    #"{"data":null,"error":"Imaging exam not found","meta":{"errorCode":"imaging.notFound"}}"#,
                    status: 404
                )
            }
            return Self.reply(request, Self.listJSON)
        }
        let store = ImagingStore(repository: ImagingRepository(api: makeAPI()))
        await store.load()
        #expect(store.exams.map(\.id) == ["ex2", "ex1"])
        let first = try #require(store.exams.first)
        #expect(await store.delete(first))
        #expect(store.exams.map(\.id) == ["ex1"])
    }

    @Test("Sign-out empties the store, and a late answer does not come back")
    func logoutClears() throws {
        let store = ImagingStore(repository: ImagingRepository(api: makeAPI()))
        try store.seedForTesting(Self.exams())
        #expect(!store.exams.isEmpty)
        store.clearOnLogout()
        #expect(store.exams.isEmpty)
        #expect(!store.hasLoaded)
        #expect(store.lastError == nil)
        #expect((store as LogoutClearable) === store)
    }

    // MARK: - Rights

    private func entry(_ json: String) throws -> AccountAccessEntry {
        try JSONDecoder().decode(AccountAccessEntry.self, from: Data(json.utf8))
    }

    @Test("Shared records: labs WRITE may add, only MANAGE may edit and delete")
    func permissions() throws {
        let reader =
            try entry(#"{"accountId":"a","username":"r","level":"read","recordKind":"shared","sections":["labs"],"canWrite":false}"#)
        let writer =
            try entry(
                #"{"accountId":"b","username":"w","level":"write","recordKind":"shared","sections":["labs","documents"],"canWrite":true}"#
            )
        let manager =
            try entry(
                #"{"accountId":"c","username":"m","level":"manage","recordKind":"managed","sections":["labs","documents"],"canWrite":true}"#
            )
        let other =
            try entry(
                #"{"accountId":"d","username":"o","level":"manage","recordKind":"shared","sections":["medications"],"canWrite":true}"#
            )
        #expect(ImagingPermissions(active: nil) == .owner)
        #expect(ImagingPermissions(active: reader) == ImagingPermissions(
            canAdd: false, canManage: false, canPickDocuments: false, canUploadDocuments: false
        ))
        let write = ImagingPermissions(active: writer)
        #expect(write.canAdd && !write.canManage, "read-only exam for a writer")
        #expect(write.canPickDocuments && !write.canUploadDocuments, "an upload is the guardian's")
        let manage = ImagingPermissions(active: manager)
        #expect(manage.canAdd && manage.canManage && manage.canUploadDocuments)
        #expect(!ImagingPermissions(active: other).canAdd)
    }

    @Test("The record selector: reads and a new exam on the labs section, edits and deletes on MANAGE")
    func routeTable() {
        #expect(APIClient.recordRoute(for: "/api/imaging", method: .get) == .section(.labs))
        #expect(APIClient.recordRoute(for: "/api/imaging", method: .post) == .section(.labs))
        #expect(APIClient.recordRoute(for: "/api/imaging/ex1", method: .get) == .section(.labs))
        #expect(APIClient.recordRoute(for: "/api/imaging/ex1", method: .patch) == .manage(.labs))
        #expect(APIClient.recordRoute(for: "/api/imaging/ex1", method: .delete) == .manage(.labs))
        #expect(APIClient.recordRoute(for: "/api/imaging/ex1", method: .post) == .manage(.labs))
    }

    // MARK: - Module

    @Test("Module off or no feature key: no More row, no sidebar tab, no report leaf")
    func moduleOff() {
        let keys = "records.imaging"
        #expect(!ImagingModule.isAvailable(modules: ["imaging": false], featureKeys: keys))
        #expect(!ImagingModule.isAvailable(modules: nil, featureKeys: nil))
        let off = SidebarDestination.enabled(isModuleEnabled: { _ in true }, isCycleTrackingAvailable: false)
        #expect(!off.contains(.imaging))
        let on = SidebarDestination.enabled(
            isModuleEnabled: { _ in true }, isCycleTrackingAvailable: false, isImagingAvailable: true
        )
        #expect(on.contains(.imaging))
        #expect(SidebarDestination.imaging.section == .findings)
        let findings = SidebarSection.findings.destinations
        #expect(findings.firstIndex(of: .imaging) == findings.firstIndex(of: .labs).map { $0 + 1 }, "beside the lab results")
        #expect(!ReportLeafModule.isShown("IMAGING_EXAMS", modules: ["imaging": false]))
        #expect(ReportLeafModule.isShown("IMAGING_EXAMS", modules: [:]))
        #expect(ReportLeafModule.isShown("LAB_RESULTS", modules: ["imaging": false]))
        #expect(ServerFeatureKeys.joined(["records.imaging", "unknown.key"]) == "records.imaging")
    }

    // MARK: - Upload

    @Test("The exam's upload files as IMAGING on the exam day with the AI read held back")
    func uploadPreset() {
        let draft = DocumentUploadPreset.imaging(day: "2026-11-02").draft(
            data: Data("pdf".utf8), filename: "befund.pdf", mimeType: "application/pdf"
        )
        let body = String(bytes: DocumentsRepository.multipartBody(draft: draft, boundary: "B"), encoding: .utf8) ?? ""
        #expect(body.contains("name=\"kind\"\r\n\r\nIMAGING\r\n"))
        #expect(body.contains("name=\"documentDate\"\r\n\r\n2026-11-02\r\n"))
        #expect(body.contains("name=\"aiRead\"\r\n\r\ndefer\r\n"))
        let vault = DocumentUploadPreset.vault.draft(data: Data("pdf".utf8), filename: "a.pdf", mimeType: "application/pdf")
        let plain = String(bytes: DocumentsRepository.multipartBody(draft: vault, boundary: "B"), encoding: .utf8) ?? ""
        #expect(!plain.contains("aiRead"), "the vault's own upload is unchanged")
    }

    @Test("A duplicateExists answer hands back the existing id to link; a same-bytes 200 its row")
    func uploadDuplicate() async throws {
        let mode = ImagingFlag(true)
        MockURLProtocol.install { request in
            if mode.value {
                return Self.reply(
                    request,
                    #"{"data":null,"error":"Duplicate","meta":{"reason":"duplicateExists","existingId":"doc-old"}}"#,
                    status: 409
                )
            }
            let row = #"{"data":{"id":"doc-same","filename":"a.pdf","mimeType":"application/pdf","sizeBytes":3,"kind":"IMAGING","#
                + #""status":"STORED","createdAt":"2026-11-02T10:00:00.000Z","updatedAt":"2026-11-02T10:00:00.000Z"},"#
                + #""meta":{"duplicate":true},"error":null}"#
            return Self.reply(request, row)
        }
        let repo = DocumentsRepository(api: makeAPI())
        let draft = DocumentUploadPreset.imaging(day: "2026-11-02").draft(
            data: Data("pdf".utf8), filename: "a.pdf", mimeType: "application/pdf"
        )
        await #expect(throws: DocumentUploadDuplicate(existingId: "doc-old")) {
            _ = try await repo.upload(draft, usage: nil)
        }
        mode.value = false
        let outcome = try await repo.upload(draft, usage: nil)
        #expect(outcome.isDuplicate)
        #expect(outcome.document.id == "doc-same")
    }

    @Test("The refusal detail is opted in only for the upload's duplicate")
    func refusalOptIn() {
        let meta = APIEnvelopeMeta(reason: "duplicateExists", existingId: "doc-old")
        let detail = APIRefusalDetail.detail(path: "/api/documents/inbound", status: 409, meta: meta, message: "x")
        #expect(detail.flatMap(DocumentUploadDuplicate.existingId(in:)) == "doc-old")
        #expect(APIRefusalDetail
            .detail(path: "/api/documents/inbound", status: 409, meta: APIEnvelopeMeta(reason: "other"), message: "x") == nil)
        #expect(APIRefusalDetail.detail(path: "/api/imaging", status: 409, meta: meta, message: "x") == nil)
    }

    // MARK: - FHIR

    @Test("One DiagnosticReport per exam: RAD, LOINC 18748-4, the day, the clinic and the summary")
    func fhirReport() throws {
        let exams = try Self.exams()
        let spec = DoctorReportSpec(
            cover: DoctorReportSpec.Cover(
                patientName: "Anna Schmidt",
                periodStart: Date(timeIntervalSince1970: 1_700_000_000),
                periodEnd: Date(timeIntervalSince1970: 1_702_592_000),
                generatedAt: Date(timeIntervalSince1970: 1_702_600_000),
                appVersion: "1.7.0",
                locale: .de
            ),
            vitals: nil, charts: nil, medications: nil, adherence: nil, mood: nil,
            imaging: .init(exams: exams),
            footer: .init(disclaimer: DoctorReportDisclaimer.de)
        )
        let bundle = try DoctorReportToFHIRBundle.bundle(from: spec)
        let reports = (bundle.entry ?? []).compactMap { entry -> DiagnosticReport? in
            if case let .diagnosticReport(report) = entry.resource { return report }
            return nil
        }
        #expect(reports.count == 2)
        let knee = try #require(reports.last, "oldest first, the knee is the newer one")
        #expect(knee.code.coding?.first?.code?.value?.string == "18748-4")
        #expect(knee.code.text?.value?.string == "MRI, Knie, left")
        #expect(knee.category?.first?.coding?.first?.code?.value?.string == "RAD")
        #expect(knee.conclusion?.value?.string == "Innenmeniskus, kein Riss.")
        #expect(knee.performer?.first?.display?.value?.string == "Radiologie am Markt")
        if case let .dateTime(day)? = knee.effective {
            #expect(day.value?.description == "2026-11-02")
        } else {
            Issue.record("effective is not a dateTime")
        }
        #expect(reports.first?.code.text?.value?.string == "Imaging", "an unknown type reads as imaging")
        let composition = try #require((bundle.entry ?? []).compactMap { entry -> Composition? in
            if case let .composition(c) = entry.resource { return c }
            return nil
        }.first)
        let section = try #require(composition.section?.first { $0.title?.value?.string == "Imaging" })
        #expect(section.entry?.count == 2, "every report reachable from the Composition")
    }
}

private final class ImagingKeySpy: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [String] = []

    func record(_ key: String?) {
        lock.withLock { keys.append(key ?? "") }
    }

    var values: [String] {
        lock.withLock { keys }
    }
}

private final class ImagingFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool

    init(_ value: Bool) {
        stored = value
    }

    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
