import Foundation
@testable import HealthLog

/// Records what the phone hands to the system for the watch.
@MainActor
final class RecordingWatchLink: WatchSnapshotLink {
    var isReady = true
    var before: WatchSnapshot?
    private(set) var sent: [WatchSnapshot] = []
    private(set) var faceUpdates: [WatchSnapshot] = []
    private(set) var withdrawals = 0

    init(before: WatchSnapshot? = nil) {
        self.before = before
    }

    func lastSent() -> WatchSnapshot? {
        sent.last ?? before
    }

    func send(_ snapshot: WatchSnapshot) throws {
        sent.append(snapshot)
    }

    func sendToFace(_ snapshot: WatchSnapshot) {
        faceUpdates.append(snapshot)
    }

    func withdrawFaceUpdates() {
        withdrawals += 1
    }
}
