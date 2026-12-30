import Foundation

/// A data source the HealthLog server fetches from, with the parts of its
/// contract the app acts on: how it is connected, which routes it has and
/// with which method.
///
/// One table for all of them (#286). Withings, Nightscout and the sign-in
/// providers each had a repository, a store and a page of their own, and what
/// one of them learned stayed there: Withings sent `DELETE` to a disconnect
/// route that has only ever answered `POST`, had no connection test and
/// offered a sign-in the server could not start. A new source is one case
/// here; the page, the store and the requests follow from it.
///
/// The raw value is the server's key, the same in `/api/<key>/…`, in
/// `GET /api/integrations/overview` and in `/settings/integrations#<key>`.
/// WHOOP is not in the table yet: it signs in with a one-time ticket, which
/// the server has for no other provider.
public enum ConnectionProvider: String, Sendable, CaseIterable, Hashable {
    case withings
    case googleHealth = "google-health"
    case garmin
    case oura
    case polar
    case strava
    case fitbit
    case nightscout
    case dawarich
}

// MARK: - How it is connected

public extension ConnectionProvider {
    enum Setup: Sendable, Equatable {
        /// The person signs in with the provider in a browser window.
        /// `sharedApp`: the server may have an app registered with the
        /// provider for everybody; otherwise each person registers their own
        /// first.
        case signIn(sharedApp: Bool)
        /// The person enters what the provider or their own instance gave
        /// them, in this order.
        case details([Field])
    }

    /// One thing the form asks for.
    enum Field: Sendable, Hashable {
        case address
        case key(isOptional: Bool)
        /// How long the key is valid. Garmin does not say, so the server
        /// can only warn in time when the person picks it.
        case validity
        /// Garmin runs a service of its own for accounts in China.
        case region
    }

    var setup: Setup {
        switch self {
        case .withings, .googleHealth: .signIn(sharedApp: false)
        case .oura, .polar, .strava, .fitbit: .signIn(sharedApp: true)
        case .garmin: .details([.key(isOptional: false), .validity, .region])
        case .dawarich: .details([.address, .key(isOptional: false)])
        case .nightscout: .details([.address, .key(isOptional: true)])
        }
    }

    /// What the form asks for; empty for a provider with a sign-in.
    var fields: [Field] {
        if case let .details(fields) = setup { return fields }
        return []
    }

    var usesSignIn: Bool {
        if case .signIn = setup { return true }
        return false
    }

    /// The name as the provider writes it, never translated.
    var displayName: String {
        switch self {
        case .withings: "Withings"
        case .googleHealth: "Google Health"
        case .garmin: "Garmin"
        case .oura: "Oura"
        case .polar: "Polar"
        case .strava: "Strava"
        case .fitbit: "Fitbit"
        case .nightscout: "Nightscout"
        case .dawarich: "Dawarich"
        }
    }
}

// MARK: - Routes

public extension ConnectionProvider {
    /// `/api/<key>/…`.
    var basePath: String {
        "/api/\(rawValue)"
    }

    /// The live connection test. Withings and Google Health have theirs
    /// under `/api/integrations/`; Fitbit's is gone with the turndown.
    var testPath: String? {
        switch self {
        case .withings, .googleHealth: "/api/integrations/\(rawValue)/test"
        case .garmin, .oura, .polar, .strava, .nightscout, .dawarich: "\(basePath)/test"
        case .fitbit: nil
        }
    }

    /// The route behind `health.action == "resume"`, or `nil`: the server
    /// has it for Withings and Google Health (and WHOOP) only. For the others
    /// ``ConnectionStore/nextStep`` turns it into connecting again.
    var resumePath: String? {
        switch self {
        case .withings, .googleHealth: "/api/integrations/\(rawValue)/resume"
        case .garmin, .oura, .polar, .strava, .fitbit, .nightscout, .dawarich: nil
        }
    }

    /// The page a sign-in starts from: this provider's entry in the web
    /// settings, never `/api/<key>/connect` itself. That route needs a web
    /// session. A person who signed in to the app with a password has none in
    /// the browser and got the refusal as bare JSON, while the settings page
    /// asks them to sign in and then offers the same connect.
    func signInPage(on baseURL: URL) -> URL? {
        guard usesSignIn,
              var parts = URLComponents(
                  url: baseURL.appendingPathComponent("settings/integrations"),
                  resolvingAgainstBaseURL: false
              ) else { return nil }
        parts.fragment = rawValue
        return parts.url
    }

    /// The address a person gives the provider when they register their own
    /// app: where the provider sends the browser back to. The sign-in can
    /// only end on the server the browser is signed in to, so it is this one.
    func returnAddress(on baseURL: URL) -> URL? {
        guard usesSignIn else { return nil }
        return baseURL.appendingPathComponent("api/\(rawValue)/callback")
    }

    /// The setup guide, the page the web links to.
    var guideURL: URL? {
        self == .fitbit ? nil : URL(string: "https://docs.healthlog.dev/guides/connect-\(rawValue)/")
    }

    /// Where the provider hands out the key, when that is one fixed page.
    var keyPageURL: URL? {
        self == .garmin ? URL(string: "https://connect.garmin.com/app/settings/personalApiToken") : nil
    }
}
