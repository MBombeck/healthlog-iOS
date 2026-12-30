import Foundation

/// `GET /api/<provider>/status`, one shape for every ``ConnectionProvider``.
///
/// The routes agree on `connected` and `health`; everything else belongs to
/// one or a few of them and is optional, so a provider that does not send it
/// and a server that sends more both read fine.
///
/// **The connection state is `health` only.** The older ledger fields
/// (`state`, `lastError`, `tokenExpired`, `hasActivityScope`) are not read. A
/// server before v1.42.4 sends no `health`, and the surface then shows no
/// state line rather than a guess.
public struct ConnectionStatus: Codable, Sendable, Hashable {
    public let connected: Bool
    /// Withings and Google Health: the person's own app is stored. The key
    /// and address providers: something is stored.
    public let configured: Bool?
    /// Oura, Polar and Strava: an app to sign in with exists, the person's
    /// own or the server's.
    public let available: Bool?
    /// Oura, Polar and Strava: the person stored an app of their own.
    public let hasOwnCredentials: Bool?
    public let lastSyncedAt: Date?
    public let lastSuccessAt: Date?
    /// The server's unified connection state (v1.42.4+).
    public let health: ConnectionHealth?
    /// Garmin: when the key stops working.
    public let keyExpiry: ConnectionKeyExpiry?
    /// Dawarich: whether the home place is chosen. The place itself is not
    /// on the wire.
    public let homePlaceSet: Bool?

    public init(
        connected: Bool,
        configured: Bool? = nil,
        available: Bool? = nil,
        hasOwnCredentials: Bool? = nil,
        lastSyncedAt: Date? = nil,
        lastSuccessAt: Date? = nil,
        health: ConnectionHealth? = nil,
        keyExpiry: ConnectionKeyExpiry? = nil,
        homePlaceSet: Bool? = nil
    ) {
        self.connected = connected
        self.configured = configured
        self.available = available
        self.hasOwnCredentials = hasOwnCredentials
        self.lastSyncedAt = lastSyncedAt
        self.lastSuccessAt = lastSuccessAt
        self.health = health
        self.keyExpiry = keyExpiry
        self.homePlaceSet = homePlaceSet
    }

    private enum CodingKeys: String, CodingKey {
        case connected, configured, available, hasOwnCredentials, lastSyncedAt, lastSuccessAt
        case health, keyExpiry, homePlaceSet
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        connected = try c.decode(Bool.self, forKey: .connected)
        configured = try c.decodeIfPresent(Bool.self, forKey: .configured)
        available = try c.decodeIfPresent(Bool.self, forKey: .available)
        hasOwnCredentials = try c.decodeIfPresent(Bool.self, forKey: .hasOwnCredentials)
        lastSyncedAt = try c.decodeIfPresent(Date.self, forKey: .lastSyncedAt)
        lastSuccessAt = try c.decodeIfPresent(Date.self, forKey: .lastSuccessAt)
        health = ConnectionHealth.tolerant(from: c, forKey: .health)
        keyExpiry = try? c.decodeIfPresent(ConnectionKeyExpiry.self, forKey: .keyExpiry)
        homePlaceSet = try? c.decodeIfPresent(Bool.self, forKey: .homePlaceSet)
    }

    /// The most recent successful fetch: the connection's own time, else the
    /// ledger's, else the one in `health` (Dawarich sends only that).
    public var lastSync: Date? {
        lastSyncedAt ?? lastSuccessAt ?? health?.lastSuccessAt
    }

    /// Whether the person stored an app of their own with the provider.
    public func hasOwnApp(with provider: ConnectionProvider) -> Bool {
        guard case let .signIn(sharedApp) = provider.setup else { return false }
        return (sharedApp ? hasOwnCredentials : configured) ?? false
    }

    /// Whether the server has an app to start the sign-in with. A server that
    /// does not say counts as yes: the sign-in then explains itself.
    public func canSignIn(with provider: ConnectionProvider) -> Bool {
        guard case let .signIn(sharedApp) = provider.setup else { return false }
        return (sharedApp ? available : configured) ?? true
    }
}

/// When a pasted key stops working, as the server resolved it
/// (`keyExpiry` of `GET /api/garmin/status`).
public struct ConnectionKeyExpiry: Codable, Sendable, Hashable {
    /// `ok`, `expiring` (a week ahead), `expired`, `unknown`, or a word this
    /// build does not know.
    public let state: String
    public let expiresAt: Date?

    public init(state: String, expiresAt: Date?) {
        self.state = state
        self.expiresAt = expiresAt
    }

    /// A new key is needed now or within days.
    public var needsNewKey: Bool {
        state == "expiring" || state == "expired"
    }
}

/// What a connection page is about right now. One answer for every provider,
/// so no page works it out for itself.
public enum ConnectionStage: Sendable, Equatable {
    /// Nothing read yet.
    case loading
    /// The provider turned its interface off (Fitbit).
    case retired
    case connected
    /// A sign-in needs the person's own app with the provider first.
    case needsOwnApp
    case signIn
    /// The address and key form.
    case details

    public init(provider: ConnectionProvider, status: ConnectionStatus?, isRetired: Bool = false) {
        if isRetired {
            self = .retired
        } else if let status {
            if status.connected {
                self = .connected
            } else if !provider.usesSignIn {
                self = .details
            } else {
                self = status.canSignIn(with: provider) ? .signIn : .needsOwnApp
            }
        } else {
            self = .loading
        }
    }
}

/// A place on the person's Dawarich instance (`GET /api/dawarich/places`).
public struct ConnectionPlace: Codable, Sendable, Hashable, Identifiable {
    public let id: Int
    public let name: String

    public init(id: Int, name: String) {
        self.id = id
        self.name = name
    }
}

/// `PUT /api/<provider>/credentials` body — the user's OAuth client id + secret.
/// `Codable` (not just `Encodable`) so tests can round-trip the wire body. Maps
/// 1:1 onto the server `*CredentialsSchema` (`{ clientId, clientSecret }`).
public struct BYOCredentialsBody: Codable, Sendable {
    public let clientId: String
    public let clientSecret: String

    public init(clientId: String, clientSecret: String) {
        self.clientId = clientId
        self.clientSecret = clientSecret
    }
}

/// The live connection test every provider's `test` route answers:
/// `{ ok, latencyMs }`. `latencyMs` is tolerant (absent → `nil`).
public struct ConnectionTestResult: Codable, Sendable, Hashable {
    public let ok: Bool
    public let latencyMs: Int?

    public init(ok: Bool, latencyMs: Int? = nil) {
        self.ok = ok
        self.latencyMs = latencyMs
    }

    private enum CodingKeys: String, CodingKey {
        case ok, latencyMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        latencyMs = try c.decodeIfPresent(Int.self, forKey: .latencyMs)
    }
}
