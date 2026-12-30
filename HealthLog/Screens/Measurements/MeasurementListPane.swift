import SwiftUI

/// What the detail beside the list of readings shows.
enum MeasurementListPaneRule {
    /// Whether a metric has a trend worth drawing: an event that only
    /// occurred, a type this build does not know and mood (no reading) have
    /// none.
    static func drawsTrend(_ kind: MetricKind) -> Bool {
        !kind.isCategoricalEvent && !kind.isUnknown && kind != .mood
    }

    /// The reading beside the list: the selected one while the list still
    /// holds it. Without one the trend stands there alone; a metric without a
    /// trend shows its first reading, so the pane is never empty.
    static func reading(selected: String?, in rows: [Measurement], kind: MetricKind) -> Measurement? {
        if let selected, let match = rows.first(where: { $0.id == selected }) { return match }
        return drawsTrend(kind) ? nil : rows.first
    }

    /// The selection after a tap on a row: a second tap on the selected row
    /// gives the pane back to the trend.
    static func selection(afterTapOn id: String, current: String?) -> String? {
        id == current ? nil : id
    }
}

/// The trend beside the list: the metric page's chart store, its period and
/// the full screen cover. The list screen owns it, not the pane, so the
/// period and an open cover survive a window that folds the pane away.
@MainActor
@Observable
final class MeasurementListTrend {
    let store: ChartDetailStore
    var selectedDate: Date?
    var showsFullScreen = false
    @ObservationIgnored private var loadedKey: String?

    init(store: ChartDetailStore) {
        self.store = store
    }

    /// The period and the settled writes a load answers.
    func loadKey(settledWrites: UInt64) -> String {
        "\(store.queryKey)-\(settledWrites)"
    }

    /// Loads once per key: a pane that comes back asks for nothing new.
    func load(key: String) async {
        guard loadedKey != key else { return }
        await store.load()
        if !Task.isCancelled, store.error == nil { loadedKey = key }
    }
}

/// The detail beside the list of readings: the selected reading, under it the
/// trend over the chosen period; the trend alone while nothing is selected.
/// One page for both, so choosing a reading never reloads the chart.
struct MeasurementListPane: View {
    let kind: MetricKind
    let measurement: Measurement?
    let trend: MeasurementListTrend
    let settledWrites: UInt64
    let onEdit: (Measurement) -> Void
    let onDelete: (Measurement) async -> Void

    @Environment(\.unitPreferences) private var units
    @Namespace private var chartNamespace

    private var drawsTrend: Bool {
        MeasurementListPaneRule.drawsTrend(kind)
    }

    var body: some View {
        HLPage {
            if let measurement {
                MeasurementReadingContent(measurement: measurement)
            }
            if drawsTrend {
                StoredStateLine(text: trend.store.pageAgeLine())
                ChartCard(
                    kind: kind,
                    store: trend.store,
                    selectedDate: Bindable(trend).selectedDate,
                    emphasisTint: HLColor.inkGraphite,
                    zoomNamespace: chartNamespace,
                    zoomSourceID: "measurements.list.trend",
                    onTapChart: { trend.showsFullScreen = true },
                    summary: MetricPeriodSummary.Model.resolve(store: trend.store, units: units)
                )
            }
        }
        .hlPeriodBar(selection: Bindable(trend.store).range, label: "Time range", isShown: drawsTrend)
        .hlPageActions(actions)
        .accessibilityIdentifier("measurements.list.pane")
        .task(id: trend.loadKey(settledWrites: settledWrites)) {
            guard drawsTrend else { return }
            await trend.load(key: trend.loadKey(settledWrites: settledWrites))
        }
    }

    /// Edit and delete of the selected reading, as on its row; none for a
    /// reading the server owns.
    private var actions: HLTabHeaderActions {
        guard let measurement, !measurement.isServerDerivedReadOnly else { return .none }
        return [
            .more(identifier: "measurements.list.pane.more") {
                Button(HLControlWord.edit.key, systemImage: HLRowEdit.symbol) { onEdit(measurement) }
                // The store keeps the way back: no question, the undo hint.
                HLDeleteMenuItem(.undoable { await onDelete(measurement) })
            }
        ]
    }
}

/// One reading: when, the value as the figure, where it came from, its note.
struct MeasurementReadingContent: View {
    let measurement: Measurement
    @Environment(\.unitPreferences) private var units

    var body: some View {
        HLColumnHeader(
            verbatim: HLDateFormat.dateTime(measurement.recordedAt),
            titleIdentifier: "measurements.list.pane.title"
        )
        HLCard {
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                Text(verbatim: MeasurementChronoModel.formattedValue(measurement, units: units))
                    .hlText(.heroValue)
                    .lineLimit(1)
                    .minimumScaleFactor(HLReadingHeroStyle.numberMinimumScaleFactor)
                    .accessibilityIdentifier("measurements.list.pane.value")
                SleepSplitCaption(split: measurement.sleepSplit)
                HLZoneNote(at: measurement.recordedAt)
                if let zone = MeasurementRow.zoneHint(for: measurement) {
                    Text(verbatim: zone)
                        .hlText(.rowSubtitle)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HLFactGroup {
                    HLFactRow("labs.detail.source", value: measurement.source.measurementRowLabel)
                }
                // The page of the one reading that was picked: its background
                // stands under the source, nothing to open first.
                if let background = ReadingBackground(measurement, namesSource: false, explainsLock: true) {
                    ReadingBackgroundNote(background: background)
                }
            }
        }
        if let note = measurement.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            HLCard("labs.detail.note") {
                Text(verbatim: note)
                    .hlText(.prose)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
    }
}

/// The trend's chart on the whole screen. It hangs on the list screen, so it
/// stays open while the window under it changes its width.
struct MeasurementListTrendCover: ViewModifier {
    let kind: MetricKind
    let trend: MeasurementListTrend?
    @Environment(AppRouter.self) private var router

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: Binding(
                get: { trend?.showsFullScreen ?? false },
                set: { trend?.showsFullScreen = $0 }
            )) {
                if let trend {
                    FullscreenChartCover(kind: kind, store: trend.store, selectedDate: Bindable(trend).selectedDate)
                }
            }
            // A deep link that switches the tab takes the cover with it.
            .onChange(of: router.selectedTab) { _, _ in trend?.showsFullScreen = false }
    }
}
