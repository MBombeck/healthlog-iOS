import Foundation

/// **Visits (HealthLog#2043, #279)** — `GET`/`POST /api/encounters`,
/// `GET`/`PATCH`/`DELETE /api/encounters/{id}` with its restore and links, the
/// procedure history and the visit a filed record may belong to.
///
/// The list is cache-first through the SWR coordinator (`.visits`, 60 s) like
/// the allergy list, so the page paints from disk when it opens offline; every
/// write that lands invalidates it. Nothing reads it at launch: the store asks
/// only when the page opens. The route has no module gate on the server (a
/// visit is core); a server before 1.37.2 has no route and answers `404`,
/// which ``isRouteMissing(_:)`` names.
///
/// **Network-direct, no outbox**, like the vaccinations: the form sends a new
/// visit through a ``CreateAttempt``, so a retry after a lost answer files it
/// once, also when more was typed in between. The questions are the exception:
/// they are typed on the way and ticked off in a consulting room without
/// reception, so each addition and each tick is stored before it is sent.
public actor VisitsRepository {
    /// The route; also in the route matrix inventory.
    static let path = "/api/encounters"
    /// The rows of one arm the server sends unasked.
    static let armLimit = 100

    private let api: APIClientProtocol
    private let swr: SWRCoordinator?
    private let outbox: OutboxQueue?

    public init(api: APIClientProtocol, outbox: OutboxQueue? = nil, swr: SWRCoordinator? = nil) {
        self.api = api
        self.outbox = outbox
        self.swr = swr
    }

    /// `404`: this server has no visit route. `403`: the shared record's grant
    /// does not reach the profile section. Either way there is nothing to show,
    /// and neither is an error to put in front of the person.
    public nonisolated static func isRouteMissing(_ error: Error) -> Bool {
        if case let HLError.server(status, _, _) = error { return status == 404 || status == 403 }
        if case HLError.moduleDisabled = error { return true }
        return false
    }

    /// Both arms as the server orders them. `forceRevalidate` is the pull to
    /// refresh: past a fresh cache row, never past the offline fallback.
    public func list(forceRevalidate: Bool = false) async throws -> VisitList {
        let api = api
        @Sendable func fetch() async throws -> VisitList {
            let request: APIRequest<VisitList> = .get(Self.path)
            return try await api.send(request)
        }
        guard let swr else { return try await fetch() }
        return try await swr.fetchCachingFirst(
            .visits,
            decoding: VisitList.self,
            forceRevalidate: forceRevalidate,
            fetch: fetch
        )
    }

    /// `404` without a code of its own: the visit is gone (deleted elsewhere).
    /// A `404` naming the doctor or the series is a refusal of the body.
    public nonisolated static func isVisitNotFound(_ error: Error) -> Bool {
        if case let HLError.server(status, code, _) = error {
            return status == 404 && code?.hasPrefix("encounter.") != true
        }
        return false
    }

    /// One visit with its links and every related record.
    public func detail(id: String) async throws -> Visit {
        let request: APIRequest<Visit> = .get(Self.path(id))
        return try await api.send(request)
    }

    /// `201`; the key makes a repeated send of the same body land once.
    public func create(_ body: VisitCreate, idempotencyKey: IdempotencyKey) async throws -> Visit {
        let request: APIRequest<Visit> = try .post(Self.path, body: body, idempotencyKey: idempotencyKey)
        let created = try await api.send(request)
        await swr?.invalidate(Self.dependentKeys)
        return created
    }

    public func update(id: String, _ patch: VisitPatch) async throws -> Visit {
        let request: APIRequest<Visit> = try .patch(Self.path(id), body: patch)
        let updated = try await api.send(request)
        await swr?.invalidate(Self.dependentKeys)
        return updated
    }

    /// Sends one edit of a visit's questions and answers with the whole list as
    /// it stands then, the other devices' lines included.
    ///
    /// An addition and a tick are on disk before they leave. An error that is
    /// ``HLError/shouldPersistToOutbox`` means the edit waits there and goes
    /// out by itself; any other one on an addition means it was set aside
    /// (``unsentQuestions(visit:)``).
    func editQuestions(id: String, _ edit: VisitQuestionEdit) async throws -> [VisitQuestion] {
        let key = IdempotencyKey()
        let request = try Self.questionRequest(id: id, edit, idempotencyKey: key)
        let answer: VisitQuestionsAnswer = if let outbox, let op = try edit.operation(visit: id, key: key) {
            try await outbox.writeAhead(op) { [api] in try await api.send(request) }
        } else {
            try await api.send(request)
        }
        await swr?.invalidate([.visits])
        return answer.questions
    }

    /// The outbox sends a kept edit again, under the key of its first send.
    func replayQuestion(_ edit: VisitQuestionEdit, visit: String, idempotencyKey: String) async throws {
        _ = try await api.send(Self.questionRequest(id: visit, edit, idempotencyKey: IdempotencyKey(raw: idempotencyKey)))
        await swr?.invalidate([.visits])
    }

    /// Whether a failed addition or tick is kept on this phone.
    nonisolated var keepsQuestions: Bool {
        outbox != nil
    }

    /// The edits of a visit's questions the server does not have yet.
    func unsentQuestions(visit: String) async -> [UnsentVisitQuestion] {
        await outbox?.unsentQuestions(ofVisit: visit) ?? []
    }

    /// A line each time something in the outbox moved.
    func outboxChanges() async -> AsyncStream<[OutboxQueue.Operation]>? {
        await outbox?.changes
    }

    /// Drops an edit that was set aside, on the person's word.
    func discardUnsent(_ row: UUID) async throws {
        try await outbox?.remove(id: row)
    }

    nonisolated static func questionRequest(
        id: String,
        _ edit: VisitQuestionEdit,
        idempotencyKey: IdempotencyKey = IdempotencyKey()
    ) throws -> APIRequest<VisitQuestionsAnswer> {
        let list = path(id) + "/questions"
        switch edit {
        case .add:
            var body = edit.body
            // Every send of a kept question has the same key.
            body?.externalId = idempotencyKey.raw
            return try .post(list, body: body, idempotencyKey: idempotencyKey)
        case let .tick(question, _):
            return try .patch("\(list)/\(escaped(question))", body: edit.body, idempotencyKey: idempotencyKey)
        case let .remove(question): return .delete("\(list)/\(escaped(question))", idempotencyKey: idempotencyKey)
        }
    }

    /// A soft delete on the server; the reminder of a booked visit goes with it.
    public func delete(id: String) async throws {
        let request: APIRequest<EmptyPayload> = .delete(Self.path(id))
        try await api.sendVoid(request)
        await swr?.invalidate(Self.dependentKeys)
    }

    /// Brings a deleted visit back with everything filed against it (`POST
    /// .../restore`, MANAGE like the delete).
    public func restore(id: String) async throws -> Visit {
        let request: APIRequest<Visit> = try .post(
            Self.path(id) + "/restore",
            body: EmptyPayload(),
            idempotencyKey: IdempotencyKey()
        )
        let restored = try await api.send(request)
        await swr?.invalidate(Self.dependentKeys)
        return restored
    }

    /// Files records against a visit, or takes them off (`isLinked: false`).
    /// The record's owner only.
    public func link(id: String, kind: RelatedLink.Kind, ids: [String], isLinked: Bool = true) async throws {
        guard !ids.isEmpty else { return }
        let body = VisitLinkWrite(targetKind: kind, targetIds: ids)
        let path = Self.path(id) + "/links"
        let request: APIRequest<EmptyPayload> = isLinked ? try .post(path, body: body) : try .delete(path, body: body)
        try await api.sendVoid(request)
        await swr?.invalidate([.visits])
    }

    /// The visits a record of `anchor` may belong to, by the server's rule.
    public func suggestions(anchor: Date) async throws -> VisitSuggestions {
        let request: APIRequest<VisitSuggestions> = .get(
            Self.path + "/suggest",
            query: [("anchor", anchor.formatted(.iso8601))]
        )
        return try await api.send(request)
    }

    /// The procedures that took place, newest first.
    public func procedures() async throws -> [Visit] {
        let request: APIRequest<ProcedureHistory> = .get(Self.path + "/procedures")
        return try await api.send(request).procedures
    }

    /// A visit write may move a reminder or close a check-up on the server.
    private static let dependentKeys: [CacheKey] = [.visits, .measurementReminders]

    static func path(_ id: String) -> String {
        "\(path)/\(escaped(id))"
    }

    /// An id as one path segment.
    static func escaped(_ id: String) -> String {
        id.addingPercentEncoding(
            withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        ) ?? id
    }
}
