import Foundation

/// Whose card is on screen, as far as the Wallet pass is concerned (#193):
/// the owner's own record, a managed profile the caller is guardian of, or a
/// record the caller may not make a pass for (a delegate on an adult's record).
public enum EmergencyWalletRecord: Sendable, Equatable {
    case owner
    case guardian
    case other

    /// The record from the selected grant: none selected is the owner.
    static func from(active: AccountAccessEntry?) -> EmergencyWalletRecord {
        guard let active else { return .owner }
        return active.isGuardianOfManagedProfile ? .guardian : .other
    }
}

/// What `GET <downloadPath>` answered.
public enum EmergencyWalletPassDownload: Sendable, Equatable {
    /// The signed `.pkpass` and the version `HL-Wallet-State` names. The bytes
    /// go straight to PassKit and are never stored.
    case pass(Data, state: EmergencyWalletPass.State)
    /// 503 `emergency-card.wallet.signer_unavailable`: ask again after
    /// `retryAfter` seconds and keep the installed pass.
    case signerUnavailable(retryAfter: TimeInterval)
    /// 404 `emergency-card.wallet.none`: the record has no pass on the server.
    case gone
}

/// The two reads of the Wallet card. A seam so the store's rules are tested
/// without a network.
public protocol EmergencyWalletTransport: Sendable {
    /// `emergencyCard.wallet.apple` for the record on screen; `nil` when the
    /// server says nothing about it.
    func status(for record: EmergencyWalletRecord) async throws -> EmergencyWalletApple?
    func downloadPass(path: String) async throws -> EmergencyWalletPassDownload
    /// `POST /api/emergency-card/wallet/apple/relay-hint` `{ dismissed: true }`:
    /// the caller said no to the relay prompt. Idempotent, per person.
    func dismissRelayHint() async throws
    /// `POST /api/emergency-card/wallet/apple/ready-push/dismiss` (#193,
    /// HealthLog#1587): the "ready for Wallet" push was swiped away. No body,
    /// idempotent, per person; nothing is kept on the device.
    func dismissReadyPush() async throws
}

/// A download that hands back the 404 and 503 answers with their headers
/// instead of throwing them, so `Retry-After` survives.
protocol EmergencyWalletRawDownloading: Sendable {
    func downloadKeepingStatuses(_ request: APIRequest<Data>, keep statuses: Set<Int>) async throws -> (Data, HTTPURLResponse)
}

extension APIClient: EmergencyWalletRawDownloading {
    func downloadKeepingStatuses(_ request: APIRequest<Data>, keep statuses: Set<Int>) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await executeSharingAuthMe(request)
        if statuses.contains(response.statusCode) { return (data, response) }
        try ensureSuccess(response: response, data: data)
        return (data, response)
    }
}

/// The live reads over the app's client (Bearer, pinning, the record selector).
public struct EmergencyWalletRepository: EmergencyWalletTransport {
    static let statusPath = "/api/emergency-card/wallet/apple"
    static let relayHintPath = "/api/emergency-card/wallet/apple/relay-hint"
    static let readyPushDismissPath = "/api/emergency-card/wallet/apple/ready-push/dismiss"
    /// The server's floor for `Retry-After` on this route.
    static let defaultRetryAfter: TimeInterval = 60

    private let api: APIClientProtocol

    public init(api: APIClientProtocol) {
        self.api = api
    }

    public func status(for record: EmergencyWalletRecord) async throws -> EmergencyWalletApple? {
        switch record {
        case .owner:
            // The shared `/api/auth/me` snapshot: no extra round trip.
            let request: APIRequest<AuthMeEmergencyCard> = .get("/api/auth/me")
            return try await api.send(request).apple
        case .guardian:
            // `/api/auth/me` never carries the record selector, so a managed
            // profile reads the same object from its own route, which does.
            let request: APIRequest<EmergencyWalletStatusAnswer> = .get(Self.statusPath)
            return try await api.send(request).apple
        case .other:
            return nil
        }
    }

    public func downloadPass(path: String) async throws -> EmergencyWalletPassDownload {
        // One attempt: a 503 is answered by waiting `Retry-After`, not by
        // the transport's backoff.
        let request = APIRequest<Data>(method: .get, path: path, maxRetries: 0)
        let (data, response): (Data, HTTPURLResponse)
        if let raw = api as? EmergencyWalletRawDownloading {
            (data, response) = try await raw.downloadKeepingStatuses(request, keep: [404, 503])
        } else {
            do {
                (data, response) = try await api.download(request)
            } catch let HLError.server(status, _, _) where status == 404 {
                return .gone
            } catch let HLError.server(status, _, _) where status == 503 {
                return .signerUnavailable(retryAfter: Self.defaultRetryAfter)
            }
        }
        return Self.answer(data: data, response: response)
    }

    private struct RelayHintBody: Encodable {
        let dismissed = true
    }

    public func dismissRelayHint() async throws {
        let request: APIRequest<EmptyResponse> = try .post(Self.relayHintPath, body: RelayHintBody())
        _ = try await api.send(request)
    }

    public func dismissReadyPush() async throws {
        let request = APIRequest<EmptyResponse>(method: .post, path: Self.readyPushDismissPath)
        _ = try await api.send(request)
    }

    static func answer(data: Data, response: HTTPURLResponse) -> EmergencyWalletPassDownload {
        switch response.statusCode {
        case 404:
            return .gone
        case 503:
            return .signerUnavailable(retryAfter: retryAfter(response))
        default:
            let state = response.value(forHTTPHeaderField: "HL-Wallet-State")
                .map { EmergencyWalletPass.State(wireValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) } ?? .live
            return .pass(data, state: state)
        }
    }

    /// `Retry-After` in seconds, at least the server's floor; the HTTP date
    /// form and anything unreadable fall back to the floor.
    static func retryAfter(_ response: HTTPURLResponse) -> TimeInterval {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After"),
              let seconds = TimeInterval(raw.trimmingCharacters(in: .whitespaces)), seconds > 0 else
        {
            return defaultRetryAfter
        }
        return min(max(seconds, 1), 3600)
    }
}
