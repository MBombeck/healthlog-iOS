import Foundation

// **#190 5.1 (2), final names in #191 — what `/api/auth/me` says.**
//
// `push.relay` names the operator's offer, the sealing keys and parameters;
// `push.device` is this device's own state, resolved by the server from
// `X-Device-Id` (the same block `POST /api/devices` answers with).
// Tolerant like every capability decode: a missing or odd field means "not
// offered", never a thrown decode. The app gates on these fields only, never
// on a server version.

public struct RelayCapability: Sendable, Equatable {
    public enum State: String, Sendable {
        case ok
        case degraded
        case down
        case off
    }

    public enum DeviceRelayState: String, Sendable {
        case none
        case bound
        case rebindNeeded = "rebind_needed"
        case conflict
    }

    /// `push.relay.operatorDecision` (contract 1.7): whether the server's
    /// admin answered "send pushes through the relay?".
    public enum OperatorDecision: String, Sendable {
        case undecided
        case on
        case off
    }

    public enum IntakeSync: String, Sendable {
        case ok
        case degraded
    }

    /// Why the intake sync is not `ok` (`push.device.intakeSync.reason`).
    public enum IntakeSyncReason: String, Sendable {
        /// The relay does not deliver to this device.
        case relay
        /// A dose recorded elsewhere did not reach this device.
        case intakeRecordedDropped = "intake_recorded_dropped"
        /// A reminder's delivery was not confirmed by this device.
        case alertUnconfirmed = "alert_unconfirmed"
    }

    public enum Transport: String, Sendable {
        case relay
        case direct
        case none
    }

    /// `push.device`: the server's view of this device (`X-Device-Id`), the
    /// same block the `POST /api/devices` answer carries.
    public struct Device: Sendable, Equatable {
        public var transport: Transport
        /// `1` once the server seals for this device; `nil` before.
        public var envelope: Int?
        public var consent: Bool
        public var relayState: DeviceRelayState
        public var intakeSync: IntakeSync
        /// `intakeSync.reason`; `nil` when the server names none, names one
        /// this build does not know, or sends the older plain string.
        public var intakeSyncReason: IntakeSyncReason?
        public var senderKeys: [Data]
        public var relayInstanceId: String?
        /// The relay accepted this device's Live Activity consent.
        public var liveActivityConsent: Bool
        /// The dose of the Activity the relay started (#190, 18:29): the
        /// push and the attributes carry none on purpose. `nil` once the
        /// slot is taken, skipped or ended.
        public var liveActivityStarted: StartedDose?
        /// **#196 (server 1.50).** `push.device.liveActivityStarts`: every
        /// relay start of the last 8 hours whose dose is still open, oldest
        /// first. `nil` when the block does not carry the list (an older
        /// server): then nothing is said about the starts.
        public var liveActivityStarts: [LiveActivityStart]?
        /// **D1 (8).** The block named `envelope` at all, `null` included.
        /// Only an explicit `envelope: null` turns envelope mode off; a block
        /// without the key says nothing.
        public var reportsEnvelope: Bool = false
        /// #223: the block named `relayState` at all. A block without it
        /// says nothing about the binding, so nothing is bound again for it.
        public var reportsRelayState: Bool = false
        /// **#196 (server 1.50, `push.live-activity-token-state`).**
        /// `liveActivityStartToken`: the server holds a push-to-start token
        /// for this row that the relay still takes. `nil` when the block does
        /// not say (an older server). Never a token value.
        public var liveActivityStartTokenHeld: Bool?
        /// `liveActivityPushToken`: the server holds the direct path's
        /// legacy Live Activity token. `nil` when the block does not say.
        public var liveActivityPushTokenHeld: Bool?

        public struct StartedDose: Sendable, Equatable {
            public let medicationId: String
            public let slotInstant: Date?
        }

        /// One entry of `liveActivityStarts`: the dose a start id names.
        public struct LiveActivityStart: Sendable, Equatable {
            public let startId: String
            public let medicationId: String
            public let slotInstant: Date
            public let startedAt: Date?

            public init(startId: String, medicationId: String, slotInstant: Date, startedAt: Date? = nil) {
                self.startId = startId
                self.medicationId = medicationId
                self.slotInstant = slotInstant
                self.startedAt = startedAt
            }

            public var dose: StartedDose {
                StartedDose(medicationId: medicationId, slotInstant: slotInstant)
            }
        }

        public init(
            transport: Transport = .none,
            envelope: Int? = nil,
            consent: Bool = false,
            relayState: DeviceRelayState = .none,
            intakeSync: IntakeSync = .ok,
            senderKeys: [Data] = [],
            relayInstanceId: String? = nil,
            liveActivityConsent: Bool = false,
            liveActivityStarted: StartedDose? = nil,
            liveActivityStarts: [LiveActivityStart]? = nil,
            reportsEnvelope: Bool = false,
            intakeSyncReason: IntakeSyncReason? = nil,
            liveActivityStartTokenHeld: Bool? = nil,
            liveActivityPushTokenHeld: Bool? = nil,
            reportsRelayState: Bool = false
        ) {
            self.transport = transport
            self.envelope = envelope
            self.consent = consent
            self.relayState = relayState
            self.intakeSync = intakeSync
            self.intakeSyncReason = intakeSyncReason
            self.senderKeys = senderKeys
            self.relayInstanceId = relayInstanceId
            self.liveActivityConsent = liveActivityConsent
            self.liveActivityStarted = liveActivityStarted
            self.liveActivityStarts = liveActivityStarts
            self.reportsEnvelope = reportsEnvelope || envelope != nil
            self.liveActivityStartTokenHeld = liveActivityStartTokenHeld
            self.liveActivityPushTokenHeld = liveActivityPushTokenHeld
            self.reportsRelayState = reportsRelayState
        }
    }

    /// The relay is usable at all (its identity keys are pinned on the server).
    public var available: Bool
    /// The operator turned it on.
    public var offered: Bool
    public var state: State
    /// Since when `state` holds.
    public var since: Date?
    public var instanceId: String?
    /// The server's X25519 sealing keys (current first), raw 32 bytes.
    public var senderKeys: [Data]
    /// Present whenever the server seals: relay offered or its own APNs key.
    public var envelopeVersions: [Int]
    /// The Live Activity pushes over the relay (`["end"]` in 1.49.0; `start`
    /// and `update` need their own consent, #191).
    public var liveActivity: [String]
    /// `push.relay.liveActivityConsentTextVersion` (`2026-11-21`).
    public var liveActivityConsentTextVersion: String?
    /// `push.relay.host`: the relay the server talks to. When it is not the
    /// relay of this build, the relay counts as not offered (#190 §9).
    public var host: String?
    public var termsURL: URL?
    public var privacyURL: URL?
    public var consentTextVersion: String?
    /// `push.relay.reason`: an open string, why `state` is not `ok`.
    public var reason: String?
    /// `nil` unless the server reports the features key
    /// ``ServerFeatureKey/relayOperatorDecision`` and names a decision.
    public var operatorDecision: OperatorDecision?
    /// This account is an admin of a server that can use the relay.
    public var canDecide = false
    /// `nil` when the server does not know this device yet.
    public var device: Device?

    public init(
        available: Bool = false,
        offered: Bool = false,
        state: State = .off,
        since: Date? = nil,
        instanceId: String? = nil,
        senderKeys: [Data] = [],
        envelopeVersions: [Int] = [],
        liveActivity: [String] = [],
        termsURL: URL? = nil,
        privacyURL: URL? = nil,
        consentTextVersion: String? = nil,
        host: String? = nil,
        device: Device? = nil
    ) {
        self.available = available
        self.offered = offered
        self.state = state
        self.since = since
        self.instanceId = instanceId
        self.senderKeys = senderKeys
        self.envelopeVersions = envelopeVersions
        self.liveActivity = liveActivity
        self.termsURL = termsURL
        self.privacyURL = privacyURL
        self.consentTextVersion = consentTextVersion
        self.host = host
        self.device = device
    }

    public static let notOffered = RelayCapability()

    /// The server seals envelope v1 and named a key to trust: the device
    /// registers its push key (#191), relay or not.
    public var seals: Bool {
        envelopeVersions.contains(1) && !trustedSenderKeys.isEmpty
    }

    /// The device's own sender list when the server sent one, else the
    /// capability's.
    public var trustedSenderKeys: [Data] {
        let own = device?.senderKeys ?? []
        return Array((own.isEmpty ? senderKeys : own).prefix(RelayKeyring.maxSenders))
    }

    /// The server names a relay other than this build's: not offered (§9).
    public var usesOtherRelay: Bool {
        guard let host, !host.isEmpty else { return false }
        return host.lowercased() != HLPushRelayKeys.host.lowercased()
    }

    /// The relay can be offered to the person: available, offered, this
    /// build's relay, envelope v1, an instance and a consent text to record.
    public var isUsable: Bool {
        available && offered && !usesOtherRelay && seals && instanceId.map(Self.isInstanceId) == true
            && consentTextVersion?.isEmpty == false && (operatorDecision ?? .on) == .on
    }

    /// The admin has not answered yet and this account may: point to the
    /// web admin page (contract 1.7).
    public var asksOperator: Bool {
        operatorDecision == .undecided && canDecide
    }

    /// The server confirmed it seals for this device; from now on unsealed
    /// content is refused (#190 5.3).
    ///
    /// **D1 (14).** Any reported version counts: a later server's `2` must
    /// never turn plaintext back on. An envelope this build cannot open ends
    /// as `unsupportedVersion`, i.e. the placeholder.
    public var sealsForThisDevice: Bool {
        device?.envelope != nil
    }

    /// The line about a disrupted sync (#191): offered, bound, and either the
    /// relay or the intake sync is not well.
    public var isDegraded: Bool {
        guard offered, let device, device.relayState == .bound else { return false }
        return state != .ok || device.intakeSync == .degraded
    }

    static func isInstanceId(_ text: String) -> Bool {
        text.count == 36 && text == text.lowercased() && UUID(uuidString: text) != nil
    }

    /// **D1 (4).** Up to three sealing keys. An entry may carry `status`
    /// (`next`, `current`, `previous`): those are ordered current, next,
    /// previous, so none falls out of the three; any other status (a retired
    /// key) is not trusted. An entry without status keeps its place.
    static func keys(_ value: Any?) -> [Data] {
        struct Ranked {
            let rank: Int
            let index: Int
            let key: Data
        }
        let rank = ["current": 0, "next": 1, "previous": 2]
        let parsed: [Ranked] = (value as? [Any] ?? []).enumerated().compactMap { index, entry in
            let object = entry as? [String: Any]
            let text = (entry as? String) ?? (object?["publicKey"] as? String)
            guard let text, let key = Data(relayBase64URL: text), key.count == 32 else { return nil }
            guard let status = object?["status"] as? String else { return Ranked(rank: 0, index: index, key: key) }
            guard let order = rank[status] else { return nil }
            return Ranked(rank: order, index: index, key: key)
        }
        var seen = Set<Data>()
        return parsed.sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }
            .map(\.key)
            .filter { seen.insert($0).inserted }
    }

    static func https(_ value: Any?) -> URL? {
        (value as? String).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
    }

    /// `push.device`, also the `push` block of the `POST /api/devices` answer.
    static func parseDevice(_ value: Any?) -> Device? {
        guard let device = value as? [String: Any] else { return nil }
        return Device(
            transport: (device["transport"] as? String).flatMap(Transport.init(rawValue:)) ?? .none,
            envelope: (device["envelope"] as? NSNumber)?.intValue,
            consent: device["consent"] as? Bool ?? false,
            relayState: (device["relayState"] as? String).flatMap(DeviceRelayState.init(rawValue:)) ?? .none,
            intakeSync: intakeSync(device["intakeSync"]).state,
            senderKeys: keys(device["senderKeys"]),
            relayInstanceId: device["relayInstanceId"] as? String,
            // #241: a block without the flag (an older server) owes
            // nothing; only an explicit `false` signs the consent again.
            liveActivityConsent: device["liveActivityConsent"] as? Bool ?? true,
            liveActivityStarted: (device["liveActivityStarted"] as? [String: Any]).flatMap { started in
                (started["medicationId"] as? String).map {
                    Device.StartedDose(
                        medicationId: $0,
                        slotInstant: (started["slotInstant"] as? String).flatMap { APNsPayload.parseISO8601($0) }
                    )
                }
            },
            liveActivityStarts: starts(device["liveActivityStarts"]),
            reportsEnvelope: device.keys.contains("envelope"),
            intakeSyncReason: intakeSync(device["intakeSync"]).reason,
            liveActivityStartTokenHeld: device["liveActivityStartToken"] as? Bool,
            liveActivityPushTokenHeld: device["liveActivityPushToken"] as? Bool,
            reportsRelayState: device["relayState"] is String
        )
    }

    /// `intakeSync`, either `{ state, reason }` or the plain state an older
    /// server sends. Anything unreadable is `ok` without a reason.
    static func intakeSync(_ value: Any?) -> (state: IntakeSync, reason: IntakeSyncReason?) {
        if let text = value as? String {
            return (IntakeSync(rawValue: text) ?? .ok, nil)
        }
        guard let object = value as? [String: Any] else { return (.ok, nil) }
        let state = (object["state"] as? String).flatMap(IntakeSync.init(rawValue:)) ?? .ok
        guard state != .ok else { return (.ok, nil) }
        return (state, (object["reason"] as? String).flatMap(IntakeSyncReason.init(rawValue:)))
    }

    /// `liveActivityStarts`, tolerant: an entry without a valid start id,
    /// medication or slot is left out; a value that is no list is "not said".
    static func starts(_ value: Any?) -> [Device.LiveActivityStart]? {
        guard let list = value as? [Any] else { return nil }
        return list.compactMap { item in
            guard let entry = item as? [String: Any],
                  let startId = RelayStartId.valid(entry["startId"] as? String),
                  let medicationId = entry["medicationId"] as? String, !medicationId.isEmpty,
                  let slot = (entry["slotInstant"] as? String).flatMap({ APNsPayload.parseISO8601($0) }) else { return nil }
            return Device.LiveActivityStart(
                startId: startId,
                medicationId: medicationId,
                slotInstant: slot,
                startedAt: (entry["startedAt"] as? String).flatMap { APNsPayload.parseISO8601($0) }
            )
        }
    }

    /// Whether the `/api/auth/me` object carries a `push` block at all.
    /// Without one the answer says nothing about sealing or the relay (R1 (6)).
    public static func reportsPush(me: [String: Any]) -> Bool {
        pushBlock(in: me) != nil
    }

    private static func pushBlock(in me: [String: Any]) -> [String: Any]? {
        let root = (me["user"] as? [String: Any]).flatMap { $0["push"] == nil ? nil : $0 } ?? me
        return root["push"] as? [String: Any]
    }

    /// Reads `push.relay` and `push.device` out of the `/api/auth/me` object.
    ///
    /// `operatorDecision` and `canDecide` are read only while the server
    /// reports their features key; without it both stay "not said".
    public static func parse(
        me: [String: Any],
        readsOperatorDecision: Bool = ServerFeatureKeys.isOpen(.relayOperatorDecision)
    ) -> RelayCapability {
        guard let push = pushBlock(in: me) else { return .notOffered }
        var capability = RelayCapability()
        capability.device = parseDevice(push["device"])
        guard let relay = push["relay"] as? [String: Any] else { return capability }
        capability.available = relay["available"] as? Bool ?? false
        capability.offered = relay["offered"] as? Bool ?? false
        capability.state = (relay["state"] as? String).flatMap(State.init(rawValue:)) ?? .off
        capability.since = (relay["since"] as? String).flatMap { APNsPayload.parseISO8601($0) }
        capability.instanceId = relay["instanceId"] as? String
        capability.senderKeys = keys(relay["senderKeys"])
        capability.envelopeVersions = (relay["envelopeVersions"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue }
        capability.liveActivity = relay["liveActivity"] as? [String] ?? []
        capability.termsURL = https(relay["termsUrl"])
        capability.privacyURL = https(relay["privacyUrl"])
        capability.consentTextVersion = relay["consentTextVersion"] as? String
        capability.host = relay["host"] as? String
        capability.liveActivityConsentTextVersion = relay["liveActivityConsentTextVersion"] as? String
        capability.reason = (relay["reason"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if readsOperatorDecision {
            capability.operatorDecision = (relay["operatorDecision"] as? String).flatMap(OperatorDecision.init(rawValue:))
            capability.canDecide = relay["canDecide"] as? Bool ?? false
        }
        return capability
    }
}

/// `GET /api/auth/me`, read only for `push.relay`.
public struct AuthMeRelay: Decodable, Sendable {
    public let relay: RelayCapability
    /// `false` when the answer has no `push` block: "unknown", not "off".
    public let reportsPush: Bool

    public init(from decoder: any Decoder) throws {
        let json = (try? RelayJSON(from: decoder)) ?? .null
        let me = json.propertyListValue as? [String: Any]
        relay = me.map { RelayCapability.parse(me: $0) } ?? .notOffered
        reportsPush = me.map(RelayCapability.reportsPush(me:)) ?? false
    }
}

extension RelayJSON: Decodable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([RelayJSON].self) {
            self = .array(value)
        } else {
            self = try .object(container.decode([String: RelayJSON].self))
        }
    }
}

/// `POST /api/devices` answers `{ id, push }`; `push` is the same block as
/// `push.device` on `/api/auth/me`. Read tolerantly: anything else is no
/// answer about the relay.
public struct DeviceRegistrationAnswer: Decodable, Sendable {
    public let device: RelayCapability.Device?
    /// **#204 (server 1.50, HealthLog#1570, `devices.ignored-fields`).**
    /// The Live Activity fields the server left out while the device
    /// registered with the rest. Empty when the answer names none (nothing
    /// left out, or a server without the key, which never says).
    public let ignored: [IgnoredField]

    /// One left-out field: its name (`liveActivityStart`,
    /// `liveActivityTokens[2]`, …) and the reason code. Never a token value.
    public struct IgnoredField: Sendable, Equatable {
        public let field: String
        public let code: String?

        public init(field: String, code: String?) {
            self.field = field
            self.code = code
        }
    }

    public init(from decoder: any Decoder) throws {
        let json = (try? RelayJSON(from: decoder)) ?? .null
        let object = json.propertyListValue as? [String: Any]
        device = RelayCapability.parseDevice(object?["push"])
        ignored = Self.ignoredFields(object?["ignored"])
    }

    /// `ignored`, tolerant: a value that is no list is none, an entry without
    /// a readable `field` is left out. Field and code are kept only when they
    /// look like a name (letters, digits, `.`, `_`, `-`, `[`, `]`, at most
    /// 64), so whatever lands in the log can never be a token.
    static func ignoredFields(_ value: Any?) -> [IgnoredField] {
        guard let list = value as? [Any] else { return [] }
        return list.compactMap { item in
            guard let entry = item as? [String: Any], let field = name(entry["field"]) else { return nil }
            return IgnoredField(field: field, code: name(entry["code"]))
        }
    }

    private static func name(_ value: Any?) -> String? {
        guard let text = value as? String, (1 ... 64).contains(text.count) else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-[]")
        return text.unicodeScalars.allSatisfy(allowed.contains) ? text : nil
    }
}
