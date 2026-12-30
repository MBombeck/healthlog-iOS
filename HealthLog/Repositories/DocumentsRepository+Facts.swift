import Foundation

// MARK: - Review of staged facts and preview pictures (#291)

extension DocumentsRepository {
    /// The first server release that files a lab value without a day of its own
    /// under the document's day. Before it, the value landed on the day of the
    /// confirm.
    static let documentDayMinimumServerVersion = "1.46.2"

    /// Whether the server dates an undated lab value by its document. Unknown
    /// means no: the review then sends the day it shows.
    static func filesUndatedByDocument(defaults: UserDefaults = .standard) -> Bool {
        KnownServerVersion.isAtLeast(documentDayMinimumServerVersion, defaults: defaults)
    }

    /// `PATCH /api/documents/inbound/{id}/facts/{factId}`: the corrected fact.
    /// `fields` is the whole payload of the fact with the corrections in it:
    /// the server replaces what it holds, so a field left out would be lost.
    func editFact(documentId: String, factId: String, fields: [String: HLJSONValue]) async throws -> ExtractedFact {
        let req: APIRequest<ExtractedFact> = try .patch(
            "/api/documents/inbound/\(documentId)/facts/\(factId)", body: fields
        )
        return try await api.send(req)
    }

    /// `POST /api/documents/inbound/{id}/confirm`: carries out the decisions.
    func confirmFacts(documentId: String, decisions: [DocumentFactDecision]) async throws -> DocumentFactConfirmResult {
        let req: APIRequest<DocumentFactConfirmResult> = try .post(
            "/api/documents/inbound/\(documentId)/confirm", body: DocumentFactConfirmRequest(decisions: decisions)
        )
        return try await api.send(req)
    }

    /// `GET /api/documents/inbound/{id}/thumbnail`: a JPEG of about 320 px.
    /// Asked once: a row whose picture does not come keeps its symbol.
    func thumbnail(id: String) async throws -> Data {
        let req: APIRequest<Data> = APIRequest(
            method: .get,
            path: "/api/documents/inbound/\(id)/thumbnail",
            extraHeaders: ["Accept": "image/jpeg"],
            maxRetries: 0
        )
        return try await api.download(req).0
    }
}
