import Foundation

/// The requests of one connection (#286): state, connect, fetch now,
/// test, own app, disconnect. The same for every ``ConnectionProvider``; what
/// differs between them stands in that table.
///
/// Connecting with a sign-in is **not** here: it runs in a browser window
/// (``ConnectionProvider/signInPage(on:)``), the server never hands the
/// provider's tokens to the app.
///
/// **`maxRetries: 0` on everything that reaches the provider.** The server
/// allows five to ten of these a minute per account, and `APIClient` treats a
/// 5xx as retriable: with the default of three, one tap on "Test connection"
/// spent four of the five and asked a provider that was down four times. It
/// also hands the 429 and the 502 to the caller as they are.
public actor ConnectionRepository {
    private let api: APIClientProtocol
    public nonisolated let provider: ConnectionProvider

    public init(api: APIClientProtocol, provider: ConnectionProvider) {
        self.api = api
        self.provider = provider
    }

    private var base: String {
        provider.basePath
    }

    private struct EmptyBody: Encodable {}

    // MARK: - Every connection

    /// `GET /api/<provider>/status`. No cache: the page reads it again after
    /// every change.
    public func status() async throws -> ConnectionStatus {
        let req: APIRequest<ConnectionStatus> = .get("\(base)/status")
        return try await api.send(req)
    }

    /// `POST /api/<provider>/disconnect`. What was imported stays.
    public func disconnect() async throws {
        let req: APIRequest<EmptyPayload> = try .post("\(base)/disconnect", body: EmptyBody())
        try await api.sendVoid(req)
    }

    /// `POST /api/<provider>/sync`: fetch now, answered with the server's own
    /// verdict. Dawarich answers that the fetch is queued instead.
    public func sync() async throws -> ManualSyncResult {
        let req: APIRequest<ManualSyncResult> = try .post("\(base)/sync", body: EmptyBody(), maxRetries: 0)
        return try await api.send(req)
    }

    /// The live test. A refused key or a silent provider comes back as a
    /// typed `HLError`.
    public func test() async throws -> ConnectionTestResult {
        guard let path = provider.testPath else { throw ConnectionUnsupported() }
        let req: APIRequest<ConnectionTestResult> = try .post(path, body: EmptyBody(), maxRetries: 0)
        return try await api.send(req)
    }

    /// Lets a paused connection fetch again. Only for a provider with a
    /// ``ConnectionProvider/resumePath``.
    public func resume() async throws {
        guard let path = provider.resumePath else { return }
        let req: APIRequest<WhoopResumeResult> = try .post(path, body: EmptyBody())
        _ = try await api.send(req)
    }

    // MARK: - Address and key

    /// `POST /api/<provider>/connect`. The server asks the provider before it
    /// stores anything, so a wrong key fails here. Connecting again replaces
    /// what is stored.
    public func connect(_ details: ConnectionDetails) async throws {
        let entered = details.trimmed
        let path = "\(base)/connect"
        let req: APIRequest<EmptyPayload>
        switch provider {
        case .garmin:
            req = try .post(path, body: KeyBody(entered), maxRetries: 0)
        case .dawarich:
            req = try .post(path, body: AddressBody(entered), maxRetries: 0)
        case .nightscout:
            req = try .post(path, body: NightscoutBody(entered), maxRetries: 0)
        case .withings, .googleHealth, .oura, .polar, .strava, .fitbit:
            throw ConnectionUnsupported()
        }
        try await api.sendVoid(req)
    }

    /// `garminConnectSchema`.
    private struct KeyBody: Encodable {
        let apiKey: String
        let region: ConnectionDetails.Region
        let validityDays: Int?

        init(_ details: ConnectionDetails) {
            apiKey = details.key
            region = details.region
            validityDays = details.validityDays
        }
    }

    /// `dawarichConnectSchema`, a closed shape: one more field is a 422.
    private struct AddressBody: Encodable {
        let url: String
        let apiKey: String

        init(_ details: ConnectionDetails) {
            url = details.address
            apiKey = details.key
        }
    }

    /// `nightscoutConnectSchema`. Its `allowPrivateHost` is left out: the
    /// server ignores it, only its operator can allow a private address.
    private struct NightscoutBody: Encodable {
        let url: String
        let token: String

        init(_ details: ConnectionDetails) {
            url = details.address
            token = details.key
        }
    }

    // MARK: - The person's own app with the provider

    /// `PUT /api/<provider>/credentials`. Stored encrypted; no read ever
    /// returns the secret.
    public func saveCredentials(clientId: String, clientSecret: String) async throws {
        let req: APIRequest<EmptyPayload> = try .put(
            "\(base)/credentials",
            body: BYOCredentialsBody(clientId: clientId, clientSecret: clientSecret)
        )
        try await api.sendVoid(req)
    }

    /// `DELETE /api/<provider>/credentials`. The connection made with them
    /// ends too.
    public func deleteCredentials() async throws {
        let req: APIRequest<EmptyPayload> = .delete("\(base)/credentials")
        try await api.sendVoid(req)
    }

    // MARK: - Dawarich: the home place

    private struct PlacesPayload: Decodable {
        let places: [ConnectionPlace]
    }

    private struct HomeBody: Encodable {
        let homePlaceId: Int
    }

    /// `GET /api/dawarich/places`: the places to choose the home place from,
    /// read live from the person's instance.
    public func places() async throws -> [ConnectionPlace] {
        guard provider == .dawarich else { return [] }
        let req: APIRequest<PlacesPayload> = .get("\(base)/places")
        return try await api.send(req).places
    }

    private struct HomeAnswer: Decodable {
        let homePlaceId: Int?
    }

    /// `PATCH /api/dawarich/settings`: the home place the server stored. It
    /// measures the stored days again against it.
    public func saveHome(placeID: Int) async throws -> Int? {
        guard provider == .dawarich else { throw ConnectionUnsupported() }
        let req: APIRequest<HomeAnswer> = try .patch("\(base)/settings", body: HomeBody(homePlaceId: placeID), maxRetries: 0)
        return try await api.send(req).homePlaceId
    }

    // MARK: - Fitbit: the turndown

    /// The turndown and removal, read from the consolidated
    /// `GET /api/integrations/status` (the only read that carries them). `nil`
    /// for every other provider.
    public func fitbitState() async throws -> FitbitConsolidatedState? {
        guard provider == .fitbit else { return nil }
        let req: APIRequest<IntegrationsRetirementPayload> = .get("/api/integrations/status")
        return try await api.send(req).fitbitState
    }

    /// Clears the Fitbit removal note for this account (server 1.48.0,
    /// `POST /api/integrations/fitbit-removal-notice/dismiss`, idempotent).
    public func dismissFitbitRemovalNotice() async throws {
        guard provider == .fitbit else { return }
        let req: APIRequest<EmptyPayload> = try .post("/api/integrations/fitbit-removal-notice/dismiss", body: EmptyBody())
        try await api.sendVoid(req)
    }
}

/// The app asked for something this provider has no route for. A page never
/// offers it, so this is a mistake in the app and not a state to explain.
struct ConnectionUnsupported: Error {}
