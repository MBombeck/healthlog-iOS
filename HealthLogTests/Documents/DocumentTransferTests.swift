// swiftlint:disable force_unwrapping
import Foundation
@testable import HealthLog
import Testing
import UIKit
import UniformTypeIdentifiers

/// The original going out through a share link and files coming in by drag
/// and drop (#339).
@Suite("Document sharing and dropping", .serialized, .mockURLSession)
@MainActor
struct DocumentTransferTests {
    private nonisolated static let accepted = [".pdf", ".jpg", ".jpeg", ".png", ".webp", ".gif"]

    // MARK: - Out

    @Test("a shared file keeps its name and gets an extension only where none fits", arguments: [
        ("befund.pdf", UTType.pdf, "befund.pdf"),
        ("BEFUND.PDF", UTType.pdf, "BEFUND.PDF"),
        ("foto.jpg", UTType.jpeg, "foto.jpg"),
        ("foto.jpeg", UTType.jpeg, "foto.jpeg"),
        ("Befund 12.11", UTType.pdf, "Befund 12.11.pdf"),
        ("brief", UTType.data, "brief"),
        ("brief.docx", UTType.data, "brief.docx")
    ])
    func sharedName(stored: String, type: UTType, expected: String) {
        #expect(DocumentShareFile.filename(stored, type: type) == expected)
    }

    @Test("a document without a file name goes out under a plain one")
    func sharedNameMissing() {
        #expect(DocumentShareFile.filename(nil, type: .pdf) == "document.pdf")
        #expect(DocumentShareFile.filename("", type: .pdf) == "document.pdf")
    }

    // MARK: - In

    @Test("accepted types go up as they are, every other picture as a JPEG", arguments: [
        ("a.pdf", DocumentDropIntake.Form.original(mimeType: "application/pdf")),
        ("a.PNG", DocumentDropIntake.Form.original(mimeType: "image/png")),
        ("a.jpg", DocumentDropIntake.Form.original(mimeType: "image/jpeg")),
        ("a.heic", DocumentDropIntake.Form.jpeg),
        ("a.tiff", DocumentDropIntake.Form.jpeg),
        ("a", DocumentDropIntake.Form.jpeg)
    ])
    func form(filename: String, expected: DocumentDropIntake.Form) {
        #expect(DocumentDropIntake.form(filename: filename, acceptedExtensions: Self.accepted) == expected)
    }

    @Test("the server's list decides, but a PDF is never re-encoded")
    func formFollowsServer() {
        #expect(DocumentDropIntake.form(filename: "a.png", acceptedExtensions: ["pdf"]) == .jpeg)
        #expect(DocumentDropIntake.form(filename: "a.pdf", acceptedExtensions: ["png"]) == .original(mimeType: "application/pdf"))
    }

    @Test("a re-encoded picture keeps its name")
    func jpegName() {
        #expect(DocumentDropIntake.jpegName("IMG_1.HEIC") == "IMG_1.jpg")
        #expect(DocumentDropIntake.jpegName("") == "photo.jpg")
    }

    @Test("one drop becomes drafts linked to the condition, and counts what it could not read")
    func drafts() async throws {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let pdf = Data("%PDF-1.4".utf8)
        let intake = await DocumentDropIntake.drafts(
            from: [
                DroppedDocument(filename: "befund.pdf", data: pdf),
                DroppedDocument(filename: "bild.tiff", data: picture),
                DroppedDocument(filename: "kaputt.heic", data: Data("nothing".utf8)),
                DroppedDocument(filename: "weg.pdf", data: nil)
            ],
            acceptedExtensions: Self.accepted,
            episodeId: "e1"
        )
        #expect(intake.unreadable == 2)
        #expect(intake.drafts.map(\.filename) == ["befund.pdf", "bild.jpg"])
        #expect(intake.drafts.map(\.mimeType) == ["application/pdf", "image/jpeg"])
        #expect(intake.drafts.map(\.episodeIds) == [["e1"], ["e1"]])
        let first = try #require(intake.drafts.first)
        #expect(first.data == pdf)
    }

    // MARK: - The import both ways in share

    @Test("an import says what was stored, keeps what was refused and counts the unreadable")
    func importReport() async {
        MockURLProtocol.install { req in
            let body = if req.url?.path == "/api/documents/inbound/usage" {
                #"{"data":{"usedBytes":0,"quotaBytes":10000,"maxFileBytes":500,"acceptedExtensions":[".pdf"],"linkedEpisodes":[]},"error":null}"#
            } else if req.httpMethod == "POST" {
                #"{"data":"# + Self.documentJSON("new") + #","meta":{"duplicate":false},"error":null}"#
            } else {
                #"{"data":{"documents":["# + Self.documentJSON("new") + #"],"nextCursor":null},"error":null}"#
            }
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let store = makeStore()
        await store.load()
        let small = DocumentUploadDraft(data: Data([1]), filename: "a.pdf", mimeType: "application/pdf")
        let large = DocumentUploadDraft(data: Data(count: 600), filename: "b.pdf", mimeType: "application/pdf")

        var heard: [String] = []
        let report = await store.importAll([small, large], unreadable: 1) { heard.append($0.id) }

        #expect(heard == ["new"])
        #expect(report.stored.map(\.id) == ["new"])
        #expect(report.refused == [large])
        #expect(report.outcome.selected == 3)
        #expect(report.outcome.failedCount == 2)
        #expect(!report.outcome.isComplete)
    }

    // MARK: - The column beside the list

    @Test("a PDF keeps the phone's height and grows only in a tall column")
    func previewHeight() {
        #expect(DocumentPreviewView.height(pageHeight: 600) == 420)
        #expect(DocumentPreviewView.height(pageHeight: 700) == 420)
        #expect(DocumentPreviewView.height(pageHeight: 1000) == 600)
    }

    @Test("the page's bar carries the chat only where the document can be asked")
    func barRoles() throws {
        let document = try Self.document("d1", createdAt: "2026-05-01T09:00:00.000Z")
        let file = DocumentShareFile(filename: "d1.pdf", type: .pdf) { Data() }
        let asked = DocumentDetailScreen.actions(document: document, shareFile: file, canAsk: true, ask: {}, delete: {})
        let silent = DocumentDetailScreen.actions(document: document, shareFile: file, canAsk: false, ask: {}, delete: {})
        #expect(asked.items.map(\.role) == [.coach, .more])
        #expect(silent.items.map(\.role) == [.more])
    }

    // MARK: - Helpers

    private nonisolated static func documentJSON(_ id: String, createdAt: String = "2026-05-01T09:00:00.000Z") -> String {
        """
        {"id":"\(id)","kind":"OTHER","title":null,"filename":"\(id).pdf","mimeType":"application/pdf",
         "byteSize":10,"status":"STORED","providerType":null,"reportDate":null,"documentDate":"2026-05-01",
         "errorReason":null,"factCount":0,"pendingCount":0,"conditionLinks":[],"servingClass":"inline",
         "createdAt":"\(createdAt)","updatedAt":"\(createdAt)"}
        """
    }

    private static func document(_ id: String, createdAt: String) throws -> InboundDocument {
        try JSONDecoder.hlDefault.decode(InboundDocument.self, from: Data(documentJSON(id, createdAt: createdAt).utf8))
    }

    private func makeStore() -> DocumentsStore {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.0",
            buildNumber: "1"
        )
        let keychain = InMemoryKeychain()
        try? keychain.setString("token", forKey: KeychainKey.authToken)
        let api = APIClient(environment: env, keychain: keychain, sessionConfiguration: .mock())
        let lease = DocumentAIConsentLease(ownerUserID: "test-user", bearerToken: "token", scope: .serverManaged)
        return DocumentsStore(repository: DocumentsRepository(
            api: api,
            externalAIConsent: DocumentAIConsentLeaseProvider { lease }
        ))
    }
}
