import Foundation

// MARK: - Lab values without AI (server 1.50.0, MBombeck/HealthLog#1438)

public extension DocumentsRepository {
    /// `POST /api/documents/inbound/{id}/lab-values`: reads the lab values of
    /// a stored document by rule, with no model, from the text the server
    /// already holds (the PDF text layer or its own OCR), and stages them as
    /// PENDING facts for the same review the AI extraction fills. Answers with
    /// the document and its staged facts (`InboundLabValuesEnvelope`).
    ///
    /// Asks for no AI capability. Refused once a fact is APPROVED (409
    /// `documents.inbound.alreadyPartlyConfirmed`), for a CONFIRMED document
    /// (422 `alreadyConfirmed`) or one without stored text yet (422
    /// `notIndexed`); 30 a minute per account (429). Offered only where
    /// ``ServerFeatureKey/documentLabValues`` is open.
    @discardableResult
    func readLabValues(id: String) async throws -> InboundDocumentDetail {
        let req: APIRequest<InboundDocumentDetail> = try .post(
            "/api/documents/inbound/\(id)/lab-values", body: EmptyPayload()
        )
        return try await api.send(req)
    }
}
