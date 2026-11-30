import Foundation

// **#196 (server 1.50) — a relay Activity bound by its start id.**
//
// The relay writes the start id into the attributes (`s`); the device reports
// it as `startId` and reads `push.device.liveActivityStarts`, the server's own
// record of which dose each start shows. An Activity is bound to the entry
// whose `startId` equals its `s`, without looking at the countdown. Without a
// start id (an older relay, a server without `push.live-activity-start-id`)
// the countdown rule of 1.49 stays (``RelayDoseActivityAudit``).
//
// Pure: the observer hands in the Activity's `s`, the feature and the list,
// and gets back what the Activity is bound to.

public enum RelayDoseStartBinding {
    public typealias Start = RelayCapability.Device.LiveActivityStart
    public typealias StartedDose = RelayCapability.Device.StartedDose

    public enum Binding: Sendable, Equatable {
        /// No start id to go by: the countdown rule of 1.49.
        case legacy
        /// The server names this start: the Activity shows this dose.
        case bound(StartedDose)
        /// The server's list does not carry this start (answered, missed,
        /// opt-in off, unknown id): nothing left to show. Neutral, no button;
        /// the server ends it.
        case neutral
        /// The server has said nothing about the starts yet: what the
        /// Activity holds stays, nothing new is bound.
        case unchanged
    }

    /// The start id the device goes by: the Activity's `s`, while the server
    /// reports the features key and the value is a start id at all.
    public static func startId(attribute raw: String?, featureOpen: Bool) -> String? {
        featureOpen ? RelayStartId.valid(raw) : nil
    }

    /// What an Activity with `startId` is bound to, given the server's list
    /// (`nil`: not reported).
    public static func binding(startId: String?, starts: [Start]?) -> Binding {
        guard let startId else { return .legacy }
        guard let starts else { return .unchanged }
        guard let entry = starts.first(where: { RelayStartId.same($0.startId, startId) }) else { return .neutral }
        return .bound(entry.dose)
    }

    /// Whether the server will still name this Activity's dose: it carries
    /// a start id, and the server has said nothing about the starts yet.
    public static func awaitsNaming(startId: String?, starts: [Start]?) -> Bool {
        binding(startId: startId, starts: starts) == .unchanged
    }

    /// The doses the list names for the start ids of running Activities. An
    /// Activity without a start id never takes one of them over its
    /// countdown: each start has exactly one Activity.
    public static func claimed(by startIds: [String], in starts: [Start]?) -> [StartedDose] {
        (starts ?? []).filter { entry in startIds.contains { RelayStartId.same($0, entry.startId) } }.map(\.dose)
    }
}
