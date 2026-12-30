import Foundation

public struct HealthKitSyncConfig: Codable, Sendable, Equatable {
    public let entries: [HealthKitSyncEntry]
    public let lastSyncedAt: Date?

    // MARK: - Sync-Gesundheit, nur im GET

    /// Server ≥ v1.32.31 legt vier Felder dem GET von
    /// `/api/integrations/healthkit` bei; das PATCH-Echo trägt sie NICHT. Alle
    /// vier sind deshalb optional und werden beim Encodieren weggelassen — der
    /// PATCH-Body bleibt byte-identisch zur Vor-CU-21-Form (`entries` +
    /// `lastSyncedAt`), sonst schickten wir dem Server Felder zurück, die sein
    /// Schema auf dieser Route nicht kennt.
    ///
    /// Auslöser des zuletzt vom Server gesehenen Sweeps
    /// (`foreground` | `background` | `push`). Bewusst als **roher String**
    /// gehalten: ein vierter Wert vom Server soll die Integration nicht kippen,
    /// und die Fläche kann ihn wörtlich anzeigen. Typisierte Lesart über
    /// ``lastSyncTriggerKind``.
    public let lastSyncTrigger: String?
    /// Wann zuletzt ein Sweep ankam, den die App **nicht** im Vordergrund
    /// ausgelöst hat. Das ist der harte Beleg für „dieses Telefon liefert
    /// selbstständig".
    public let lastBackgroundSyncAt: Date?
    /// **Legacy, fallback only.** Deprecated in server v1.43, removed in
    /// v1.44. Read only when ``health`` is absent (a server before v1.42.4).
    public let syncHealth: HealthKitSyncHealth?
    /// The server's unified connection state for Apple Health (v1.42.4+,
    /// GET only). Null until the phone has delivered anything.
    public let health: ConnectionHealth?
    /// Nur Typen, die tatsächlich geliefert haben. `nil` = der Server kennt das
    /// Feld nicht (älterer Server); `[]` = er kennt es, aber noch kein Typ hat
    /// geliefert. Der Unterschied ist für die Fläche relevant, deshalb optional.
    public let metricFreshness: [MetricFreshness]?
    /// HK-NEW (1.5, HealthLog#1340, requested) — the HealthKit identifiers the
    /// server's batch route maps. GET only, never sent back. `nil` = the server
    /// does not publish the list (every release up to v1.47.0); the app's own
    /// table then decides (`HealthKitServerTypeGate`).
    public let acceptedTypes: [String]?
    /// #198 (server 1.50.0) — the account's iPhones whose Apple Health
    /// upload went quiet against their own rhythm (the rule behind
    /// `SYNC_STALLED`). GET only, never sent back. `nil` = an older server;
    /// `[]` = every phone delivers.
    public let quietDevices: [HealthKitQuietDevice]?
    /// #300: apps whose readings arrive through a direct connection. GET
    /// only, never sent back. `nil` = the server sent no readable list.
    public private(set) var directSources: HealthKitDirectSourceList?

    /// Typisierte Lesart von ``lastSyncTrigger``; `nil` sowohl bei Abwesenheit
    /// als auch bei einem Wort, das dieser Build nicht kennt.
    public var lastSyncTriggerKind: SyncTrigger? {
        lastSyncTrigger.flatMap(SyncTrigger.init(rawValue:))
    }

    public init(
        entries: [HealthKitSyncEntry],
        lastSyncedAt: Date?,
        lastSyncTrigger: String? = nil,
        lastBackgroundSyncAt: Date? = nil,
        syncHealth: HealthKitSyncHealth? = nil,
        metricFreshness: [MetricFreshness]? = nil,
        health: ConnectionHealth? = nil,
        acceptedTypes: [String]? = nil,
        quietDevices: [HealthKitQuietDevice]? = nil
    ) {
        self.entries = entries
        self.lastSyncedAt = lastSyncedAt
        self.lastSyncTrigger = lastSyncTrigger
        self.lastBackgroundSyncAt = lastBackgroundSyncAt
        self.syncHealth = syncHealth
        self.metricFreshness = metricFreshness
        self.health = health
        self.acceptedTypes = acceptedTypes
        self.quietDevices = quietDevices
    }

    private enum CodingKeys: String, CodingKey {
        case entries, lastSyncedAt, lastSyncTrigger, lastBackgroundSyncAt, syncHealth, metricFreshness, health, acceptedTypes
        case quietDevices
        case directSources = "skipBundles"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = try c.decodeIfPresent([HealthKitSyncEntry].self, forKey: .entries) ?? []
        lastSyncedAt = try c.decodeIfPresent(Date.self, forKey: .lastSyncedAt)
        lastSyncTrigger = try c.decodeIfPresent(String.self, forKey: .lastSyncTrigger)
        lastBackgroundSyncAt = try c.decodeIfPresent(Date.self, forKey: .lastBackgroundSyncAt)
        // Fallback field: once v1.44 drops it, absence is the normal case.
        syncHealth = try? c.decodeIfPresent(HealthKitSyncHealth.self, forKey: .syncHealth)
        metricFreshness = try c.decodeIfPresent([MetricFreshness].self, forKey: .metricFreshness)
        health = ConnectionHealth.tolerant(from: c, forKey: .health)
        // Tolerant: a malformed list reads as absent, so the table decides.
        acceptedTypes = try? c.decodeIfPresent([String].self, forKey: .acceptedTypes)
        // Tolerant too: a malformed list reads as absent, never costs the read.
        quietDevices = try? c.decodeIfPresent([HealthKitQuietDevice].self, forKey: .quietDevices)
        directSources = HealthKitDirectSourceList(from: c, forKey: .directSources)
    }

    /// Das PATCH-Echo mit den Lesefeldern des vorigen GET.
    ///
    /// Die PATCH-Route antwortet mit `lastSyncedAt: null` und ohne die vier
    /// CU-21-Felder: sie sagt damit nichts über den letzten Sync, sie kennt ihn
    /// dort nur nicht. Übernähme der Store das Echo wörtlich, fiele nach jedem
    /// Umschalten eines Datentyps der Server-Stempel weg, auf den
    /// "Last synced" zurückfällt, und die Server-Sicht der Sync-Diagnose gleich
    /// mit. Die Einträge kommen aus dem Echo, jedes Lesefeld, das das Echo
    /// nicht trägt, aus `previous`.
    public func keepingReadFields(of previous: HealthKitSyncConfig?) -> HealthKitSyncConfig {
        guard let previous else { return self }
        var config = HealthKitSyncConfig(
            entries: entries,
            lastSyncedAt: lastSyncedAt ?? previous.lastSyncedAt,
            lastSyncTrigger: lastSyncTrigger ?? previous.lastSyncTrigger,
            lastBackgroundSyncAt: lastBackgroundSyncAt ?? previous.lastBackgroundSyncAt,
            syncHealth: syncHealth ?? previous.syncHealth,
            metricFreshness: metricFreshness ?? previous.metricFreshness,
            health: health ?? previous.health,
            acceptedTypes: acceptedTypes ?? previous.acceptedTypes,
            quietDevices: quietDevices ?? previous.quietDevices
        )
        config.directSources = directSources ?? previous.directSources
        return config
    }

    /// Schreibt ausschließlich die zwei Felder, die der PATCH-Body kennt.
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(entries, forKey: .entries)
        try c.encodeIfPresent(lastSyncedAt, forKey: .lastSyncedAt)
    }
}

/// #198 (server 1.50.0) — one iPhone of the account whose Apple Health
/// upload has gone quiet (`quietDevices[]` on `GET /api/integrations/healthkit`).
public struct HealthKitQuietDevice: Codable, Sendable, Equatable {
    /// The model the device registered with, or `nil`.
    public let model: String?
    /// The device's last Apple Health delivery of a background type.
    public let quietSince: Date

    public init(model: String?, quietSince: Date) {
        self.model = model
        self.quietSince = quietSince
    }
}

public struct HealthKitSyncEntry: Codable, Sendable, Identifiable, Equatable {
    /// Stable identifier matching `DEFAULT_HEALTHKIT_ENTRIES` row id
    /// server-side (`src/app/api/integrations/healthkit/route.ts:45-67`).
    public let id: String
    /// Raw HK identifier vocabulary (`"bodyMass"`, `"bloodPressure"`,
    /// `"bloodGlucose"`, `"heartRate"`, `"stepCount"`, `"sleepAnalysis"`,
    /// future entries). Server emits the string verbatim — pre-v0.4.0 iOS
    /// tried to coerce into the domain `MetricKind` enum and `dataCorrupted`
    /// on `bodyMass`/`heartRate`/`stepCount`/`sleepAnalysis` (A4-Audit row 7).
    /// UI translates via `kindDisplayName` extension.
    public let kind: String
    public let direction: SyncDirection
    public let enabled: Bool
    /// #115 · 1.7 — the direction exactly as the server sent it. The whole
    /// config is PATCHed back on every toggle, so an entry whose direction this
    /// build does not know (``SyncDirection/unknown``) must go back with the
    /// server's own word, not with `"unknown"`.
    private let directionWire: String

    public init(id: String, kind: String, direction: SyncDirection, enabled: Bool) {
        self.id = id
        self.kind = kind
        self.direction = direction
        self.enabled = enabled
        directionWire = direction.rawValue
    }

    private init(id: String, kind: String, directionWire: String, enabled: Bool) {
        self.id = id
        self.kind = kind
        direction = SyncDirection(wireValue: directionWire)
        self.enabled = enabled
        self.directionWire = directionWire
    }

    /// The same entry with `enabled` flipped — keeps the server's direction
    /// word verbatim, known or not.
    public func withEnabled(_ enabled: Bool) -> HealthKitSyncEntry {
        HealthKitSyncEntry(id: id, kind: kind, directionWire: directionWire, enabled: enabled)
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, direction, enabled
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let wire = try c.decode(String.self, forKey: .direction)
        try self.init(
            id: c.decode(String.self, forKey: .id),
            kind: c.decode(String.self, forKey: .kind),
            directionWire: wire,
            enabled: c.decode(Bool.self, forKey: .enabled)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(directionWire, forKey: .direction)
        try c.encode(enabled, forKey: .enabled)
    }
}

public extension HealthKitSyncEntry {
    /// User-facing label for the HK kind identifier. The translation table is
    /// finite — extend when the server adds new defaults to
    /// `DEFAULT_HEALTHKIT_ENTRIES`.
    var kindDisplayName: String {
        switch kind {
        case "bodyMass": "Weight"
        case "bloodPressure": "Blood pressure"
        case "bloodGlucose": "Blood glucose"
        case "heartRate": "Pulse"
        case "stepCount": "Steps"
        case "sleepAnalysis": "Sleep"
        case "oxygenSaturation": "Oxygen saturation"
        case "bodyFatPercentage": "Body fat"
        case "bodyTemperature": "Body temperature"
        default: kind // Unknown kind from a newer server — render verbatim.
        }
    }
}

public enum SyncDirection: String, Codable, Sendable, TolerantServerEnum {
    case readOnly
    case writeOnly
    case bidirectional
    /// Server v1.4.x adds `disabled` as a fourth case for explicitly-
    /// turned-off entries (`src/app/api/integrations/healthkit/route.ts:24`).
    /// Pre-v0.4.0 iOS rejected the whole config payload with `dataCorrupted`
    /// when any row was disabled (A4-Audit row 6) — settings screen broke
    /// for every user who ever toggled an entry off.
    case disabled
    /// #115 · 1.7 — the next such word. Displayed as unknown; the entry keeps
    /// the server's own word for the PATCH round-trip (`HealthKitSyncEntry`).
    case unknown

    public static let unknownFallback = SyncDirection.unknown
    public static let wireVocabulary: StaticString = "HealthKit sync direction"
}

/// APNs-Environment-Marker, den iOS pro Build-Config setzt + Server zur
/// Wahl des korrekten APNs-Endpoints (sandbox vs. production) verwendet.
/// Eine .p8-Auth-Key dient beiden — Apple unterscheidet über den HTTP/2-Host.
public enum APNsEnvironment: String, Codable, Sendable, Equatable {
    case sandbox
    case production
}

/// Body für `POST /api/devices`. Server-Schema (Zod, src/app/api/devices/route.ts):
/// `apnsToken` + `apnsEnvironment` müssen entweder beide gesetzt oder beide
/// `nil` sein — die `precondition` im Initializer spiegelt das, damit ein
/// Programmer-Error sofort crasht statt als opaker 422 vom Server zurückkommt.
///
/// `token` ist hier die per-Install-Device-UUID aus dem Keychain (siehe
/// `KeychainKey.deviceID`), NICHT der APNs-Token. Server bindet den Refresh-
/// Token an diese Device-Row + nutzt sie für Audit + Revocation.
public struct DeviceRegistration: Codable, Sendable, Equatable {
    public let token: String
    public let bundleId: String
    public let locale: String
    public let appVersion: String
    public let model: String
    public let apnsToken: String?
    public let apnsEnvironment: APNsEnvironment?
    /// ActivityKit push token for a running medication Live
    /// Activity (hex). When present, the server (≥ v1.17.1) sends a direct
    /// `apns-push-type: liveactivity` `end`/`update` push to the running
    /// Activity so a remote intake clears the lock-screen countdown even
    /// with the app fully closed — not only on the silent-push reconcile.
    /// Optional + omitted from the encoded body when `nil` so pre-1.17.1
    /// servers (and devices with no running Activity) see the unchanged
    /// shape. This is the per-Activity **update** token (a push-to-start
    /// token can only start an Activity, not push to a running one).
    public let liveActivityPushToken: String?
    /// **#191 — one update token per running Activity**, with its medication
    /// and slot: the full current list, `[]` clears it. Omitted when `nil`
    /// (the capability is shut), so the body stays byte-identical for older
    /// servers.
    public let liveActivityTokens: [LiveActivityTokenWire]?
    /// The fields this device reports on its own behalf (#179, #190), in
    /// their own type so other additions to the body merge without conflict.
    /// Empty by default: the body is then byte-identical to before.
    public var pushFields = DeviceRegistrationPushFields()

    private enum CodingKeys: String, CodingKey {
        case token, bundleId, locale, appVersion, model, apnsToken, apnsEnvironment, liveActivityPushToken
        case liveActivityTokens
    }

    public init(
        token: String,
        bundleId: String,
        locale: String,
        appVersion: String,
        model: String,
        apnsToken: String? = nil,
        apnsEnvironment: APNsEnvironment? = nil,
        liveActivityPushToken: String? = nil,
        liveActivityTokens: [LiveActivityTokenWire]? = nil
    ) {
        precondition(
            (apnsToken == nil) == (apnsEnvironment == nil),
            "DeviceRegistration: apnsToken + apnsEnvironment müssen gemeinsam gesetzt sein."
        )
        self.token = token
        self.bundleId = bundleId
        self.locale = locale
        self.appVersion = appVersion
        self.model = model
        self.apnsToken = apnsToken
        self.apnsEnvironment = apnsEnvironment
        self.liveActivityPushToken = liveActivityPushToken
        self.liveActivityTokens = liveActivityTokens
    }

    /// Custom encoding so `liveActivityPushToken` is **omitted** from the
    /// JSON body when `nil` (rather than serialized as `null`). Keeps the
    /// request shape byte-identical to the pre-W-B189 body for servers
    /// that do not know the field. The remaining keys encode unconditionally
    /// to match the synthesized behaviour the server schema already accepts.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(token, forKey: .token)
        try container.encode(bundleId, forKey: .bundleId)
        try container.encode(locale, forKey: .locale)
        try container.encode(appVersion, forKey: .appVersion)
        try container.encode(model, forKey: .model)
        try container.encodeIfPresent(apnsToken, forKey: .apnsToken)
        try container.encodeIfPresent(apnsEnvironment, forKey: .apnsEnvironment)
        try container.encodeIfPresent(liveActivityPushToken, forKey: .liveActivityPushToken)
        try encodeLiveActivityTokens(into: &container)
        try pushFields.encode(into: encoder)
    }
}

extension DeviceRegistration {
    /// One list: the app's own Activities and, while the relay is on, the
    /// Activities the relay started (`relayStart: true`, no medication).
    private enum TokenEntry: Encodable {
        case app(LiveActivityTokenWire)
        case relay(RelayStartedActivityToken)

        func encode(to encoder: any Encoder) throws {
            switch self {
            case let .app(entry): try entry.encode(to: encoder)
            case let .relay(entry): try entry.encode(to: encoder)
            }
        }
    }

    private func encodeLiveActivityTokens(into container: inout KeyedEncodingContainer<CodingKeys>) throws {
        let relay = pushFields.relayStartedActivities
        guard liveActivityTokens != nil || !relay.isEmpty else { return }
        let entries = (liveActivityTokens ?? []).map(TokenEntry.app) + relay.map(TokenEntry.relay)
        try container.encode(entries, forKey: .liveActivityTokens)
    }
}

/// One entry of ``DeviceRegistration/liveActivityTokens`` (#191): the Activity's update token (hex), the medication it
/// shows and the slot it books against.
public struct LiveActivityTokenWire: Codable, Sendable, Equatable {
    public let token: String
    public let medicationId: String
    public let slotInstant: Date
    /// #190 5.4 — `statement` and `signature` (`hl-activity-v1`) while the
    /// relay is on; without them the server sends no `end` through the relay.
    public var relayProof: RelayActivityProof?

    public init(token: String, medicationId: String, slotInstant: Date, relayProof: RelayActivityProof? = nil) {
        self.token = token
        self.medicationId = medicationId
        self.slotInstant = slotInstant
        self.relayProof = relayProof
    }

    private enum CodingKeys: String, CodingKey {
        case token, medicationId, slotInstant
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(token, forKey: .token)
        try container.encode(medicationId, forKey: .medicationId)
        try container.encode(slotInstant, forKey: .slotInstant)
        try relayProof?.encode(into: encoder)
    }
}
