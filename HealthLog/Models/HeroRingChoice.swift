import Foundation

/// **Which rings the score row on Home shows, and in what order** (server
/// 1.51, #232, behind ``ServerFeatureKey/dashboardHeroRings``).
///
/// Alex's rule, which the server implements: three rings by default (the
/// Health score, the sleep score, readiness); by hand as many more as the
/// person likes, up to every ring the server offers, the cycle ring
/// included; the person decides which and in what order. At least one ring
/// stays chosen.
///
/// The choice lives in the layout's existing fields: `heroRingOrder` holds
/// the chosen rings in order (the Health score only when chosen),
/// `selectedScoreRings` the chosen rings other than the Health score
/// (`src/lib/dashboard/hero-rings.ts`, `heroRingFields`). The row itself
/// draws `DailyMorning.heroRings.shown` and works nothing out.
///
/// Without the key nothing here applies: the picker keeps its cap of three
/// score rings with the Health score always first (``ScoreRingID/maxSelected``).
public enum HeroRingChoice {
    /// The row of anyone who never chose (server `DEFAULT_HERO_RINGS`).
    public static let defaultChosen: [HeroRingID] = [.healthScore, .sleepScore, .readiness]

    /// What the row held before 1.51 for anyone who never chose; the server
    /// fills it to three from the default.
    static let legacyDefault: [HeroRingID] = [.healthScore, .medCompliance]

    /// Both defaults as the server resolves them, the 1.50 one filled to
    /// three: what an account holds that never chose a ring.
    static let neverChosen: [[HeroRingID]] = [
        defaultChosen, chosen(resolved: nil, storedOrder: legacyDefault.map(\.rawValue))
    ]

    /// Every ring the picker can list, in the server's order
    /// (`HERO_RING_CHOICES`).
    public static let catalogue: [HeroRingID] = [
        .healthScore, .sleepScore, .readiness, .recovery, .medCompliance, .cycle
    ]

    /// Whether the server lists ``ServerFeatureKey/dashboardHeroRings``.
    public static func isOpen(featureKeys: String?) -> Bool {
        ServerFeatureKeys.isOpen(.dashboardHeroRings, in: featureKeys)
    }

    /// The most rings a person may choose. With the key: every ring the
    /// picker offers (the server has no cap below the whole set). Without
    /// it: the anchor plus three score rings, as before.
    public static func maximum(heroRingsOpen: Bool, offered: [HeroRingID]) -> Int {
        heroRingsOpen ? max(1, offered.count) : HeroRingID.maxOrderLength
    }

    /// The chosen rings to pre-fill the picker with: the server's resolved
    /// `heroRings.chosen` when the morning carries it, else the layout's
    /// stored order read by the server's rule (`chosenHeroRings`): known,
    /// distinct ids in order; none is the default; the untouched 1.50
    /// default is filled to three.
    public static func chosen(resolved: [HeroRingID]?, storedOrder: [String]?) -> [HeroRingID] {
        if let resolved, !resolved.isEmpty { return distinct(resolved) }
        let stored = distinct((storedOrder ?? []).compactMap(HeroRingID.init(rawValue:)))
        if stored.isEmpty { return defaultChosen }
        if stored == legacyDefault {
            return stored + defaultChosen.filter { !stored.contains($0) }.prefix(defaultChosen.count - stored.count)
        }
        return stored
    }

    /// The rings the picker lists: the server's `heroRings.choices` when the
    /// morning carries them, else every ring but the cycle (which only the
    /// server may offer, while a cycle is tracked). A chosen ring is always
    /// listed, so a choice never vanishes from its list.
    public static func offered(choices: [HeroRingID]?, chosen: [HeroRingID]) -> [HeroRingID] {
        let base = choices ?? catalogue.filter { $0 != .cycle }
        return catalogue.filter { base.contains($0) || chosen.contains($0) }
    }

    /// The two layout fields that store `chosen`, as the server writes them
    /// (`heroRingFields`): the order is the chosen rings, the selection the
    /// chosen rings other than the Health score. Empty is the default.
    public static func fields(_ chosen: [HeroRingID]) -> (selected: [String], order: [String]) {
        let rings = chosen.isEmpty ? defaultChosen : distinct(chosen)
        return (rings.filter { $0 != .healthScore }.map(\.rawValue), rings.map(\.rawValue))
    }

    /// `ring` added at the end, or taken out; the last ring stays.
    public static func toggling(_ ring: HeroRingID, in chosen: [HeroRingID], maximum: Int) -> [HeroRingID] {
        if let index = chosen.firstIndex(of: ring) {
            guard chosen.count > 1 else { return chosen }
            var next = chosen
            next.remove(at: index)
            return next
        }
        guard chosen.count < maximum else { return chosen }
        return chosen + [ring]
    }

    /// `ring` one place earlier (`offset` -1) or later (+1); unchanged at an end.
    public static func moving(_ ring: HeroRingID, by offset: Int, in chosen: [HeroRingID]) -> [HeroRingID] {
        guard let from = chosen.firstIndex(of: ring) else { return chosen }
        let to = from + offset
        guard chosen.indices.contains(to) else { return chosen }
        var next = chosen
        next.swapAt(from, to)
        return next
    }

    private static func distinct(_ rings: [HeroRingID]) -> [HeroRingID] {
        var seen = Set<HeroRingID>()
        return rings.filter { seen.insert($0).inserted }
    }
}
