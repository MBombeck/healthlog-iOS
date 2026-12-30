import SwiftUI

/// The column a block of an ``HLPageFlow`` stands in once the page has two.
public enum HLPageColumnSide: Equatable, Sendable {
    case leading
    case trailing
}

/// The blocks of a page whose order belongs to the person: one column in
/// exactly that order on a phone, two equal columns from two modules
/// (``HLLayout/pairMinimum``) on, each keeping the order among its own
/// blocks. A block names its column with ``SwiftUI/View/hlPageColumn(_:)``.
///
/// ``HLPage`` with `columns: .pair` stacks its first column over its second;
/// this one keeps the mixed order when it stacks. The blocks stay the same
/// views in both forms, so an open disclosure or a running load survives a
/// change of width.
public struct HLPageFlow<Content: View>: View {
    private let content: Content
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        HLPageFlowLayout(dynamicTypeSize: dynamicTypeSize) { content }
            .accessibilityElement(children: .contain)
    }
}

public extension View {
    /// Puts a block of an ``HLPageFlow`` into a column. The block may draw
    /// several elements (a header and its card) or none; an empty one takes
    /// no gap.
    func hlPageColumn(_ side: HLPageColumnSide) -> some View {
        modifier(HLPageColumnModifier(side: side))
    }
}

private struct HLPageColumnModifier: ViewModifier {
    let side: HLPageColumnSide
    @Environment(\.hlPageContentWidth) private var pageWidth
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        VStack(alignment: .leading, spacing: HLLayout.cardGap) { content }
            .hlContainerGap(HLLayout.cardGap)
            .accessibilityElement(children: .contain)
            // Side by side VoiceOver reads the leading column to its end
            // first; stacked the order on screen is the reading order.
            .accessibilitySortPriority(isPair && side == .leading ? 1 : 0)
            .layoutValue(key: HLPageColumnKey.self, value: side)
    }

    private var isPair: Bool {
        guard let pageWidth else { return false }
        return HLPageColumns.pair.arrangement(width: pageWidth, dynamicTypeSize: dynamicTypeSize) == .sideBySide
    }
}

private nonisolated struct HLPageColumnKey: LayoutValueKey {
    static let defaultValue = HLPageColumnSide.leading
}

/// Places the blocks from the width it is offered, in the same pass.
struct HLPageFlowLayout: Layout {
    var dynamicTypeSize: DynamicTypeSize = .large

    /// One block as the rule sees it.
    struct Block: Equatable, Sendable {
        let side: HLPageColumnSide
        let height: CGFloat
    }

    /// The least the shorter column holds of the longer one's height.
    nonisolated static let minimumColumnShare: CGFloat = 0.25

    /// Two columns only where the page has room for two and both columns
    /// carry something: with one of them empty the other would stand beside
    /// a hole, so the blocks take the whole width. A column with little more
    /// than a heading beside a full one is the same hole
    /// (``minimumColumnShare``).
    nonisolated static func isPair(blocks: [Block], width: CGFloat, dynamicTypeSize: DynamicTypeSize = .large) -> Bool {
        guard HLPageColumns.pair.arrangement(width: width, dynamicTypeSize: dynamicTypeSize) == .sideBySide else { return false }
        let filled = blocks.filter { $0.height > 0 }
        func height(_ side: HLPageColumnSide) -> CGFloat {
            filled.filter { $0.side == side }.reduce(0) { $0 + $1.height }
        }
        let (leading, trailing) = (height(.leading), height(.trailing))
        return min(leading, trailing) > 0 && min(leading, trailing) >= max(leading, trailing) * minimumColumnShare
    }

    /// The top of every block and the height of the whole, with the card gap
    /// between two blocks of a column. An empty block takes no gap.
    nonisolated static func positions(blocks: [Block], isPair: Bool) -> (tops: [CGFloat], height: CGFloat) {
        var next: [HLPageColumnSide: CGFloat] = [:]
        var bottom: CGFloat = 0
        let tops = blocks.map { block -> CGFloat in
            let column = isPair ? block.side : .leading
            let top = next[column] ?? 0
            guard block.height > 0 else { return top }
            bottom = max(bottom, top + block.height)
            next[column] = top + block.height + HLLayout.cardGap
            return top
        }
        return (tops, bottom)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout Void) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return CGSize(width: width, height: resolve(width: width, subviews: subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout Void) {
        let resolved = resolve(width: bounds.width, subviews: subviews)
        for (index, subview) in subviews.enumerated() {
            let isTrailing = resolved.isPair && subview[HLPageColumnKey.self] == .trailing
            subview.place(
                at: CGPoint(
                    x: bounds.minX + (isTrailing ? resolved.columnWidth + HLLayout.cardGap : 0),
                    y: bounds.minY + resolved.tops[index]
                ),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: resolved.columnWidth, height: nil)
            )
        }
    }

    private struct Resolved {
        let isPair: Bool
        let columnWidth: CGFloat
        let tops: [CGFloat]
        let height: CGFloat
    }

    private func resolve(width: CGFloat, subviews: Subviews) -> Resolved {
        func blocks(at columnWidth: CGFloat) -> [Block] {
            subviews.map { subview in
                let size = subview.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil))
                return Block(side: subview[HLPageColumnKey.self], height: size.height)
            }
        }
        if HLPageColumns.pair.arrangement(width: width, dynamicTypeSize: dynamicTypeSize) == .sideBySide {
            let columnWidth = HLPageColumns.columnWidth(width: width)
            let halves = blocks(at: columnWidth)
            if Self.isPair(blocks: halves, width: width, dynamicTypeSize: dynamicTypeSize) {
                let placed = Self.positions(blocks: halves, isPair: true)
                return Resolved(isPair: true, columnWidth: columnWidth, tops: placed.tops, height: placed.height)
            }
        }
        let placed = Self.positions(blocks: blocks(at: width), isPair: false)
        return Resolved(isPair: false, columnWidth: width, tops: placed.tops, height: placed.height)
    }
}
