import Charts
import SwiftUI

// Server 1.50.0 (#200): what happened around a metric, on its chart.
//
// Quiet on purpose, the line stays the subject: a thin dashed line per
// medication change, a faint wash over an illness, and, when switched on,
// the cycle phases as a narrow ribbon along the floor of the plot. Under the
// plot a row of small marks at their days opens what happened there, and a
// mark with a page in the app opens it. Modelled on the web chart
// (`context-layers`, `context-rail.tsx`), with the app's own chart pieces:
// the rail detail reads like the lab marker's tapped reading, the switch is
// a chip like the sleep overlays'.

/// Where the cycle choice lives: one reading preference for every chart on
/// this device, off until switched on (the web keeps it per browser).
enum ChartContextChoice {
    static let showCyclePhasesKey = "hl.chartContext.showCyclePhases"
}

/// The marks inside the chart, drawn before the series so they sit behind it.
/// Hidden from VoiceOver: the rail under the chart reads them out.
struct ChartContextChartContent: ChartContent {
    let marks: ChartContextMarks?
    /// The value domain, for the ribbon at the floor of the plot.
    let valueDomain: ClosedRange<Double>
    let useLog: Bool
    let colorScheme: ColorScheme

    /// The share of the value range the cycle ribbon takes at the floor.
    nonisolated static let ribbonShare = 0.035
    /// The medication line: thin, short dashes, in the quiet ink.
    static let lineStyle = StrokeStyle(lineWidth: HLChartStyle.secondaryLineWidth, dash: HLChartGrid.contextDash)
    static let illnessOpacity = 0.09
    static let phaseOpacity = 0.55

    /// The ribbon's top on the value axis: a share of the span, on a log
    /// axis a share of its decades, so it keeps its height either way.
    nonisolated static func ribbonTop(domain: ClosedRange<Double>, useLog: Bool) -> Double {
        if useLog, domain.lowerBound > 0 {
            return domain.lowerBound * pow(domain.upperBound / domain.lowerBound, ribbonShare)
        }
        return domain.lowerBound + (domain.upperBound - domain.lowerBound) * ribbonShare
    }

    var body: some ChartContent {
        if let marks {
            ForEach(marks.areas) { area in
                RectangleMark(
                    xStart: .value("chartContext.day", area.range.lowerBound),
                    xEnd: .value("chartContext.day", area.range.upperBound)
                )
                .foregroundStyle(HLColor.statusWarn.opacity(Self.illnessOpacity))
                .accessibilityHidden(true)
            }
            ForEach(marks.phases) { phase in
                RectangleMark(
                    xStart: .value("chartContext.day", phase.range.lowerBound),
                    xEnd: .value("chartContext.day", phase.range.upperBound),
                    yStart: .value("chartContext.value", valueDomain.lowerBound),
                    yEnd: .value("chartContext.value", Self.ribbonTop(domain: valueDomain, useLog: useLog))
                )
                .foregroundStyle(
                    CyclePhasePalette.tint(for: ChartContextCyclePalette.phase(phase.phase), scheme: colorScheme)
                        .opacity(Self.phaseOpacity)
                )
                .accessibilityHidden(true)
            }
            ForEach(marks.lines) { line in
                RuleMark(x: .value("chartContext.day", line.at))
                    .foregroundStyle(HLChartTints.seriesMid)
                    .lineStyle(Self.lineStyle)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// The wire phase as the palette's phase, and its name in the app's words.
enum ChartContextCyclePalette {
    nonisolated static func phase(_ phase: ChartContextCyclePhase.Phase) -> CyclePhasePalette.Phase {
        switch phase {
        case .menstrual: .menstrual
        case .follicular: .follicular
        case .ovulatory: .ovulatory
        case .luteal: .luteal
        }
    }

    static func name(_ phase: ChartContextCyclePhase.Phase) -> LocalizedStringKey {
        switch phase {
        case .menstrual: "cycle.phase.menstrual.name"
        case .follicular: "cycle.phase.follicular.name"
        case .ovulatory: "cycle.phase.ovulatory.name"
        case .luteal: "cycle.phase.luteal.name"
        }
    }
}

/// Where the plot sits inside the chart's frame, measured from the chart.
struct ChartPlotSpan: Equatable {
    var leading: CGFloat
    var width: CGFloat
}

extension View {
    /// Measures the plot's horizontal span inside the chart, for the rail
    /// under it. The plot frame is an anchor only a geometry proxy resolves,
    /// so it is read the way the scrubber reads it, in the chart's own
    /// background, which takes no room of its own.
    func hlMeasurePlotSpan(_ span: Binding<ChartPlotSpan?>) -> some View {
        chartBackground { proxy in
            GeometryReader { geometry in
                let measured = proxy.plotFrame.map { frame in
                    let rect = geometry[frame]
                    return ChartPlotSpan(leading: rect.minX, width: rect.width)
                }
                Color.clear
                    .allowsHitTesting(false)
                    .onAppear { span.wrappedValue = measured }
                    .onChange(of: measured) { _, new in span.wrappedValue = new }
            }
        }
    }
}

/// What the chart card shows under its plot about the context: the rail of
/// marks, the detail of the chosen one, the cycle switch and its legend.
struct ChartContextParts: View {
    let marks: ChartContextMarks
    /// The plot's span in the chart above; until it is measured the rail
    /// waits, so no mark ever jumps into place.
    let plot: ChartPlotSpan?
    @Binding var showCycle: Bool

    @State private var selectedID: ChartContextMarks.Group.ID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    /// A fingertip: two marks closer than this share one place.
    static let markHitSize: CGFloat = HLHitTarget.minimum
    /// The visible mark inside it.
    static let markSize: CGFloat = 24

    private var groups: [ChartContextMarks.Group] {
        guard let plot else { return [] }
        return marks.groups(plotWidth: plot.width, minimumGap: Self.markHitSize)
    }

    private var selected: ChartContextMarks.Group? {
        groups.first { $0.id == selectedID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.sm) {
            if let plot, !groups.isEmpty {
                rail(plot)
            }
            if let selected {
                ChartContextDetail(entries: selected.entries)
                    .transition(.opacity)
            }
            if marks.hasCycle {
                cycleSwitch
            }
        }
        .hlAnimation(.easeInOut(duration: 0.2), value: selectedID)
        // A new window can drop the chosen place; the detail goes with it.
        .onChange(of: groups.map(\.id)) { _, ids in
            if let selectedID, !ids.contains(selectedID) { self.selectedID = nil }
        }
    }

    private func rail(_ plot: ChartPlotSpan) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(groups) { group in
                ChartContextMarkButton(group: group, isSelected: group.id == selectedID) {
                    selectedID = selectedID == group.id ? nil : group.id
                }
                .offset(x: plot.leading + plot.width * group.position - Self.markHitSize / 2)
            }
        }
        .frame(maxWidth: .infinity, minHeight: Self.markHitSize, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(
            groups.contains { $0.entries.contains(where: \.isHypertensionNotice) }
                ? "chartContext.listLabelWithNotices"
                : "chartContext.listLabel"
        ))
        .accessibilityIdentifier("chart.context.rail")
    }

    private var cycleSwitch: some View {
        VStack(alignment: .leading, spacing: HLSpace.xs) {
            HLChip("chartContext.cyclePhases", isSelected: showCycle) {
                showCycle.toggle()
            }
            .accessibilityAddTraits(showCycle ? .isSelected : [])
            .accessibilityIdentifier("chart.context.cycle")
            if showCycle {
                HLChartLegend(ChartContextCyclePhase.Phase.allCases.map { phase in
                    .init(
                        .point(CyclePhasePalette.tint(for: ChartContextCyclePalette.phase(phase), scheme: colorScheme)),
                        ChartContextCyclePalette.name(phase)
                    )
                })
                .transition(reduceMotion ? .identity : .opacity)
                .accessibilityIdentifier("chart.context.cycleLegend")
            }
        }
    }
}

/// One place on the rail: a pill, a thermometer or the sign of a watch
/// notification, or how many marks share
/// it. Tapping it shows them under the rail.
private struct ChartContextMarkButton: View {
    let group: ChartContextMarks.Group
    let isSelected: Bool
    let action: () -> Void

    private var onlyIllness: Bool {
        group.entries.allSatisfy(\.isIllness)
    }

    private var symbol: String {
        if onlyIllness { return "thermometer.medium" }
        return group.entries.first?.isHypertensionNotice == true ? "heart.text.square" : "pills"
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(isSelected ? AnyShapeStyle(HLSelectedSurface.fill) : AnyShapeStyle(HLSurface.secondary))
                if group.entries.count > 1 {
                    // Chart geometry: the count stays the mark's size at any
                    // text size, like the plot symbols.
                    Text(verbatim: "\(group.entries.count)")
                        .font(.hlIcon(HLIconSize.xs))
                        .monospacedDigit()
                } else {
                    Image(systemName: symbol)
                        .font(.hlIcon(HLIconSize.xs))
                }
            }
            .foregroundStyle(isSelected ? HLSelectedSurface.ink : (onlyIllness ? HLColor.statusWarn : HLText.secondary))
            .frame(width: ChartContextParts.markSize, height: ChartContextParts.markSize)
            .frame(width: ChartContextParts.markHitSize, height: ChartContextParts.markHitSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.hlRow)
        .accessibilityLabel(Text(verbatim: ChartContextWording.spoken(group.entries, dayText: ChartContextDetail.dayText)))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("chart.context.mark")
    }
}

/// The marks of the chosen place: day, what happened, and the page behind
/// it where the app has one.
struct ChartContextDetail: View {
    let entries: [ChartContextMarks.Entry]

    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.sm) {
            ForEach(entries) { entry in
                VStack(alignment: .leading, spacing: HLSpace.xxs) {
                    Text(verbatim: Self.dayText(ChartContextWording.day(entry)))
                        .hlText(.rowSubtitle)
                    Text(verbatim: ChartContextWording.text(entry, dayText: Self.dayText))
                        .hlText(.rowTitle)
                        .fixedSize(horizontal: false, vertical: true)
                    if let link = ChartContextWording.link(for: entry) {
                        openLink(link)
                    }
                    if entry.isHypertensionNotice {
                        HypertensionNoticeNote()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityIdentifier("chart.context.detail")
    }

    /// The page behind the mark, as the app's quiet push link.
    private func openLink(_ link: RelatedLink) -> some View {
        HLLinkButton("chartContext.open", systemImage: link.kind.icon, alignment: .leading, destination: {
            RelatedRecordDestination(link: link)
        })
        .accessibilityLabel(Text(verbatim: "\(String(localized: "chartContext.open")), \(link.label)"))
        .accessibilityIdentifier("chart.context.open")
    }

    /// A day key in the person's date format, read as that calendar day.
    static func dayText(_ key: String) -> String {
        guard let date = TimelineRepository.date(fromDayKey: key) else { return key }
        return HLDateFormat.date(date, style: .long)
    }
}
