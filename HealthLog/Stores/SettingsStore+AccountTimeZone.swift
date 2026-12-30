import Foundation

// #282 — the account time zone, set from the phone.
//
// The server cuts days, sends reminders and words reports in the account's
// zone (`/api/auth/me` `timezone`). The app read it and could not set it, so a
// traveller got reminders at home time until they opened the web. The profile
// editor now picks the zone (`PUT /api/auth/me/timezone`), and when this
// device stands in another zone the editor asks once whether the account
// should follow. A "No" is remembered per device zone.

/// When the editor asks whether the account zone should follow the device.
/// Pure, so the rule is pinned by tests.
enum AccountTimeZonePrompt {
    /// The device zones the person answered "No" for, per account.
    static let declinedDefaultsKey = "hl.settings.accountTimeZone.declinedDeviceZones.v1"

    /// Ask only when the account has a zone, the device clock shows another
    /// time than the account's right now, and the person has not said "No"
    /// for this device zone. Two names for the same clock (Berlin and Paris)
    /// are no reason to ask.
    static func shouldAsk(account: TimeZone?, device: TimeZone, declined: Set<String>, now: Date = .now) -> Bool {
        guard let account, account.identifier != device.identifier else { return false }
        guard account.secondsFromGMT(for: now) != device.secondsFromGMT(for: now) else { return false }
        return !declined.contains(device.identifier)
    }

    static func declined(in defaults: UserDefaults) -> Set<String> {
        Set(defaults.stringArray(forKey: declinedDefaultsKey) ?? [])
    }

    static func recordDeclined(_ identifier: String, in defaults: UserDefaults) {
        var zones = declined(in: defaults)
        zones.insert(identifier)
        defaults.set(zones.sorted(), forKey: declinedDefaultsKey)
    }

    static func forget(in defaults: UserDefaults) {
        defaults.removeObject(forKey: declinedDefaultsKey)
    }

    /// Every zone the picker offers: the names this device knows, sorted.
    static func pickerZones(known: [String] = TimeZone.knownTimeZoneIdentifiers) -> [String] {
        known.filter { TimeZone(identifier: $0) != nil }.sorted()
    }

    /// The picker's rows for a search: a match on the place, the full name
    /// or the localized zone name, ignoring case and diacritics.
    static func filter(_ zones: [String], query: String, locale: Locale = .current) -> [String] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return zones }
        return zones.filter { identifier in
            let zone = TimeZone(identifier: identifier)
            let haystack = [
                identifier.replacingOccurrences(of: "_", with: " "),
                zone?.localizedName(for: .generic, locale: locale) ?? ""
            ]
            return haystack.contains { $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }
}

extension SettingsStore {
    /// Kept while the server says the profile holds no zone. The device's own
    /// counts then, also on a start without a connection, and not the zone the
    /// profile answer names as a stand-in.
    static let accountTimeZoneUnsetKey = "hl.settings.accountTimeZone.unset.v1"

    var accountTimeZoneIsUnset: Bool {
        defaults.bool(forKey: Self.accountTimeZoneUnsetKey)
    }

    /// The zone the account is in as far as this device knows: the `/me`
    /// zone, else the profile's; `nil` before either arrived (no fallback to
    /// the device, which would hide a difference). A profile without a zone is
    /// in the device's.
    var knownAccountTimeZone: TimeZone? {
        if let zone = ReadingTimeZone.zone(accountTimeZoneIdentifier) { return zone }
        return accountTimeZoneIsUnset ? .current : ReadingTimeZone.zone(profile?.timezone)
    }

    /// Whether the editor asks to move the account to `device`.
    func asksToFollowDeviceTimeZone(device: TimeZone = .current, now: Date = .now) -> Bool {
        AccountTimeZonePrompt.shouldAsk(
            account: knownAccountTimeZone,
            device: device,
            declined: AccountTimeZonePrompt.declined(in: defaults),
            now: now
        )
    }

    /// "No" for this device zone: the question does not come back while the
    /// device stays in it.
    func declineDeviceTimeZone(_ device: TimeZone = .current) {
        AccountTimeZonePrompt.recordDeclined(device.identifier, in: defaults)
    }
}
