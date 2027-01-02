import Foundation

/// **#303 — the operator's "late" and "missed" thresholds.**
///
/// `GET /api/settings/reminder-thresholds` answers the deployment's
/// `lateMinutes` / `missedMinutes` (admin settings, defaults 120 and 240),
/// the two numbers the web card and the server's reminder push grade a dose
/// with. ``MedicationWindowStatus`` grades the card, the Live Activity and the
/// widget snapshot with the same pair, so all three agree with the web.
///
/// Kept in the App Group like ``MedicationSnooze``: the widget and the Live
/// Activity are graded from the same stored pair, and a cold start grades with
/// the last known values before the first read lands. A failed read, an older
/// server or an answer outside ``allowedMinutes`` keeps the web defaults
/// (``standard``). There is no editor in the app; the values belong to the
/// operator and stay in the web admin.
public struct MedicationReminderThresholds: Equatable, Sendable {
    public let lateMinutes: Int
    public let missedMinutes: Int

    public init(lateMinutes: Int, missedMinutes: Int) {
        self.lateMinutes = lateMinutes
        self.missedMinutes = missedMinutes
    }

    /// The web and server defaults (`app-settings.ts` `getReminderThresholds`).
    public static let standard = MedicationReminderThresholds(lateMinutes: 120, missedMinutes: 240)

    /// What a stored or served value may be; anything else reads as the
    /// default. The admin form allows 15...480 and 30...720; the wider span
    /// only guards against a broken row, not against the operator's choice.
    public static let allowedMinutes = 1 ... 1440

    static let lateDefaultsKey = "hl.medications.reminderLateMinutes"
    static let missedDefaultsKey = "hl.medications.reminderMissedMinutes"

    /// The pair to grade with: the stored server values, or ``standard``.
    public static var current: MedicationReminderThresholds {
        current(defaults: MedicationCapabilities.appGroupDefaults)
    }

    public static func current(defaults: UserDefaults?) -> MedicationReminderThresholds {
        let late = valid(defaults?.object(forKey: lateDefaultsKey) as? Int) ?? standard.lateMinutes
        let missed = valid(defaults?.object(forKey: missedDefaultsKey) as? Int) ?? standard.missedMinutes
        return MedicationReminderThresholds(lateMinutes: late, missedMinutes: missed)
    }

    /// Keeps what the server answered. A field that is absent or out of range
    /// removes its stored value, so that side reads the default again.
    public static func record(
        lateMinutes: Int?,
        missedMinutes: Int?,
        defaults: UserDefaults? = MedicationCapabilities.appGroupDefaults
    ) {
        store(valid(lateMinutes), key: lateDefaultsKey, defaults: defaults)
        store(valid(missedMinutes), key: missedDefaultsKey, defaults: defaults)
    }

    /// Server change or sign-out: the values described the previous host.
    public static func forget(defaults: UserDefaults? = MedicationCapabilities.appGroupDefaults) {
        defaults?.removeObject(forKey: lateDefaultsKey)
        defaults?.removeObject(forKey: missedDefaultsKey)
    }

    private static func valid(_ minutes: Int?) -> Int? {
        minutes.flatMap { allowedMinutes.contains($0) ? $0 : nil }
    }

    private static func store(_ value: Int?, key: String, defaults: UserDefaults?) {
        if let value {
            if defaults?.object(forKey: key) as? Int != value { defaults?.set(value, forKey: key) }
        } else if defaults?.object(forKey: key) != nil {
            defaults?.removeObject(forKey: key)
        }
    }
}

/// The wire shape of `GET /api/settings/reminder-thresholds` (`data`). Only
/// the two operator thresholds are read; `lowStockRunwayDays` and
/// `reorderLeadDays` ride along and arrive elsewhere already. Both fields are
/// optional so an answer without one still keeps the other.
struct ReminderThresholdsResponse: Decodable, Sendable {
    let lateMinutes: Int?
    let missedMinutes: Int?
}
