import Accessibility
import Charts
import SwiftUI

/// v1.28 — the medication-efficacy ("Wirkung") section on the
/// medication detail screen.
///
/// **Association-only — a safety/trust surface.** This view relates a
/// medication to the outcome metric/lab its class is prescribed to move, around
/// the medication's start. It renders the SERVER-authoritative efficacy DTO
/// verbatim (``MedicationEfficacyDTO``) — it never recomputes a delta, a mean,
/// or an adherence rate on device (PROJECT_GUIDE.md Med-Compliance rule). The copy
/// describes a **temporal association**, nothing causal: NO verdict, NO efficacy
/// score, NO "works / doesn't work" wording, NO dose advice. The banned-word
/// guard `MedicationEfficacyCopyGuardTests` enforces that structurally.
///
/// **Honest insufficient-data states.** A short/empty series renders a plain
/// "no readings yet" line; a missing before/after renders the server's honest
/// reason (need-before / need-after / need-start / need-data); a missing start
/// renders a "set a start date" note. Nothing misleading is drawn.
///
/// The whole section self-suppresses upstream (`store.efficacy == nil` or
/// `!eligible`), so this view always has an eligible DTO to render.
///
/// **Design:** monochrome (graphite series + tokens reused from `BiomarkerChart`
/// / `HLChartTints`); the start marker is the one accent ("signal-colour only
/// for markers"). Chart primitive vocabulary (`Chart` + `LineMark`/`PointMark`/
/// `RuleMark`/`RectangleMark` + `HLChartStyle`/`HLChartGrid`) mirrors the
/// metric/biomarker detail charts.
struct MedicationEfficacySection: View {
    let efficacy: MedicationEfficacyDTO
    /// Pin / clear the tracked target. Sync (fire-and-forget) — the screen
    /// wraps it in a `Task` calling the store, which owns the async PUT +
    /// re-fetch and surfaces any failure via the shared `ErrorBanner`. Same
    /// idiom as `LedgerHistorySection`'s retro-mutate callbacks.
    let onSelectTarget: (EfficacyTargetSelection) -> Void

    var body: some View {
        HLSectionHeader("med.wirkung.title", rank: .area)

        // Wirkung is chart-and-number-forward (web parity, 2026-07-18): the
        // two generic MDR prose blocks (med.wirkung.intro / .disclaimer) were
        // removed — they read as a confusing text wall above the chart.
        // Nothing stands between the label and the cards any more.
        // "Set a start date" is the comparison block's own sentence
        // (`needStart`); the first-reading fallback rides in each card's
        // foot. Verdict wording remains banned structurally by
        // MedicationEfficacyCopyGuardTests.
        if !efficacy.overrideOptions.isEmpty {
            EfficacyRetargetControl(
                options: efficacy.overrideOptions,
                isOverride: efficacy.resolution.isOverride,
                onSelectTarget: onSelectTarget
            )
        }

        ForEach(efficacy.targets) { target in
            EfficacyTargetCard(
                target: target,
                markers: efficacy.markers,
                adherence: efficacy.adherence,
                minWeeksPerSide: efficacy.minWeeksPerSide
            )
        }
    }
}

// MARK: - Per-target card

/// One tracked outcome: its label + primary badge, the series chart with
/// markers, the before/after-start comparison, an adherence readout, and the
/// optional conservative level-shift note.
private struct EfficacyTargetCard: View {
    let target: MedicationEfficacyDTO.Target
    let markers: MedicationEfficacyDTO.Markers
    let adherence: [MedicationEfficacyDTO.AdherencePoint]
    let minWeeksPerSide: Int

    var body: some View {
        HLCard {
            VStack(alignment: .leading, spacing: HLSpace.md) {
                header

                if target.series.count >= 2 {
                    EfficacyTargetChart(target: target, markers: markers)
                } else {
                    Text("med.wirkung.noSeries")
                        .hlText(.factLabel)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, HLSpace.sm)
                }

                EfficacyBeforeAfterCard(target: target, minWeeksPerSide: minWeeksPerSide)

                if !adherence.isEmpty {
                    EfficacyAdherenceReadout(points: adherence)
                }

                if let foot = footNote {
                    Text(foot)
                        .hlText(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: HLSpace.sm) {
            // The card head in the size of every card head; the section
            // header above is the page's heading.
            Text(verbatim: target.label)
                .font(HLRowTitle.font)
                .foregroundStyle(HLText.primary)
            Spacer(minLength: HLSpace.sm)
            if target.primary {
                HLBadge(String(localized: "med.wirkung.primaryBadge"))
            }
        }
    }

    /// 1.4 B2 / MED: one foot line, the level shift, the start fallback and the carry-over caveat.
    private var footNote: String? {
        var parts: [String] = []
        if let shift = target.levelShift, shift.isNearStart, let at = shift.at {
            parts.append(levelShiftText(at))
        }
        if markers.startFromFirstReading {
            parts.append(String(localized: "med.wirkung.startFallback"))
        }
        parts += [target.autocorrelationCaveatText].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private func levelShiftText(_ at: Date) -> String {
        String(
            format: String(localized: "med.wirkung.levelShift"),
            HLDateFormat.date(at, style: .abbreviated)
        )
    }
}

// MARK: - Chart

/// The target series over time with the medication's markers overlaid. Reuses
/// the app chart vocabulary (`HLChartStyle` / `HLChartGrid` / `HLChartTints`)
/// like `BiomarkerChart`: a faint "typical range" reference band, shaded pause
/// bands, the monochrome series line + dots, a dashed dose-change rule per
/// change, and a single accent start marker. A legend beneath names each mark.
private struct EfficacyTargetChart: View {
    let target: MedicationEfficacyDTO.Target
    let markers: MedicationEfficacyDTO.Markers

    /// Chronological series (the DTO order is not guaranteed).
    private var points: [MedicationEfficacyDTO.Target.Point] {
        target.series.sorted { $0.t < $1.t }
    }

    /// The value range: the readings and the typical band, padded.
    private var yDomain: ClosedRange<Double> {
        var values = points.map(\.value)
        if let band = target.referenceBand { values += [band.low, band.high] }
        return ChartValueDomain.fitting(values) ?? 0 ... 1
    }

    /// Every date the time axis spans: readings, start, dose changes, pauses.
    private var axisDates: [Date] {
        points.map(\.t) + [markers.start].compactMap(\.self) + markers.doseChanges.map(\.at)
            + markers.pauses.flatMap { [$0.from, $0.to].compactMap(\.self) }
    }

    /// Where an open pause (`to == nil`) runs to — the latest datum, so the
    /// render stays pure (no `Date.now` in the body).
    private var rightEdge: Date? {
        points.last?.t
    }

    /// The reading under the finger while the chart is held (Z12).
    @State private var selectedDate: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.sm) {
            chart
                .frame(height: HLChartStyle.heightRegular)
                .accessibilityLabel(Text("med.wirkung.chart.a11y"))
            legend
        }
    }

    private var chart: some View {
        Chart {
            referenceBandMark
            pauseMarks
            seriesMarks
            doseChangeMarks
            startMark
            HLChartScrubber.marks(selectedDate: selectedDate, in: points, date: \.t, value: \.value) { point in
                HLScrubCallout(
                    title: HLDateFormat.date(point.t, style: .abbreviated),
                    value: HLValueFormat.number(point.value, fractionDigits: 0 ... 2),
                    unit: target.unit
                )
            }
        }
        // The shared axes: values left with the unit, the app's date axis
        // over everything the chart draws on its time axis.
        .hlChartAxes(dates: axisDates, unit: target.unit ?? "")
        // The y range follows the readings (and the typical band)
        // instead of starting at zero, where the line lay flat along the top.
        .chartYScale(domain: yDomain)
        .hlChartScrub($selectedDate) { date in
            HLChartScrubber.nearest(to: date, in: points, date: \.t).map {
                "\(HLDateFormat.date($0.t, style: .abbreviated)), \(HLValueFormat.number($0.value, fractionDigits: 0 ... 2)) \(target.unit ?? "")"
            }
        }
        .accessibilityChartDescriptor(HLChartDescriptor(chartDescriptor))
    }

    /// `AXChartDescriptor` for VoiceOver — x = the reading date (spoken as a
    /// medium date), y = the outcome value (spoken with its unit). Built off the
    /// same chronological `points` series the chart plots so the spoken trend
    /// matches the drawn one. Mirrors `BiomarkerChart.chartDescriptor` /
    /// `HLChartAX.singleSeries`, the path every other line chart uses.
    private var chartDescriptor: AXChartDescriptor {
        let pts = points
        let triples = pts.enumerated().map { idx, point in
            (
                x: Double(idx),
                y: point.value,
                xLabel: HLDateFormat.date(point.t, style: .abbreviated)
            )
        }
        let unit = target.unit ?? ""
        let unitSuffix = unit.isEmpty ? "" : " \(unit)"
        return HLChartAX.singleSeries(
            title: String(localized: "med.wirkung.chart.a11y"),
            summary: "",
            xAxisTitle: String(localized: "med.wirkung.axis.date"),
            yAxisTitle: unit.isEmpty ? target.label : unit,
            seriesName: target.label,
            points: triples,
            yValueLabel: { value in
                let formatted = HLValueFormat.number(value, fractionDigits: 0 ... 2)
                return "\(formatted)\(unitSuffix)"
            }
        )
    }

    // MARK: Marks

    /// Population "typical range" as its two dashed edges, never a filled
    /// area and never a goal line (Z15, the descriptive-only posture).
    @ChartContentBuilder
    private var referenceBandMark: some ChartContent {
        if let band = target.referenceBand {
            HLChartReferenceLines.band(
                lower: band.low,
                upper: band.high,
                label: String(localized: "med.wirkung.legend.typicalRange"),
                unit: target.unit ?? ""
            )
        }
    }

    /// A pause as a pair of quiet rules at its start and end; an open pause
    /// ends at the latest datum.
    @ChartContentBuilder
    private var pauseMarks: some ChartContent {
        ForEach(markers.pauses) { pause in
            ForEach([pause.from, pause.to ?? rightEdge ?? pause.from], id: \.self) { edge in
                RuleMark(x: .value(String(localized: "med.wirkung.legend.pause"), edge))
                    .foregroundStyle(HLChartTints.seriesLow)
                    .lineStyle(StrokeStyle(lineWidth: HLChartGrid.thresholdWidth))
            }
        }
    }

    @ChartContentBuilder
    private var seriesMarks: some ChartContent {
        ForEach(points) { point in
            LineMark(
                x: .value(String(localized: "med.wirkung.axis.date"), point.t),
                y: .value(target.label, point.value)
            )
            .foregroundStyle(HLChartTints.series)
            .lineStyle(StrokeStyle(lineWidth: HLChartStyle.lineWidth, lineJoin: .round))
            .interpolationMethod(.monotone)

            PointMark(
                x: .value(String(localized: "med.wirkung.axis.date"), point.t),
                y: .value(target.label, point.value)
            )
            .foregroundStyle(HLChartTints.series)
            .symbolSize(24)
        }
    }

    /// Quiet dashed dose-change markers — neutral, no attribution.
    @ChartContentBuilder
    private var doseChangeMarks: some ChartContent {
        ForEach(markers.doseChanges) { change in
            RuleMark(x: .value(String(localized: "med.wirkung.legend.doseChange"), change.at))
                .foregroundStyle(HLChartTints.seriesMid)
                .lineStyle(StrokeStyle(lineWidth: HLChartGrid.thresholdWidth, dash: HLChartGrid.thresholdDash))
        }
    }

    /// The start marker — the ONE accent ("signal-colour only for markers"),
    /// a solid rule labelled "Beginn".
    @ChartContentBuilder
    private var startMark: some ChartContent {
        if let start = markers.start {
            RuleMark(x: .value(String(localized: "med.wirkung.startMarker"), start))
                .foregroundStyle(HLAccent.primary)
                .lineStyle(StrokeStyle(lineWidth: HLChartGrid.thresholdWidth))
                .annotation(position: .top, alignment: .leading, spacing: HLSpace.xxs) {
                    Text("med.wirkung.startMarker")
                        .font(.hlCaption2.weight(.semibold))
                        .foregroundStyle(HLText.secondary)
                }
        }
    }

    // MARK: Legend

    private var legend: some View {
        HStack(spacing: HLSpace.md) {
            if markers.start != nil {
                EfficacyLegendEntry(titleKey: "med.wirkung.startMarker", style: .solid(HLAccent.primary))
            }
            if !markers.doseChanges.isEmpty {
                EfficacyLegendEntry(titleKey: "med.wirkung.legend.doseChange", style: .dashed(HLChartTints.seriesMid))
            }
            if !markers.pauses.isEmpty {
                EfficacyLegendEntry(titleKey: "med.wirkung.legend.pause", style: .solid(HLChartTints.seriesLow))
            }
            if target.referenceBand != nil {
                EfficacyLegendEntry(
                    titleKey: "med.wirkung.legend.typicalRange",
                    style: .dashed(HLChartTints.thresholdHigh)
                )
            }
            Spacer(minLength: 0)
        }
    }
}

/// One legend swatch + label. `.solid` (start), `.dashed` (dose change),
/// `.band` (pause / typical-range fill).
private struct EfficacyLegendEntry: View {
    enum Style {
        case solid(Color)
        case dashed(Color)
        case band(Color)
    }

    let titleKey: LocalizedStringKey
    let style: Style

    var body: some View {
        HStack(spacing: HLSpace.xs) {
            swatch
            Text(titleKey)
                .font(.hlCaption2)
                .foregroundStyle(HLText.secondary)
        }
    }

    @ViewBuilder
    private var swatch: some View {
        switch style {
        case let .solid(color):
            RoundedRectangle(cornerRadius: 1).fill(color).frame(width: 14, height: 2)
        case let .dashed(color):
            HStack(spacing: HLSpace.xxs) {
                RoundedRectangle(cornerRadius: 1).fill(color).frame(width: 4, height: 2)
                RoundedRectangle(cornerRadius: 1).fill(color).frame(width: 4, height: 2)
            }
            .frame(width: 14)
        case let .band(color):
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 14, height: 10)
        }
    }
}

// MARK: - Before / after

/// The before/after-start comparison, as ``MedicationEfficacyComparison``
/// reads it. A server with `medication.efficacy-result` words the sentence
/// (`result.text`, shown as it comes, also when it explains what is missing);
/// the means then stand under it as figures. An older server gets the app's
/// neutral "Ø before, Ø since, a change of Δ" line or its honest
/// insufficient-data reason. Descriptive only, never "improvement" / "worse".
private struct EfficacyBeforeAfterCard: View {
    let target: MedicationEfficacyDTO.Target
    let minWeeksPerSide: Int
    /// Observed through ``ObservedDefaultsString``, not `@AppStorage`: the
    /// dotted key ran the card on every write to the user defaults.
    private var featureKeys: String? {
        ServerFeatureKeys.observed.value
    }

    private var comparison: MedicationEfficacyComparison {
        MedicationEfficacyComparison(
            target: target,
            minWeeksPerSide: minWeeksPerSide,
            resultOffered: ServerFeatureKeys.isOpen(.efficacyResult, in: featureKeys)
        )
    }

    var body: some View {
        let comparison = comparison
        // Rows of the card, not a filled box inside it.
        VStack(alignment: .leading, spacing: comparison.means == nil ? HLSpace.xxs : HLSpace.xs) {
            if let sentence = comparison.sentence {
                HStack(alignment: .firstTextBaseline, spacing: HLSpace.xs) {
                    if let direction = comparison.direction {
                        // A quiet sign in the label's face: no tint, no verdict.
                        Image(systemName: direction.symbolName)
                            .hlText(.factLabel)
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: sentence)
                        .hlText(comparison.isComparison ? .prose : .factLabel)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let means = comparison.means {
                HLFactGroup {
                    HLFactRow("med.wirkung.beforeAfter.meanBefore", value: means.before)
                    HLFactRow("med.wirkung.beforeAfter.meanAfter", value: means.after)
                }
            }
            if let counts = comparison.counts {
                Text(verbatim: counts)
                    .hlText(.footnote)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Adherence readout

/// The cadence-aware adherence lane, rendered in the med-compliance idiom
/// (`HLSparkline`, like `ComplianceRingCard`): the server's daily rate trend +
/// summed taken/missed counts. Counts are server integers summed for display —
/// NOT a client-recomputed compliance percentage.
private struct EfficacyAdherenceReadout: View {
    let points: [MedicationEfficacyDTO.AdherencePoint]

    private var takenTotal: Int {
        points.reduce(0) { $0 + $1.taken }
    }

    private var expectedTotal: Int {
        points.reduce(0) { $0 + $1.taken + $1.missed }
    }

    var body: some View {
        HStack(alignment: .center, spacing: HLSpace.md) {
            VStack(alignment: .leading, spacing: HLSpace.xxs) {
                Text("med.wirkung.adherence.title")
                    .hlText(.groupHeader)
                Text(captionText)
                    .hlText(.footnote)
                    .monospacedDigit()
            }
            Spacer(minLength: HLSpace.sm)
            HLSparkline(values: points.map(\.rate))
                .frame(width: 96, height: HLChartStyle.heightCompact)
        }
        // A row of the card, without its own fill.
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var captionText: String {
        String(
            format: String(localized: "med.wirkung.adherence.caption"),
            takenTotal,
            expectedTotal
        )
    }
}

// MARK: - Retarget control

/// The target picker — pins the metric/lab the medication is tracked against
/// (wired to `PUT /efficacy/target` via the store), plus a "reset to default"
/// item when an override is active. Applies on selection; the store owns the
/// async write + re-fetch, so the section simply repaints when it lands.
private struct EfficacyRetargetControl: View {
    let options: MedicationEfficacyDTO.OverrideOptions
    let isOverride: Bool
    let onSelectTarget: (EfficacyTargetSelection) -> Void

    var body: some View {
        Menu {
            if !options.metrics.isEmpty {
                Section(String(localized: "med.wirkung.retarget.metricsGroup")) {
                    ForEach(options.metrics) { metric in
                        Button(metric.label) { onSelectTarget(.metric(metric.key)) }
                    }
                }
            }
            if !options.biomarkers.isEmpty {
                Section(String(localized: "med.wirkung.retarget.labsGroup")) {
                    ForEach(options.biomarkers) { biomarker in
                        Button(biomarker.label) { onSelectTarget(.lab(biomarker.id)) }
                    }
                }
            }
            if isOverride {
                Divider()
                Button(role: .destructive) { onSelectTarget(.clear) } label: {
                    Label(String(localized: "med.wirkung.retarget.reset"), systemImage: "arrow.uturn.backward")
                }
            }
        } label: {
            HStack(spacing: HLSpace.xs) {
                Image(systemName: "slider.horizontal.3")
                    .font(.hlIcon(HLIconSize.sm))
                Text("med.wirkung.retarget.label")
                    .font(.hlFootnote)
                Image(systemName: "chevron.down")
                    .font(.hlIcon(HLIconSize.xs))
            }
            .foregroundStyle(HLText.secondary)
        }
    }
}
