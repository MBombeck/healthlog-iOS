import Foundation

/// `POST /api/search` (server 1.42.2, #289): one search over everything
/// recorded. A POST that only reads: what the person looks for is health data
/// and stays out of addresses and their logs. Nothing of it is cached or
/// written to disk here, neither the words nor the answer.
///
/// It stands beside its store and not in `Repositories/`: its answer names
/// pages of the app, which the widgets and the platform-free core do not have.
actor RecordSearchRepository {
    /// The bounds of the server's query (`src/lib/search/contract.ts`), which
    /// counts in UTF-16 units.
    static let queryLength = 2 ... 100
    /// Hits per kind of a first answer, and the most the server gives.
    static let firstLimit = 5
    static let fullLimit = 20

    private let api: APIClientProtocol

    init(api: APIClientProtocol) {
        self.api = api
    }

    private struct Body: Encodable {
        let q: String
        let limit: Int
    }

    /// The query as it goes out: trimmed and within the server's length;
    /// `nil` while there is too little to search for.
    nonisolated static func wireQuery(_ typed: String) -> String? {
        var query = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        while query.utf16.count > queryLength.upperBound {
            query.removeLast()
        }
        return query.utf16.count >= queryLength.lowerBound ? query : nil
    }

    /// Not re-sent by the transport: the person is typing on, and a search
    /// the server holds back is asked again by the store when its time is up.
    func search(_ query: String, limit: Int) async throws -> RecordSearchAnswer {
        let request = try APIRequest<RecordSearchAnswer>(
            method: .post,
            path: APIClient.recordSearchPath,
            body: JSONEncoder().encode(Body(q: query, limit: limit)),
            maxRetries: 0
        )
        return try await api.send(request)
    }
}

/// Whether the search is offered at all: the server has it, it has not
/// refused it, and the record is the person's own or shared as a whole. The
/// search lays every section side by side, so a share of single sections
/// never opens it (the web asks the same).
enum RecordSearchAvailability {
    static let minimumServerVersion = "1.42.2"

    static func isAvailable(serverVersion: String?, active: AccountAccessEntry?, isRefused: Bool) -> Bool {
        guard !isRefused, active?.allowsWholeRecord(write: false) != false else { return false }
        guard let serverVersion else { return true }
        return ServerVersionInfo(version: serverVersion).isAtLeast(minimumServerVersion)
    }

    /// `404`, `405`: a server without the route. `403`: the share does not
    /// reach the whole record. Neither is an error to put before the person.
    static func isRefusal(_ error: Error) -> Bool {
        switch error as? HLError {
        case let .server(status, _, _): [403, 404, 405].contains(status)
        case .moduleDisabled: true
        default: false
        }
    }
}
