import Foundation

/// The two calls behind the account's closed hints (server 1.50.0, #203).
protocol DismissedHintsTransport: Sendable {
    /// `dismissedHints` of `GET /api/auth/me`; `nil` when the server sends none.
    func list() async throws -> [String]?
    /// `PATCH /api/auth/me/dismissed-hints`: the stored list after the change.
    func change(dismiss: [String], restore: [String]) async throws -> [String]
}

struct DismissedHintsRepository: DismissedHintsTransport {
    static let patchPath = "/api/auth/me/dismissed-hints"

    private let api: APIClientProtocol

    init(api: APIClientProtocol) {
        self.api = api
    }

    func list() async throws -> [String]? {
        // The shared `/api/auth/me` snapshot, read for this one field.
        let request: APIRequest<AuthMeDismissedHints> = .get("/api/auth/me")
        return try await api.send(request).dismissedHints
    }

    func change(dismiss: [String], restore: [String]) async throws -> [String] {
        // One attempt: the store repeats the write itself, on its next read.
        let request: APIRequest<DismissedHintsAnswer> = try .patch(
            Self.patchPath,
            body: DismissedHintsPatch(dismiss: dismiss, restore: restore),
            maxRetries: 0
        )
        return try await api.send(request).dismissedHints
    }
}
