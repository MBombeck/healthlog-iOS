import SwiftUI

/// The body-render ordering/visibility helpers, hoisted off
/// `extension DashboardScreen` into a free static namespace so the new
/// store-scoped leaf hosts (`DashboardMetricsHost` in `Sub/DashboardSlots.swift`)
/// can call them WITHOUT re-introducing a body dependency on `DashboardScreen`
/// itself.
///
/// **Why a static helper, not extension members.** Under Observation, every
/// `@Observable` property read during a view's `body` registers a dependency on
/// THAT view. The pre-INV-3 `DashboardScreen.body` called these helpers inline,
/// so the layout/store/moduleGate reads landed on the screen body — any unrelated
/// mutation re-rendered the whole home surface. By moving the render logic here as
/// pure statics that take the stores as parameters, the leaf host that calls them
/// (and reads the stores via its OWN `@Environment`) is the only view that takes
/// the dependency.
///
/// **Behaviour is byte-identical** to the previous `extension DashboardScreen`
/// members — same filter/sort rules, same load-bearing `gate.modules` and
/// `store.policyTick` Observation touches (INV-3 hazards C3/C4), same memoised
/// lookups. The reads still happen during the CALLER's `body`, so the
/// `@Observable` dependency chain is preserved on the calling leaf.
@MainActor
enum DashboardMetricOrdering {
    /// The union of `MetricKind`s owned by every server-disabled module.
    /// Empty when no `ModuleGate` is wired (previews / tests) or every module is
    /// on. Reading `moduleGate.modules` (via the memoised accessor) makes the
    /// CALLER re-evaluate when the map changes (the gate is `@Observable`).
    static func moduleDisabledMetricKinds(container: AppContainer?) -> Set<MetricKind> {
        guard let gate = container?.moduleGate else { return [] }
        // W-PERF-SWR (High) — the per-call set-build (loop over every
        // `ModuleKey` × its kinds) is memoized on the gate keyed on `modules`,
        // so `orderedMetrics`'s up-to-3×-per-body call no longer rebuilds it.
        // The accessor reads `modules` internally → the @Observable dependency
        // is preserved (a disable still flips the tile out).
        return gate.dashboardDisabledMetricKinds()
    }

    /// Applies the user's preferred order + visibility to the metrics array
    /// returned by `/api/dashboard/summary`. The layout store is the authority on
    /// which tiles appear and in what sequence.
    ///
    /// Behaviour rules:
    /// - Drop metrics whose corresponding widget id is `tileVisible: false`.
    /// - Keep metrics whose widget id is unknown to the layout (defensive
    ///   against server adding a kind before the layout endpoint catches up).
    /// - Sort by the layout's `order`. Unmapped metrics float to the end.
    /// - #20 — with resting heart rate in `digest`, the pulse slot shows the
    ///   resting tile and the standalone resting tile is not repeated
    ///   (``DashboardPulseTileSource``). The slot keeps the pulse row's order,
    ///   visibility and pin; the empty-tile policy judges the tile it shows.
    static func orderedMetrics(
        _ metrics: [DashboardMetric],
        digest: ComprehensiveDigest?,
        store: DashboardStore,
        layoutStore: DashboardLayoutStore,
        container: AppContainer?
    ) -> [DashboardMetric] {
        orderedSlots(metrics, digest: digest, store: store, layoutStore: layoutStore, container: container)
            .map(\.metric)
    }

    /// ``orderedMetrics(_:digest:store:layoutStore:container:)`` with the layout
    /// row that owns each tile. "Remove from Home" has to act on that row
    /// (`layoutKind`), not on the kind the tile shows: in the pulse slot the two
    /// differ, and hiding the resting row leaves the tile where it is (#37).
    /// `includingEmpty` also returns the tiles the empty-tile policy hides,
    /// for the line that names them (``DashboardEmptyValues``).
    static func orderedSlots(
        _ metrics: [DashboardMetric],
        digest: ComprehensiveDigest?,
        store: DashboardStore,
        layoutStore: DashboardLayoutStore,
        container: AppContainer?,
        includingEmpty: Bool = false
    ) -> [DashboardPulseTileSource.Slot] {
        // The two id→order / id→visibility dictionaries depend ONLY on
        // the layout, so they're memoized on the store (`widgetOrderLookup`) and
        // recomputed only when the layout changes — not on every body eval driven
        // by an unrelated store's churn. The per-metric live reads (`policyTick`,
        // `metricStates`, `recentlyPinnedIds`) stay in the closure below so the
        // empty-tile policy still re-evaluates on data changes.
        let lookup = layoutStore.widgetOrderLookup
        let orderById = lookup.orderById
        let visibilityById = lookup.visibilityById
        // Drop tiles whose owning module is switched OFF server-side. The
        // gate fails open (all-on) when the server map is absent / not loaded,
        // so this is a no-op until the #30 deploy goes live.
        let moduleDisabledKinds = moduleDisabledMetricKinds(container: container)
        let pulseTileVisible = !moduleDisabledKinds.contains(.pulse)
            && (DashboardWidgetId.id(forMetricKind: .pulse).map { visibilityById[$0] != false } ?? true)
        return DashboardPulseTileSource
            .slots(
                for: metrics,
                digest: digest,
                restingState: store.metricStates[.restingHeartRate],
                pulseTileVisible: pulseTileVisible,
                hrvMeasure: hrvMeasure(store: store, container: container, blocked: moduleDisabledKinds)
            )
            .compactMap { slot -> (Int, DashboardPulseTileSource.Slot)? in
                let metric = slot.metric
                // Module-gated kind hidden by a server-disabled module.
                if moduleDisabledKinds.contains(slot.layoutKind) || moduleDisabledKinds.contains(metric.kind) {
                    return nil
                }
                guard let widgetId = DashboardWidgetId.id(forMetricKind: slot.layoutKind) else {
                    // Unknown to the layout — keep it (float to end).
                    return (.max, slot)
                }
                // Hidden by the user.
                if visibilityById[widgetId] == false { return nil }
                // V051B F1b + V052-A1 N1 — auto-hide tiles with no data ever,
                // and additionally hide tiles whose per-kind state stayed
                // `.unknown`/`.loading` after `recentAll()` failed (fan-out
                // settled but no derivation landed). Both branches require
                // the metric itself to carry no remembered value or sparkline.
                // Touch `policyTick` so the @Observable
                // dependency chain re-evaluates this predicate when the
                // post-settle 1.6s tick fires. Without this read, a cold
                // launch with HK + network both failing would leave tiles
                // on `.loading` forever (no further state change drives a
                // re-render past the 1.5s grace window).
                _ = store.policyTick
                // NEVER auto-hide a tile the user explicitly
                // pinned via "Add to Home". A freshly pinned synth tile has
                // no data yet, so the empty-tile policy would filter it right
                // back out (operator bug: "pin does nothing"). The explicit
                // pin is the user's intent; render it (skeleton / em-dash)
                // until the per-kind fan-out resolves. Genuinely-empty
                // NON-pinned tiles still auto-hide as before.
                let isUserPinned = layoutStore.recentlyPinnedIds.contains(widgetId)
                if !includingEmpty, !isUserPinned,
                   DashboardEmptyTilePolicy.shouldAutoHide(
                       metric,
                       states: store.metricStates,
                       fanOutSettledAt: store.fanOutSettledAt
                   ) { return nil }
                return (orderById[widgetId] ?? .max, slot)
            }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
    }

    /// Home D's charts under the tiles (``DashboardHomeCharts``): the web's
    /// measurement charts whose chart switch is on and that have data, in the
    /// saved order. Independent of the tile switch. A switched-off module
    /// takes its chart away, as it does the tile. The pulse chart shows the
    /// resting series when there is one; with only resting heart rate the
    /// resting tile stands in for it, as the web's pulse chart does.
    static func chartSlots(
        _ metrics: [DashboardMetric],
        digest: ComprehensiveDigest?,
        store: DashboardStore,
        layoutStore: DashboardLayoutStore,
        container: AppContainer?
    ) -> [DashboardPulseTileSource.Slot] {
        let moduleDisabledKinds = moduleDisabledMetricKinds(container: container)
        _ = store.policyTick
        var available: [MetricKind: DashboardPulseTileSource.Slot] = [:]
        let slots = DashboardPulseTileSource.slots(
            for: metrics,
            digest: digest,
            restingState: store.metricStates[.restingHeartRate],
            pulseTileVisible: true,
            hrvMeasure: hrvMeasure(store: store, container: container, blocked: moduleDisabledKinds)
        )
        for slot in slots {
            if moduleDisabledKinds.contains(slot.layoutKind) || moduleDisabledKinds.contains(slot.metric.kind) {
                continue
            }
            if DashboardEmptyTilePolicy.shouldAutoHide(
                slot.metric,
                states: store.metricStates,
                fanOutSettledAt: store.fanOutSettledAt
            ) { continue }
            if available[slot.layoutKind] == nil { available[slot.layoutKind] = slot }
        }
        if available[.pulse] == nil, let resting = available[.restingHeartRate] {
            available[.pulse] = DashboardPulseTileSource.Slot(layoutKind: .pulse, metric: resting.metric)
        }
        return DashboardHomeCharts.ordered(widgets: layoutStore.layout.widgets, available: available)
    }

    /// The account's HRV measure for the HRV slot (#2013, ``HRVMeasureRule``).
    static func hrvMeasure(store: DashboardStore, container: AppContainer?, blocked: Set<MetricKind>) -> MetricKind {
        DashboardHRVTileSource.measure(
            family: container?.serverStatsStores.recovery.family,
            rmssdState: store.metricStates[.hrvRMSSD],
            blocked: blocked
        )
    }

    /// Tile visibility of the `medications` widget row.
    /// Gates every compliance surface on Home (ring card on cards/list, mini-card
    /// on hero) so the customize screen's "Medications" toggle has a real effect.
    /// Defaults to visible when the row is missing (defensive against a server
    /// layout that drops the id — never hide silently).
    static func medicationsTileVisible(layoutStore: DashboardLayoutStore) -> Bool {
        layoutStore.layout.widgets
            .first { $0.id == DashboardWidgetId.medications }?
            .effectiveTileVisible ?? true
    }

    /// `true` only when every metric-mappable widget row in the layout is
    /// explicitly tile-hidden — i.e. the empty grid is the user's own doing.
    /// Non-metric rows (`medications`, `mood`, …) don't count: they never render
    /// in the tile strip, so their visibility can't empty it.
    static func hasUserHiddenAllMetricTiles(layoutStore: DashboardLayoutStore) -> Bool {
        let metricRows = layoutStore.layout.widgets
            .filter { DashboardWidgetId.metricKind(forId: $0.id) != nil }
        guard !metricRows.isEmpty else { return false }
        return metricRows.allSatisfy { !$0.effectiveTileVisible }
    }
}
