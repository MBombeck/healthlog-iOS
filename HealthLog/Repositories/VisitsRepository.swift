import Foundation

/// **Visits (HealthLog#2043)** — the one read behind the visit list:
/// `GET /api/encounters`, both arms, read-only.
///
/// Cache-first through the SWR coordinator (`.visits`, 60 s) like the allergy
/// list, so the page paints from disk when it opens offline. Nothing reads it
/// at launch: the store asks only when the page opens. The route has no module
/// gate on the server (a visit is core); a server before 1.37.2 has no route
/// and answers `404`, which ``isRouteMissing(_:)`` names.
public actor VisitsRepository {
    /// The route; also in the route matrix inventory.
    static let path = "/api/encounters"

    private let api: APIClientProtocol
    private let swr: SWRCoordinator?

    public init(api: APIClientProtocol, swr: SWRCoordinator? = nil) {
        self.api = api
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
}
