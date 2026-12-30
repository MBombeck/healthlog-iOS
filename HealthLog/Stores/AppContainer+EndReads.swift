import Foundation

extension AppContainer {
    /// Ends every read of the record that is leaving and empties the caches,
    /// in the one order that leaves nothing behind (#204). Every sign-out,
    /// server switch, record switch and data reset starts with it.
    ///
    /// The reads are cancelled first. The coordinator's purge then cancels the
    /// shared requests they wait on, so they end at once, and only when they
    /// have ended are the repositories' own caches emptied: a read still
    /// running would fill them again.
    func endReadsAndPurgeCaches() async {
        OutlivingLoads.shared.cancelAll()
        await api.cancelSharedReads()
        await swr.invalidateAll()
        await OutlivingLoads.shared.settle()
        await serverStatsRepos.invalidateAll()
    }
}
