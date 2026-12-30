import Foundation

extension WatchRing {
    /// The rings of the Home score row, in its order and with its numbers,
    /// then the other rings a widget may be set to. The cycle travels only
    /// when the person put it on Home, so nothing ever suggests it.
    @MainActor
    static func current(
        digest: DailyDigest?,
        morning: DailyMorning?,
        day: String?,
        shortLabels: Bool = ServerFeatureKeys.isOpen(.dailyScoresShortLabels),
        heroRings: Bool = ServerFeatureKeys.isOpen(.dashboardHeroRings),
        isModuleEnabled: (ModuleKey) -> Bool
    ) -> [WatchRing] {
        var tiles = TodayScoreRowPresentation.tiles(
            digest: digest, morning: morning, shortLabels: shortLabels, heroRings: heroRings, isModuleEnabled: isModuleEnabled
        )
        let onHome = Set(tiles.map(\.id))
        if heroRings, morning?.heroRings != nil {
            let others = HeroRingChoice.catalogue.filter { $0 != .cycle && !onHome.contains(TodayScoreTile.Score($0)) }
            tiles += TodayScoreRowPresentation.chosenTiles(
                others, digest: digest, scores: morning?.scores, shortLabels: shortLabels
            )
        }
        return tiles.compactMap { tile in
            guard let ring = HeroRingID.allCases.first(where: { TodayScoreTile.Score($0) == tile.id }) else { return nil }
            return WatchRing(
                id: ring.rawValue,
                name: tile.name,
                shortName: tile.shortName,
                valueText: tile.value,
                fraction: tile.fraction,
                band: tile.tone.band?.wireToken,
                day: morning?.scores?.score(ring)?.ring.asOfDay ?? day,
                isStale: tile.isStale,
                isOnHome: onHome.contains(tile.id),
                readDay: day
            )
        }
    }
}

private extension HLScoreBand {
    /// The server's word for the band, what ``init(serverBand:)`` reads.
    var wireToken: String {
        switch self {
        case .good: "green"
        case .fair: "yellow"
        case .low: "red"
        }
    }
}

private extension DailyMorning.Scores {
    func score(_ ring: HeroRingID) -> DailyMorning.Score? {
        switch ring {
        case .healthScore: nil
        case .sleepScore: sleep
        case .readiness: readiness
        case .recovery: recovery
        case .medCompliance: medications
        case .cycle: cycle
        }
    }
}
