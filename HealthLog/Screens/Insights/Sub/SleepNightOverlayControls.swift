import Charts
import SwiftUI

// Server 1.50 B (#197): the night metrics under and over the timeline.
//
// The switches stand under the hypnogram, one per metric with a series; at
// most two lines show at once, each on its own scale, and a chosen switch
// names the range its scale spans, which is how a line without an axis of its
// own is read. Metrics with one value for the night are numbers under the
// switches, never lines. Values are drawn as the server sent them and only
// converted into the account's unit for the text (°C or °F, the signed
// deviation by its factor alone). Modelled on the web card
// (`sleep-night-overlays.tsx`).

/// The switches and the night's single values. Draws nothing when the night
/// has no overlays (a server before 1.50, a reconstructed night, a night
/// without readings), so the card stays as it was.
struct SleepNightOverlayControls: View {
    let overlays: SleepNightOverlays
    let shown: [SleepNightOverlayKind]
    let toggle: (SleepNightOverlayKind) -> Void

    @Environment(\.unitPreferences) private var units

    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.sm) {
            if !overlays.lines.isEmpty {
                Text("sleep.overlay.group")
                    .hlText(.rowSubtitle)
                HLFlowLayout(spacing: HLSpace.xs) {
                    ForEach(overlays.lines) { metric in
                        chip(metric)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text("sleep.overlay.group"))
                .accessibilityIdentifier("sleep.overlay.switches")
            }
            if !overlays.nightValues.isEmpty {
                Text("sleep.overlay.nightValues")
                    .hlText(.rowSubtitle)
                HLFactGroup {
                    ForEach(overlays.nightValues) { metric in
                        HLFactRow(
                            label: Text(verbatim: SleepNightOverlayFormat.label(metric.kind)),
                            value: Text(verbatim: SleepNightOverlayFormat.value(metric, metric.nightValue ?? .nan, units: units))
                        )
                    }
                }
                .accessibilityIdentifier("sleep.overlay.nightValues")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chip(_ metric: SleepNightOverlayMetric) -> some View {
        let slot = shown.firstIndex(of: metric.kind)
        return HLChip(
            verbatim: SleepNightOverlayFormat.chipTitle(metric, slot: slot, units: units),
            systemImage: slot.map(SleepNightOverlayStyle.symbol),
            isSelected: slot != nil
        ) { toggle(metric.kind) }
            .accessibilityIdentifier("sleep.overlay.\(metric.kind.rawValue)")
    }
}

/// How the two line slots are told apart: the first a solid stroke, the
/// second a dotted one, both in the chart's graphite, so a line never sinks
/// into a stage band of its own hue and the app's charts keep their ink.
enum SleepNightOverlayStyle {
    static func symbol(_ slot: Int) -> String {
        slot == 0 ? "minus" : "ellipsis"
    }

    static func stroke(_ slot: Int) -> StrokeStyle {
        slot == 0
            ? StrokeStyle(lineWidth: HLChartStyle.lineWidth, lineCap: .round, lineJoin: .round)
            : StrokeStyle(lineWidth: HLChartStyle.lineWidth, lineCap: .round, lineJoin: .round, dash: [1, 4])
    }
}

/// The lines over the hypnogram, in the hypnogram's own chart: each placed
/// on its own scale into the lane span `0 ... laneCount`.
struct SleepNightOverlayMarks: ChartContent {
    let lines: [SleepNightOverlayLine]
    let laneCount: Int

    /// One drawn point: where, how high on the lane span, which stroke.
    struct Mark: Identifiable {
        let id: Int
        let at: Date
        let y: Double
        let series: String
        let slot: Int
    }

    /// The lines flattened into one list, so the chart builds one `ForEach`.
    nonisolated static func marks(_ lines: [SleepNightOverlayLine], laneCount: Int) -> [Mark] {
        var out: [Mark] = []
        for (slot, line) in lines.enumerated() {
            for (runIndex, run) in line.runs.enumerated() {
                for sample in run {
                    let y = SleepNightOverlayGeometry.position(sample.value, in: line.domain, height: Double(laneCount))
                    out.append(Mark(id: out.count, at: sample.at, y: y, series: "\(line.kind.rawValue)-\(runIndex)", slot: slot))
                }
            }
        }
        return out
    }

    var body: some ChartContent {
        ForEach(Self.marks(lines, laneCount: laneCount)) { mark in
            LineMark(
                x: .value("Time", mark.at),
                y: .value("Overlay", mark.y),
                series: .value("Line", mark.series)
            )
            .interpolationMethod(HLChartStyle.seriesInterpolation)
            .lineStyle(SleepNightOverlayStyle.stroke(mark.slot))
            .foregroundStyle(HLChartTints.series)
        }
    }
}

// MARK: - Wording (pure, testable)

enum SleepNightOverlayFormat {
    static func label(_ kind: SleepNightOverlayKind) -> String {
        switch kind {
        case .pulse: String(localized: "sleep.overlay.kind.pulse")
        case .hrv: String(localized: "sleep.overlay.kind.hrv")
        case .respiration: String(localized: "sleep.overlay.kind.respiration")
        case .spo2: String(localized: "sleep.overlay.kind.spo2")
        case .skinTemperature: String(localized: "sleep.overlay.kind.skinTemperature")
        case .roomTemperature: String(localized: "sleep.overlay.kind.roomTemperature")
        }
    }

    /// A value of `metric` in the account's unit, with that unit. A type the
    /// app has no metric for keeps the server's unit token and the number as
    /// sent.
    static func value(_ metric: SleepNightOverlayMetric, _ value: Double, units: UnitPreferences, bare: Bool = false) -> String {
        guard let kind = ServerMeasurementType(rawValue: metric.type)?.metricKind else {
            guard value.isFinite else { return Double.emDashPlaceholder }
            let number = HLValueFormat.number(value, fractionDigits: 0 ... 1)
            return bare || metric.unit.isEmpty ? number : "\(number) \(metric.unit)"
        }
        let number = MetricValueFormatter.account(value, kind: kind, units: units) { converted in
            MetricValueFormatter.styled(converted, style: kind.descriptor.formatStyle)
        }
        guard !bare, number != Double.emDashPlaceholder else { return number }
        return "\(number) \(MetricValueFormatter.unitSuffix(for: kind, units: units))"
    }

    /// The server's range over the session, "52 bis 68 bpm".
    static func range(_ metric: SleepNightOverlayMetric, units: UnitPreferences) -> String? {
        guard let summary = metric.summary else { return nil }
        let low = value(metric, summary.min, units: units, bare: true)
        let high = value(metric, summary.max, units: units)
        return String(localized: "sleep.overlay.range \(low) \(high)")
    }

    /// The switch's text: the metric, and while its line shows, the range of
    /// its scale.
    static func chipTitle(_ metric: SleepNightOverlayMetric, slot: Int?, units: UnitPreferences) -> String {
        let name = label(metric.kind)
        guard slot != nil, let range = range(metric, units: units) else { return name }
        return "\(name) \(range)"
    }
}
