import Foundation

/// **Server 1.50, the small alignments** (`-uitest-s150-pack`).
///
/// The fixture server answers as `release/v1.50.0` does with server PRs
/// #1630 and #1632:
/// - `GET /api/version` lists `integrations.overview` and
///   `account.dismissed-hints`;
/// - `GET /api/integrations/overview`: every source, then every channel,
///   with a source in error, one switched off, one that needs the
///   person's own credentials, what the server does not offer, and a key
///   this build does not know;
/// - `GET /api/settings/email`: an instance with SMTP and a saved address,
///   so Notifications shows the email card;
/// - the status of four connections, for their pages.
///
/// `-uitest-s150-no-healthkit` beside it makes the device one that cannot
/// connect Apple Health (an iPad without Health), whatever it runs on.
/// Times are relative to now. Invented values only; no real person.
enum Server150PackFixtures {
    static let argument = "-uitest-s150-pack"
    static let noHealthKitArgument = "-uitest-s150-no-healthkit"

    /// Whether the walk plays a device that cannot connect Apple Health.
    static var deviceWithoutHealthKit: Bool {
        FixtureSwitches.arguments.contains(noHealthKitArgument)
    }

    static func response(forPath path: String, method: String) -> (status: Int, body: Data)? {
        guard method == "GET", FixtureSwitches.arguments.contains(argument) else { return nil }
        switch path {
        case "/api/version":
            return envelope(#"{"version":"1.50.0","features":["integrations.overview","account.dismissed-hints"]}"#)
        case "/api/settings/email":
            return envelope(#"{"enabled":true,"recipient":"person@example.org","smtpConfigured":true}"#)
        case "/api/integrations/overview":
            return envelope(#"{"items":[\#(rows.joined(separator: ","))]}"#)
        default:
            return connectionAnswers[path].map(envelope)
        }
    }

    /// The pages behind three of the rows (#286): a Dawarich with places
    /// to choose the home place from, a Withings whose sign-in ran out, and a
    /// Google Health that asks for the person's own app. Garmin answers "not
    /// connected" like the rest of the fixture server and shows its form.
    private static let connectionAnswers: [String: String] = [
        "/api/dawarich/status": #"{"connected":true,"configured":true,"homePlaceSet":true,"#
            + #""health":{"state":"ok","reason":"first_sync_pending","since":null,"action":null,"unavailable":[]}}"#,
        "/api/dawarich/places": #"{"places":[{"id":1,"name":"Office"},{"id":2,"name":"Garden"}]}"#,
        "/api/google-health/status": #"{"connected":false,"configured":false}"#,
        "/api/withings/status": #"{"connected":true,"configured":true,"#
            + #""health":{"state":"action_required","reason":"reauth_required","since":null,"action":"reconnect","unavailable":[]}}"#
    ]

    private static func envelope(_ data: String) -> (Int, Data) {
        (200, Data(#"{"data":\#(data),"error":null}"#.utf8))
    }

    private static var rows: [String] {
        [
            row("apple-health", "source", status: "active", reason: "data_arriving", hoursAgo: 2),
            row("withings", "source", status: "error", reason: "reauth_required", hoursAgo: 78),
            row("whoop", "source", status: "off", reason: "paused", hoursAgo: 400),
            row("google-health", "source"),
            row("garmin", "source"),
            row("oura", "source", note: "own_credentials"),
            row("polar", "source"),
            row("strava", "source", status: "active", reason: "data_arriving", hoursAgo: 26),
            row("nightscout", "source"),
            row("dawarich", "source", status: "active", reason: "first_sync_pending"),
            row("health-connect-remote", "source", offered: false),
            row("document-sources", "source", offered: false),
            row("sleep-ring-9", "source", status: "active", reason: "data_arriving", hoursAgo: 5),
            row("telegram", "channel", status: "active", hoursAgo: 15),
            row("ntfy", "channel", status: "error", reason: "delivery_failing", hoursAgo: 50),
            row("web-push", "channel", offered: false),
            row("webhook", "channel"),
            row("email", "channel"),
            row("apns", "channel", status: "active", hoursAgo: 1, offered: false)
        ]
    }

    /// One row; without a status it is not set up.
    private static func row(
        _ key: String,
        _ group: String,
        status: String? = nil,
        reason: String? = nil,
        hoursAgo: Double? = nil,
        offered: Bool = true,
        note: String? = nil
    ) -> String {
        func quoted(_ value: String?) -> String {
            value.map { #""\#($0)""# } ?? "null"
        }
        let lastAt = hoursAgo.map { iso.string(from: Date.now.addingTimeInterval(-$0 * 3600)) }
        return #"{"key":"\#(key)","group":"\#(group)","setUp":\#(status != nil),"status":\#(quoted(status)),"#
            + #""reason":\#(quoted(reason)),"lastAt":\#(quoted(lastAt)),"offered":\#(offered),"#
            + #""setupNote":\#(quoted(note))}"#
    }

    private static var iso: ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }
}
