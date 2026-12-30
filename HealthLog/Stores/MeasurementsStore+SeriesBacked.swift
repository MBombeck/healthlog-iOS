import Foundation

/// The steps of the widgets (#378). The app's own pages read their series
/// themselves, so this one is read only while a widget that shows steps is
/// placed: Insights and a launch ask for nothing nobody sees (#204).
extension MeasurementsStore {
    /// Starts the read beside the recent page and does not hold it up. A read
    /// still under way is cancelled and awaited inside the new task, so the
    /// teardown that awaits the new one has both.
    func refreshSeriesBackedKinds(lease: AuthenticatedSessionLease) {
        let previous = seriesHydrationTask
        previous?.cancel()
        seriesHydrationTask = Task { [weak self, showsSeriesBacked] in
            await previous?.value
            guard await showsSeriesBacked(), !Task.isCancelled else { return }
            await self?.hydrateSeriesBackedKinds(lease: lease)
        }
    }

    /// Reads every kind whose `prefersSeriesForRecent` is true through
    /// `/api/measurements/series`. A failed read keeps the last series.
    func hydrateSeriesBackedKinds(lease: AuthenticatedSessionLease) async {
        for kind in MetricKind.allCases where kind.prefersSeriesForRecent {
            do {
                try lease.requireCurrent()
                let samples = try await repo.recent(kind: kind, limit: 400)
                try lease.requireCurrent()
                seriesBackedByKind[kind] = samples
            } catch {
                guard authenticatedEffectIsCurrent(lease) else { return }
                HLLog.api.warning(
                    "Series-backed recent fetch failed for \(kind.rawValue, privacy: .public): \(LogSanitizer.redact(String(describing: error)))"
                )
            }
        }
    }
}
