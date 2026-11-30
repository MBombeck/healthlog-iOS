import Foundation

// **Device test 27.11. — an Activity the relay started is always reported.**
//
// The relay's updates and its end reach an Activity only once the server
// holds its update token with `relayStart: true` (and the start id, #196).
// Until 1.7.0 (332) the token went out when it changed and never again: a
// registration built before `/me` was read in this process (a launch by the
// push-to-start itself, a background refresh, a silent push) carries no relay
// part at all, and nothing sent the token afterwards. The server then kept
// `relay_started = false` and updated nothing.
//
// Here the store remembers what the server took. While a running Activity is
// not among it, the report is owed: it goes with the next registration, a
// process that has not read `/me` yet reads it first, and one without the
// APNs token of this launch asks the system for it.

/// What the server holds of the Activities the relay started.
struct RelayActivityReport: Equatable {
    /// By update token: the start id the server took it with, `""` for none.
    var taken: [String: String] = [:]
    /// `/me` was read in this process. Before that the registration carries
    /// no relay part (``PushRelayStore/registrationFields(apnsTokenHex:)``).
    var capabilityRead = false
    /// The last reading asked for because a report was owed.
    var readAskedAt: Date?

    /// Not more often than this does an owed report ask for `/me`.
    static let readInterval: TimeInterval = 60

    /// Whether one of `tokens` has not reached the server as it is now: the
    /// token itself, or the start id it has since got.
    func owes(tokens: [String], startIds: [String: String]) -> Bool {
        tokens.contains { taken[$0] != (startIds[$0] ?? "") }
    }

    /// The server took a body with these entries; a token that left the
    /// device is forgotten.
    mutating func note(taken entries: [RelayStartedActivityToken], running tokens: [String]) {
        for entry in entries {
            taken[entry.token] = entry.startId ?? ""
        }
        taken = taken.filter { tokens.contains($0.key) }
    }
}

extension PushRelayStore {
    /// A running Activity of the relay has not reached the server yet.
    var relayActivityReportOwed: Bool {
        liveActivityUpdatesOn
            && activityReport.owes(tokens: relayStartedActivityTokens, startIds: relayStartedActivityStartIds)
    }

    /// Sends what is owed. Called after every pass over the running
    /// Activities (launch, foreground, background refresh, a push, a token).
    /// Nothing owed: nothing happens. An unchanged body is dropped by the
    /// registration's own dedup, so a server that refuses the tokens is not
    /// asked again and again.
    func reportRelayActivitiesIfOwed() async {
        guard relayActivityReportOwed else { return }
        guard activityReport.capabilityRead else {
            // This process has not read `/me`: the body would carry no relay
            // part. The reading posts once it knows (``apply(_:)``).
            let now = clock()
            if let asked = activityReport.readAskedAt,
               now.timeIntervalSince(asked) < RelayActivityReport.readInterval { return }
            activityReport.readAskedAt = now
            await refresh()
            return
        }
        await (reRegisterFetchingToken ?? reRegister)?()
    }

    /// The server took a registration with these relay entries.
    func noteRelayActivitiesTaken(_ fields: DeviceRegistrationPushFields) {
        activityReport.note(taken: fields.relayStartedActivities, running: relayStartedActivityTokens)
    }
}
