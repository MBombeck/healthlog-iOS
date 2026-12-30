import SwiftUI

/// What a list beside its detail holds, and so how wide it gets.
public enum HLListDetailKind: Equatable, Sendable {
    /// Rows of a history (visits, readings, documents): the detail moves
    /// beside the list from the ``HLLayoutStage/pair`` stage of the page's
    /// content on, the list takes 300 to 400 pt and the detail is never
    /// narrower than the list.
    case rows
    /// A table of several columns (labs): the detail moves beside it from
    /// ``HLListDetailLayout/tableBesideMinimum`` (900) on, the table takes
    /// 55 % between 400 and 600 pt. Narrower, in a high window, the detail
    /// stands under it.
    case table
    /// A list of places (settings): the rows keep the width of the app's own
    /// sidebar (``HLLayout/sidebarWidth``) at every size, so the page beside
    /// them takes everything a wider window adds. It moves beside the list
    /// where ``rows`` does.
    case navigation
}

public extension HLListDetailLayout {
    /// Share of the width a list of rows takes beside its detail.
    static let rowsListShare: CGFloat = 0.38
    /// The narrowest a list of rows gets beside its detail: one module.
    static let rowsListMinimum: CGFloat = HLLayout.module
    /// The widest a list of rows gets: a wider row is no easier to read and
    /// leaves the detail the room.
    static let rowsListMaximum: CGFloat = 400

    /// Where the detail of a list of `kind` moves beside it, from the width
    /// the container measured and the text size. `.table` is the rule of
    /// ``resolve(width:typeSize:detailAvailable:)``. `.rows` stands side by
    /// side once the content (the width less a page margin on each side)
    /// reaches the pair stage, which caps it at the accessibility sizes and
    /// takes one column from AX3 on. With a `height` a narrow table keeps its
    /// detail under it (``standsBelow(width:height:typeSize:)``). `.navigation` follows the same rule.
    static func resolve(
        width: CGFloat?,
        height: CGFloat? = nil,
        typeSize: DynamicTypeSize,
        detailAvailable: Bool = true,
        kind: HLListDetailKind
    ) -> Resolution {
        switch kind {
        case .table:
            if detailAvailable, let width, width.isFinite, standsBelow(width: width, height: height, typeSize: typeSize) {
                return Resolution(placement: .below, listWidth: width)
            }
            return resolve(width: width, typeSize: typeSize, detailAvailable: detailAvailable)
        case .rows, .navigation:
            guard let width, width.isFinite, width > 0 else {
                return Resolution(isSideBySide: false, listWidth: 0)
            }
            let content = width - 2 * HLLayout.pageMargin
            guard detailAvailable, HLLayout.stage(width: content, dynamicTypeSize: typeSize) >= .pair else {
                return Resolution(isSideBySide: false, listWidth: width)
            }
            return Resolution(isSideBySide: true, listWidth: listWidth(in: width, kind: kind))
        }
    }

    /// The list's width in a window of `width` that has room for two.
    static func listWidth(in width: CGFloat, kind: HLListDetailKind) -> CGFloat {
        switch kind {
        case .table:
            return listWidth(in: width)
        case .rows:
            let share = min(rowsListMaximum, max(rowsListMinimum, (width * rowsListShare).rounded()))
            // The detail is never narrower than the list.
            return min(share, (width / 2).rounded(.down))
        case .navigation:
            return min(HLLayout.sidebarWidth.ideal, (width / 2).rounded(.down))
        }
    }
}
