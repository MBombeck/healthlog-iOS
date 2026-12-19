import SwiftUI

// The per-card hide helpers + `HideScoreCardMenu` moved
// to `InsightsScoreCardsBlock+Visibility.swift`, to keep this file under the
// 600-line file-length budget after the show/hide additions (project
// file-length discipline).

/// **The wellness-score RING CARDS on the Insights overview.**
///
/// Replaced the plain-text "More from your data" rendering for the wellness
/// scores with monochrome `HLScoreRing` cards (the centrepiece of the Insights
/// redesign). Layout, top→bottom:
///
/// Every 0 to 100 score stands in the score row at the head of the page as
/// the same compact tile (``InsightsScoreHead``): Bereitschaft, Schlafscore
/// and Gesundheitsscore since server 1.50, and with them Erholung, Stress
/// and Belastung. This grid holds what is no 0 to 100 score:
///
/// - **Cardio-Fitness** — an open-bottom gauge card (VO₂max is a spectrum
///   position, not a 0–100 quality score).
/// - **Signale des Tages** — an HONEST deviation-COUNT card (text/count, never a
///   ring, never AI).
///
/// Since v0.14.9 the re-frame metrics (Vascular age, HRV balance) render as
/// ring tiles here too, so every derived score has exactly one surface (the old
/// text lane was deleted in 1.4 B4). Monochrome, no glass (glass lives only on
/// the detail-sheet hero), reduce-motion-gated.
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
    /// The tile grid is two-up at standard text sizes and ONE column at
    /// an accessibility size, where a half-width tile is narrower than the
    /// number it has to print. Read here (not from a width heuristic) so the
    /// decision follows the setting the user actually changed, and so it agrees
    /// with `HLSettingsRow`, which switches on the same predicate.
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

    /// The one shipped tile surface.
    private var tileStyle: InsightsTileStyle {
        .shippingDefault
    }

    /// The 0 to 100 score ring the hide catalogue leads with. The tile
    /// itself stands at the head of the page (``InsightsScoreHead``); the id
    /// stays in ``hideableCardOrder`` so the ring selection and the hide
    /// list govern it as before.
    nonisolated static let ringScoreOrder = ["RECOVERY_SCORE"]

    /// The scores HealthLog estimates from heart data, in the web's order
    /// (`estimates-section.tsx`): stress, then strain.
    nonisolated static let estimateIDs = ["STRESS_SCORE", "STRAIN_SCORE"]

    /// The Cardio-Fitness gauge ID — rendered as the open-bottom gauge card.
    nonisolated static let gaugeID = "FITNESS_AGE"
    /// The vascular-age years-delta ID, promoted from the "More from
    /// your data" text lane into a years-delta ring tile (the SAME shape as
    /// Cardio-Fitness — a delta, not a 0–100 score).
    nonisolated static let vascularID = "VASCULAR_AGE_DELTA"
    /// The HRV-balance band ID, promoted from the text lane into a
    /// band ring tile (no 0–100 score — the server band is positioned on the arc).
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

    /// The most score tiles in one row at standard text sizes. Four on a
    /// wide page; with even columns three never happens, so on the open Duo
    /// no tile lies across the fold. Five only where the page holds five
    /// tiles in one row and that row takes every tile, so five scores never
    /// leave one alone under four. On the phone the 132 pt minimum keeps the
    /// two-up grid it has always had.
    static let maximumTileColumns = 5

    /// The columns the grid may use: ``maximumTileColumns`` at standard text
    /// sizes, one at an accessibility size, where a narrow tile would cut its
    /// own number.
    private var maximumColumns: Int {
        InsightsTileGrid.columnCount(
            standard: Self.maximumTileColumns,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
    }

    /// One tile in the grid. An enum so the heterogeneous cards share
    /// ONE ordered list: each gets a stable grid index for the phase-offset glow
    /// breath (Task C), and the cycle ring (Task B) slots in last.
    private enum Tile: Identifiable {
        case fitness(DerivedMetricDTO)
        case vascular(DerivedMetricDTO), hrv(DerivedMetricDTO)

        var id: String {
            switch self {
            case let .fitness(dto): "fitness.\(dto.metric)"
            case let .vascular(dto): "vascular.\(dto.metric)"
            case let .hrv(dto): "hrv.\(dto.metric)"
            }
        }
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
    /// scores of the catalogue stand at the head of the page.
    private var tiles: [Tile] {
        // Each id resolves to its own tile SHAPE (score ring / delta ring /
        // band ring); the data gates below are unchanged — a card with no
        // presentable value never renders regardless of visibility.
        orderedCardIDs.compactMap { id in
            guard !InsightsScoreHead.optionalIDs.contains(id), let dto = byMetric[id] else { return nil }
            switch id {
            case Self.gaugeID:
                return dto.value != nil ? .fitness(dto) : nil
            case Self.vascularID:
                return Self.isRenderableScore(dto) ? .vascular(dto) : nil
            case Self.hrvBalanceID:
                guard Self.isRenderableScore(dto),
                      WellnessScorePresentation.hrvBalanceValueText(dto) != nil else { return nil }
                return .hrv(dto)
            default:
                return nil
            }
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

    private func metricID(of tile: Tile) -> String {
        switch tile {
        case let .fitness(dto), let .vascular(dto), let .hrv(dto): dto.metric
        }
    }

    @ViewBuilder
    private func tileView(_ tile: Tile, index: Int) -> some View {
        switch tile {
        case let .fitness(dto):
            FitnessDeltaRingCard(
                dto: dto,
                style: tileStyle,
                glowPhaseIndex: index
            ) { detail = .derived(dto) }
        case let .vascular(dto):
            VascularDeltaRingCard(
                dto: dto,
                style: tileStyle,
                glowPhaseIndex: index
            ) { detail = .derived(dto) }
        case let .hrv(dto):
            HrvBalanceRingCard(
                dto: dto,
                style: tileStyle,
                glowPhaseIndex: index
            ) { detail = .derived(dto) }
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
                }
                // Half-width tiles, two per row: bigger ring +
                // number + short label below, NO right-hand text block.
                // Driven off an ORDERED `tiles` list so each tile gets
                // a STABLE grid index for the phase-offset "living light" breath.
                // The tile gap is the dashboard's, so both tabs read as one
                // grid; the column count comes from the width the grid gets.
                HLTileGrid(
                    minimumTileWidth: HLTileGrid.ringTileMinimumWidth,
                    maximumColumns: maximumColumns,
                    evenColumns: true,
                    avoidsLoneTile: true,
                    spansLoneTile: true
                ) {
                    ForEach(Array(tiles.enumerated()), id: \.element.id) { index, tile in
                        tileView(tile, index: index)
                            // Long-press a score card to hide it (the
                            // direct "this card is useless to me" affordance; the
                            // customisation screen's "Score cards" toggles bring
                            // it back). Not offered on the cycle tile.
                            .modifier(HideScoreCardMenu(
                                id: hideableID(for: metricID(of: tile)),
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
            .sheet(isPresented: $showRingPicker) {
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
                if !summary.contributing.isEmpty {
                    Text(factorsText)
                        .hlText(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(bodyText). \(factorsText)"))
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
    private var factorsText: String {
        WellnessScorePresentation.factorsText(summary)
    }
}

extension WellnessScorePresentation {
    /// The factor line under "Signals of the day". N8 (bughunt 6): with an
    /// active illness the web says what the shifts likely reflect instead of
    /// leaving "possible factors" open.
    static func factorsText(_ summary: DeviationSummary) -> String {
        if summary.illnessExplained {
            return String(localized: "insights.derived.coincident.illnessExplained")
        }
        let names = summary.contributing.map(WellnessScorePresentation.vitalLabel).joined(separator: ", ")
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
