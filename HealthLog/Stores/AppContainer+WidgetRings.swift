import Foundation
import WidgetKit

/// Feeds the rings and the steps of "My rings" and "My overview" (#379)
/// from the stores that already hold them. No read is added for the rings;
/// the steps read their day series and, once, the person's target ranges
/// when nothing else has, and only while a widget that shows them is placed.
extension AppContainer {
    /// The rings, with every morning read. A server without
    /// ``ServerFeatureKey/dashboardHeroRings`` leaves the list empty, and the
    /// widgets know the health score alone, as before.
    static func wireRingWidgetSnapshot(writer: WidgetSnapshotWriter, digestStore: DailyDigestStore) {
        let previous = digestStore.onMorningDidChange
        digestStore.onMorningDidChange = { [weak digestStore] morning in
            previous?(morning)
            let isOpen = ServerFeatureKeys.isOpen(.dashboardHeroRings)
            // The store drops yesterday's morning before it reads today's.
            // The stored rings know their own day, so they stay meanwhile.
            guard morning != nil || !isOpen else { return }
            writer.refreshRings(WidgetRingGlance.home(digest: digestStore?.digest, morning: morning, heroRings: isOpen))
        }
    }

    /// The day totals of the step series and the goal out of the target
    /// ranges.
    static func wireStepsWidgetSnapshot(
        writer: WidgetSnapshotWriter,
        measurementsStore: MeasurementsStore,
        thresholdsStore: UserThresholdsStore,
        showsSteps: @escaping @Sendable () async -> Bool = AppContainer.hasStepsWidget,
        timeZone: @escaping @MainActor () -> TimeZone = { ProfileTimeZoneBox.shared.current }
    ) {
        let write: @MainActor () -> Void = { [weak measurementsStore, weak thresholdsStore] in
            // No entry: not read yet, or signed out. An empty one: no steps.
            guard let rows = measurementsStore?.seriesBackedByKind[.steps], let thresholdsStore else { return }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone()
            let goalIsKnown = thresholdsStore.lastLoadedAt != nil
            let steps = WidgetStepsGlance.make(
                rows: rows.map { (date: $0.recordedAt, value: $0.primaryValue) },
                goal: thresholdsStore.band(for: .activitySteps)?.min,
                now: .now,
                calendar: calendar
            )
            writer.refreshSteps(steps, goalIsKnown: goalIsKnown)
        }
        measurementsStore.showsSeriesBacked = showsSteps
        let previousSeries = measurementsStore.onSeriesBackedDidChange
        measurementsStore.onSeriesBackedDidChange = { [weak thresholdsStore] in
            previousSeries?()
            write()
            guard let thresholdsStore, thresholdsStore.lastLoadedAt == nil, !thresholdsStore.isLoading else { return }
            Task {
                guard await showsSteps(), thresholdsStore.lastLoadedAt == nil, !thresholdsStore.isLoading else { return }
                await thresholdsStore.load()
            }
        }
        let previousBands = thresholdsStore.onBandsDidChange
        thresholdsStore.onBandsDidChange = {
            previousBands?()
            write()
        }
    }

    /// Whether "My rings" or "My overview" is placed. A cold launch asks the
    /// server for nothing only a widget would show (``AppLaunchRequestBudgetTests``).
    nonisolated static func hasStepsWidget() async -> Bool {
        await withCheckedContinuation { continuation in
            WidgetCenter.shared.getCurrentConfigurations { result in
                let placed = (try? result.get()) ?? []
                continuation.resume(returning: placed.contains { [WidgetKind.healthScore, WidgetKind.overview].contains($0.kind) })
            }
        }
    }
}

extension WidgetRingGlance {
    /// The rings the Home score row draws, in its order, then the chosen ones
    /// without a value today, then the others the server offers. Numbers, bands and short names are those
    /// of the row itself (``TodayScoreRowPresentation``).
    ///
    /// The cycle is on the list only while it stands on Home: the server reads
    /// it for nobody else, and nothing may suggest it.
    @MainActor
    static func home(
        digest: DailyDigest?,
        morning: DailyMorning?,
        shortLabels: Bool = ServerFeatureKeys.isOpen(.dailyScoresShortLabels),
        heroRings: Bool = ServerFeatureKeys.isOpen(.dashboardHeroRings),
        now: Date = .now
    ) -> [WidgetRingGlance] {
        guard heroRings, let rings = morning?.heroRings else { return [] }
        let shown = rings.shownRings
        let chosen = rings.chosenRings.filter { !shown.contains($0) }
        let others = rings.choiceRings.filter { !shown.contains($0) && !chosen.contains($0) && $0 != .cycle }
        return (shown + chosen + others).map { ring in
            let tile = TodayScoreRowPresentation.chosenTiles(
                [ring], digest: digest, scores: morning?.scores, shortLabels: shortLabels
            ).first
            let name = TodayScoreRowPresentation.name(of: TodayScoreTile.Score(ring))
            return WidgetRingGlance(
                kindRaw: ring.rawValue,
                name: tile?.name ?? name,
                shortName: tile?.shortName ?? name,
                value: tile.flatMap { $0.isStale ? nil : $0.value },
                spokenValue: morning?.scores?.countLine(ring),
                fraction: tile?.fraction ?? 0,
                bandRaw: tile?.tone.band?.serverToken,
                line: tile?.line,
                isStale: tile?.isStale ?? false,
                isOnHome: shown.contains(ring),
                readAt: now
            )
        }
    }
}

private extension HLScoreBand {
    /// The word ``init(serverBand:)`` reads back.
    var serverToken: String {
        switch self {
        case .good: "green"
        case .fair: "yellow"
        case .low: "red"
        }
    }
}

private extension DailyMorning.Scores {
    /// The server's words for a ring whose centre is a count, not a score.
    func countLine(_ ring: HeroRingID) -> String? {
        switch ring {
        case .medCompliance: medications?.line
        case .cycle: cycle?.line
        case .healthScore, .sleepScore, .readiness, .recovery: nil
        }
    }
}
