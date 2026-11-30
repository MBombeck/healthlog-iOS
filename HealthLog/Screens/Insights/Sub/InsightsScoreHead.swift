import SwiftUI

/// **The score row at the head of Insights: every score as the same tile.**
///
/// Under the heading "Scores" one row of equally wide, equally tall tiles
/// (``InsightsScoreTile``): Bereitschaft, Schlafscore and Gesundheitsscore,
/// then the scores the app shows beyond them (Erholung, Stress, Belastung),
/// then the cycle for an account that tracks it. Decided 27 Nov on the
/// mockup "A, kompakt ohne Verlauf", for the web and the app (web PR #1634,
/// `ScoreRingTile` in size `compact`).
///
/// A tile is a ring with its number, its name and one line. It shows
/// no course and no band word: a tap opens the score's own page
/// (``ScoreDetailPage``), where the course stands. The row scrolls sideways
/// with the next tile showing at the edge; where every tile fits, they share
/// the width and nothing scrolls (``InsightsScoreRowLayout``). At the
/// accessibility text sizes the row becomes a grid.
///
/// Not a section on purpose, as on the web: a section the account hid would
/// take the rings with it. The first three always stand here when they have
/// a value. Erholung, Stress and Belastung keep what governed them before:
/// the ring selection and the local hide list (``optionalScores``), so a
/// card hidden before the update stays hidden.
///
/// Pure reordering of data the app already reads, so it holds against a
/// 1.49 server as well. A pillar the server withholds for safety
/// signposting is not named at the ring (HealthLog#1606, as on the web); the
/// score's page says it in one sentence with the way to help
/// (``InsightsHealthScoreExtras``).
struct InsightsScoreHead: View {
    /// The full derived list (`DerivedInsightsStore.metrics`).
    let metrics: [DerivedMetricDTO]
    let healthScore: HealthScore?
    /// The ids of ``optionalIDs`` that show, in order (``optionalScores``).
    var shownOptionalIDs: [String] = []
    /// The cycle's tile for an account that tracks one, `nil` otherwise.
    var cycle: InsightsScoreTileModel?
    /// The id a tile's long press hides, `nil` for a tile without the menu.
    var hideableID: (String) -> String? = { _ in nil }
    /// The local hide list the menu writes; `nil` draws no menu.
    var visibility: WellnessCardVisibilityStore?
    let onSelectMetric: ((MetricKind) -> Void)?
    var onSelectMood: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The server's feature keys, so a tile's name and line follow the
    /// contract the moment the version answer arrives. Read through
    /// ``ObservedDefaultsString``: `@AppStorage` with this key ran the row on
    /// every write to the user defaults, whatever key was written.
    private var featureKeys: String? {
        ServerFeatureKeys.observed.value
    }

    /// The narrowest tile at the reader's text size.
    @ScaledMetric(relativeTo: .caption) private var minimumTileWidth = InsightsScoreRowLayout.minimumTileWidth
    @State private var width: CGFloat = 0
    @State private var detail: InsightsScoreCardDetail?

    /// The ids at the head, in their fixed order. The health score follows them.
    nonisolated static let derivedIDs = ["READINESS", "SLEEP_SCORE"]

    /// The scores that follow the health score when the account shows them:
    /// recovery, then the estimates in the web's order (stress, strain).
    nonisolated static let optionalIDs = ["RECOVERY_SCORE", "STRESS_SCORE", "STRAIN_SCORE"]

    /// One tile of the row.
    enum Tile: Equatable, Identifiable {
        case derived(DerivedMetricDTO)
        case health(HealthScore)
        case cycle(InsightsScoreTileModel)

        var id: String {
            switch self {
            case let .derived(dto): dto.metric
            case .health: "HEALTH_SCORE"
            case let .cycle(model): model.id
            }
        }
    }

    /// The tiles that have a value: Readiness, Sleep score, Health score,
    /// then the ids of `optional` in the order given, then the cycle. A
    /// score without a value leaves no gap and gets no tile. The cycle joins
    /// a row of scores; it never stands under "Scores" alone.
    nonisolated static func tiles(
        metrics: [DerivedMetricDTO],
        healthScore: HealthScore?,
        optional: [String] = [],
        cycle: InsightsScoreTileModel? = nil
    ) -> [Tile] {
        let byMetric = Dictionary(metrics.map { ($0.metric, $0) }, uniquingKeysWith: { first, _ in first })
        func derived(_ ids: [String]) -> [Tile] {
            ids.compactMap { id in
                guard let dto = byMetric[id], InsightsScoreCardsBlock.isRenderableScore(dto) else { return nil }
                return .derived(dto)
            }
        }
        var result = derived(derivedIDs)
        if let healthScore { result.append(.health(healthScore)) }
        result += derived(optional.filter { optionalIDs.contains($0) })
        if let cycle, !result.isEmpty { result.append(.cycle(cycle)) }
        return result
    }

    /// Which of ``optionalIDs`` show, in order: what the ring selection and
    /// the local hide list left visible, exactly as they governed these
    /// cards in the grid (``InsightsScoreCardResolution``).
    nonisolated static func optionalScores(selection: [ScoreRingID]?, hidden: Set<String>) -> [String] {
        InsightsScoreCardResolution.visibleOrderedIDs(catalogue: optionalIDs, selection: selection, hidden: hidden)
    }

    /// What a tile shows (``InsightsScoreTileModel``).
    nonisolated static func model(for tile: Tile, contract: Bool, shortLabels: Bool) -> InsightsScoreTileModel {
        switch tile {
        case let .derived(dto): .derived(dto, contract: contract, shortLabels: shortLabels)
        case let .health(score): .health(score, shortLabels: shortLabels)
        case let .cycle(model): model
        }
    }

    var body: some View {
        let tiles = Self.tiles(metrics: metrics, healthScore: healthScore, optional: shownOptionalIDs, cycle: cycle)
        if !tiles.isEmpty {
            let contract = ServerFeatureKeys.isOpen(.scoreOrigin, in: featureKeys)
            let shortLabels = ServerFeatureKeys.isOpen(.insightsScoreShortLabels, in: featureKeys)
            VStack(alignment: .leading, spacing: HLLayout.cardGap) {
                HLSectionHeader("insights.scores.heading", rank: .area)
                row(tiles.map { Self.model(for: $0, contract: contract, shortLabels: shortLabels) })
                    // The row reads as one list of scores.
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(Text("insights.scores.regionLabel"))
                    .accessibilityIdentifier("insights.scoreHead")
            }
            .hlContainerGap(HLLayout.cardGap)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .sheet(item: $detail) { detail in
                InsightsScoreDetailRoute(detail: detail, onSelectMetric: onSelectMetric, onSelectMood: onSelectMood)
            }
        }
    }

    @ViewBuilder
    private func row(_ models: [InsightsScoreTileModel]) -> some View {
        let nameLines = InsightsScoreTile.nameLines(for: models.map(\.name))
        if dynamicTypeSize.isAccessibilitySize {
            // A row tile is narrower than its own name at these sizes.
            HLTileGrid(
                minimumTileWidth: InsightsScoreRowLayout.minimumTileWidth,
                maximumColumns: InsightsScoreRowLayout.accessibilityColumns(dynamicTypeSize),
                maximumTileWidth: nil,
                spacing: InsightsScoreRowLayout.gap
            ) {
                ForEach(models) { model in
                    tile(model, ringDiameter: HLScoreRingLockup.tileDiameter, nameLines: nameLines)
                }
            }
        } else {
            let layout = InsightsScoreRowLayout.row(width: width, count: models.count, minimum: minimumTileWidth)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: InsightsScoreRowLayout.gap) {
                    ForEach(models) { model in
                        tile(model, ringDiameter: InsightsScoreTile.ringDiameter, nameLines: nameLines)
                            .frame(width: layout.tileWidth)
                            .frame(maxHeight: .infinity)
                    }
                }
                // Every tile as tall as the tallest of the row.
                .fixedSize(horizontal: false, vertical: true)
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .scrollDisabled(!layout.scrolls)
            // The next tile shows across the page margin, up to the edge.
            .scrollClipDisabled()
        }
    }

    private func tile(_ model: InsightsScoreTileModel, ringDiameter: CGFloat, nameLines: Int) -> some View {
        InsightsScoreTile(model: model, ringDiameter: ringDiameter, nameLines: nameLines) { detail = $0 }
            .modifier(HideScoreCardMenu(
                id: Self.optionalIDs.contains(model.id) ? hideableID(model.id) : nil,
                store: visibility
            ))
    }
}

// MARK: - The row's widths

/// **How wide the tiles of the score row are, as a pure function.**
///
/// Every tile has the same width. Where all of them fit at the minimum, they
/// share the row and nothing scrolls. Where they do not, the row scrolls and
/// the width is chosen so that whole tiles stand from the leading edge and a
/// part of the next one (``peek``) shows at the trailing edge of the window:
/// the cut tile says that there is more.
enum InsightsScoreRowLayout {
    /// The narrowest tile at the standard text size: three and a part on
    /// every phone from 375 pt on, with the ring of 60 pt and the longest
    /// glossary name on one line.
    nonisolated static let minimumTileWidth: CGFloat = 100
    /// The widest tile, so a ring never floats in an empty card on a wide
    /// window with few scores.
    nonisolated static let maximumTileWidth: CGFloat = 168
    /// The gap between two tiles.
    nonisolated static let gap: CGFloat = HLSpace.sm
    /// The share of the next tile that shows at the edge of a scrolling row.
    nonisolated static let peek: CGFloat = 0.3

    struct Row: Equatable {
        let tileWidth: CGFloat
        /// Whether the row scrolls sideways; `false` where every tile fits.
        let scrolls: Bool
    }

    /// The row for `count` tiles in a column of `width`. `trailingRoom` is
    /// what lies between the column and the edge of the window (the page
    /// margin): a scrolling row shows its next tile across it.
    nonisolated static func row(
        width: CGFloat,
        count: Int,
        minimum: CGFloat = minimumTileWidth,
        trailingRoom: CGFloat = HLLayout.pageMargin
    ) -> Row {
        guard count > 0, width > 0 else { return Row(tileWidth: minimum, scrolls: false) }
        let gaps = gap * CGFloat(count - 1)
        if minimum * CGFloat(count) + gaps <= width {
            let share = (width - gaps) / CGFloat(count)
            return Row(tileWidth: min(max(minimum, maximumTileWidth), share), scrolls: false)
        }
        let visible = width + trailingRoom
        func tileWidth(whole: Int) -> CGFloat {
            (visible - gap * CGFloat(whole)) / (CGFloat(whole) + peek)
        }
        // As many whole tiles as stand at the minimum, at least one.
        let whole = (1 ..< count).reversed().first { tileWidth(whole: $0) >= minimum } ?? 1
        return Row(tileWidth: max(minimum, min(max(minimum, maximumTileWidth), tileWidth(whole: whole))), scrolls: true)
    }

    /// The columns of the grid the row becomes at an accessibility text
    /// size: two up to AX2, one from AX3 on (the house rule of the adaptive
    /// layout: a half-width tile is narrower than its own number there).
    nonisolated static func accessibilityColumns(_ size: DynamicTypeSize) -> Int {
        size >= .accessibility3 ? 1 : 2
    }
}

// MARK: - The slot that mounts the head

/// Mounts ``InsightsScoreHead`` above the overview sections and owns its
/// store reads, so a derived refresh invalidates only the head. Shows the
/// tile skeleton while the derived batch warms. The cycle joins the row
/// under the gate of the cycle card further down (the account tracks a
/// cycle and shows its section), as on the web.
struct InsightsScoreHeadSlot: View {
    let appContainer: AppContainer?
    let onSelectMetric: (MetricKind) -> Void
    let onSelectMood: () -> Void

    @Environment(DerivedInsightsStore.self) private var derivedInsightsStore
    @Environment(HealthScoreStore.self) private var healthScoreStore
    /// The local hide list of the score cards (recovery, stress, strain).
    @Environment(WellnessCardVisibilityStore.self) private var cardVisibility: WellnessCardVisibilityStore?
    /// The server-synced ring selection; optional like in the score grid,
    /// for hosts that mount the head outside the app's environment.
    @Environment(DashboardLayoutStore.self) private var dashboardLayoutStore: DashboardLayoutStore?
    /// Which overview sections show; the cycle's tile follows the cycle's.
    @Environment(InsightsLayoutStore.self) private var layoutStore: InsightsLayoutStore?

    /// The cycle store, only for an account that tracks a cycle and shows
    /// its section on the overview.
    private var cycleStore: CycleStore? {
        guard let appContainer, appContainer.cycleGate.isCycleTrackingAvailable,
              layoutStore?.layout.visibleSectionIds.contains(InsightsLayoutSectionId.cycleSummary) == true,
              !appContainer.cycleStore.isDisabled else { return nil }
        return appContainer.cycleStore
    }

    /// The cycle's tile, `nil` while the server names no day or phase.
    private var cycleTile: InsightsScoreTileModel? {
        guard let store = cycleStore, let verdict = store.verdict?.verdict else { return nil }
        return .cycle(
            verdict: verdict,
            prediction: store.prediction,
            stillLearning: InsightsCycleTile.isStillLearning(
                calendarCyclesObserved: store.calendar?.profile?.cyclesObserved,
                predictionCyclesObserved: store.prediction?.cyclesObserved,
                confirmedCycleCount: store.cycles.filter { !$0.isPredicted }.count,
                stillLearning: store.prediction?.stillLearning
            )
        )
    }

    /// The person's explicit ring choice, `nil` when they never picked one.
    private var explicitSelection: [ScoreRingID]? {
        guard let store = dashboardLayoutStore, store.hasExplicitScoreRingSelection else { return nil }
        return store.selectedScoreRings
    }

    var body: some View {
        if InsightsOverviewGate.isVisible(.wellnessScores, appContainer) {
            let selection = explicitSelection
            InsightsScoreHead(
                metrics: derivedInsightsStore.metrics,
                healthScore: healthScoreStore.score,
                shownOptionalIDs: InsightsScoreHead.optionalScores(
                    selection: selection,
                    hidden: cardVisibility?.hiddenIDs ?? []
                ),
                cycle: cycleTile,
                // A card the ring selection owns has no local "Hide card":
                // the hide list is not asked for it.
                hideableID: { id in
                    guard selection != nil else { return id }
                    return InsightsScoreCardResolution.selectionGovernedIDs(catalogue: InsightsScoreHead.optionalIDs)
                        .contains(id) ? nil : id
                },
                visibility: cardVisibility,
                onSelectMetric: onSelectMetric,
                onSelectMood: onSelectMood
            )
            // The score's page needs the pillar report and the course's
            // history (read here ahead of the tap); the tile needs neither.
            .hlFreshTask(id: healthScoreStore.score?.score) {
                guard healthScoreStore.score != nil else { return true }
                await healthScoreStore.loadPillars()
                await healthScoreStore.loadHistory()
                return LoadFreshness.arrived(healthScoreStore.pillarError)
            }
            // The cycle card further down reads the same store; it may not be
            // on screen yet when the row is.
            .task(id: cycleStore != nil) {
                await cycleStore?.load()
            }
            // Warm-in-flight placeholder, gone the instant a score lands.
            if derivedInsightsStore.warming, derivedInsightsStore.presentable.isEmpty {
                InsightsScoreCardsSkeleton()
            }
        }
    }
}
