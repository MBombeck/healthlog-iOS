import Foundation

/// Wraps `GET /api/insights/context` (server 1.50.0, #200), the marks a
/// metric chart draws around its line (``ChartContext``).
///
/// Read-only and thin like ``BloodPressureTimeOfDayRepository``: no outbox
/// kind and no disk cache. The page reads the whole record once and keeps the
/// answer in memory while it is open; a medication, illness or cycle change
/// shows on the next visit or pull.
///
/// The route takes the whole record (`APIClient.recordRoute` files
/// `/api/insights` under it): a delegate with a grant scoped to some sections
/// gets the local sharing denial before anything goes out, as the server
/// would answer it (403). Gated on ``ServerFeatureKey/chartContext``, never on
/// the version number.
public actor ChartContextRepository {
    public static let path = "/api/insights/context"

    private let api: APIClientProtocol

    public init(api: APIClientProtocol) {
        self.api = api
    }

    /// The whole record up to today: no `from`, no `to`, as the web reads it.
    public func fetch() async throws -> ChartContext {
        let request: APIRequest<ChartContext> = .get(Self.path)
        return try await api.send(request)
    }
}
