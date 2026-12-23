import Foundation

/// Wraps `GET /api/insights/intraday?kind=spo2|hrv` (server 1.51.0, #215).
///
/// Read-only and thin like ``IntradayPulseRepository``: no outbox kind, no
/// disk cache (the server answers `no-store`), an in-session memo for past
/// days only, today always read again.
///
/// The caller asks only when `insights.vital-intraday` is in the server's
/// features. A `403`, `404` or `422` still resolves to `nil`, so a server that
/// lost the route shows nothing instead of an error. An HRV day whose readings
/// belong to the switched-off recovery module comes back as `200` with an
/// empty `series` and is passed on as such.
public actor IntradayVitalRepository {
    private let api: APIClientProtocol
    private var memo: [String: IntradayVitalDTO] = [:]

    public init(api: APIClientProtocol) {
        self.api = api
    }

    /// One day of `kind`. `dateKey == nil` lets the server resolve today.
    public func fetch(
        kind: IntradayVitalDTO.Kind,
        dateKey: String?,
        todayKey: String
    ) async throws -> IntradayVitalDTO? {
        let isToday = dateKey == nil || dateKey == todayKey
        let memoKey = dateKey.map { "\(kind.rawValue)|\($0)" }
        if !isToday, let memoKey, let cached = memo[memoKey] { return cached }

        var query: [(String, String)] = [("kind", kind.rawValue)]
        if let dateKey { query.append(("date", dateKey)) }
        let request: APIRequest<IntradayVitalDTO> = .get("/api/insights/intraday", query: query)
        do {
            let payload = try await api.send(request)
            if !isToday, let memoKey { memo[memoKey] = payload }
            return payload
        } catch let HLError.server(status, _, _) where status == 403 || status == 404 || status == 422 {
            return nil
        }
    }

    public func invalidateCache() {
        memo.removeAll()
    }
}
