import Foundation

/// Actor repository for the imaging exams (server 1.50.0, `records.imaging`,
/// #203): `GET`/`POST /api/imaging`, `GET`/`PATCH`/`DELETE
/// /api/imaging/{id}`.
///
/// **Network-direct, no outbox**, like the seizure diary: the sheet keeps the
/// draft and its idempotency key until the server answers, so a second tap or
/// a retry after a lost answer records the exam once. The files themselves
/// go through the vault upload (``DocumentsRepository/uploadImagingFile(_:day:)``)
/// and are linked by id.
public actor ImagingRepository {
    private let api: APIClientProtocol

    public init(api: APIClientProtocol) {
        self.api = api
    }

    /// `404 imaging.notFound`: the exam is gone (another device deleted it).
    public nonisolated static func isNotFound(_ error: Error) -> Bool {
        if case let HLError.server(status, code, _) = error { return status == 404 && code == "imaging.notFound" }
        return false
    }

    /// `422 imaging.invalid`: the body broke a server rule.
    public nonisolated static func isInvalid(_ error: Error) -> Bool {
        if case let HLError.server(status, code, _) = error { return status == 422 && code == "imaging.invalid" }
        return false
    }

    /// Newest first, at most 500.
    public func list() async throws -> [ImagingExam] {
        let request: APIRequest<ImagingExamList> = .get(ImagingRoutePaths.collection)
        return try await api.send(request).exams
    }

    public func exam(id: String) async throws -> ImagingExam {
        let request: APIRequest<ImagingExam> = .get(Self.path(id))
        return try await api.send(request)
    }

    /// `201`; the key makes a repeated send land once.
    public func create(_ body: ImagingExamCreate, idempotencyKey: IdempotencyKey) async throws -> ImagingExam {
        let request: APIRequest<ImagingExam> = try .post(
            ImagingRoutePaths.collection, body: body, idempotencyKey: idempotencyKey
        )
        return try await api.send(request)
    }

    public func update(id: String, _ patch: ImagingExamPatch) async throws -> ImagingExam {
        let request: APIRequest<ImagingExam> = try .patch(Self.path(id), body: patch)
        return try await api.send(request)
    }

    /// A hard delete; the documents stay in the vault.
    public func delete(id: String) async throws {
        let request: APIRequest<EmptyPayload> = .delete(Self.path(id))
        try await api.sendVoid(request)
    }

    private static func path(_ id: String) -> String {
        let escaped = id.addingPercentEncoding(
            withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        ) ?? id
        return "\(ImagingRoutePaths.collection)/\(escaped)"
    }
}
