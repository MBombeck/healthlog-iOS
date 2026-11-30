import Foundation

/// The email delivery channel (`/api/settings/email`, server 1.17.1; the
/// routes answer the app's bearer token as they answer the web's session).
///
/// - `GET  /api/settings/email`      `{ enabled, recipient, smtpConfigured }`
/// - `PUT  /api/settings/email`      `{ recipient, enabled }`, `{ saved }`;
///   400 when the operator configured no SMTP, 422 for a missing or
///   malformed address.
/// - `POST /api/settings/email/test` no body, `{ sent }`; 400 without SMTP,
///   without a channel or without an address; 502 with `meta.errorCode` and
///   `meta.smtpCode` when the mail server or the way to it failed.
///
/// The test runs exactly once (no retry on its 502), like the other channel
/// tests: the route allows five per five minutes.
public struct EmailChannelRepository: Sendable {
    public static let path = "/api/settings/email"
    public static let testPath = "/api/settings/email/test"

    private let api: APIClientProtocol

    public init(api: APIClientProtocol) {
        self.api = api
    }

    public func config() async throws -> EmailChannelConfig {
        let request: APIRequest<EmailChannelConfig> = .get(Self.path)
        return try await api.send(request)
    }

    public func save(recipient: String, enabled: Bool) async throws {
        let request: APIRequest<EmptyPayload> = try .put(
            Self.path,
            body: EmailChannelSaveBody(recipient: recipient, enabled: enabled)
        )
        try await api.sendVoid(request)
    }

    public func test() async throws -> NotificationChannelTestResult {
        let request: APIRequest<NotificationChannelTestResult> = try .post(
            Self.testPath,
            body: EmailChannelTestBody(),
            maxRetries: NotificationServicesRepository.channelTestMaxRetries
        )
        return try await api.send(request)
    }
}

/// The empty JSON body of the bodiless test POST.
private struct EmailChannelTestBody: Encodable {}
