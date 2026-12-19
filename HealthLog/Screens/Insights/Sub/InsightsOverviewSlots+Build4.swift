import SwiftUI

// Further overview section slots; the sibling `InsightsOverviewSlots.swift`
// owns the composition. Same store-scoped-leaf idiom as that file: each slot
// reads the SMALLEST set of `@Observable` stores it needs, so a refresh
// invalidates only that slot.

// MARK: - Rhythm-events slot (RhythmEventsStore + Backend)

/// **The `rhythm-events` overview section.**
///
/// The card (device-flagged categorical-event timeline + the permanent
/// regulatory disclaimer) has existed since v0.12 and was mounted inside
/// `InsightsServerDerivedOverview` — but the overview's only call site handed it
/// a hardcoded empty array, so it suppressed itself unconditionally. The web
/// renders it on BOTH the dashboard and the Insights overview; iOS showed it
/// only as the Home tile. This slot feeds it the real store.
///
/// Self-suppression is unchanged and load-bearing: `RhythmEventsStore.events` is
/// empty on `hasEvents:false` / 404 / 422 / error, and the card renders nothing
/// for an empty list — no header, no shell, no alarming empty card.
struct InsightsRhythmEventsSlot: View {
    let appContainer: AppContainer?

    @Environment(RhythmEventsStore.self) private var rhythmEventsStore

    var body: some View {
        if InsightsOverviewGate.isVisible(.rhythmEvents, appContainer) {
            InsightsRhythmEventsCard(events: rhythmEventsStore.events)
        }
    }
}

// MARK: - Clinical-signals slots (ClinicalSignalsStore + Backend + owning module)

/// v1.25 — the baseline-drift health-status card. Self-suppresses
/// when the server read is absent (server-authoritative).
///
/// Split out of the former combined
/// `InsightsClinicalSignalsSlot` because web models `health-status` and
/// `breathing` as two INDEPENDENT overview sections; keeping them fused would
/// have made one of the two section toggles a lie.
struct InsightsHealthStatusSlot: View {
    let appContainer: AppContainer?

    @Environment(ClinicalSignalsStore.self) private var clinicalSignalsStore

    var body: some View {
        if InsightsOverviewGate.isVisible(.healthStatus, appContainer) {
            InsightsHealthStatusCard(status: clinicalSignalsStore.healthStatus)
        }
    }
}

/// v1.25 — the sleep-breathing screening card. See
/// ``InsightsHealthStatusSlot`` for why the two are separate slots.
struct InsightsBreathingSlot: View {
    let appContainer: AppContainer?

    @Environment(ClinicalSignalsStore.self) private var clinicalSignalsStore

    var body: some View {
        if InsightsOverviewGate.isVisible(.breathing, appContainer) {
            InsightsBreathingScreeningCard(screening: clinicalSignalsStore.breathing)
        }
    }
}

// MARK: - Labs-changes slot (ClinicalSignalsStore + Backend + `labs` module)

/// **The `labs-changes` overview section.**
///
/// `LabsChangesCard` was built for v1.25 but mounted in exactly one place
/// (`LabsScreen.swift:202`). The web renders it on the Insights overview too,
/// where "what changed since your last panel" is the piece of lab context that
/// belongs next to the day's other awareness cards. Same DTO, same store, no new
/// data path.
///
/// **Closing (server 1.50.0, #1644).** With `account.dismissed-hints` the
/// card is the account hint `labs-changes.<latestDate>`, as on the web's
/// overview: closed there or on Labs it is closed here, and it can be closed
/// here for the account. Without the key there is no close on the overview:
/// the Labs screen's own per-panel dismissal (`LabsChangesDismissStore`) is a
/// matter of that screen, and the card self-suppresses on `hasContent` alone.
struct InsightsLabsChangesSlot: View {
    let appContainer: AppContainer?

    @Environment(ClinicalSignalsStore.self) private var clinicalSignalsStore

    var body: some View {
        let hints = appContainer?.dismissedHintsStore
        let latestDate = clinicalSignalsStore.labsChanges?.latestDate
        if InsightsOverviewGate.isVisible(.labsChanges, appContainer),
           !LabsChangesAccountHint.isClosed(latestDate: latestDate, in: hints)
        {
            LabsChangesCard(
                changes: clinicalSignalsStore.labsChanges,
                onDismiss: LabsChangesAccountHint.closesOnAccount(latestDate: latestDate, in: hints)
                    ? { Task { await LabsChangesAccountHint.close(latestDate: latestDate, in: hints) } }
                    : nil
            )
        }
    }
}

// MARK: - Vitals slot (DashboardStore)

/// **The `vitals` overview section, remounted.**
///
/// `InsightsVitalsDashboard` was written for W52 and then orphaned: the v0.14.1
/// §4 overview rework dropped its call site and never restored one, leaving a
/// fully-built, fully-tested block with ZERO call sites in the tree. That is the
/// concrete reason the operator reported "BMI / Gewicht / Schlaf sieht man auf
/// der Übersicht nicht" — the web renders `SECTION_VITALS` there and iOS
/// rendered nothing.
///
/// No new data path: it reads `DashboardStore.summary?.metrics`, the same array
/// the Home tiles already fetch, so remounting costs no extra round-trip.
struct InsightsVitalsSlot: View {
    let appContainer: AppContainer?
    /// Deep-nav into a vital's Insights page.
    let onSelect: (MetricKind) -> Void

    @Environment(DashboardStore.self) private var dashboardStore
    /// 1.5 VERDICTS — the target and snapshot verdicts, as on Today.
    @Environment(InsightsTargetsStore.self) private var insightsTargetsStore
    @Environment(DailyBriefingStore.self) private var briefingStore

    var body: some View {
        InsightsVitalsDashboard(
            metrics: dashboardStore.summary?.metrics ?? [],
            onSelect: onSelect,
            container: appContainer,
            trendVerdicts: TileTrendVerdicts(
                targets: insightsTargetsStore.response,
                snapshot: briefingStore.snapshotBriefing
            ),
            hrvMeasure: DashboardMetricOrdering.hrvMeasure(
                store: dashboardStore,
                container: appContainer,
                blocked: DashboardMetricOrdering.moduleDisabledMetricKinds(container: appContainer)
            )
        )
    }
}
