import SwiftUI

// MARK: - Heading

/// **The heading of a card on the start page** (Alex, 28 Nov 2026): the
/// card's name and nothing else. No symbol before, above or beside it; 17 pt
/// semibold in the content ink (``HLTextRole/homeCardTitle``), so it is never
/// smaller than the text under it. One line up to xxxLarge, wrapping in the
/// accessibility sizes (``HLHeadingLine``).
struct HLHomeCardHeading: View {
    let title: Text
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(_ title: Text) {
        self.title = title
    }

    init(verbatim title: String) {
        self.title = Text(verbatim: title)
    }

    var body: some View {
        title
            .hlText(.homeCardTitle)
            .lineLimit(HLHeadingLine.lineLimit(at: dynamicTypeSize))
            .minimumScaleFactor(HLHeadingLine.scale(at: dynamicTypeSize))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Heading and content

/// **A start page card's heading over its content**, the one place the room
/// between them is set: ``HLLayout/homeCardHeadingGap`` in every card of the
/// start page. The content's first line starts right there; a card that
/// stands a ring beside its text aligns both to the top, so the text never
/// floats down to the ring's middle.
///
/// Goes inside an ``HLCard`` (which brings the surface and the inset).
struct HLHomeCardStack<Content: View>: View {
    let title: Text
    @ViewBuilder let content: () -> Content

    init(_ title: Text, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    init(verbatim title: String, @ViewBuilder content: @escaping () -> Content) {
        self.init(Text(verbatim: title), content: content)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HLLayout.homeCardHeadingGap) {
            HLHomeCardHeading(title)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - A row

/// **A row of a start page card** ("To do today", the ask card): the title
/// in the row title role (15, content ink) over one meta line (13, meta
/// ink), both on the card's reading edge. No symbol in front (Alex, 28 Nov
/// 2026). The rows of a card stand ``HLLayout/homeRowSpacing`` apart.
struct HLHomeRowLabels: View {
    let title: String
    let meta: String?
    /// Lines the title and the meta line may take; `nil` takes what they need.
    var titleLineLimit: Int?
    var metaLineLimit: Int?

    /// The face of the meta line.
    static let metaRole: HLTextRole = .note
    /// The face of the title.
    static let titleRole: HLTextRole = .rowTitle

    var body: some View {
        VStack(alignment: .leading, spacing: HLRowMetrics.labelSpacing) {
            Text(verbatim: title)
                .hlText(Self.titleRole)
                .lineLimit(titleLineLimit)
                .fixedSize(horizontal: false, vertical: true)
            if let meta, !meta.isEmpty {
                Text(verbatim: meta)
                    .hlText(Self.metaRole)
                    .lineLimit(metaLineLimit)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
