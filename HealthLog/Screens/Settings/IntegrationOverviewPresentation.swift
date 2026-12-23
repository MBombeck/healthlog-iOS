import SwiftUI

/// How the app shows a row of `GET /api/integrations/overview`.
///
/// The status word, the reason and the order are the server's. This type
/// only adds what the wire does not carry: the name, the symbol, the words
/// for the codes and where a row leads. Kept off the views so the mapping is
/// pinned by tests.
enum IntegrationOverviewPresentation {
    // MARK: - Name and symbol

    /// The integration's name. A key this build does not know is shown as
    /// sent: a neutral row instead of none.
    static func name(_ key: String) -> String {
        if let brand = brandNames[key] { return brand }
        guard localizedNames.contains(key) else { return key }
        return localized("integration.overview.name.", key)
    }

    /// Names that are the same in every language.
    private static let brandNames: [String: String] = [
        "apple-health": "Apple Health",
        // The Android sync (server 1.50, `health-connect-app`): the web's
        // `settings.healthConnectApp.name`, the same in every language.
        "health-connect-app": "HealthLog Sync",
        "withings": "Withings",
        "whoop": "WHOOP",
        "google-health": "Google Health",
        "garmin": "Garmin",
        "oura": "Oura",
        "polar": "Polar",
        "strava": "Strava",
        "nightscout": "Nightscout",
        "dawarich": "Dawarich",
        "telegram": "Telegram",
        "ntfy": "ntfy"
    ]

    /// Names the catalogue words (`integration.overview.name.<key>`).
    private static let localizedNames: Set<String> = [
        "health-connect-remote", "document-sources", "web-push", "webhook", "email", "apns"
    ]

    /// The catalogue's words for a key built from a family and a server
    /// code. The key goes in as a plain string: an interpolated literal
    /// would be read as a format with an argument and never match.
    private static func localized(_ family: String, _ code: String) -> String {
        String(localized: String.LocalizationValue(family + code))
    }

    /// The symbols the provider rows had before, and one per new key.
    static func icon(_ key: String) -> String {
        symbols[key] ?? "link"
    }

    private static let symbols: [String: String] = [
        "apple-health": "heart.fill",
        // The Health Connect chip's symbol (`SourcesChipStrip`).
        "health-connect-app": "link.circle.fill",
        "withings": "scalemass.fill",
        "whoop": "bolt.heart.fill",
        "google-health": "heart.text.square.fill",
        "garmin": "applewatch",
        "oura": "moon.fill",
        "polar": "stopwatch.fill",
        "strava": "figure.outdoor.cycle",
        "nightscout": "drop.circle.fill",
        "dawarich": "location.circle.fill",
        "health-connect-remote": "icloud.and.arrow.down.fill",
        "document-sources": "archivebox.fill",
        "telegram": "paperplane.fill",
        "ntfy": "bell.fill",
        "web-push": "bell.badge.fill",
        "webhook": "arrow.up.forward.app.fill",
        "email": "envelope.fill",
        "apns": "iphone"
    ]

    static func isKnown(_ key: String) -> Bool {
        symbols[key] != nil
    }

    // MARK: - Status

    /// "Aktiv", "Fehler", "Aus": the web's `common.status.*`.
    static func statusWord(_ status: IntegrationOverviewItem.Status) -> String {
        switch status {
        case .active: String(localized: "integration.overview.status.active")
        case .error: String(localized: "integration.overview.status.error")
        case .off: String(localized: "integration.overview.status.off")
        }
    }

    /// The row's status as text; `nil` for a row not set up and for a word
    /// this build does not know (no word is better than a guessed one).
    static func pill(_ item: IntegrationOverviewItem) -> HLStatusPill.State? {
        guard let status = item.knownStatus else { return nil }
        let label = statusWord(status)
        return switch status {
        case .active: .connected(label: label)
        case .error: .error(label: label)
        case .off: .disconnected(label: label)
        }
    }

    // MARK: - The line under the name

    /// The short reason for a server reason code; `nil` for an unknown code.
    static func reasonLine(_ reason: String?) -> String? {
        guard let reason, reasonCodes.contains(reason) else { return nil }
        return localized("integration.overview.reason.", reason)
    }

    static let reasonCodes: Set<String> = [
        "data_arriving", "first_sync_pending", "plan_limited", "permission_limited", "provider_errors",
        "sync_stalled", "no_new_data", "unexpected_silence", "reauth_required", "paused_after_errors",
        "not_connected", "paused", "switched_off", "auto_disabled", "sending_paused", "delivery_failing"
    ]

    /// Which of the two lines a set-up row shows, the web's rule: the reason
    /// when the status is not active, else when it last worked.
    enum Meta: Equatable {
        case reason(String)
        case lastAt(Date)
        case never
    }

    static func meta(_ item: IntegrationOverviewItem) -> Meta {
        if item.knownStatus != .active, let reason = item.reason, reasonCodes.contains(reason) {
            return .reason(reason)
        }
        if let lastAt = item.lastAt { return .lastAt(lastAt) }
        if let reason = item.reason, reasonCodes.contains(reason) { return .reason(reason) }
        return .never
    }

    static func metaLine(_ item: IntegrationOverviewItem, now: Date = .now, calendar: Calendar = .current) -> String {
        switch meta(item) {
        case let .reason(reason):
            reasonLine(reason) ?? ""
        case let .lastAt(date):
            String(localized: "integration.overview.lastAt \(when(date, now: now, calendar: calendar))")
        case .never:
            String(localized: "integration.overview.never")
        }
    }

    /// "heute, 08:00", "gestern, 08:00", else the date and the time.
    static func when(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let time = HLTimeFormat.time(date)
        if calendar.isDate(date, inSameDayAs: now) {
            return String(localized: "integration.overview.when.today \(time)")
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return String(localized: "integration.overview.when.yesterday \(time)")
        }
        let day = HLDateFormat.dayMonth(date, relativeTo: now, calendar: calendar)
        return String(localized: "integration.overview.when.date \(day) \(time)")
    }

    // MARK: - Where a row leads

    /// The key of the one row whose connection is made on the device.
    static let appleHealthKey = "apple-health"

    /// Whether this device can connect Apple Health: it is one that reads
    /// HealthKit (``HealthKitAvailabilityPolicy``) and HealthKit has a store
    /// on it (`HKHealthStore.isHealthDataAvailable()`).
    static func deviceConnectsAppleHealth(policy: HealthKitAvailabilityPolicy, healthDataAvailable: Bool) -> Bool {
        policy.offersAuthorization && healthDataAvailable
    }

    /// The `apple-health` row is the account's and stays as the server
    /// sends it. A device that cannot connect Apple Health adds only a note
    /// of its own to it, and no way in: there is nothing to connect here.
    static func isAppleHealthWithoutDevice(_ item: IntegrationOverviewItem, deviceConnectsAppleHealth: Bool) -> Bool {
        item.key == appleHealthKey && !deviceConnectsAppleHealth
    }

    /// The device's note under the sources card: only where the account's
    /// `apple-health` row is among the set-up rows and this device cannot
    /// connect it.
    static func showsDeviceNote(_ sources: [IntegrationOverviewItem], deviceConnectsAppleHealth: Bool) -> Bool {
        sources.contains { isAppleHealthWithoutDevice($0, deviceConnectsAppleHealth: deviceConnectsAppleHealth) }
    }

    /// The Android sync. It is paired on the web (the pairing code needs a
    /// browser session) and runs in the Android app, so its add row says
    /// what it brings, which names the Android app, instead of only "on the
    /// web", and has no way in here.
    static let healthConnectAppKey = "health-connect-app"

    /// The page of a set-up row, or `nil` for a row the app only shows.
    static func route(_ item: IntegrationOverviewItem, deviceConnectsAppleHealth: Bool = true) -> SettingsRoute? {
        switch item.key {
        case appleHealthKey:
            deviceConnectsAppleHealth ? .appleHealthDetail : nil
        case "telegram", "ntfy", "webhook", "email", "apns":
            // The channels are managed on Notifications.
            .notifications
        default:
            IntegrationRoute(source: item.key).map(SettingsRoute.integration)
        }
    }

    /// Where an "Add" row leads: the page that connects it in the app, or
    /// `nil` when it can only be set up on the web. `apns` never has one.
    /// `email` is on the list only when the server offers it, which is
    /// exactly when the operator configured SMTP; its card on Notifications
    /// then sets it up.
    static func addRoute(_ item: IntegrationOverviewItem, deviceConnectsAppleHealth: Bool = true) -> SettingsRoute? {
        switch item.key {
        case appleHealthKey:
            deviceConnectsAppleHealth ? .appleHealthDetail : nil
        case "telegram", "ntfy", "webhook", "email":
            .notifications
        case "apns":
            nil
        default:
            IntegrationRoute(source: item.key).map(SettingsRoute.integration)
        }
    }

    /// The line under an "Add" row: what it needs first, else what it
    /// brings, and for a row the app cannot set up that the web does it.
    /// Apple Health on a device that cannot connect it says that instead:
    /// the web cannot connect it either.
    static func addLine(_ item: IntegrationOverviewItem, deviceConnectsAppleHealth: Bool = true) -> String {
        if isAppleHealthWithoutDevice(item, deviceConnectsAppleHealth: deviceConnectsAppleHealth) {
            return String(localized: "integration.overview.appleHealth.deviceCannotConnect")
        }
        if item.key == healthConnectAppKey { return localized("integration.overview.brings.", item.key) }
        if addRoute(item) == nil { return String(localized: "integration.dawarich.webOnly") }
        if item.setupNote == "own_credentials" { return String(localized: "integration.overview.ownCredentials") }
        guard isKnown(item.key) else { return "" }
        return localized("integration.overview.brings.", item.key)
    }
}
