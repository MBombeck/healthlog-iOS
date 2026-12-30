import Foundation
@testable import HealthLog
import Testing

// #286: what a connection's page is about, and the words on it. What the
// app sends and what the store makes of the answers: `ConnectionTests`.

private let connectedBody = #"{"connected":true,"configured":true}"#
private let emptyBody = #"{"connected":false,"configured":false,"available":false}"#

@Suite("Connections: what the page is about")
struct ConnectionStageTests {
    private func status(_ json: String) throws -> ConnectionStatus {
        try JSONDecoder.hlDefault.decode(ConnectionStatus.self, from: Data(json.utf8))
    }

    @Test(
        "Withings and Google Health need the person's own app first; the server has none to lend",
        arguments: [ConnectionProvider.withings, .googleHealth]
    )
    func ownAppFirst(provider: ConnectionProvider) throws {
        let without = try status(#"{"connected":false,"configured":false}"#)
        let with = try status(#"{"connected":false,"configured":true}"#)
        #expect(ConnectionStage(provider: provider, status: without) == .needsOwnApp)
        #expect(ConnectionStage(provider: provider, status: with) == .signIn)
        #expect(with.hasOwnApp(with: provider) && !without.hasOwnApp(with: provider))
    }

    /// Their `configured` means "connected" on the wire, so `available` says
    /// whether a sign-in can start.
    @Test(
        "Oura, Polar and Strava sign in with the server's app where it has one",
        arguments: [ConnectionProvider.oura, .polar, .strava]
    )
    func sharedApp(provider: ConnectionProvider) throws {
        let shared = try status(#"{"connected":false,"configured":false,"available":true,"hasOwnCredentials":false}"#)
        let none = try status(#"{"connected":false,"configured":false,"available":false,"hasOwnCredentials":false}"#)
        #expect(ConnectionStage(provider: provider, status: shared) == .signIn)
        #expect(ConnectionStage(provider: provider, status: none) == .needsOwnApp)
        #expect(!shared.hasOwnApp(with: provider))
        // A server that does not say: the sign-in explains itself.
        #expect(try ConnectionStage(provider: provider, status: status(#"{"connected":false}"#)) == .signIn)
    }

    @Test("a source without a sign-in shows its form", arguments: [ConnectionProvider.garmin, .dawarich, .nightscout])
    func form(provider: ConnectionProvider) throws {
        #expect(try ConnectionStage(provider: provider, status: status(emptyBody)) == .details)
        #expect(!ConnectionDetails().isComplete(for: provider))
        #expect(ConnectionDetails(address: "https://a.example", key: "k").isComplete(for: provider))
    }

    @Test("Nightscout's key may stay empty, Dawarich's not; spaces are nothing")
    func complete() {
        let onlyAddress = ConnectionDetails(address: "https://a.example", key: "  ")
        #expect(onlyAddress.isComplete(for: .nightscout))
        #expect(!onlyAddress.isComplete(for: .dawarich))
        #expect(!ConnectionDetails(address: "https://a.example").isComplete(for: .garmin))
    }

    @Test("not read yet, connected, turned off")
    func others() throws {
        #expect(ConnectionStage(provider: .oura, status: nil) == .loading)
        #expect(try ConnectionStage(provider: .garmin, status: status(connectedBody)) == .connected)
        #expect(try ConnectionStage(provider: .fitbit, status: status(connectedBody), isRetired: true) == .retired)
    }

    @Test("the last fetch: the connection's own time, else the ledger's, else the one in health")
    func lastSync() throws {
        #expect(try status(connectedBody).lastSync == nil)
        let health = try status(#"""
        {"connected":true,"health":{"state":"ok","reason":"data_arriving","action":null,"unavailable":[],
         "lastSuccessAt":"2026-12-20T08:00:00.000Z"}}
        """#)
        #expect(health.lastSync != nil && health.lastSync == health.health?.lastSuccessAt)
    }

    @Test("the pill: checking until read and nothing after a failed read; connected follows health")
    func pill() {
        #expect(ConnectionPill.state(stage: .loading, health: nil, failed: true) == nil)
        #expect(ConnectionPill.state(stage: .loading, health: nil, failed: false) == .unknown(label: String(localized: "Checking")))
        #expect(ConnectionPill.state(stage: .connected, health: nil, failed: false) == .connected(label: String(localized: "Connected")))
        let paused = ConnectionHealth(state: .actionRequired, reason: .pausedAfterErrors)
        #expect(ConnectionPill.state(stage: .connected, health: paused, failed: false)
            == ConnectionHealthPresentation(health: paused).pill)
    }

    @Test("Garmin's key: its end is said, nothing while it is unknown")
    func keyLine() throws {
        let garmin = try status(#"""
        {"connected":true,"keyExpiry":{"state":"expiring","expiresAt":"2026-12-28T12:00:00.000Z","daysLeft":4}}
        """#)
        #expect(garmin.keyExpiry?.needsNewKey == true)
        let line = try #require(ConnectionScreen.keyLine(garmin.keyExpiry))
        #expect(!line.hasPrefix("connection.key"))
        #expect(ConnectionScreen.keyLine(ConnectionKeyExpiry(state: "unknown", expiresAt: nil)) == nil)
        #expect(ConnectionScreen.keyLine(ConnectionKeyExpiry(state: "sleepy", expiresAt: .now)) == nil)
        #expect(ConnectionScreen.keyLine(nil) == nil)
    }

    @Test("the validity is worded by the system in the asked language")
    func validity() {
        #expect(ConnectionDetailsForm.validityText(days: 90, locale: Locale(identifier: "de_DE")) == "90 Tage")
        #expect(ConnectionDetailsForm.validityText(days: 365, locale: Locale(identifier: "en_US")) == "365 days")
    }
}

@Suite("Connections: words and secrets")
struct ConnectionWordingTests {
    @Test("the server's codes read as one of a few causes", arguments: [
        ("credentials_rejected", ConnectionErrorText.Cause.refused),
        ("garmin.key_refused", .refused),
        ("dawarich.credentials_rejected", .refused),
        ("connection_failed", .unreachable),
        ("garmin.unreachable", .unreachable),
        ("dawarich.unreachable", .unreachable),
        ("garmin.rate_limited", .tooSoon),
        ("dawarich.invalid", .address),
        ("private_origin_not_approved", .privateAddress),
        ("url_not_public", .privateAddress)
    ])
    func causes(code: String, cause: ConnectionErrorText.Cause) {
        #expect(ConnectionErrorText.cause(of: .server(status: 422, code: code, message: "x")) == cause)
    }

    @Test("no refusal shows the server's English; what is no refusal keeps the app's sentence")
    func sentences() {
        let english = "The server's English sentence"
        let refusals: [(status: Int, code: String?)] = [
            (422, nil), (422, "dawarich.invalid"), (502, "timeout"), (422, "private_origin_not_approved"),
            (422, "dawarich.home_place_unknown"), (409, "dawarich.not_connected"), (403, nil)
        ]
        for (status, code) in refusals {
            let text = ConnectionErrorText.sentence(for: .server(status: status, code: code, message: english), provider: .nightscout)
            #expect(text != english && !text.hasPrefix("connection.error"), "\(code ?? "none")")
        }
        #expect(ConnectionErrorText.cause(of: .rateLimited(retryAfter: 3)) == .tooSoon)
        #expect(ConnectionErrorText.cause(of: .offline) == nil)
        #expect(ConnectionErrorText.sentence(for: .offline, provider: .garmin) == HLError.offline.userFacingDescription)
    }

    @Test("the account to sign in with: the user name, else the address, never the display name")
    func accountName() {
        func user(_ username: String?, _ email: String?) -> User {
            User(id: "u", email: email, username: username, displayName: "Sam", createdAt: .now)
        }
        #expect(ConnectionScreen.accountName(profile: nil, user: user("sam", "sam@a.example")) == "sam")
        #expect(ConnectionScreen.accountName(profile: nil, user: user(" ", "sam@a.example")) == "sam@a.example")
        #expect(ConnectionScreen.accountName(profile: nil, user: user(nil, nil)) == nil)
    }

    @Test("details describe themselves without their content")
    func withheld() {
        let details = ConnectionDetails(address: "https://a.example", key: "abcdefghijklmnop")
        var dumped = ""
        dump(details, to: &dumped)
        for text in ["\(details)", String(reflecting: details), dumped] {
            #expect(!text.contains("abcdefghijklmnop") && !text.contains("a.example"))
        }
    }
}
