import Foundation

/// Server-Channel (typischerweise nur \`APNS\` auf iOS, aber Server kann
/// auch \`WEB_PUSH\` / \`TELEGRAM\` / \`NTFY\` zurückgeben — die UI rendert
/// nur die für iOS relevanten Channels in v0.3.x).
public struct NotificationChannel: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let type: String
    public let label: String
    public let enabled: Bool
    public let globallyEnabled: Bool

    public init(id: String, type: String, label: String, enabled: Bool, globallyEnabled: Bool) {
        self.id = id
        self.type = type
        self.label = label
        self.enabled = enabled
        self.globallyEnabled = globallyEnabled
    }
}

/// Per-(channel × event) Toggle-Status. \`enabled = false\` heißt: Server
/// schickt diesen Channel keine Pushes für diesen eventType.
public struct NotificationPreference: Codable, Sendable, Equatable {
    public let channelId: String
    public let eventType: String
    public let enabled: Bool

    public init(channelId: String, eventType: String, enabled: Bool) {
        self.channelId = channelId
        self.eventType = eventType
        self.enabled = enabled
    }
}

/// Per-user mood-reminder settings (server v1.7.0). Nested under
/// `notificationPrefs.mood`. `reminderHour` is the local-clock hour (0–23)
/// the evening mood nudge should fire at — the **source of truth** for the
/// iOS-local `UNCalendarNotificationTrigger`. Optional on the wire because
/// older servers (pre-v1.7.0) omit it; the client falls back to a local
/// default (22) then.
public struct MoodNotificationPrefs: Codable, Sendable, Equatable {
    public let reminderHour: Int?

    public init(reminderHour: Int?) {
        self.reminderHour = reminderHour
    }
}

/// Wire shape of `GET /api/auth/me/notification-prefs` (server v1.7.0).
///
/// **Why a separate type from ``NotificationPreferencesPayload``.** The
/// `mood.reminderHour` source-of-truth lives here, NOT on
/// `GET /api/notifications/preferences` (which returns only
/// `{ channels, preferences, eventTypes }` — no `mood` block). The earlier
/// cold-read of the hour off `/api/notifications/preferences` therefore always
/// missed the server value and silently fell to the local default 22 (AUDIT-G
/// A1-B1). This endpoint carries the fully-resolved
/// `{ medication: { clientManaged, deliveryDefault }, mood: { reminderHour } }`
/// so the cold read sees the server-canonical hour. The matching WRITE is the
/// existing `PATCH /api/auth/me/notification-prefs` (unchanged).
///
/// The server always returns the fully-resolved shape (missing keys filled
/// from defaults), so `mood.reminderHour` is non-optional here — but the nested
/// objects stay optional for forward-compat with a drifted/older server.
public struct AuthNotificationPrefsPayload: Codable, Sendable, Equatable {
    public struct Mood: Codable, Sendable, Equatable {
        public let reminderHour: Int?

        public init(reminderHour: Int?) {
            self.reminderHour = reminderHour
        }
    }

    /// **Low-supply runway threshold.** Nested under
    /// `notificationPrefs.medication`. `lowStockRunwayDays` is the projected
    /// days-of-supply at or below which the low-supply alert fires (server cron
    /// pushes once per crossing; iOS renders the runway on the card/detail and
    /// surfaces the local low-supply notification). Range 1–60, server default
    /// 7, `null` = the alert is off. Optional on the wire because pre-v1.16.11
    /// servers omit the field — the client then keeps the alert off.
    public struct Medication: Codable, Sendable, Equatable {
        public let lowStockRunwayDays: Int?
        /// **The field the concurrency token exists to protect.**
        /// When `true` the *client* owns medication reminder delivery (iOS
        /// schedules them locally) and the server must not also push them.
        ///
        /// The server deep-merges the whole `notificationPrefs` blob, so a web
        /// session PATCHing from a read taken before this flag was set silently
        /// resets it — and the user gets a server push *and* a local
        /// notification for the same dose. That is the double-reminder bug.
        /// With `baseUpdatedAt` on the PATCH the write either lands or comes
        /// back as `409 notification_prefs_conflict`; it can no longer be
        /// clobbered from a stale read. Decoded so the client can see (and a
        /// test can pin) the value that survives a conflict.
        public let clientManaged: Bool?
        /// The roaming `deliveryDefault` (`"server" | "client"`, server
        /// v1.7.0). `"client"` pins `clientManaged` to `true` on the server
        /// (`applyDeliveryDefaultMapping`), so a `clientManaged: false` write
        /// cannot lift the suppression while it stands. Read so the app can
        /// tell that case apart instead of re-sending a write that has no
        /// effect. `nil` on a server that omits it.
        public let deliveryDefault: String?
        /// #191 — the account's snooze span in minutes (default 30), read
        /// behind ``MedicationCapability/snoozeSetting``. `nil` on an older
        /// server; never sent unless set.
        public let snoozeMinutes: Int?
        /// M9 (Bughunt 3) — the account's reorder lead in days (0 to 60,
        /// server default 10). Widens the low-stock trigger to
        /// `max(lowStockRunwayDays, lead + one dose interval)`; a medication's
        /// own `reorderLeadDays` overrides it. `nil` on an older server.
        public let reorderLeadDays: Int?

        public init(
            lowStockRunwayDays: Int?,
            clientManaged: Bool? = nil,
            deliveryDefault: String? = nil,
            snoozeMinutes: Int? = nil,
            reorderLeadDays: Int? = nil
        ) {
            self.reorderLeadDays = reorderLeadDays
            self.lowStockRunwayDays = lowStockRunwayDays
            self.clientManaged = clientManaged
            self.deliveryDefault = deliveryDefault
            self.snoozeMinutes = snoozeMinutes
        }
    }

    /// **Preventive-care (Vorsorge) reminder suppression.**
    ///
    /// **`clientManaged == true` SUPPRESSES delivery** (server
    /// `client-managed-apns.ts`; APNs-only since v1.33.1, every channel before).
    /// It is not an opt-in to receive. Nested
    /// under `notificationPrefs.measurementReminder` (server v1.17.1). The
    /// `MEASUREMENT_REMINDER` event fires when a preventive-care measurement is
    /// due; `clientManaged` mirrors the medication opt-in precedent — when the
    /// server surfaces it, the Settings toggle reflects the persisted state and
    /// the user opts in/out. Optional on the wire because pre-v1.17.1 servers
    /// omit the block — the client then keeps the opt-in off.
    public struct MeasurementReminder: Codable, Sendable, Equatable {
        public let clientManaged: Bool?

        public init(clientManaged: Bool?) {
            self.clientManaged = clientManaged
        }
    }

    /// #126 3.3 (server v1.42.2) — what a notification may show:
    /// `content.detail` is `generic` (default, no health figure) or `detailed`
    /// (adds figures such as the morning score). `nil` on an older server; the
    /// setting is then hidden.
    public struct Content: Codable, Sendable, Equatable {
        public let detail: String?

        public init(detail: String?) {
            self.detail = detail
        }

        public static let generic = "generic"
        public static let detailed = "detailed"
    }

    public let mood: Mood?
    public let medication: Medication?
    public let measurementReminder: MeasurementReminder?
    public let content: Content?
    /// **Optimistic-concurrency token.** Echoed as
    /// `baseUpdatedAt` on the next PATCH; a stale one yields
    /// `409 notification_prefs_conflict` and nothing is written. Guards the
    /// shared `User.updatedAt`
    /// (`api/auth/me/notification-prefs/route.ts:130`). `nil` on an older
    /// server — the next write is then unconditional.
    public let updatedAt: String?

    public init(
        mood: Mood?,
        medication: Medication? = nil,
        measurementReminder: MeasurementReminder? = nil,
        content: Content? = nil,
        updatedAt: String? = nil
    ) {
        self.mood = mood
        self.medication = medication
        self.measurementReminder = measurementReminder
        self.content = content
        self.updatedAt = updatedAt
    }

    /// `true` for `detailed`, `false` for `generic` (or a word this build does
    /// not know: the server's default is generic), `nil` when the server sent
    /// no `content` block at all.
    public var contentDetailed: Bool? {
        guard let content else { return nil }
        return content.detail == Content.detailed
    }

    /// The local-clock hour (0–23) for the evening mood reminder, clamped, or
    /// `nil` when the server omitted it (a drifted/older server) so the caller
    /// keeps its local mirror / default rather than overwriting it with a guess.
    public var moodReminderHour: Int? {
        mood?.reminderHour.map { max(0, min(23, $0)) }
    }

    /// The configured low-supply runway threshold (1–60 days),
    /// clamped, or `nil` when the alert is off / the server omitted the field.
    public var lowStockRunwayDays: Int? {
        medication?.lowStockRunwayDays.map { max(1, min(60, $0)) }
    }

    /// Whether the preventive-care (Vorsorge) reminder is
    /// opted in (`measurementReminder.clientManaged`), or `nil` when the server
    /// omitted the block (a pre-v1.17.1 / drifted server) so the caller keeps
    /// its local mirror rather than overwriting it with a guess.
    public var measurementReminderClientManaged: Bool? {
        measurementReminder?.clientManaged
    }

    /// Whether medication reminder delivery is client-managed
    /// (`medication.clientManaged`). `nil` when the server omitted the field so
    /// the caller keeps its local mirror rather than guessing.
    public var medicationClientManaged: Bool? {
        medication?.clientManaged
    }

    /// The medication-reminder delivery state this payload reports,
    /// or `nil` when the server omitted `medication.clientManaged` (an older
    /// server: the app then never writes the flag).
    var medicationReminderDelivery: MedicationReminderServerDelivery? {
        guard let clientManaged = medication?.clientManaged else { return nil }
        return MedicationReminderServerDelivery(
            clientManaged: clientManaged,
            deliveryDefault: medication?.deliveryDefault
        )
    }
}

/// Server bounds on the low-supply runway threshold.
public let medicationLowStockRunwayMin = 1
public let medicationLowStockRunwayMax = 60
/// Server default when the user has never set a threshold (v1.16.11).
public let medicationLowStockRunwayDefault = 7

/// Aggregat-Payload aus \`GET /api/notifications/preferences\`. \`eventTypes\`
/// liefert die Server-known Event-Catalogue — iOS rendert sie in dieser
/// Reihenfolge.
public struct NotificationPreferencesPayload: Codable, Sendable, Equatable {
    public let channels: [NotificationChannel]
    public let preferences: [NotificationPreference]
    public let eventTypes: [String]
    /// v1.7.0 — per-user mood-reminder settings (`notificationPrefs.mood`).
    /// `nil` on a legacy server; the iOS-local reminder defaults its hour to
    /// 22 in that case.
    public let mood: MoodNotificationPrefs?
    /// KONTO (#149, server 1.43.11) — the server's own per-event default
    /// for a (channel, event) with no stored row. Wins over the mirrored table
    /// in ``NotificationEventDefaults``, which stays the fallback for an older
    /// server (and for an event this map leaves out). Optional, so a payload
    /// cached by 1.4.1 still decodes.
    public let eventDefaults: [String: Bool]?

    public init(
        channels: [NotificationChannel],
        preferences: [NotificationPreference],
        eventTypes: [String],
        mood: MoodNotificationPrefs? = nil,
        eventDefaults: [String: Bool]? = nil
    ) {
        self.channels = channels
        self.preferences = preferences
        self.eventTypes = eventTypes
        self.mood = mood
        self.eventDefaults = eventDefaults
    }

    private enum CodingKeys: String, CodingKey {
        case channels, preferences, eventTypes, mood, eventDefaults
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        channels = try c.decode([NotificationChannel].self, forKey: .channels)
        preferences = try c.decode([NotificationPreference].self, forKey: .preferences)
        eventTypes = try c.decode([String].self, forKey: .eventTypes)
        mood = try c.decodeIfPresent(MoodNotificationPrefs.self, forKey: .mood)
        // Tolerant: a malformed map is the same as none, never a failed read.
        eventDefaults = try? c.decodeIfPresent([String: Bool].self, forKey: .eventDefaults)
    }

    /// The local-clock hour (0–23) for the evening mood reminder, clamped to a
    /// valid range, defaulting to ``defaultMoodReminderHour`` (22) when the
    /// server doesn't surface one.
    public var moodReminderHour: Int {
        guard let raw = mood?.reminderHour else { return Self.defaultMoodReminderHour }
        return max(0, min(23, raw))
    }

    /// Local fallback when the server omits `notificationPrefs.mood.reminderHour`.
    public static let defaultMoodReminderHour = 22

    /// Lookup-Helper: ist (channel × event) **explizit** enabled?
    /// Liefert nur `true`, wenn eine echte Preference-Row mit `enabled = true`
    /// existiert — eine fehlende Row ist hier NICHT „default-on". Für die
    /// effektive (server-parity) Toggle-Stellung siehe ``effectiveEnabled``.
    public func isEnabled(channelId: String, eventType: String) -> Bool {
        preferences.first(where: { $0.channelId == channelId && $0.eventType == eventType })?.enabled ?? false
    }

    /// **Build 6.5 — server-parity Toggle-Stellung.** Der Dispatcher entscheidet
    /// bei fehlender Preference-Row anhand von `EVENT_DEFAULT_ENABLED[eventType]
    /// ?? true` (`lib/notifications/dispatcher.ts`), NICHT „aus". Eine reine
    /// `isEnabled`-Anzeige zeigte darum default-on-Events (Medikamente, System,
    /// Vorsorge …) fälschlich als aus. `effectiveEnabled` spiegelt die
    /// Server-Default-Policy: existiert eine explizite Row, gewinnt sie; sonst
    /// gilt der gespiegelte Default (``NotificationEventDefaults``).
    public func effectiveEnabled(channelId: String, eventType: String) -> Bool {
        if let pref = preferences.first(where: { $0.channelId == channelId && $0.eventType == eventType }) {
            return pref.enabled
        }
        return eventDefaults?[eventType] ?? NotificationEventDefaults.isOn(eventType)
    }
}

/// **Build 6.5 — mirror of the server's `EVENT_DEFAULT_ENABLED`**
/// (`lib/notifications/types.ts`). The per-event default the dispatcher applies
/// when a channel has no explicit `NotificationPreference` row. Every event is
/// opt-out (default ON) EXCEPT the privacy-/noise-sensitive ones the server
/// keeps silent until an explicit opt-in. An UNKNOWN (future) event defaults ON,
/// matching the server's `?? true` — a new default-on event a client doesn't yet
/// know still reads as on rather than silently off.
public enum NotificationEventDefaults {
    /// Events the server keeps OFF by default (must be explicitly enabled).
    private static let offByDefault: Set<String> = [
        "PERSONAL_RECORD",
        "MOOD_REMINDER",
        "CYCLE_PERIOD_SOON",
        "CYCLE_PERIOD_CONFIRM",
        "CYCLE_FERTILE_SOON",
        "DAILY_BRIEFING"
    ]

    /// The default-enabled state for `eventType` when no explicit preference
    /// exists — `false` for the opt-in set above, `true` otherwise (incl. unknown
    /// future events, mirroring the server's `?? true`).
    public static func isOn(_ eventType: String) -> Bool {
        !offByDefault.contains(eventType)
    }
}
