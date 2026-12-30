import Foundation

/// The readings and moods the wrist has sent and what became of them, kept
/// over a restart of the watch app: a reading that was not saved used to be
/// forgotten with it (#366).
struct WatchEntryState: Codable, Equatable {
    /// A mood action and its state, so a failed one can be sent again as it
    /// was, at its original time.
    struct TrackedAction: Codable, Equatable {
        let action: WatchAction
        var state: WatchActionState
    }

    var measurements = WatchMeasurementLog()
    var moodActions: [String: TrackedAction] = [:]
    var lastMoodActionID: String?
    /// Moods the phone's count does not have yet, by action id.
    var pendingMoodTaps: [String: Date] = [:]
    /// Tapped before the session was ready, not handed to the system yet.
    /// Handed over once more under the same id at worst, and the phone
    /// answers a known id from memory.
    var unsent: [WatchAction] = []

    /// What is still worth showing after a restart (``WatchMeasurementLog/prune(at:)``).
    mutating func prune(at now: Date) {
        measurements.prune(at: now)
        moodActions = moodActions.filter { _, tracked in
            let age = now.timeIntervalSince(tracked.action.tappedAt)
            return switch tracked.state {
            case .saved, .queued: false
            case .pending: age <= 24 * 60 * 60
            case .failed: age <= 7 * 24 * 60 * 60
            }
        }
    }
}

extension WatchLocalStore where Value == WatchEntryState {
    static var entries: WatchLocalStore {
        WatchLocalStore(filename: "watch-entries.json")
    }
}
