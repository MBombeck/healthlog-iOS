import Foundation

// Parity Build 4 · Items 4.3 / 4.8 — the score-ring slice of the widgets
// layout: the hero ring SELECTION (v1.27.7) and, new in Build 4, the hero ring
// ORDER incl. the health-score anchor. Split out of `DashboardWidgetLayout.swift`
// for file-length discipline; pure movement plus the two order helpers.

public extension DashboardWidgetLayout {
    /// **v1.27.7 — set the hero score-ring selection.** Returns the whole
    /// layout with the new `selectedScoreRings` (deduped, clamped to
    /// ``ScoreRingID/maxSelected``, order-preserving). Its save sends the
    /// field (``wireBody(sending:)``); every other save leaves it out, so the
    /// server keeps the stored choice.
    func settingSelectedScoreRings(_ ids: [ScoreRingID]) -> DashboardWidgetLayout {
        settingScoreRings(selected: ids, heroOrder: nil)
    }

    /// **Set the selection AND/OR the hero ring order.**
    ///
    /// One helper for both fields because the ring editor commits them
    /// together: dropping a ring from the selection must also drop it from the
    /// order, and both belong in the SAME PUT so the server never sees a
    /// half-applied edit. `heroOrder: nil` leaves the order as it stands (the
    /// save sends the selection only, the server keeps its order); a non-nil order
    /// is reconciled against the new selection first, so an id the user just
    /// deselected can never survive in the order.
    func settingScoreRings(
        selected: [ScoreRingID],
        heroOrder: [HeroRingID]?
    ) -> DashboardWidgetLayout {
        var seen = Set<ScoreRingID>()
        let deduped = Array(
            selected.filter { seen.insert($0).inserted }.prefix(ScoreRingID.maxSelected)
        )
        // A ring id this build cannot name (a newer server's ring) is
        // carried back verbatim while the cap leaves room, instead of being
        // silently deselected by an edit that never showed it. The person's own
        // choice among the rings they can see comes first.
        let unknownKept = Array(
            unknownRawValues(selectedScoreRings) { ScoreRingID(rawValue: $0) != nil }
                .prefix(max(0, ScoreRingID.maxSelected - deduped.count))
        )
        return changing(
            selectedScoreRings: deduped.map(\.rawValue) + unknownKept,
            heroRingOrder: heroOrder.map { order in
                let known = HeroRingID.resolved(order: order, selected: deduped).map(\.rawValue)
                let storedUnknown = (heroRingOrder ?? []).filter(unknownKept.contains)
                let unknownOrder = storedUnknown + unknownKept.filter { !storedUnknown.contains($0) }
                return Array((known + unknownOrder).prefix(HeroRingID.maxOrderLength))
            }
        )
    }

    /// **Server 1.51 (#232) — set the rings of Home's score row.**
    /// Writes both fields the way the server stores a choice
    /// (``HeroRingChoice/fields(_:)``): the order is the chosen rings, the
    /// selection the chosen rings other than the Health score, no cap. A
    /// ring id this build cannot name (a later server's ring) that the
    /// stored order holds is carried back at its end, never dropped by an
    /// edit that did not show it. Only with
    /// ``ServerFeatureKey/dashboardHeroRings``: an older server refuses
    /// `CYCLE` and more than three.
    func settingHeroRings(_ chosen: [HeroRingID]) -> DashboardWidgetLayout {
        let fields = HeroRingChoice.fields(chosen)
        let unknownOrder = unknownRawValues(heroRingOrder) { HeroRingID(rawValue: $0) != nil }
        return changing(
            selectedScoreRings: fields.selected + unknownOrder,
            heroRingOrder: fields.order + unknownOrder
        )
    }

    /// The raw tokens in `raw` that `known` cannot parse, deduped, in order.
    internal func unknownRawValues(_ raw: [String]?, isKnown: (String) -> Bool) -> [String] {
        var seen = Set<String>()
        return (raw ?? []).filter { !isKnown($0) && seen.insert($0).inserted }
    }

    /// The current hero ring order, reconciled against the current selection —
    /// the pre-fill source for the order editor and the honest read of what the
    /// server will resolve.
    var resolvedHeroRingOrder: [HeroRingID] {
        HeroRingID.resolved(
            order: heroRingOrder?.compactMap(HeroRingID.init(rawValue:)),
            selected: resolvedScoreRingSelection
        )
    }

    /// **Whether the ring selection governs the Insights cards it covers**
    /// (only `RECOVERY_SCORE` today: readiness and the sleep score stand
    /// fixed at the head of Insights, the dose ring has no card).
    ///
    /// True whenever the layout carries a selection. That is every layout a
    /// server sends: it resolves the field on read, so an account that never
    /// chose gets the server's default, `[MED_COMPLIANCE]` up to 1.50 and
    /// `[SLEEP_SCORE, READINESS]` from 1.51 (#232). Neither default holds
    /// `RECOVERY_SCORE`, so for such an account the recovery card stays
    /// hidden on both versions and the Insights page looks the same. No
    /// server field tells a chosen default from an untouched one, so the app
    /// does not try. Only a layout without the field (before the first read)
    /// leaves every card to the local hide list.
    var hasExplicitScoreRingSelection: Bool {
        selectedScoreRings?.isEmpty == false
    }

    /// The current selection parsed back into the closed set (unknown/dropped
    /// ids ignored), falling back to ``ScoreRingID/defaultSelection`` when the
    /// layout carries none — the pre-selection source for the picker.
    var resolvedScoreRingSelection: [ScoreRingID] {
        guard let selectedScoreRings else { return ScoreRingID.defaultSelection }
        let parsed = selectedScoreRings.compactMap(ScoreRingID.init(rawValue:))
        return parsed.isEmpty ? ScoreRingID.defaultSelection : parsed
    }
}
