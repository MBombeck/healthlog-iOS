import Foundation

/// The read behind the integrations list (server 1.50.0, #203).
public struct IntegrationOverviewRepository: Sendable {
    public static let path = "/api/integrations/overview"

    private let api: APIClientProtocol

    public init(api: APIClientProtocol) {
        self.api = api
    }

    /// `GET /api/integrations/overview`: every source, then every channel.
    public func overview() async throws -> IntegrationOverview {
        let request: APIRequest<IntegrationOverview> = .get(Self.path)
        return try await api.send(request)
    }

    /// `GET /api/integrations/status`: the connections a server without the
    /// overview lists.
    func listedConnections() async throws -> ListedConnections {
        let request: APIRequest<ListedConnections> = .get("/api/integrations/status")
        return try await api.send(request)
    }
}
