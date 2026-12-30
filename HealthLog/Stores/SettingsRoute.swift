import Foundation

/// Typed `morePath` payload for the Settings stack, resolved by a
/// `.navigationDestination(for:)` in `MoreScreen`.
///
/// Lives in its own file per the `file_length` discipline in `PROJECT_GUIDE.md` —
/// `AppRouter.swift` had grown past the 600-line budget and this enum is the
/// one self-contained piece of it. Pure move: no case added or removed here,
/// no behaviour changed.
enum SettingsRoute: Hashable {
    case root
    case notifications
    /// Settings → Assistant ("KI"-Hub). Pushed by
    /// ``AppRouter/requestSettingsAssistant()`` so the Coach's "External AI
    /// needs a server provider" surface can route the user to where they set
    /// one up, instead of silently bouncing back to the chooser.
    case assistant
    /// Web-parity `TodayHero` — Settings → Integrations. Pushed by
    /// ``AppRouter/requestSettingsIntegrations()`` so the daily-digest rail's
    /// `sync.reconnect` action lands where a broken integration is reconnected.
    case integrations
    /// Settings → Integrationen → Apple-Health-Import. Pushed by
    /// ``AppRouter/requestAppleHealthImport()`` so the ECG surface's empty state
    /// can hand the operator the archive-import path it names instead of only
    /// describing it.
    case appleHealthImport
    /// Settings → Integrationen → Apple Health. Pushed by
    /// ``AppRouter/requestAppleHealthSettings()`` so the ECG empty state can
    /// hand over the upload switch itself instead of describing where it lives
    /// (UI-Standard R4 — Wegweiser werden Absprünge).
    case appleHealthDetail
    /// Settings → Integrationen → blood pressure monitors with a vendor app.
    /// Pushed by ``AppRouter/requestVendorMonitor()`` from the notice about
    /// the removed Bluetooth pairing (#316).
    case vendorMonitor
    /// The entries that were not sent, from the notice on Home (#390).
    case unsentEntries
    /// Settings → Sicherheit, the push path `/settings/security` of a
    /// security alert. Pushed by ``AppRouter/applyMoreStackRoute(_:)``.
    case security
    /// Vorsorge (`/checkups`), pushed straight onto the More stack.
    case checkups
    /// The cycle home (`/cycle`), pushed straight onto the More stack.
    case cycle
    /// #153 follow-up — Settings › Server › Access headers. A value, so the
    /// page comes back after the privacy shield rebuilt the window.
    case serverAccessHeaders
    /// The pages one level further down, pushed as values so
    /// they come back after the privacy shield too: Account › Sessions,
    /// Account › Security › Passkeys and › Two-factor, and each provider page
    /// under Integrations.
    case sessions
    case passkeys
    case twoFactor
    case integration(IntegrationRoute)
    /// Settings, Modules: where the notice of a link into a switched-off
    /// module leads (``AppRouter/openModuleSettings()``).
    case modules
}

/// One provider page under Settings › Integrations, in the order of the list
/// (the server's).
enum IntegrationRoute: Hashable, CaseIterable {
    case withings
    case whoop
    case googleHealth
    case garmin
    case oura
    case polar
    case fitbit
    case strava
    case nightscout
    case dawarich

    /// The connection behind the page; `nil` for WHOOP, which has a page of
    /// its own.
    var provider: ConnectionProvider? {
        switch self {
        case .withings: .withings
        case .whoop: nil
        case .oura: .oura
        case .polar: .polar
        case .fitbit: .fitbit
        case .strava: .strava
        case .nightscout: .nightscout
        case .googleHealth: .googleHealth
        case .garmin: .garmin
        case .dawarich: .dawarich
        }
    }

    /// The server's key.
    private var source: String {
        provider?.rawValue ?? "whoop"
    }

    /// The page of a server connection key (`/settings/integrations#oura`);
    /// `nil` for a source without a page of its own here.
    init?(source: String) {
        // Fitbit is gone from the server's keys (1.48.0).
        let pages = Self.allCases.filter { $0 != .fitbit }
        guard let page = pages.first(where: { $0.source == source }) else { return nil }
        self = page
    }
}
