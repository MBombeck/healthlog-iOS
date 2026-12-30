import Foundation
@testable import HealthLog
import Testing
import UIKit

/// #291: the preview pictures of the document rows. Asked for only where
/// the server holds one, kept in memory, never past a sign-out.
@MainActor
@Suite("Document preview pictures")
struct DocumentThumbnailTests {
    private actor Calls {
        private(set) var paths: [String] = []
        func note(_ path: String) {
            paths.append(path)
        }
    }

    private func document(hasThumbnail: Bool) -> InboundDocument {
        InboundDocument(
            id: "d1", kind: .labResult, title: "Labor", filename: nil, mimeType: "application/pdf",
            byteSize: 1, status: .stored, providerType: nil, reportDate: nil, documentDate: nil,
            errorReason: nil, factCount: 0, pendingCount: 0, conditionLinks: [], servingClass: .inline,
            hasThumbnail: hasThumbnail, createdAt: "2026-05-01T09:00:00.000Z", updatedAt: "2026-05-01T09:00:00.000Z"
        )
    }

    private static let jpeg: Data = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 226, height: 320), format: format)
            .jpegData(withCompressionQuality: 0.8) { context in
                UIColor.white.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 226, height: 320))
            }
    }()

    @Test("The list says whether a picture exists; an older server means no")
    func decodesFlag() throws {
        let base = #""id":"d1","kind":"OTHER","mimeType":"application/pdf","status":"STORED","servingClass":"inline""#
        let decoder = JSONDecoder.hlDefault
        #expect(try decoder.decode(InboundDocument.self, from: Data("{\(base),\"hasThumbnail\":true}".utf8)).hasThumbnail)
        #expect(try !decoder.decode(InboundDocument.self, from: Data("{\(base)}".utf8)).hasThumbnail)
    }

    @Test("Without a picture nothing is asked; with one it is asked once and kept small")
    func asksOnceAndOnlyWhereThereIsOne() async throws {
        let calls = Calls()
        let api = ScriptedDocumentsAPI()
        let jpeg = Self.jpeg
        api.route = { _, path, _ in
            await calls.note(path)
            return jpeg
        }
        let store = DocumentsStore(repository: DocumentsRepository(api: api))
        #expect(await store.thumbnail(for: document(hasThumbnail: false)) == nil)
        #expect(await calls.paths.isEmpty)

        let first = try #require(await store.thumbnail(for: document(hasThumbnail: true)))
        #expect(max(first.size.width, first.size.height) <= CGFloat(DocumentThumbnails.maxPixelSize))
        #expect(await store.thumbnail(for: document(hasThumbnail: true)) === first)
        #expect(await calls.paths == ["/api/documents/inbound/d1/thumbnail"])

        store.clearOnLogout()
        #expect(store.thumbnails.image(id: "d1") == nil)
    }

    @Test("A picture that arrives after the sign-out is dropped")
    func lateAnswerIsDropped() async {
        let script = DocumentScript()
        let api = ScriptedDocumentsAPI()
        let jpeg = Self.jpeg
        api.route = { _, _, _ in
            await script.holdUntilReleased()
            return jpeg
        }
        let store = DocumentsStore(repository: DocumentsRepository(api: api))
        let document = document(hasThumbnail: true)
        let load = Task { await store.thumbnail(for: document) }
        await script.waitUntilHeld()
        store.clearOnLogout()
        await script.release()
        #expect(await load.value == nil)
        #expect(store.thumbnails.image(id: "d1") == nil)
    }

    @Test("Pictures of another epoch are not kept, whatever the session says")
    func epochGuards() {
        let thumbnails = DocumentThumbnails()
        let before = thumbnails.epoch
        thumbnails.wipe()
        #expect(!thumbnails.keep(UIImage(), id: "d1", epoch: before))
        #expect(thumbnails.keep(UIImage(), id: "d1", epoch: thumbnails.epoch))
    }
}
