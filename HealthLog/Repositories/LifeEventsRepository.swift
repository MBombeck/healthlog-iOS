import Foundation

/// The person's life events (`/api/life-events`, server 1.42) and what the
/// timeline still lacks (`GET /api/timeline/readiness`).
///
/// Owner only: the server refuses every grant on a shared record, and
/// `APIClient` sends no such request while another record is selected. No
/// disk cache and no outbox: title and note never touch the disk, and the
/// form stays open with everything typed when a save fails.
public actor LifeEventsRepository {
    static let path = "/api/life-events"
    static let readinessPath = "/api/timeline/readiness"

    private let api: APIClientProtocol

    public init(api: APIClientProtocol) {
        self.api = api
    }

    public func list() async throws -> [LifeEvent] {
        let request: APIRequest<LifeEventList> = .get(Self.path)
        return try await api.send(request).events
    }

    /// The key makes a repeated send of the same body land once. The answer
    /// is the event as filed, which a changed form then edits.
    public func create(_ body: LifeEventWrite, idempotencyKey: IdempotencyKey) async throws -> LifeEvent {
        let request: APIRequest<LifeEvent> = try .post(Self.path, body: body, idempotencyKey: idempotencyKey)
        return try await api.send(request)
    }

    public func update(id: String, _ patch: LifeEventWrite) async throws {
        let request: APIRequest<EmptyPayload> = try .patch(Self.path(id), body: patch)
        try await api.sendVoid(request)
    }

    public func delete(id: String) async throws {
        let request: APIRequest<EmptyPayload> = .delete(Self.path(id))
        try await api.sendVoid(request)
    }

    public func readiness() async throws -> TimelineReadiness {
        let request: APIRequest<TimelineReadiness> = .get(Self.readinessPath)
        return try await api.send(request)
    }

    static func path(_ id: String) -> String {
        let escaped = id.addingPercentEncoding(
            withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        ) ?? id
        return "\(path)/\(escaped)"
    }
}
