import Foundation
import WatchConnectivity

/// How a snapshot leaves the phone. A seam, because a unit test has no paired
/// watch and "exactly one push per intake" has to be countable.
@MainActor
protocol WatchSnapshotLink {
    /// The system takes snapshots now.
    var isReady: Bool { get }
    /// The snapshot the phone handed over last, also by an earlier process.
    func lastSent() -> WatchSnapshot?
    /// The latest state, replacing an undelivered one.
    func send(_ snapshot: WatchSnapshot) throws
    /// The same state on the fast lane for the watch face, while the system
    /// grants transfers.
    func sendToFace(_ snapshot: WatchSnapshot)
    /// Takes undelivered fast lane snapshots back (sign-out).
    func withdrawFaceUpdates()
}

struct WCSessionSnapshotLink: WatchSnapshotLink {
    let session: WCSession

    var isReady: Bool {
        session.activationState == .activated
    }

    func lastSent() -> WatchSnapshot? {
        // `WCSession` keeps the last context this phone sent across launches.
        WatchTransport.decodeSnapshot(session.applicationContext)
    }

    func send(_ snapshot: WatchSnapshot) throws {
        try session.updateApplicationContext(WatchTransport.encode(snapshot: snapshot))
    }

    func sendToFace(_ snapshot: WatchSnapshot) {
        // Zero without one of our widgets on the active face, and once the
        // day's transfers are used up; the context still arrives then.
        guard session.remainingComplicationUserInfoTransfers > 0 else { return }
        session.transferCurrentComplicationUserInfo(WatchTransport.encode(snapshot: snapshot))
    }

    func withdrawFaceUpdates() {
        for transfer in session.outstandingUserInfoTransfers
            where WatchTransport.decodeSnapshot(transfer.userInfo) != nil
        {
            transfer.cancel()
        }
    }
}
