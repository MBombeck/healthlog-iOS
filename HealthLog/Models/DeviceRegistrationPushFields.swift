import Foundation

// **The fields this device adds to `POST /api/devices` on its own behalf.**
//
// Kept apart from ``DeviceRegistration`` so the body's other additions (the
// per-Activity tokens of #188) and these merge without touching each other:
// ``DeviceRegistration`` holds one optional value of this type and encodes it
// into the same JSON object.
//
// - `medicationDelivery` (#179): who delivers this device's medication
//   reminders. Omitted until the device has decided, so a body built before
//   the first evaluation, or by 1.6, says nothing (the server reads `null`).
// - `pushKey` (#191): as soon as the server seals (it reports
//   `envelopeVersions`), through the relay or with its own APNs key.
// - `relayConsent`, `relayBinding` (#190 5.2): only after the person turned
//   the relay on, and the withdrawal after turning it off.
// - The Live Activity proof (#190 5.4) is not part of this type: it rides
//   inside each `liveActivityTokens[]` entry (``RelayActivityProof``).

/// Per-device medication reminder delivery (#179).
public enum DeviceMedicationDelivery: String, Codable, Sendable, Equatable {
    /// This device plans the reminders itself; the server sends it none.
    case client
    /// This device has no local reminders; the server delivers them.
    case server
}

/// The device's answer, including the explicit "not me".
public enum DeviceMedicationDeliveryReport: Sendable, Equatable {
    case delivery(DeviceMedicationDelivery)
    /// This device does not remind (an iPad next to an active iPhone): sent as
    /// `null`, so the account setting and the other device decide.
    case none

    /// The rule, from what the device already knows.
    ///
    /// - A device that does not plan local reminders at all reports `null`:
    ///   asking the server for pushes would duplicate the phone's reminders.
    /// - A device that plans and delivers them reports `client`, with the
    ///   relay on too, and says how far its plan reaches
    ///   (``DeviceLocalRunway``): past that instant the server reminds.
    /// - A device that would plan but delivers nothing (no permission, no
    ///   armed medication, a runway cut short) reports `server`: the server's
    ///   reminders then reach it directly or through the relay, which is the
    ///   server-reminder mode of #190 5.6.
    public static func decide(plansLocally: Bool, deliversLocally: Bool) -> DeviceMedicationDeliveryReport {
        guard plansLocally else { return .none }
        return .delivery(deliversLocally ? .client : .server)
    }

    var wireValue: String? {
        switch self {
        case let .delivery(value): value.rawValue
        case .none: nil
        }
    }
}

/// **`localRunwayUntil` (contract 1.3): how long this device reminds itself.**
///
/// The server stays quiet for a `client` device until this instant and takes
/// over after it; without the field it takes over 72 hours after it last
/// heard from the device. So a `client` device always names its reach: the
/// end of the shortest cut-short runway, or the server's bound of 14 days
/// when every reminder rides a repeating trigger. A device that does not
/// remind locally sends `null`, which clears a value it sent before.
public enum DeviceLocalRunway {
    /// The server refuses more than 14 days ahead; an hour of room for a
    /// clock that runs ahead.
    public static let maximumAhead: TimeInterval = 14 * 24 * 60 * 60 - 60 * 60

    /// `nil`: say nothing (undecided). `.some(nil)`: `null`.
    public static func value(report: DeviceMedicationDeliveryReport?, coverageEnd: Date?, now: Date) -> Date?? {
        guard let report else { return nil }
        guard report == .delivery(.client) else { return .some(nil) }
        let bound = now.addingTimeInterval(maximumAhead)
        return .some(max(now, min(coverageEnd ?? bound, bound)))
    }
}

/// `pushKey`: the device's X25519 key for the envelope (#191, final names).
public struct RelayPushKey: Codable, Sendable, Equatable {
    public let v: Int
    public let suites: [Int]
    /// Raw 32 bytes, unpadded base64url.
    public let publicKey: String

    public init(publicKey: String) {
        v = 1
        suites = [1]
        self.publicKey = publicKey
    }
}

/// `relayBinding`: the signed binding statement (`hl-bind-v1`).
public struct RelayBindingStatement: Codable, Sendable, Equatable {
    public struct Statement: Codable, Sendable, Equatable {
        public let instanceId: String
        public let tokenTag: String
        public let kind: String
        public let seq: Int64
        public let iat: Int64
    }

    /// Ed25519, unpadded base64url.
    public let bindingKey: String
    public let statement: Statement
    public let signature: String
}

/// `relayConsent`: the person's answer and the consent text it was given to.
/// `granted: false` withdraws the relay; the push key stays.
public struct RelayConsentRecord: Codable, Sendable, Equatable {
    public let granted: Bool
    public let textVersion: String

    public init(granted: Bool, textVersion: String) {
        self.granted = granted
        self.textVersion = textVersion
    }
}

/// The relay part of one `liveActivityTokens[]` entry (`hl-activity-v1`).
/// The entry itself (`token`, `medicationId`, `slotInstant`) belongs to the
/// per-Activity token list of #188; this adds `statement` and `signature` to
/// it, and nothing else. Without it the server sends no `end` through the
/// relay.
public struct RelayActivityProof: Codable, Sendable, Equatable {
    public struct Statement: Codable, Sendable, Equatable {
        public let instanceId: String
        public let tokenTag: String
        public let laTokenTag: String
        public let iat: Int64
    }

    public let statement: Statement
    public let signature: String

    private enum CodingKeys: String, CodingKey { case statement, signature }

    /// Writes `statement` and `signature` into the entry's own object.
    public func encode(into encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(statement, forKey: .statement)
        try container.encode(signature, forKey: .signature)
    }
}

/// `liveActivityConsent` (`hl-la-consent-v1`): the separate consent to Live
/// Activity start and update over the relay. The relay and Apple then see
/// when a dose is due; the content state never carries a name.
public struct RelayLiveActivityConsent: Codable, Sendable, Equatable {
    public let textVersion: String
    public let iat: Int64
    public let signature: String
}

/// `liveActivityWithdraw` (`hl-la-withdraw-v1`).
public struct RelayLiveActivityWithdraw: Codable, Sendable, Equatable {
    public let iat: Int64
    public let signature: String
}

/// `liveActivityStart` (`hl-la-start-v1`): the push-to-start token of
/// ``HealthLogDoseAttributes``, signed at least every 30 days.
public struct RelayLiveActivityStart: Codable, Sendable, Equatable {
    public struct Statement: Codable, Sendable, Equatable {
        public let instanceId: String
        public let tokenTag: String
        public let laTokenTag: String
        public let iat: Int64
    }

    public let token: String
    public let statement: Statement
    public let signature: String
}

/// One `liveActivityTokens[]` entry for an Activity the relay started:
/// `relayStart: true`; the proof lets the relay update and end it.
///
/// Server 1.49.0: once the app knows which dose the Activity shows (from
/// `push.device.liveActivityStarted`, the server's own words), the entry
/// carries that `medicationId` and `slotInstant` too, so the server matches
/// the Activity to its dose without guessing. Until then it has neither.
///
/// Server 1.50 (#196): an Activity whose attributes carry a start id (`s`)
/// reports it as `startId`, exactly as read; the server then names the dose
/// from its own record of that start. An Activity of an older relay (no `s`)
/// goes without it, as before.
public struct RelayStartedActivityToken: Encodable, Sendable, Equatable {
    /// A relay update or end needs a statement younger than 12 hours less 5
    /// minutes (contract 1.6); after eleven the entry counts as changed, so
    /// the registration goes out again with a fresh one.
    public static let proofRefresh: TimeInterval = 11 * 60 * 60

    public let token: String
    public let relayStart = true
    public var medicationId: String?
    public var slotInstant: Date?
    public var startId: String?
    public var proof: RelayActivityProof?

    public init(
        token: String,
        medicationId: String? = nil,
        slotInstant: Date? = nil,
        startId: String? = nil,
        proof: RelayActivityProof?
    ) {
        self.token = token
        self.medicationId = medicationId
        self.slotInstant = slotInstant
        self.startId = startId
        self.proof = proof
    }

    private enum CodingKeys: String, CodingKey { case token, relayStart, medicationId, slotInstant, startId }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(token, forKey: .token)
        try container.encode(relayStart, forKey: .relayStart)
        try container.encodeIfPresent(medicationId, forKey: .medicationId)
        try container.encodeIfPresent(slotInstant, forKey: .slotInstant)
        try container.encodeIfPresent(startId, forKey: .startId)
        try proof?.encode(into: encoder)
    }

    /// This entry's part of the registration dedup key: the token, the dose
    /// once known, the start id, and the eleven-hour span its statement was
    /// signed in. Never the signature or the exact time. Without a start id
    /// the part is the one of earlier builds.
    public var fingerprintPart: String {
        let dose = medicationId.map { "\($0)@\(slotInstant.map { String(Int($0.timeIntervalSince1970)) } ?? "-")" } ?? "-"
        let span = proof.map { String($0.statement.iat / Int64(Self.proofRefresh)) } ?? "-"
        let base = "\(token):\(dose):\(span)"
        return startId.map { "\(base):s\($0)" } ?? base
    }
}

/// What the body says about the envelope and the relay.
public enum DevicePushKeyPart: Sendable, Equatable {
    /// The device's key, because the server seals (relay or its own APNs key).
    case key(RelayPushKey)
    /// `pushKey: null`: the server stopped sealing, or the device signed out.
    case withdrawn
}

/// Everything this device adds to the body, encoded into the same object.
public struct DeviceRegistrationPushFields: Sendable, Equatable {
    public var medicationDelivery: DeviceMedicationDeliveryReport?
    /// `.some(nil)` sends `localRunwayUntil: null` (``DeviceLocalRunway``).
    public var localRunwayUntil: Date??
    public var pushKey: DevicePushKeyPart?
    public var relayConsent: RelayConsentRecord?
    /// Only when the person turned the relay on; never on its own (#190 §4).
    public var relayBinding: RelayBindingStatement?
    public var liveActivityConsent: RelayLiveActivityConsent?
    public var liveActivityWithdraw: RelayLiveActivityWithdraw?
    /// `.some(nil)` sends `liveActivityStart: null` (the token is withdrawn).
    public var liveActivityStart: RelayLiveActivityStart??
    /// Joined into `liveActivityTokens[]` by ``DeviceRegistration``.
    public var relayStartedActivities: [RelayStartedActivityToken] = []

    public init(
        medicationDelivery: DeviceMedicationDeliveryReport? = nil,
        pushKey: DevicePushKeyPart? = nil,
        relayConsent: RelayConsentRecord? = nil,
        relayBinding: RelayBindingStatement? = nil
    ) {
        self.medicationDelivery = medicationDelivery
        self.pushKey = pushKey
        self.relayConsent = relayConsent
        self.relayBinding = relayBinding
    }

    public var isEmpty: Bool {
        medicationDelivery == nil && localRunwayUntil == nil && pushKey == nil && relayConsent == nil && relayBinding == nil
            && liveActivityConsent == nil && liveActivityWithdraw == nil && liveActivityStart == nil
            && relayStartedActivities.isEmpty
    }

    /// This body as the next attempt builds it once the server answered 2xx:
    /// the parts sent only while they are due (a binding, the relay consent's
    /// withdrawal, the key's withdrawal, the Live Activity consent, its
    /// withdrawal and its start statement) are gone, the standing parts stay.
    /// A post right after such a one that carries nothing new is dropped by
    /// its fingerprint (``NotificationService/SentRegistration``).
    public var afterAcceptance: DeviceRegistrationPushFields {
        var next = self
        next.relayBinding = nil
        if relayConsent?.granted == false { next.relayConsent = nil }
        if pushKey == .withdrawn { next.pushKey = nil }
        next.liveActivityConsent = nil
        next.liveActivityWithdraw = nil
        next.liveActivityStart = nil
        return next
    }

    /// Part of the registration dedup key; empty when nothing is added, so an
    /// installation without either keeps its fingerprint. Signatures and
    /// times stay out, so an unchanged registration is not posted again. Two
    /// exceptions: the local runway counts by its day, and a Live Activity
    /// consent by its `iat`, because it is only in the body while it is due
    /// and a second one must not be mistaken for the first.
    public var fingerprint: String {
        guard !isEmpty else { return "" }
        let delivery = medicationDelivery.map { $0.wireValue ?? "null" } ?? "-"
        let key = switch pushKey {
        case let .key(value): value.publicKey
        case .withdrawn: "null"
        case nil: "-"
        }
        let consent = relayConsent.map { "\($0.granted):\($0.textVersion)" } ?? "-"
        let binding = relayBinding.map { "b\($0.statement.seq)" } ?? "-"
        let liveActivity = [
            liveActivityConsent.map { "c\($0.textVersion)@\($0.iat)" } ?? "",
            liveActivityWithdraw == nil ? "" : "w",
            liveActivityStart.map { $0?.statement.laTokenTag ?? "null" } ?? "",
            relayStartedActivities.map(\.fingerprintPart).joined(separator: ",")
        ].joined(separator: "/")
        let base = "md=\(delivery);pk=\(key);rc=\(consent);rb=\(binding);la=\(liveActivity)"
        // Only when sent, so a registration without it keeps its fingerprint.
        guard let localRunwayUntil else { return base }
        let day = localRunwayUntil.map { String(Int($0.timeIntervalSince1970 / 86400)) } ?? "null"
        return base + ";lr=\(day)"
    }

    private enum CodingKeys: String, CodingKey {
        case medicationDelivery, localRunwayUntil, pushKey, relayConsent, relayBinding
        case liveActivityConsent, liveActivityWithdraw, liveActivityStart
    }

    public func encode(into encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let medicationDelivery {
            // Explicit `null` for "not me"; absent until decided.
            try container.encode(medicationDelivery.wireValue, forKey: .medicationDelivery)
        }
        switch localRunwayUntil {
        case let .some(.some(until)):
            try container.encode(until.formatted(.iso8601), forKey: .localRunwayUntil)
        case .some(.none): try container.encodeNil(forKey: .localRunwayUntil)
        case nil: break
        }
        switch pushKey {
        case let .key(value): try container.encode(value, forKey: .pushKey)
        case .withdrawn: try container.encodeNil(forKey: .pushKey)
        case nil: break
        }
        try container.encodeIfPresent(relayConsent, forKey: .relayConsent)
        try container.encodeIfPresent(relayBinding, forKey: .relayBinding)
        try container.encodeIfPresent(liveActivityConsent, forKey: .liveActivityConsent)
        try container.encodeIfPresent(liveActivityWithdraw, forKey: .liveActivityWithdraw)
        if let liveActivityStart {
            try container.encode(liveActivityStart, forKey: .liveActivityStart)
        }
    }
}
