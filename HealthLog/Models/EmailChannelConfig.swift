import Foundation

/// `GET /api/settings/email` (server `EmailChannelResponse`): the account's
/// address and opt-in, and whether this instance can send mail at all.
///
/// The SMTP transport is the operator's; only the address is the person's.
/// `smtpConfigured` is an instance fact: while it is false nothing saved
/// here could ever be delivered and the server refuses a save with 400, so
/// the app offers no way into the channel. An account that never saved one
/// reads `{ enabled: false, recipient: "" }`.
public struct EmailChannelConfig: Decodable, Sendable, Equatable {
    public var enabled: Bool
    /// The saved address; empty when none.
    public var recipient: String
    /// Whether the operator configured SMTP. Missing or mistyped reads as
    /// `false`: no way in is the safe side.
    public var smtpConfigured: Bool

    public init(enabled: Bool, recipient: String, smtpConfigured: Bool) {
        self.enabled = enabled
        self.recipient = recipient
        self.smtpConfigured = smtpConfigured
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, recipient, smtpConfigured
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? container.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
        recipient = (try? container.decodeIfPresent(String.self, forKey: .recipient)) ?? ""
        smtpConfigured = (try? container.decodeIfPresent(Bool.self, forKey: .smtpConfigured)) ?? false
    }
}

/// `PUT /api/settings/email` (server `EmailChannelPutRequest`, the full
/// shape): both fields, so the stored address and the switch never drift.
/// `recipient` may be empty only while `enabled` is false; the server
/// answers 422 otherwise.
struct EmailChannelSaveBody: Encodable, Sendable, Equatable {
    let recipient: String
    let enabled: Bool
}
