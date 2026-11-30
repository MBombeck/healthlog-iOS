import Foundation

// #193 (server 1.50.0) — the emergency card in Apple Wallet.
//
// `emergencyCard.wallet.apple` on `GET /api/auth/me` (and the same object on
// `GET /api/emergency-card/wallet/apple`) is resolved by the server for the
// record on screen. The app renders it as sent and never recomputes it. Every
// server enum here decodes leniently: a word this build does not know lands
// on `unknown`, never on a thrown decode (schema `EmergencyWalletApple`).

/// An item frozen on the pass at creation. 1.50 added `NAME`; later servers
/// may add more.
public enum EmergencyCardField: String, Sendable, Equatable, CaseIterable, TolerantServerEnum {
    case name = "NAME"
    case bloodType = "BLOOD_TYPE"
    case allergies = "ALLERGIES"
    case conditions = "CONDITIONS"
    case medications = "MEDICATIONS"
    case pregnancy = "PREGNANCY"
    case implants = "IMPLANTS"
    case contacts = "CONTACTS"
    case advanceDirective = "ADVANCE_DIRECTIVE"
    case organDonor = "ORGAN_DONOR"
    case note = "NOTE"
    case dateOfBirth = "DATE_OF_BIRTH"
    case unknown

    public static let unknownFallback = EmergencyCardField.unknown
    public static let wireVocabulary: StaticString = "emergency card field"
}

/// The record's pass without its secrets (`EmergencyWalletPassSummary`).
public struct EmergencyWalletPass: Decodable, Sendable, Equatable {
    public enum State: String, Sendable, Equatable, TolerantServerEnum {
        case live
        /// Withdrawn: its link answers 404, the download is the withdrawn version.
        case voided
        /// Past `expiresAt`; Wallet greys it out itself.
        case expired
        case unknown

        public static let unknownFallback = State.unknown
        public static let wireVocabulary: StaticString = "wallet pass state"
    }

    public enum VoidReason: String, Sendable, Equatable, TolerantServerEnum {
        case owner
        case credentialReset = "credential_reset"
        case handover
        case guardianLost = "guardian_lost"
        case accountDeletion = "account_deletion"
        case unknown

        public static let unknownFallback = VoidReason.unknown
        public static let wireVocabulary: StaticString = "wallet pass void reason"
    }

    public static let defaultDownloadPath = "/api/emergency-card/wallet/apple/pass"

    public let serialNumber: String
    public let state: State
    public let fields: [EmergencyCardField]
    /// When the pass's content last changed. `nil` only when the server sent
    /// a time this build cannot read; such a pass is never replaced.
    public let contentChangedAt: Date?
    public let voidReason: VoidReason?
    public let downloadPath: String

    public init(
        serialNumber: String,
        state: State,
        fields: [EmergencyCardField] = [],
        contentChangedAt: Date?,
        voidReason: VoidReason? = nil,
        downloadPath: String = EmergencyWalletPass.defaultDownloadPath
    ) {
        self.serialNumber = serialNumber
        self.state = state
        self.fields = fields
        self.contentChangedAt = contentChangedAt
        self.voidReason = voidReason
        self.downloadPath = downloadPath
    }

    private enum CodingKeys: String, CodingKey {
        case serialNumber, state, fields, contentChangedAt, voidReason, downloadPath
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        serialNumber = try container.decode(String.self, forKey: .serialNumber)
        state = (try? container.decode(State.self, forKey: .state)) ?? .unknown
        fields = (try? container.decodeLossyArray(EmergencyCardField.self, forKey: .fields)) ?? []
        let changed = try? container.decodeIfPresent(String.self, forKey: .contentChangedAt)
        contentChangedAt = changed.flatMap(EmergencyWalletDate.parse)
        voidReason = try? container.decodeIfPresent(VoidReason.self, forKey: .voidReason)
        let path = try? container.decodeIfPresent(String.self, forKey: .downloadPath)
        downloadPath = path.flatMap { $0.hasPrefix("/api/") ? $0 : nil } ?? Self.defaultDownloadPath
    }
}

/// `emergencyCard.wallet.apple` (schema `EmergencyWalletApple`).
public struct EmergencyWalletApple: Decodable, Sendable, Equatable {
    public enum Reason: String, Sendable, Equatable, TolerantServerEnum {
        case ok
        case signerOff = "signer_off"
        case relayNotReady = "relay_not_ready"
        case noHttpsOrigin = "no_https_origin"
        case apiDisabled = "api_disabled"
        case notAllowed = "not_allowed"
        case unknown

        public static let unknownFallback = Reason.unknown
        public static let wireVocabulary: StaticString = "wallet availability reason"
    }

    /// `state` (features key `profile.emergency-card-apple-wallet-state`):
    /// `reason` resolved for rendering. A word this build does not know is
    /// treated as unavailable.
    public enum State: String, Sendable, Equatable, TolerantServerEnum {
        case available
        /// Signed over the push relay, which this server has not switched on.
        case relayOff = "relay_off"
        /// The relay is on but does not sign yet.
        case relayNotReady = "relay_not_ready"
        case notConfigured = "not_configured"
        case noHttpsOrigin = "no_https_origin"
        case apiDisabled = "api_disabled"
        case notAllowed = "not_allowed"
        case unknown

        public static let unknownFallback = State.unknown
        public static let wireVocabulary: StaticString = "wallet availability state"
    }

    /// `relayAction`, only with `relay_off`, by the caller's own role.
    public enum RelayAction: String, Sendable, Equatable, TolerantServerEnum {
        /// The caller is an admin and can switch the relay on (on the web).
        case enable
        /// The caller asks the server's admin.
        case askAdmin = "ask_admin"
        case unknown

        public static let unknownFallback = RelayAction.unknown
        public static let wireVocabulary: StaticString = "wallet relay action"
    }

    public static let defaultCreatePath = "/emergency-card#wallet"

    public let available: Bool
    public let reason: Reason
    /// The Pass Type ID the server signs under; `nil` when no signer is set up.
    public let passTypeIdentifier: String?
    public let createPath: String
    public let pass: EmergencyWalletPass?
    /// `nil` when the server does not send it (before the state key).
    public let state: State?
    public let relayAction: RelayAction?
    /// The caller said no to the relay prompt: never prompt unasked.
    public let relayHintDismissed: Bool

    public init(
        available: Bool,
        reason: Reason,
        passTypeIdentifier: String?,
        createPath: String = EmergencyWalletApple.defaultCreatePath,
        pass: EmergencyWalletPass?,
        state: State? = nil,
        relayAction: RelayAction? = nil,
        relayHintDismissed: Bool = false
    ) {
        self.available = available
        self.reason = reason
        self.passTypeIdentifier = passTypeIdentifier
        self.createPath = createPath
        self.pass = pass
        self.state = state
        self.relayAction = relayAction
        self.relayHintDismissed = relayHintDismissed
    }

    private enum CodingKeys: String, CodingKey {
        case available, reason, passTypeIdentifier, createPath, pass, state, relayAction, relayHintDismissed
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        available = (try? container.decode(Bool.self, forKey: .available)) ?? false
        reason = (try? container.decode(Reason.self, forKey: .reason)) ?? .unknown
        let typeIdentifier = try? container.decodeIfPresent(String.self, forKey: .passTypeIdentifier)
        passTypeIdentifier = typeIdentifier.flatMap { $0.isEmpty ? nil : $0 }
        let path = try? container.decodeIfPresent(String.self, forKey: .createPath)
        createPath = path.flatMap { $0.hasPrefix("/") && !$0.hasPrefix("//") ? $0 : nil } ?? Self.defaultCreatePath
        // A pass this build cannot read is no pass: the card then says
        // nothing about it rather than failing the whole block.
        pass = try? container.decodeIfPresent(EmergencyWalletPass.self, forKey: .pass)
        state = try? container.decodeIfPresent(State.self, forKey: .state)
        relayAction = try? container.decodeIfPresent(RelayAction.self, forKey: .relayAction)
        relayHintDismissed = (try? container.decode(Bool.self, forKey: .relayHintDismissed)) ?? false
    }
}

public extension EmergencyWalletApple {
    /// The same answer after the caller's "no" was recorded on the server.
    func withRelayHintDismissed() -> EmergencyWalletApple {
        EmergencyWalletApple(
            available: available,
            reason: reason,
            passTypeIdentifier: passTypeIdentifier,
            createPath: createPath,
            pass: pass,
            state: state,
            relayAction: relayAction,
            relayHintDismissed: true
        )
    }
}

/// `GET /api/auth/me`, read only for `emergencyCard.wallet.apple`. `apple`
/// is `nil` when the block is missing, `null` or unreadable (an older server
/// or one rendered without a request): then the app shows nothing.
public struct AuthMeEmergencyCard: Decodable, Sendable, Equatable {
    public let apple: EmergencyWalletApple?

    public init(apple: EmergencyWalletApple?) {
        self.apple = apple
    }

    private enum CodingKeys: String, CodingKey { case emergencyCard }
    private struct Block: Decodable { let wallet: Wallet? }
    private struct Wallet: Decodable { let apple: EmergencyWalletApple? }

    public init(from decoder: any Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        let block = try? container?.decodeIfPresent(Block.self, forKey: .emergencyCard)
        apple = block?.wallet?.apple
    }
}

/// `GET /api/emergency-card/wallet/apple` (`EmergencyWalletAppleStatus.data`),
/// read for a managed profile the guardian has on screen.
public struct EmergencyWalletStatusAnswer: Decodable, Sendable, Equatable {
    public let apple: EmergencyWalletApple?

    private enum CodingKeys: String, CodingKey { case apple }

    public init(from decoder: any Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        apple = try? container?.decodeIfPresent(EmergencyWalletApple.self, forKey: .apple)
    }
}

/// The server's timestamps, with or without fractional seconds.
enum EmergencyWalletDate {
    static func parse(_ raw: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: raw) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }
}
