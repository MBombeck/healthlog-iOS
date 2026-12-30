import SwiftUI

/// **The one legend of the app's charts and marked grids.**
///
/// Every entry is a key and a name: the key shows the mark as the chart draws
/// it (a line, a dashed line, a filled area, a point) in one square of one
/// size, the name stands beside it in the `chartAxis` role. The entries flow
/// like words and wrap onto the next line, so a long name in another language
/// never cuts the others. VoiceOver reads the legend as one element.
///
/// A mark no key describes (a calendar's drop, the adherence sign) is handed
/// in as ``Mark/custom(_:)``, drawn by the same code as on the grid itself.
struct HLChartLegend: View {
    /// What the key shows.
    enum Mark {
        case line(Color)
        case dashed(Color)
        case area(Color)
        case point(Color)
        /// The surface's own mark, in the key's square.
        case custom(AnyView)

        /// The surface's own mark, drawn by the code that draws it there.
        static func drawn(_ mark: some View) -> Mark {
            .custom(AnyView(mark))
        }
    }

    struct Item {
        let mark: Mark
        let label: Text
        /// The amount this entry stands for, shown at the row's end in
        /// ``Arrangement/rows`` only (the minutes of a sleep stage).
        var value: Text?

        init(_ mark: Mark, _ label: Text, value: Text? = nil) {
            self.mark = mark
            self.label = label
            self.value = value
        }

        init(_ mark: Mark, _ label: LocalizedStringKey) {
            self.init(mark, Text(label))
        }
    }

    /// How the entries stand.
    enum Arrangement: Equatable {
        /// Side by side, wrapping.
        case flow
        /// In columns of one width, for a legend of many entries whose pairs
        /// are read together (the cycle calendar).
        case columns(Int)
        /// One row each with its value at the end: label and value in a card
        /// take the roles of a fact row.
        case rows
    }

    let items: [Item]
    var arrangement: Arrangement = .flow

    init(_ items: [Item], arrangement: Arrangement = .flow) {
        self.items = items
        self.arrangement = arrangement
    }

    /// The text of an entry, in every arrangement but ``Arrangement/rows``.
    nonisolated static let labelRole: HLTextRole = .chartAxis

    var body: some View {
        switch arrangement {
        case .flow:
            HLFlowLayout(spacing: HLSpace.md, lineSpacing: HLSpace.xs) {
                entries
            }
            .accessibilityElement(children: .combine)
        case let .columns(count):
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: count),
                alignment: .leading,
                spacing: HLSpace.sm
            ) {
                entries
            }
            .accessibilityElement(children: .combine)
        case .rows:
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                ForEach(items.indices, id: \.self) { index in
                    row(items[index])
                }
            }
        }
    }

    private var entries: some View {
        ForEach(items.indices, id: \.self) { index in
            HStack(spacing: HLSpace.xs) {
                HLChartLegendKey(mark: items[index].mark)
                items[index].label
                    .hlText(Self.labelRole)
                    // The legend wraps instead of shrinking.
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ item: Item) -> some View {
        HStack(spacing: HLSpace.sm) {
            HLChartLegendKey(mark: item.mark)
            item.label
                .hlText(HLFactRow.labelRole)
            Spacer(minLength: HLSpace.sm)
            if let value = item.value {
                value
                    .hlText(HLFactRow.valueRole)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The key of one legend entry: the mark in a square that grows with the
/// text beside it. Decoration for VoiceOver, the name carries the entry.
struct HLChartLegendKey: View {
    let mark: HLChartLegend.Mark

    /// The square every key stands in, at the text size "Large".
    static let baseSide: CGFloat = 16
    /// A point's share of the square: 8 pt, as large as it reads in a plot.
    static let pointShare: CGFloat = 0.5

    @ScaledMetric(relativeTo: .caption) private var side: CGFloat = Self.baseSide

    init(mark: HLChartLegend.Mark) {
        self.mark = mark
    }

    var body: some View {
        shape
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var shape: some View {
        switch mark {
        case let .line(color):
            Capsule()
                .fill(color)
                .frame(height: HLChartStyle.lineWidth)
        case let .dashed(color):
            HLLegendLine()
                .stroke(color, style: StrokeStyle(lineWidth: HLChartGrid.thresholdWidth, dash: HLChartGrid.thresholdDash))
        case let .area(color):
            RoundedRectangle(cornerRadius: HLRadius.xs, style: .continuous)
                .fill(color)
        case let .point(color):
            Circle()
                .fill(color)
                .frame(width: side * Self.pointShare, height: side * Self.pointShare)
        case let .custom(view):
            view
        }
    }
}

/// A level stroke through the middle of the key.
private struct HLLegendLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

/// The legend of a scale: the word of its low end, the steps as points from
/// low to high, the word of its high end. Two words name five steps, so the
/// colours read as one scale and not as five things.
struct HLChartScaleLegend: View {
    let low: Text
    let high: Text
    let colors: [Color]

    var body: some View {
        HStack(spacing: HLSpace.sm) {
            low.hlText(HLChartLegend.labelRole)
            HStack(spacing: 0) {
                ForEach(colors.indices, id: \.self) { index in
                    HLChartLegendKey(mark: .point(colors[index]))
                }
            }
            high.hlText(HLChartLegend.labelRole)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview("HLChartLegend, light") {
    HLChartLegendPreview()
        .preferredColorScheme(.light)
}

#Preview("HLChartLegend, dark") {
    HLChartLegendPreview()
        .preferredColorScheme(.dark)
}

#Preview("HLChartLegend, largest type") {
    HLChartLegendPreview()
        .dynamicTypeSize(.accessibility5)
}

private struct HLChartLegendPreview: View {
    var body: some View {
        HLPage {
            HLCard {
                HLChartLegend([
                    .init(.line(HLChartTints.series), Text(verbatim: "Course")),
                    .init(.dashed(HLChartTints.seriesMid), Text(verbatim: "Dose changed")),
                    .init(.area(HLChartTints.seriesLow), Text(verbatim: "Deep")),
                    .init(.point(HLColor.statusWarn), Text(verbatim: "Latest"))
                ])
            }
            HLCard {
                HLChartScaleLegend(
                    low: Text(verbatim: "Bad"),
                    high: Text(verbatim: "Very good"),
                    colors: [HLChartTints.seriesLow, HLChartTints.seriesMid, HLChartTints.series]
                )
            }
        }
    }
}
