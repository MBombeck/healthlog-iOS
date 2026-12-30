import SwiftUI

// The per-card hide helpers + `HideScoreCardMenu` moved
// to `InsightsScoreCardsBlock+Visibility.swift`, to keep this file under the
// 600-line file-length budget after the show/hide additions (project
// file-length discipline).

/// **The derived values under "Your health scores" on the Insights overview.**
///
/// Every 0 to 100 score stands in the score row at the head of the page as
/// the same compact tile (``InsightsScoreHead``): Bereitschaft, Schlafscore
/// and Gesundheitsscore since server 1.50, and with them Erholung, Stress
/// and Belastung. This block holds what is no 0 to 100 score:
///
/// - **Cardio fitness, vascular age, HRV balance** as metric tiles
///   (``InsightsDerivedValueTile``, #334): a years delta or a band word
///   is a value, not a score, so it takes the metric tile's anatomy and the
///   metric role's grid instead of a second family of ring cards.
/// - **Signale des Tages** — an HONEST deviation-COUNT card (text/count, never a
///   ring, never AI).
///
/// Every derived value has exactly one surface (the old text lane was deleted
/// in 1.4 B4). Monochrome, no glass, reduce-motion-gated.
///
/// **Confidence gate (honest).** A core score whose server envelope is
/// `insufficient` renders a calm "noch nicht genug Daten" card, NOT a fake
/// score. The re-frame / count metrics simply self-suppress when absent.
struct InsightsScoreCardsBlock: View {
    /// The FULL derived metric list (`DerivedInsightsStore.metrics`) — both the
    /// `ok` and `insufficient` arms, so the confidence gate can render the calm
    /// state for a core score that hasn't enough data yet.
    let metrics: [DerivedMetricDTO]
    /// Deep-nav into a contributor's metric Insights page (reuses the overview's
    /// existing `trendChartMetric` push seam). `nil` → rows render non-tappable.
    let onSelectMetric: ((MetricKind) -> Void)?
    /// Deep-nav from the Stimmung contributor into the Mood special
    /// Insights page (mood is not a chartable `MetricKind`). `nil` → non-tappable.
    var onSelectMood: (() -> Void)?
    /// When false, the trailing "Signale des Tages" section is
    /// omitted so the host can render it elsewhere (the Insights overview hoists
    /// it BELOW the Einschätzung text via ``InsightsSignalsOfTheDaySection``).
    var showsSignals: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The metric role's grid caps its columns at the accessibility sizes
    /// (two from AX1, one from AX3), as every metric tile grid does.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Per-card hide state (local UI-pref). A card the operator hid
    /// (e.g. Recovery / Cardio-fitness with no Apple Watch) is dropped from the
    /// grid; re-enabled from the Insights customisation screen's "Score cards"
    /// toggles. Default empty → every renderable card shows (current behaviour).
    @Environment(WellnessCardVisibilityStore.self) private var cardVisibility
    /// The server-synced ring selection. It drives WHICH
    /// of the three shared ids render here and in what order; see
    /// ``InsightsScoreCardResolution`` for why each card has exactly one owner
    /// and why the web keeps this contract purely to feed iOS.
    ///
    /// OPTIONAL on purpose: the render-verify harnesses + previews mount this
    /// block outside the app's environment, and a non-optional lookup would trap
    /// there. `nil` resolves to "no explicit selection" → the pre-Build-4
    /// behaviour, which is exactly what a fixture render should show.
    @Environment(DashboardLayoutStore.self) private var dashboardLayoutStore: DashboardLayoutStore?
    /// Server 1.51: the resolved rings that pre-fill the score row's picker.
    @Environment(DailyDigestStore.self) private var digestStore: DailyDigestStore?
    /// The detail a tapped card opens: a derived score's, or the health
    /// score's. One sheet for both, so every card opens the same way.
    @State private var detail: InsightsScoreCardDetail?
    /// The in-place edit affordance. Before this the
    /// selection was only reachable from Settings → Appearance, so the setting
    /// changed a surface the user could not see it change.
    @State private var showRingPicker = false

    /// The 0 to 100 score ring the hide catalogue leads with. The tile
    /// itself stands at the head of the page (``InsightsScoreHead``); the id
    /// stays in ``hideableCardOrder`` so the ring selection and the hide
    /// list govern it as before.
    nonisolated static let ringScoreOrder = ["RECOVERY_SCORE"]

    /// The scores HealthLog estimates from heart data, in the web's order
    /// (`estimates-section.tsx`): stress, then strain.
    nonisolated static let estimateIDs = ["STRESS_SCORE", "STRAIN_SCORE"]

    /// The Cardio-Fitness id: a fitness-age years delta, a metric tile.
    nonisolated static let gaugeID = "FITNESS_AGE"
    /// The vascular-age years-delta id, a metric tile like Cardio-Fitness.
    nonisolated static let vascularID = "VASCULAR_AGE_DELTA"
    /// The HRV-balance band id: the server's band word, a metric tile.
    nonisolated static let hrvBalanceID = "HRV_BALANCE"
    /// The "Signale des Tages" deviation-count ID — rendered as the count card.
    nonisolated static let deviationID = "COINCIDENT_DEVIATION"

    // `hideableCardOrder` + `isCardPresent` (the per-card show/hide
    // catalogue) live in `InsightsScoreCardsBlock+Visibility.swift`.

    private var byMetric: [String: DerivedMetricDTO] {
        Dictionary(metrics.map { ($0.metric, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// v0.14.8 Issue-1 — a score DTO is renderable as a ring card ONLY when it
    /// carries a real value (`status == "ok"` AND a non-nil `value`). The old
    /// calm "insufficient" gate (a dark `HLCard` + an empty, tick-marked "—"
    /// ring) read as a broken card to the operator, so a score with no value is
    /// now HIDDEN entirely — consistent with the signals hide-when-empty pattern.
    /// Pure (off-main-actor testable): the same predicate gates `hasAnyContent`
    /// and the grid loop, so neither can disagree.
    nonisolated static func isRenderableScore(_ dto: DerivedMetricDTO?) -> Bool {
        guard let dto else { return false }
        return dto.isOK && dto.value != nil
    }

    // The cycle's dial stands in the score row at the head of the page
    // (`InsightsScoreHead`), as on the web.

    private var hasAnyContent: Bool {
        // `tiles` already applies the per-card hide filter. The signals
        // count is the separate honest "Signals of the day" section, gated
        // on its own value. Without signals here (the overview hoists them)
        // a block with no card would leave its heading alone.
        !tiles.isEmpty || (showsSignals && byMetric[Self.deviationID]?.value != nil)
    }

    /// The grid of the derived values: the metric role's (``HLTileRole/metric``),
    /// even where the readable page spans the open Duo (637 pt), so no tile
    /// lies on the fold; three share one row from 700 pt on.
    static func grid(_ size: DynamicTypeSize) -> HLAdaptiveGrid {
        HLAdaptiveGrid(role: .metric, dynamicTypeSize: size, evenColumns: true)
    }

    /// The ordered, visible card ids. Each id has exactly
    /// ONE owner: the server ring selection for the three shared ids, the local
    /// hidden-set for the rest (see ``InsightsScoreCardResolution``).
    private var orderedCardIDs: [String] {
        InsightsScoreCardResolution.visibleOrderedIDs(
            catalogue: Self.hideableCardOrder,
            selection: explicitSelection,
            hidden: cardVisibility.hiddenIDs
        )
    }

    /// The layout's ring selection, or `nil` while it carries none (or the
    /// store is absent — previews / render harnesses). See
    /// ``DashboardWidgetLayout/hasExplicitScoreRingSelection`` for what a
    /// server's default means here.
    private var explicitSelection: [ScoreRingID]? {
        guard let store = dashboardLayoutStore, store.hasExplicitScoreRingSelection else { return nil }
        return store.selectedScoreRings
    }

    /// Ordered renderable tiles, following ``orderedCardIDs``. The 0 to 100
    /// scores of the catalogue stand at the head of the page; a value with
    /// nothing honest to show has no tile, whatever its visibility.
    private var tiles: [InsightsDerivedValueTileModel] {
        orderedCardIDs.compactMap { id in
            guard !InsightsScoreHead.optionalIDs.contains(id), let dto = byMetric[id] else { return nil }
            return InsightsDerivedValueTileModel.make(dto)
        }
    }

    /// The hideable derived-metric id for a card. Drives the per-tile
    /// long-press "Hide card" action.
    private func hideableID(for id: String) -> String? {
        // A card the SERVER ring selection owns gets no
        // long-press "Hide card": that action writes the local hidden-set, which
        // is no longer consulted for those ids, so the affordance would look
        // like it worked and change nothing. Those cards are edited through the
        // ring picker (the header affordance next to "Your health scores").
        guard explicitSelection != nil else { return id }
        let governed = InsightsScoreCardResolution.selectionGovernedIDs(
            catalogue: Self.hideableCardOrder
        )
        return governed.contains(id) ? nil : id
    }

    private var ringPicker: some View {
        // The SAME sheet the Appearance
        // settings row opens (one editor, two entry points), now also
        // carrying the hero ring ORDER incl. the health-score anchor.
        ScoreRingSelectionSheet(
            initialSelection: dashboardLayoutStore?.selectedScoreRings ?? ScoreRingID.defaultSelection,
            initialOrder: dashboardLayoutStore?.heroRingOrder ?? [],
            heroRings: dashboardLayoutStore.flatMap {
                HeroRingsEdit.current(layoutStore: $0, digestStore: digestStore)
            }
        ) { chosen, order in
            guard let store = dashboardLayoutStore else { return }
            Task { await store.setScoreRings(selected: chosen, heroOrder: order) }
        }
    }

    var body: some View {
        if hasAnyContent {
            VStack(alignment: .leading, spacing: HLLayout.cardGap) {
                // The ring-selection edit affordance sits ON the surface the
                // setting changes, so the choice is visible where it takes
                // effect.
                HLSectionHeader("Your health scores", rank: .area) {
                    HLIconButton(
                        systemImage: "slider.horizontal.3",
                        label: "Choose which scores to show"
                    ) {
                        showRingPicker = true
                    }
                    .accessibilityIdentifier("insights.scoreCards.edit")
                    .hlAnchored(isPresented: $showRingPicker) { ringPicker }
                }
                // The metric role's grid (``HLTileRole/metric``), as the row
                // of metric tiles on Today: few tiles share the row, a last
                // row is closed where one column fewer closes it, and no
                // tile stretches across a row.
                Self.grid(dynamicTypeSize).callAsFunction {
                    ForEach(tiles) { tile in
                        InsightsDerivedValueTile(model: tile) {
                            if let dto = byMetric[tile.id] { detail = .derived(dto) }
                        }
                        // Long-press a card to hide it (the direct "this card
                        // is useless to me" affordance; the customisation
                        // screen's "Score cards" toggles bring it back).
                        .modifier(HideScoreCardMenu(
                            id: hideableID(for: tile.id),
                            store: cardVisibility
                        ))
                    }
                }
                if showsSignals,
                   let deviation = byMetric[Self.deviationID],
                   let summary = WellnessScorePresentation.deviationSummary(deviation),
                   WellnessScorePresentation.showsSignalsSection(summary)
                {
                    // "Signale des Tages" is its own section: the title is a
                    // heading above the card, the body sentence carries the
                    // count. `showsSignals` lets the overview hoist this BELOW
                    // the Einschätzung (``InsightsSignalsOfTheDaySection``).
                    HLSectionHeader("Signals of the day", rank: .area)
                    SignalsOfTheDayCard(summary: summary)
                }
            }
            .hlContainerGap(HLLayout.cardGap)
            .frame(maxWidth: .infinity, alignment: .leading)
            .transition(reduceMotion ? .identity : .opacity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("insights.scoreCards")
            .sheet(item: $detail) { detail in
                InsightsScoreDetailRoute(detail: detail, onSelectMetric: onSelectMetric, onSelectMood: onSelectMood)
            }
        }
    }
}

// MARK: - The Insights tile-grid width policy

/// **How wide an Insights tile grid is, as a pure function.**
///
/// The score tiles and the recovery tiles were both pinned to two flexible
/// columns. At an accessibility text size a half-width tile is narrower than
/// its own number, so the value either truncates or shrinks below the size the
/// user asked for — the type is bigger and the information is smaller, which is
/// the same defect `HLSettingsRow` had at `.accessibility5`.
///
/// The policy is deliberately a function of ONE boolean and the caller's own
/// standard grid, for three reasons:
///
/// - it is decided by ``SwiftUI/DynamicTypeSize/isAccessibilitySize``, the same
///   predicate `HLSettingsRow` switches on, so two
///   surfaces cannot disagree about where "accessibility size" begins;
/// - it is NOT a width/device heuristic — a grid that reflows on screen width
///   still truncates on a large phone at `.accessibility5`;
/// - it returns the caller's OWN first column rather than building one, so each
///   screen keeps its own spacing token and the fallback can never introduce a
///   gutter the standard grid does not have.
///
/// Pure and `GridItem`-free in its decision, so both halves are testable
/// off-main-actor: the count is the contract, and the rendered consequence (a
/// one-column grid of N tiles is taller than a two-column one) is measured
/// separately in `Phase8InsightsGridTests`.
enum InsightsTileGrid {
    /// The number of columns an Insights tile grid renders.
    static func columnCount(standard: Int, isAccessibilitySize: Bool) -> Int {
        isAccessibilitySize ? min(1, standard) : standard
    }

    /// ``standard`` at standard text sizes; its first column, alone, at an
    /// accessibility one. An empty grid stays empty — the fallback never
    /// invents a column a caller did not declare.
    static func columns(standard: [GridItem], isAccessibilitySize: Bool) -> [GridItem] {
        Array(standard.prefix(columnCount(standard: standard.count, isAccessibilitySize: isAccessibilitySize)))
    }
}

// MARK: - The detail a score card opens

/// What the score grid's one sheet shows.
enum InsightsScoreCardDetail: Identifiable, Equatable {
    case derived(DerivedMetricDTO)
    case healthScore

    var id: String {
        switch self {
        case let .derived(dto): dto.metric
        case .healthScore: "HEALTH_SCORE"
        }
    }
}

// MARK: - DerivedMetricDTO Identifiable (sheet item)

extension DerivedMetricDTO: Identifiable {
    public var id: String {
        metric
    }
}

// MARK: - Signale des Tages (honest deviation count)

private struct SignalsOfTheDayCard: View {
    let summary: WellnessScorePresentation.DeviationSummary

    var body: some View {
        // The section heading now lives ABOVE this card (call
        // site), so the card carries ONLY the honest sentence + factor list.
        // The in-card icon + title + count "0" were removed.
        HLCard {
            VStack(alignment: .leading, spacing: HLSpace.xs) {
                Text(bodyText)
                    .hlText(.factLabel)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                if !summary.contributing.isEmpty, let factorsText {
                    Text(factorsText)
                        .hlText(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text([bodyText, factorsText].compactMap(\.self).joined(separator: " ")))
        .accessibilityIdentifier("insights.scoreCard.COINCIDENT_DEVIATION")
    }

    private var bodyText: String {
        if summary.fired {
            return String(
                localized: "\(summary.contributingCount) of your vitals are outside their usual range today."
            )
        }
        return String(localized: "Your vitals are all within their usual range today.")
    }

    /// Lists the contributing vitals as POSSIBLE factors — never a named cause,
    /// never a diagnosis (Apple Vitals pattern).
    private var factorsText: String? {
        WellnessScorePresentation.factorsText(summary)
    }
}

extension WellnessScorePresentation {
    /// The factor line under "Signals of the day". N8 (bughunt 6): with an
    /// active illness the web says what the shifts likely reflect instead of
    /// leaving "possible factors" open. A vital the app has no name for is
    /// left out, and with none left there is no line.
    static func factorsText(_ summary: DeviationSummary) -> String? {
        if summary.illnessExplained {
            return String(localized: "insights.derived.coincident.illnessExplained")
        }
        var named: [String] = []
        for name in summary.contributing.compactMap(ServerName.measurement) where !named.contains(name) {
            named.append(name)
        }
        guard !named.isEmpty else { return nil }
        let names = named.joined(separator: ", ")
        return String(localized: "Possible factors: \(names)")
    }
}

// MARK: - Signale des Tages — standalone overview section

/// "Signale des Tages" as a standalone overview section so it
/// can sit AFTER the Einschätzung text (operator order: Gesundheitswerte →
/// Einschätzung → Signale → Zeitraum → Trends). Reuses the EXACT gating + card +
/// heading the score block uses; self-suppresses when there is no coincident-
/// deviation summary. The score block omits its inline copy via `showsSignals:
/// false` so this never double-renders.
struct InsightsSignalsOfTheDaySection: View {
    /// The full derived metric list (`DerivedInsightsStore.metrics`).
    let metrics: [DerivedMetricDTO]

    private var deviation: DerivedMetricDTO? {
        metrics.first { $0.metric == InsightsScoreCardsBlock.deviationID }
    }

    var body: some View {
        // v0.14.8 Item-3 — hide the WHOLE section (heading + card + spacing) when
        // there are no signals. `deviationSummary` returns non-nil even with
        // `fired == false` (the calm "all within range" sentence), so require a
        // FIRED signal with ≥1 contributing vital — no empty section, no dangling
        // heading, no orphan spacing.
        if let deviation,
           let summary = WellnessScorePresentation.deviationSummary(deviation),
           WellnessScorePresentation.showsSignalsSection(summary)
        {
            Group {
                HLSectionHeader("Signals of the day", rank: .area)
                SignalsOfTheDayCard(summary: summary)
            }
        }
    }
}
