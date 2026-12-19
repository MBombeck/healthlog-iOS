import SwiftUI

/// A label and its value on one line: "Letzte Einnahme … heute, 08:05".
///
/// A fact row is a row: the label in the role of a row title, the value in
/// the role of a row value, both in the content ink, the value one weight
/// heavier and with digits of equal width. The label always keeps the width
/// of its words: a value that does not fit beside it wraps at the trailing
/// edge, and a value too long for that (a practice with a long name, a large
/// text size) moves under its label, so neither is squeezed into a column of
/// syllables (HealthLog#2057). At the accessibility sizes the value always
/// stands under its label. Several rows stand in an ``HLFactGroup``.
public struct HLFactRow: View {
    /// Role of the label.
    public nonisolated static let labelRole: HLTextRole = .rowTitle
    /// Role of the value.
    public nonisolated static let valueRole: HLTextRole = .rowValue
    /// Role of the quieter line under the value.
    public nonisolated static let detailRole: HLTextRole = .rowSubtitle

    private let label: Text
    private let value: Text
    private let detail: Text?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Whether the layout put the value under its label; a value there reads
    /// from the leading edge, beside the label from the trailing one.
    @State private var valueStandsUnder = false

    /// A label from the catalogue and a value that exists only at run time.
    /// - Parameter detail: a quieter line under the value (the practice
    ///   under a doctor's name), or `nil`.
    public init(_ label: LocalizedStringKey, value: String, detail: String? = nil) {
        self.label = Text(label)
        self.value = Text(verbatim: value)
        self.detail = detail.map { Text(verbatim: $0) }
    }

    /// Label and value that are already texts.
    public init(label: Text, value: Text, detail: Text? = nil) {
        self.label = label
        self.value = value
        self.detail = detail
    }

    public var body: some View {
        let stacksAlways = dynamicTypeSize.isAccessibilitySize
        let leads = stacksAlways || valueStandsUnder
        HLFactRowLayout(stacksAlways: stacksAlways) {
            label
                .hlText(Self.labelRole)
            VStack(alignment: leads ? .leading : .trailing, spacing: 0) {
                value
                    .hlText(Self.valueRole)
                if let detail {
                    detail
                        .hlText(Self.detailRole)
                }
            }
            .multilineTextAlignment(leads ? .leading : .trailing)
            .onGeometryChange(for: Bool.self) { proxy in
                proxy.frame(in: .named(HLFactRowLayout.space)).minX < 0.5
            } action: { standsUnder in
                valueStandsUnder = standsUnder
            }
        }
        .coordinateSpace(.named(HLFactRowLayout.space))
        .accessibilityElement(children: .combine)
    }
}

/// Places a fact row's label and value: beside each other while the label
/// keeps the width of its words and the value fits in at most
/// ``maxLinesBeside`` lines on at least ``minValueShare`` of the row, else
/// the value under the label across the whole row.
struct HLFactRowLayout: Layout {
    /// How label and value stand.
    enum Arrangement: Equatable {
        /// Both on one line.
        case beside
        /// The label on one line, the value wrapped at the trailing edge.
        case besideWrapped
        /// The label above, the value under it.
        case stacked
    }

    static let space = "HLFactRow"
    /// Least gap between label and value side by side.
    static let gap: CGFloat = HLSpace.md
    /// Gap between label and value one above the other.
    static let stackedSpacing: CGFloat = HLSpace.xxs
    /// The share of the row a value beside its label needs at least.
    static let minValueShare: CGFloat = 0.4
    /// The most lines a value wraps to beside its label.
    static let maxLinesBeside: CGFloat = 2

    var stacksAlways = false

    /// The arrangement for a row of `available` points.
    /// - Parameters:
    ///   - labelWidth: the label on one line.
    ///   - valueWidth: the value on one line.
    ///   - valueLinesBeside: the lines the value takes in the room beside the label.
    static func arrangement(
        available: CGFloat,
        labelWidth: CGFloat,
        valueWidth: CGFloat,
        valueLinesBeside: (CGFloat) -> CGFloat
    ) -> Arrangement {
        let room = available - labelWidth - gap
        if valueWidth <= room + 0.5 { return .beside }
        guard room >= available * minValueShare else { return .stacked }
        return valueLinesBeside(room) <= maxLinesBeside + 0.5 ? .besideWrapped : .stacked
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        plan(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let plan = plan(width: bounds.width, subviews: subviews)
        for (subview, frame) in zip(subviews, [plan.label, plan.value]) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    private struct Plan {
        var size: CGSize
        var label: CGRect
        var value: CGRect
    }

    private func plan(width: CGFloat?, subviews: Subviews) -> Plan {
        guard subviews.count == 2 else { return Plan(size: .zero, label: .zero, value: .zero) }
        let label = subviews[0]
        let value = subviews[1]
        let labelLine = label.sizeThatFits(.unspecified)
        let valueLine = value.sizeThatFits(.unspecified)
        let available = width.flatMap { $0.isFinite ? $0 : nil } ?? (labelLine.width + Self.gap + valueLine.width)

        let arrangement = stacksAlways ? .stacked : Self.arrangement(
            available: available,
            labelWidth: labelLine.width,
            valueWidth: valueLine.width
        ) { room in
            guard valueLine.height > 0 else { return 1 }
            return value.sizeThatFits(ProposedViewSize(width: room, height: nil)).height / valueLine.height
        }

        switch arrangement {
        case .stacked:
            let across = ProposedViewSize(width: available, height: nil)
            let labelSize = label.sizeThatFits(across)
            let valueSize = value.sizeThatFits(across)
            let valueTop = labelSize.height + Self.stackedSpacing
            return Plan(
                size: CGSize(width: available, height: valueTop + valueSize.height),
                label: CGRect(origin: .zero, size: CGSize(width: available, height: labelSize.height)),
                value: CGRect(x: 0, y: valueTop, width: available, height: valueSize.height)
            )
        case .beside, .besideWrapped:
            let room = max(available - labelLine.width - Self.gap, 0)
            let valueSize = arrangement == .beside
                ? valueLine
                : value.sizeThatFits(ProposedViewSize(width: room, height: nil))
            // Both first lines on one baseline.
            let labelBaseline = label.dimensions(in: ProposedViewSize(labelLine))[VerticalAlignment.firstTextBaseline]
            let valueBaseline = value.dimensions(in: ProposedViewSize(valueSize))[VerticalAlignment.firstTextBaseline]
            let baseline = max(labelBaseline, valueBaseline)
            let labelFrame = CGRect(origin: CGPoint(x: 0, y: baseline - labelBaseline), size: labelLine)
            let valueFrame = CGRect(
                origin: CGPoint(x: available - valueSize.width, y: baseline - valueBaseline),
                size: valueSize
            )
            return Plan(
                size: CGSize(width: available, height: max(labelFrame.maxY, valueFrame.maxY)),
                label: labelFrame,
                value: valueFrame
            )
        }
    }
}

/// Fact rows that belong together, with the gap of one group between them.
public struct HLFactGroup<Content: View>: View {
    /// Gap between two rows of one group.
    public static var spacing: CGFloat {
        HLSpace.xs
    }

    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#Preview("HLFactRow") {
    HLPage {
        HLCard {
            HLFactGroup {
                HLFactRow(label: Text(verbatim: "Letzte Einnahme"), value: Text(verbatim: "heute, 08:05"))
                HLFactRow(label: Text(verbatim: "Nächste Einnahme"), value: Text(verbatim: "morgen, 08:00"))
                HLFactRow(label: Text(verbatim: "Vorrat"), value: Text(verbatim: "24 Stück"))
                HLFactRow(
                    label: Text(verbatim: "Praxis oder Arzt"),
                    value: Text(verbatim: "Gemeinschaftspraxis Dr. med. Brandt-Lindemann und Kollegen")
                )
            }
        }
    }
}
