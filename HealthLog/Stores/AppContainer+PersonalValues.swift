import Foundation

/// Feeds the person's own metrics and the mood into "My value" on the iPhone
/// and on the Watch (#369), from the stores that already hold them.
extension AppContainer {
    func wirePersonalValues() {
        Self.wirePersonalValues(
            writer: widgetSnapshotWriter, watch: watchSession, customMetrics: customMetricsStore, mood: moodStore,
            calendar: { ProfileDay.calendar() }
        )
    }

    static func wirePersonalValues(
        writer: WidgetSnapshotWriter,
        watch: WatchSessionCoordinator,
        customMetrics: CustomMetricsStore,
        mood: MoodStore,
        calendar: @escaping @MainActor () -> Calendar
    ) {
        let previousMetrics = customMetrics.onMetricsDidChange
        customMetrics.onMetricsDidChange = { [weak customMetrics, weak watch] in
            previousMetrics?()
            guard let customMetrics else { return }
            let metrics = customMetrics.metrics
            let entries = customMetrics.entriesByMetric
            let days = calendar()
            writer.refreshOwnMetrics { stored in
                WidgetSnapshot.MetricGlance.ownMetrics(metrics, loaded: { entries[$0] ?? [] }, stored: stored, calendar: days)
            }
            watch?.pushCurrentCoalesced()
        }

        // Siri and shortcuts write past the store.
        LogCustomMetricValue.onRecorded = { [weak customMetrics] entry, metricID, entryID in
            await customMetrics?.entryWasRecorded(entry, id: entryID, metricID: metricID)
        }

        let previousMood = mood.onEntriesDidChange
        mood.onEntriesDidChange = { [weak mood] in
            previousMood?()
            // Before the list is there only what was logged here is known;
            // the stored line must not shrink to it.
            guard let mood, mood.hasLoadedEntries else { return }
            writer.refreshMoodGlance(WidgetSnapshot.MetricGlance.mood(mood.entries, calendar: calendar()))
        }

        watch.personalProvider = { [weak customMetrics, weak mood] known in
            let days = calendar()
            let own = known.filter { WidgetValueChoice.isNamePrivate($0.id) }
            let moods = known.filter { $0.id == WidgetValueChoice.mood }
            let metrics = customMetrics.flatMap { store -> [WatchReading]? in
                guard store.hasLoaded else { return nil }
                return WidgetSnapshot.MetricGlance.ownMetrics(
                    store.metrics, loaded: store.entries(for:), stored: own.map(\.glance), calendar: days
                ).map(WatchReading.init)
            }
            // A mood logged before the list is there is newer than the known one.
            let current = mood.flatMap { WidgetSnapshot.MetricGlance.mood($0.entries, calendar: days) }.map(WatchReading.init)
            let moodReading = mood?.hasLoadedEntries == true ? [current].compactMap(\.self) : WatchReading.newer(current, than: moods.first)
            return (metrics ?? own) + moodReading
        }

        // The watch app was opened and asks for current data.
        let previousRefresh = watch.dataRefresh
        watch.dataRefresh = { [weak customMetrics] in
            await previousRefresh?()
            await customMetrics?.load()
        }
    }

    /// The list of own metrics, read when the app comes to the front: a value
    /// logged or deleted on the web is newer than the widget's.
    func refreshOwnMetrics() async {
        await customMetricsStore.load()
    }
}

private extension WatchReading {
    /// A mood of this process on top of the one the wrist has; the days of the
    /// known line stay.
    static func newer(_ current: WatchReading?, than known: WatchReading?) -> [WatchReading] {
        guard let current, let known else { return [current ?? known].compactMap(\.self) }
        guard current.latest.recordedAt > known.latest.recordedAt else { return [known] }
        return [WatchReading(latest: current.latest, trend: known.trend + current.trend)]
    }
}
