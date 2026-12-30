import SwiftUI

/// The custom-metric detail page in the section order of the Insights metric
/// pages: the head with the description behind its (i), latest value,
/// Min/Ø/Max/Median, the chart with the target band, the latest values with
/// the way to all of them. Log and edit stand in the head's actions.
///
/// **The chart is the shared ``BiomarkerChart``**, driven through its generic
/// `points:` initialiser — same tokens, same neutral band styling, same
/// VoiceOver descriptor. No second chart implementation exists.
struct CustomMetricDetailScreen: View {
    let store: CustomMetricsStore
    let metricID: String

    @State private var range: CustomMetricSeries.Range = .standard
    @State private var showEditor = false
    @State private var showEntrySheet = false
    @State private var showsFullscreen = false
    @State private var editingEntry: CustomMetricEntryDTO?

    /// How many values the detail page lists inline before the drill row to
    /// the dedicated "Alle Werte" screen.
    static let inlinePreviewCount = 5

    /// The live definition, re-read from the store so an edit repaints here.
    private var metric: CustomMetricDTO? {
        store.metric(id: metricID)
    }

    /// All loaded values, newest-first.
    private var allEntries: [CustomMetricEntryDTO] {
        store.entries(for: metricID)
    }

    /// Values inside the selected window — drives stats, chart and the preview.
    private var windowedEntries: [CustomMetricEntryDTO] {
        CustomMetricSeries.windowed(allEntries, range: range)
    }

    private var latest: CustomMetricEntryDTO? {
        allEntries.first
    }

    /// Failed when the values did not load and none are left to show;
    /// otherwise the slots draw what there is, an empty chart included.
    private var valuesPhase: HLLoadPhase {
        let failed = CustomMetricsListScreen.showsLoadFailure(
            isEmpty: allEntries.isEmpty, isLoading: store.isLoadingEntries, lastError: store.lastError
        )
        guard failed else { return .loaded }
        return .error(retry: { await store.loadEntries(metricID: metricID) })
    }

    var body: some View {
        HLPage {
            if let metric {
                header(metric)
                // The values did not load: say so instead of an empty chart.
                HLStateContainer(valuesPhase) {
                    EmptyView()
                } empty: {
                    EmptyView()
                } content: {
                    // The order of every metric page: the latest value, the
                    // key figures as tiles, then the chart.
                    latestSlot(metric)
                    statsSlot
                    chartSlot(metric)
                    recentValuesSlot(metric)
                }
                HLSyncStatusFooter(screenLoading: store.isLoading || store.isLoadingEntries)
            }
        }
        .hlPushedPageHead(LocalizedStringResource(String.LocalizationValue(metric?.name ?? "")))
        // The period bar of every detail page, floating at the bottom edge.
        .hlPeriodBar(selection: $range, label: "customMetric.detail.range.a11y")
        .task { await store.loadEntries(metricID: metricID) }
        .hlRefresh(in: .scrollView) {
            await store.load()
            await store.loadEntries(metricID: metricID)
        }
        .sheet(isPresented: $showEditor) {
            if let metric {
                CustomMetricEditorSheet(store: store, existing: metric)
            }
        }
        .sheet(isPresented: $showEntrySheet) {
            if let metric {
                CustomMetricEntrySheet(store: store, metric: metric)
            }
        }
        .sheet(item: $editingEntry) { entry in
            if let metric {
                CustomMetricEntrySheet(store: store, metric: metric, existing: entry)
            }
        }
    }

    private var pageActions: HLTabHeaderActions {
        Self.pageActions(
            metric: metric,
            fullscreen: CustomMetricSeries.chartPoints(allEntries).count >= 2 ? $showsFullscreen : nil,
            editDefinition: { showEditor = true },
            logValue: { showEntrySheet = true }
        )
    }

    /// The person's own description behind the (i), when there is one.
    /// Logging a value is the plus at the trailing edge; editing the
    /// definition is an entry of "More", never the page-setting slider.
    static func pageActions(
        metric: CustomMetricDTO?,
        fullscreen: Binding<Bool>? = nil,
        editDefinition: @escaping () -> Void,
        logValue: @escaping () -> Void
    ) -> HLTabHeaderActions {
        guard let metric else { return .none }
        var items: [HLTabHeaderAction] = []
        if let description = metric.description, !description.isEmpty {
            items.append(.info(
                HLInfoContent(title: metric.name, identifier: "customMetric.detail.info.sheet", about: description),
                identifier: "customMetric.detail.info"
            ))
        }
        if let fullscreen {
            items.append(.fullScreenChart(identifier: "customMetric.detail.fullscreen", isPresented: fullscreen))
        }
        items += [
            .more(identifier: "customMetric.detail.more") {
                Button("customMetric.detail.editDefinition", systemImage: "pencil", action: editDefinition)
                    .accessibilityIdentifier("customMetric.detail.gear")
            },
            .add(label: "customMetric.detail.logValue", identifier: "customMetric.detail.add", action: logValue)
        ]
        return HLTabHeaderActions(items)
    }

    // MARK: - Sections

    private func header(_ metric: CustomMetricDTO) -> some View {
        HLTabHeader(
            LocalizedStringResource(String.LocalizationValue(metric.name)),
            titleIdentifier: "insights.page.header.title.customMetric",
            actions: pageActions
        )
    }

    /// When the latest value was logged, in the one date line of the hero.
    static func dateText(_ entry: CustomMetricEntryDTO, defaults: UserDefaults = .standard) -> String {
        LabsDateFormat.parse(entry.measuredAt).map { HLReadingHeroStyle.dateText(for: $0, defaults: defaults) } ?? entry.measuredAt
    }

    @ViewBuilder
    private func latestSlot(_ metric: CustomMetricDTO) -> some View {
        if let latest {
            HLSectionHeader("Last measurement", rank: .area)
            HLReadingHero(
                number: latest.value.map {
                    HLValueFormat.number($0, fractionDigits: CustomMetricSeries.fractionDigits(decimals: metric.decimals))
                },
                // The entry's own unit snapshot, as everywhere else.
                unit: latest.unit,
                date: Text(verbatim: Self.dateText(latest))
            ) {
                CustomMetricBandBadge(status: latest.bandStatus(in: metric))
            }
        }
    }

    @ViewBuilder
    private var statsSlot: some View {
        if let stats = CustomMetricSeries.stats(for: windowedEntries) {
            // No section header: `StatsRow` labels each tile itself, exactly
            // as the biomarker and Insights metric pages render it.
            StatsRow(
                stats: stats,
                median: CustomMetricSeries.median(for: windowedEntries),
                unit: metric?.unit ?? "",
                fractionDigits: CustomMetricSeries.statisticFractionDigits(decimals: metric?.decimals)
            )
        }
    }

    /// "N von M im Zielbereich" — a plain count, never a score or a grade.
    /// The chart card's one line, under the band it counts against,
    /// instead of a loose line between the stats and the chart.
    private func inBandCaption(_ metric: CustomMetricDTO) -> String? {
        CustomMetricSeries.inBandCount(windowedEntries, metric: metric).map { counts in
            String(localized: "customMetric.detail.inBandCount \(counts.inBand) \(counts.total)")
        }
    }

    /// The shared chart, fed through its generic points initialiser. The target
    /// band rides in on the `reference*` parameters — the render contract there
    /// is already "calm graphite rail, never a verdict", which is exactly what a
    /// self-set goal band should look like.
    private func chartSlot(_ metric: CustomMetricDTO) -> some View {
        BiomarkerChart(
            title: metric.name,
            points: CustomMetricSeries.chartPoints(windowedEntries),
            unit: metric.unit,
            fractionDigits: CustomMetricSeries.fractionDigits(decimals: metric.decimals),
            referenceLow: metric.targetLow,
            referenceHigh: metric.targetHigh,
            caption: inBandCaption(metric),
            period: $range,
            isFullscreen: $showsFullscreen
        )
    }

    @ViewBuilder
    private func recentValuesSlot(_ metric: CustomMetricDTO) -> some View {
        if !windowedEntries.isEmpty {
            HLSectionHeader("customMetric.detail.recentValues", rank: .area)
            HLCard(layout: .rows) {
                ForEach(windowedEntries.prefix(Self.inlinePreviewCount)) { entry in
                    // A tap edits the value, as before; no chevron on a data row.
                    HLRowButton {
                        editingEntry = entry
                    } label: {
                        CustomMetricEntryRow(entry: entry, metric: metric)
                    }
                }
                // The count of the chosen period, like every drill row; the
                // list behind it holds all values.
                HLDrillRow(
                    "Show all measurements",
                    count: windowedEntries.count,
                    hasEntriesOutsidePeriod: !allEntries.isEmpty
                )
                .hlRowLink {
                    CustomMetricValuesScreen(store: store, metricID: metricID)
                }
                .accessibilityIdentifier("customMetric.detail.allValues")
            }
        }
    }
}

// MARK: - Entry row

/// One logged value as a history row: date and time, the note in the detail
/// line, the value with its band as a status text. Renders the entry's OWN
/// snapshotted unit — a later unit rename must not relabel history.
struct CustomMetricEntryRow: View {
    let entry: CustomMetricEntryDTO
    let metric: CustomMetricDTO

    var body: some View {
        HLHistoryRow(
            date: Text(verbatim: LabsDateFormat.mediumDateTime(entry.measuredAt)),
            detail: HLRowDetail.text([entry.note]),
            value: Text(verbatim: entry.displayValue(decimals: metric.decimals)),
            status: CustomMetricBandBadge.rowStatus(entry.bandStatus(in: metric))
        )
    }
}
