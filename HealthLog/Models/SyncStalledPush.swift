import Foundation

/// **#198 (server 1.50.0) — `SYNC_STALLED`, a daily source went quiet.**
///
/// An ordinary visible alert (interruption level `active`, Focus respected,
/// no actions). Its point is the case where nothing else reaches the phone:
/// after a force-quit there is no silent push and no HealthKit background
/// delivery, so only a visible alert still arrives, and opening the app once
/// runs the foreground upload.
///
/// Over APNs directly it carries `eventType`, `source` and `url`
/// (`/settings/integrations#<source>`); over the relay `t` is the event type
/// and `d.source` names the source, with no `url`. The tap is decided by the
/// source alone, so both transports land in the same place.
public enum SyncStalledPush {
    /// `eventType`, `aps.category`, `threadId` and relay `t`.
    public static let eventType = "SYNC_STALLED"
    /// The connection key of Apple Health, the one source this app uploads.
    public static let appleHealthSource = "apple-health"
    /// The connection keys the server's allowlist lets through.
    public static let knownSources: Set<String> = [
        appleHealthSource, "garmin", "oura", "whoop", "withings", "google-health", "polar", "nightscout"
    ]

    /// Where a tap on the alert lands.
    public enum Target: Equatable, Sendable {
        /// Only open the app. For Apple Health the foreground pass that every
        /// `.active` transition starts is the whole remedy: the server clears
        /// the stall on the next accepted batch from this device.
        case openApp
        /// The integrations page, where the quiet connection lives.
        case integrations
    }

    /// The landing place for `source`: Apple Health (and a source this build
    /// does not know, or none) only opens the app; every other known source
    /// opens the integrations page.
    public static func target(source: String?) -> Target {
        guard let source, source != appleHealthSource, knownSources.contains(source) else { return .openApp }
        return .integrations
    }
}
