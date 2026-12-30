import Charts
import SwiftUI

/// **The score page "Verlauf"** (concept C, feature `insights.score-detail-v2`).
///
/// The day picker, one card with the small ring, the day's coverage and the
/// month's mean, the bars of the week or the month (the floating period bar)
/// with the picked day in full ink; then
/// "Was hier zählt" with the parts of the picked day; then "Alle Werte" and
/// "Berechnung". Where the page has the width (``HLLayout/sideBySideMinimum``)
/// the card stands beside the parts.
///
/// The page draws ``ScoreTimelineModel`` and nothing else. Picking a day
/// (chevrons or a tap on a bar) goes to `onPick`; the host reads the day's
/// parts from the server and hands in the next model.
struct ScoreTimelinePage<Notes: View, MethodExtras: View>: View {
    let model: ScoreTimelineModel
    var sourcesTopic: MedicalSourceTopic
    @Binding var window: ScoreTimelineModel.Window
    let onPick: (String) -> Void
    /// A tap on a part that leads somewhere. `nil` draws every part plain.
    var onSelect: ((ScoreDetailModel.Target) -> Void)?
    /// What only one score has beside its parts (the health score's failed
    /// pillar read, the pillar withheld for safety).
    @ViewBuilder var notes: Notes
    /// What only one score has in its "Berechnung" (the health score's
    /// choice of pillars).
    @ViewBuilder var methodExtras: MethodExtras

    var body: some View {
        HLPage(readable: false) {
            dayPicker
            HLPageColumnsContent(columns: .sideBySide, primary: courseCard, secondary: partsColumn)
        }
        .navigationTitle(Text(verbatim: model.title))
        .navigationBarTitleDisplayMode(.inline)
        .hlSheetStack()
        // The period bar of every chart page, floating at the bottom edge.
        .hlPeriodBar(selection: $window, label: "Time range")
        .accessibilityIdentifier("insights.scoreTimeline.\(model.id)")
    }

    // MARK: - Day picker

    private var dayPicker: some View {
        HLStepperHeader(
            verbatim: model.dayLabel(),
            previousLabel: "insights.intraday.previousDay",
            nextLabel: "insights.intraday.nextDay",
            canGoPrevious: model.canGoPrevious,
            canGoNext: model.canGoNext,
            identifier: "insights.scoreTimeline.day",
            previous: { if let day = model.previousDay { onPick(day) } },
            next: { if let day = model.nextDay { onPick(day) } }
        )
        .frame(maxWidth: .infinity)
    }

    // MARK: - The card: ring, coverage, mean, bars

    private var courseCard: some View {
        HLCard {
            VStack(alignment: .leading, spacing: HLSpace.md) {
                HLAdaptiveStack(alignment: .center, spacing: HLSpace.md) { stacked in
                    HLScoreRingLockup(
                        fraction: model.fraction,
                        value: model.scoreText,
                        tone: model.tone,
                        isLoad: model.isLoad,
                        diameter: Self.ringDiameter,
                        accessibilityLabel: model.ringStatement()
                    )
                    facts
                    if !stacked { Spacer(minLength: 0) }
                }
                ScoreTimelineBars(
                    bars: model.visibleBars(window),
                    selectedDay: model.selectedDay,
                    title: model.title,
                    onPick: onPick
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("insights.scoreTimeline.card")
    }

    /// The small ring of the card (mockup C: 64 pt).
    nonisolated static var ringDiameter: CGFloat {
        HLScoreRingLockup.pageDiameter
    }

    @ViewBuilder
    private var facts: some View {
        if model.coverage != nil || model.mean != nil {
            VStack(alignment: .leading, spacing: HLSpace.xxs) {
                if let coverage = model.coverage {
                    Text(verbatim: coverage).hlText(.rowTitle)
                }
                if let mean = model.mean {
                    Text(verbatim: mean).hlText(.rowSubtitle)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: - The parts and the closing rows

    private var partsColumn: some View {
        VStack(alignment: .leading, spacing: HLLayout.cardGap) {
            parts
            // A pillar held back that day for safety signposting: the way
            // to the support, as on the web.
            if model.withheld {
                InsightsHealthScoreWithheldRow()
            }
            notes
            closing
        }
        .hlContainerGap(HLLayout.cardGap)
    }

    @ViewBuilder
    private var parts: some View {
        if !model.factors.isEmpty || model.factorsNote != nil {
            VStack(alignment: .leading, spacing: HLLayout.cardGap) {
                HLSectionHeader(verbatim: ScoreDetailModel.contributorsTitle, rank: .area)
                if model.factors.isEmpty, let note = model.factorsNote {
                    HLCard {
                        Text(verbatim: note)
                            .hlText(.factLabel)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .accessibilityIdentifier("insights.scoreTimeline.noFactors")
                } else {
                    HLCard(layout: .rows) {
                        ForEach(model.factors) { factor in
                            ScoreTimelineFactorRow(factor: factor, onSelect: onSelect)
                        }
                    }
                }
            }
            .hlContainerGap(HLLayout.cardGap)
        }
    }

    private var closing: some View {
        HLCard(layout: .rows) {
            NavigationLink {
                ScoreTimelineValuesPage(model: model, onPick: onPick)
            } label: {
                HLRow(
                    title: Text("All values"),
                    value: Text(verbatim: "\(model.allValuesCount)"),
                    accessory: .chevron
                ) {
                    ScoreTimelineSymbol(symbol: ScoreFactorSymbol.allValues)
                }
            }
            .buttonStyle(.hlRow)
            .accessibilityIdentifier("insights.scoreTimeline.allValues")
            NavigationLink {
                ScoreTimelineMethodPage(method: model.method, sourcesTopic: sourcesTopic) { methodExtras }
            } label: {
                HLRow(title: Text("insights.scoreDetail.method"), accessory: .chevron) {
                    ScoreTimelineSymbol(symbol: ScoreFactorSymbol.method)
                }
            }
            .buttonStyle(.hlRow)
            .accessibilityIdentifier("insights.scoreTimeline.method")
        }
    }
}

extension ScoreTimelinePage where Notes == EmptyView, MethodExtras == EmptyView {
    init(
        model: ScoreTimelineModel,
        sourcesTopic: MedicalSourceTopic,
        window: Binding<ScoreTimelineModel.Window>,
        onPick: @escaping (String) -> Void,
        onSelect: ((ScoreDetailModel.Target) -> Void)? = nil
    ) {
        self.init(model: model, sourcesTopic: sourcesTopic, window: window, onPick: onPick, onSelect: onSelect) {
            EmptyView()
        } methodExtras: {
            EmptyView()
        }
    }
}

// MARK: - The symbol of a row

/// A row's symbol on its tile in secondary ink, or nothing when
/// ``ScoreFactorSymbol/isShown`` is off.
private struct ScoreTimelineSymbol: View {
    let symbol: String?

    var body: some View {
        if let symbol {
            HLSettingsIconChip(symbol: symbol, tint: HLText.secondary)
        }
    }
}

// MARK: - One part

private struct ScoreTimelineFactorRow: View {
    let factor: ScoreTimelineModel.Factor
    let onSelect: ((ScoreDetailModel.Target) -> Void)?

    var body: some View {
        let content = HLRow(
            title: Text(verbatim: factor.label),
            detail: factor.meta.map { Text(verbatim: $0) },
            // The part's number in its band, the same rule on every score page.
            value: factor.valueText.map { Text(verbatim: $0).hlScoreBand(factor.band) }
        ) {
            ScoreTimelineSymbol(symbol: factor.symbol)
        }
        if let target = factor.target, let onSelect {
            HLRowButton { onSelect(target) } label: { content }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text(verbatim: factor.spokenLabel))
                .accessibilityHint(Text("Double-tap to open detail view"))
                .accessibilityIdentifier("insights.scoreTimeline.factor.\(factor.id)")
        } else {
            content
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text(verbatim: factor.spokenLabel))
                .accessibilityIdentifier("insights.scoreTimeline.factor.\(factor.id)")
        }
    }
}

// MARK: - The bars

/// The day bars of the card: the picked day in the series ink, every other
/// day in the low-emphasis ink of the same series (``HLChartTints``), the
/// app's axes (``HLChartAxis``) at the bands' floors 50 and 70 and the top
/// of the scale. Sliding over the bars reads them like every other chart, a
/// tap on a bar picks its day.
struct ScoreTimelineBars: View {
    let bars: [ScoreTimelineModel.Bar]
    let selectedDay: String
    let title: String
    let onPick: (String) -> Void

    @State private var selectedDate: Date?

    /// The value ticks: the bands' floors and the top (mockup C).
    nonisolated static let ticks: [Double] = [50, 70, 100]

    /// Where the bars start: 40, or the next ten below the lowest bar.
    nonisolated static func floor(_ values: [Double]) -> Double {
        let lowest = values.min() ?? 40
        return min(40, (lowest / 10).rounded(.down) * 10)
    }

    /// The stored day nearest to `date`, for a tap between two bars.
    nonisolated static func day(nearest date: Date, in bars: [ScoreTimelineModel.Bar]) -> String? {
        HLChartScrubber.nearest(to: date, in: bars, date: \.midday)?.day
    }

    var body: some View {
        let floor = Self.floor(bars.map(\.value))
        Chart {
            ForEach(bars) { bar in
                BarMark(
                    x: .value(String(localized: "Date"), bar.date, unit: .day),
                    yStart: .value(String(localized: "Value"), floor),
                    yEnd: .value(String(localized: "Value"), max(bar.value, floor))
                )
                .foregroundStyle(bar.day == selectedDay ? HLChartTints.series : HLChartTints.seriesLow)
                .cornerRadius(2)
            }
            HLChartScrubber.marks(selectedDate: selectedDate, in: bars, date: \.midday, value: \.value) { bar in
                HLScrubCallout(title: HLDateFormat.dayMonth(bar.date), value: Self.valueText(bar.value))
            }
        }
        .chartYScale(domain: floor ... 100)
        .hlChartAxes(dates: bars.map(\.date), unit: "", ticks: Self.ticks.filter { $0 >= floor })
        .hlChartScrub($selectedDate) { date in
            HLChartScrubber.nearest(to: date, in: bars, date: \.midday).map {
                HLScrubCallout.spokenText(
                    title: HLDateFormat.dayMonth($0.date),
                    value: Self.valueText($0.value),
                    unit: nil,
                    marksRecord: false
                )
            }
        } onPick: { date in
            guard let day = Self.day(nearest: date, in: bars), day != selectedDay else { return }
            onPick(day)
        }
        .sensoryFeedback(HLChartScrubber.haptic, trigger: selectedDay)
        .frame(height: HLChartStyle.height(.side))
        .accessibilityChartDescriptor(HLChartDescriptor(descriptor))
        .accessibilityIdentifier("insights.scoreTimeline.bars")
    }

    private static func valueText(_ value: Double) -> String {
        HLValueFormat.number(value, fractionDigits: 0 ... 0)
    }

    private var descriptor: AXChartDescriptor {
        HLChartAX.singleSeries(
            title: title,
            summary: String(localized: "insights.scoreDetail.bars.summary \(bars.count)"),
            xAxisTitle: String(localized: "Date"),
            yAxisTitle: title,
            seriesName: title,
            points: bars.enumerated().map { index, bar in
                (x: Double(index), y: bar.value, xLabel: HLDateFormat.dayMonth(bar.date))
            }
        )
    }
}

// MARK: - "Alle Werte"

/// Every scored day, newest first, over a month, three months or the whole record
/// (`GET /api/insights/score-history`, `days` 30, 90 or 3650). A day of the
/// page's window picks it on the page; an older day stands with its number
/// (the app has no day view to open it in). Pushed in the score's own
/// sheet: never a sheet on a sheet.
struct ScoreTimelineValuesPage: View {
    let model: ScoreTimelineModel
    let onPick: (String) -> Void

    /// The ranges of the list and the `days` each asks for.
    enum Range: Int, HLRangeOption {
        case month = 30
        case quarter = 90
        case all = 3650

        var id: Int {
            rawValue
        }

        /// The words of the app's one period set, with the three months only
        /// this list offers written the same way.
        var label: String {
            switch self {
            case .month: HLTimeRange.month.label
            case .quarter: "3M"
            case .all: HLTimeRange.all.label
            }
        }

        var rangeAccessibilityLabel: String {
            switch self {
            case .month: HLTimeRange.month.rangeAccessibilityLabel
            case .quarter: String(localized: "timeline.period.quarter")
            case .all: HLTimeRange.all.rangeAccessibilityLabel
            }
        }
    }

    @Environment(DerivedInsightsStore.self) private var derivedStore: DerivedInsightsStore?
    @Environment(\.dismiss) private var dismiss
    @State private var range: Range = .month
    @State private var loaded: [Range: [ScoreTimelineModel.Bar]] = [:]

    /// The month is the page's own window; a longer range is read once.
    private var shown: [ScoreTimelineModel.Bar] {
        (range == .month ? model.bars : loaded[range] ?? []).reversed()
    }

    var body: some View {
        HLPage {
            HLCard(layout: .rows) {
                ForEach(shown) { bar in
                    row(bar)
                }
            }
        }
        .navigationTitle(Text("All values"))
        .navigationBarTitleDisplayMode(.inline)
        .hlPeriodBar(selection: $range, label: "Time range")
        .accessibilityIdentifier("insights.scoreTimeline.values")
        .task(id: range) {
            guard range != .month, loaded[range] == nil else { return }
            let points = await derivedStore?.scoreHistory(score: model.id, days: range.rawValue) ?? []
            loaded[range] = ScoreTimelineModel.bars(points)
        }
    }

    @ViewBuilder
    private func row(_ bar: ScoreTimelineModel.Bar) -> some View {
        let content = HLRow(
            title: Text(verbatim: HLDateFormat.dayMonth(bar.date)),
            value: Text(verbatim: HLValueFormat.number(bar.value, fractionDigits: 0 ... 0))
        )
        if model.isInWindow(bar.day) {
            HLRowButton {
                onPick(bar.day)
                dismiss()
            } label: { content }
                .accessibilityIdentifier("insights.scoreTimeline.values.\(bar.day)")
        } else {
            content
        }
    }
}

// MARK: - "Berechnung"

/// Where the number comes from, what goes in with which share, which range
/// means what, and the literature: rows, no sentence (mockup "Berechnung").
/// Pushed in the score's own sheet: never a sheet on a sheet.
struct ScoreTimelineMethodPage<Extras: View>: View {
    let method: ScoreTimelineModel.Method
    var sourcesTopic: MedicalSourceTopic
    @ViewBuilder var extras: Extras

    var body: some View {
        HLPage {
            group("insights.scoreDetail.method.origin", rows: method.origin)
            group("insights.scoreDetail.method.inputs", rows: method.inputs)
            group("insights.scoreDetail.method.criteria", rows: method.criteria)
            extras
            VStack(alignment: .leading, spacing: HLLayout.cardGap) {
                HLSectionHeader("Source", rank: .area)
                // The cited standard as the server names it, then the
                // literature behind the score.
                ForEach(method.standard) { row in
                    if let link = row.link {
                        HLCard(layout: .rows) {
                            Link(destination: link) {
                                HLRow(title: Text(verbatim: row.title), accessory: .external)
                            }
                            .buttonStyle(.hlRow)
                        }
                        .accessibilityIdentifier("insights.scoreTimeline.method.standard")
                    }
                }
                HLCard {
                    HLSourcesLink(topic: sourcesTopic)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .hlContainerGap(HLLayout.cardGap)
        }
        .navigationTitle(Text("insights.scoreDetail.method"))
        .navigationBarTitleDisplayMode(.inline)
        .hlSheetStack()
        .accessibilityIdentifier("insights.scoreTimeline.methodPage")
    }

    @ViewBuilder
    private func group(_ title: LocalizedStringKey, rows: [ScoreTimelineModel.MethodRow]) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: HLLayout.cardGap) {
                HLSectionHeader(title, rank: .area)
                HLCard(layout: .rows) {
                    ForEach(rows) { row in
                        HLRow(
                            title: Text(verbatim: row.title),
                            detail: row.detail.map { Text(verbatim: $0) },
                            value: row.value.map { Text(verbatim: $0) }
                        )
                    }
                }
            }
            .hlContainerGap(HLLayout.cardGap)
        }
    }
}
