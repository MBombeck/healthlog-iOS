import Foundation

/// The calls behind the resolved setup state (server 1.50.0, #203).
protocol SetupTransport: Sendable {
    /// `GET /api/setup`.
    func state() async throws -> SetupState
    /// `PATCH /api/setup`: hides or shows the card, answers the state.
    func setCardDismissed(_ dismissed: Bool) async throws -> SetupState
    /// `onboarding` of `GET /api/auth/me`; `nil` when the server sends none.
    func ledger() async throws -> SetupLedger?
    /// `PATCH /api/onboarding/answers`: the ledger after the write.
    func answer(_ answer: SetupAnswer) async throws -> SetupLedger
    /// `features` of `GET /api/version`; `nil` when there was no answer.
    func serverFeatures() async -> [String]?
}

struct SetupRepository: SetupTransport {
    static let path = "/api/setup"
    static let answersPath = "/api/onboarding/answers"

    private let api: APIClientProtocol

    init(api: APIClientProtocol) {
        self.api = api
    }

    func state() async throws -> SetupState {
        let request: APIRequest<SetupState> = .get(Self.path)
        return try await api.send(request)
    }

    func setCardDismissed(_ dismissed: Bool) async throws -> SetupState {
        // One attempt: the person sees the refusal and can tap again.
        let request: APIRequest<SetupState> = try .patch(
            Self.path,
            body: SetupPatchRequest(cardDismissed: dismissed),
            maxRetries: 0
        )
        return try await api.send(request)
    }

    func ledger() async throws -> SetupLedger? {
        let request: APIRequest<AuthMeSetupLedger> = .get("/api/auth/me")
        return try await api.send(request).onboarding
    }

    func answer(_ answer: SetupAnswer) async throws -> SetupLedger {
        let request: APIRequest<SetupLedgerEnvelope> = try .patch(Self.answersPath, body: answer)
        return try await api.send(request).onboarding
    }

    func serverFeatures() async -> [String]? {
        try? await api.fetchServerVersion().features
    }
}
