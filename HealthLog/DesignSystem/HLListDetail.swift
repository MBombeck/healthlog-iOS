import SwiftUI

/// What a list that shows its detail beside it needs to decide, from the
/// width it measured and the text size. Pure, so the rule is tested at every
/// width without a view.
public enum HLListDetailLayout {
    /// Where the detail stands.
    public enum Placement: Equatable, Sendable {
        /// Not on this page: the list stands alone, a tap pushes the detail.
        case pushed
        case beside
        /// Under a table that is too narrow for two columns and stands in a
        /// high window (``belowMinimumHeight``).
        case below
    }

    /// How the list and its detail stand.
    public struct Resolution: Equatable, Sendable {
        public let placement: Placement
        /// The width the list gets, the whole width when it stands alone.
        public let listWidth: CGFloat

        init(placement: Placement, listWidth: CGFloat) {
            self.placement = placement
            self.listWidth = listWidth
        }

        init(isSideBySide: Bool, listWidth: CGFloat) {
            self.init(placement: isSideBySide ? .beside : .pushed, listWidth: listWidth)
        }

        /// The detail stands beside the list instead of being pushed.
        public var isSideBySide: Bool {
            placement == .beside
        }

        /// The detail is part of this page, beside or below the list: a tap
        /// selects instead of pushing.
        public var showsDetail: Bool {
            placement != .pushed
        }
    }

    /// Share of the width the list takes beside its detail.
    public static let listShare: CGFloat = 0.55
    /// The list never gets less than this beside its detail: three columns
    /// of a table still fit.
    public static let listMinimum: CGFloat = 400
    /// The list never gets more than this: a wider table is no easier to read.
    public static let listMaximum: CGFloat = 600
    /// Where the detail moves beside a table: three modules (3 x 300). Below
    /// it table and detail would both stand too narrow for their cells and
    /// their chart, so the detail is pushed.
    public static let tableBesideMinimum: CGFloat = 900
    /// The least height of a page that shows the detail under its table: two
    /// modules, one for each.
    public static let belowMinimumHeight: CGFloat = HLLayout.moduleRun(2)
    /// Share of the height the table takes over its detail.
    public static let belowListShare: CGFloat = 0.45

    /// The table's height over its detail: its share of the page, less where
    /// its rows need less.
    static func belowListHeight(page: CGFloat, content: CGFloat?) -> CGFloat {
        let share = (page * belowListShare).rounded()
        guard let content, content > 0 else { return share }
        return min(share, content.rounded(.up))
    }

    /// A table narrower than ``tableBesideMinimum`` keeps its detail under
    /// it: from two modules of content on, in a page of `height`.
    static func standsBelow(width: CGFloat, height: CGFloat?, typeSize: DynamicTypeSize) -> Bool {
        guard let height, height >= belowMinimumHeight, width < tableBesideMinimum else { return false }
        return HLLayout.stage(width: width - 2 * HLLayout.pageMargin, dynamicTypeSize: typeSize) >= .pair
    }

    /// Where the detail moves beside a table: from ``tableBesideMinimum`` on,
    /// while there is a detail to show, and not at the largest text sizes
    /// (accessibility 3 and up take one column). A list of rows has its own
    /// rule (``resolve(width:typeSize:detailAvailable:kind:)``).
    public static func resolve(width: CGFloat?, typeSize: DynamicTypeSize, detailAvailable: Bool = true) -> Resolution {
        guard let width, width.isFinite, width > 0 else {
            return Resolution(isSideBySide: false, listWidth: 0)
        }
        guard detailAvailable, width >= tableBesideMinimum, typeSize < .accessibility3 else {
            return Resolution(isSideBySide: false, listWidth: width)
        }
        return Resolution(isSideBySide: true, listWidth: listWidth(in: width))
    }

    /// The list's width in a window of `width` that has room for two.
    public static func listWidth(in width: CGFloat) -> CGFloat {
        min(listMaximum, max(listMinimum, (width * listShare).rounded()))
    }
}

/// The selection of a list that shows its detail beside it.
///
/// It belongs to the screen, not to a second navigation stack: it survives a
/// change of width, because it does not look at the width at all, and it
/// resolves to nothing the moment the selected item is gone.
public struct HLPaneSelection<ID: Hashable & Sendable>: Equatable, Sendable {
    public private(set) var selected: ID?
    /// What the detail showed when the list last changed. While nothing is
    /// chosen it stands in for the first row, so a row that arrives or moves
    /// above it does not swap the page the person is looking at
    /// (``hold(in:known:)``).
    public private(set) var held: ID?

    public init(selected: ID? = nil) {
        self.selected = selected
    }

    public mutating func select(_ id: ID?) {
        selected = id
    }

    /// The selection as far as it still exists in `available`; `nil` when the
    /// item was deleted or filtered away.
    public func resolved(in available: [ID]) -> ID? {
        guard let selected, available.contains(selected) else { return nil }
        return selected
    }

    /// The row to mark: the selection while the detail stands beside the list,
    /// none where a tap pushes the page instead.
    public func highlighted(isSideBySide: Bool, in available: [ID]) -> ID? {
        isSideBySide ? resolved(in: available) : nil
    }

    /// The selection, or what the detail showed last, or the first of
    /// `available` (a list whose detail is cheap to show starts on its first
    /// item). `known` are items that still exist though the list leaves them
    /// out (an episode that was ended while only running ones show): the
    /// detail moves on only when its item is gone for good. A tap changes the
    /// choice and not the list, so the choice is looked up in `known` too and
    /// not only what was held before it.
    public func resolvedOrFirst(in available: [ID], known: [ID] = []) -> ID? {
        if let selected, available.contains(selected) || known.contains(selected) { return selected }
        if let held, available.contains(held) || known.contains(held) { return held }
        return available.first
    }

    /// Keeps what the detail shows now. An empty list (a filter that is
    /// still loading) keeps what was held.
    public mutating func hold(in available: [ID], known: [ID] = []) {
        guard let shown = resolvedOrFirst(in: available, known: known) else { return }
        held = shown
    }
}

public extension View {
    /// Holds the item the detail beside this list shows, while it shows one
    /// (``HLPaneSelection/hold(in:known:)``).
    func hlHoldsPane<ID: Hashable & Sendable>(
        _ selection: Binding<HLPaneSelection<ID>>,
        in available: [ID],
        known: [ID] = [],
        while showsDetail: Bool
    ) -> some View {
        onChange(of: showsDetail ? [available, known] : [], initial: true) { _, items in
            guard !items.isEmpty else { return }
            selection.wrappedValue.hold(in: available, known: known)
        }
    }
}

/// A list with its detail beside it, from the width its ``HLListDetailKind``
/// asks for on (``HLListDetailLayout/resolve(width:typeSize:detailAvailable:kind:)``).
///
/// The container measures itself. Below the minimum, and at the largest text
/// sizes, only the list shows and the caller pushes the detail as before;
/// beside it the detail is part of the screen, never a second navigation
/// stack. A table too narrow for two columns keeps its detail under it in a
/// high window. The list keeps its place in the tree in every form, so its
/// scroll position and state survive a change of width.
public struct HLListDetail<Primary: View, Detail: View>: View {
    private let kind: HLListDetailKind
    private let detailAvailable: Bool
    private let primary: (HLListDetailLayout.Resolution) -> Primary
    private let detail: () -> Detail

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var width: CGFloat?
    @State private var height: CGFloat?
    /// The height the list's rows need, so a short table over its detail
    /// leaves no gap between the two.
    @State private var listContentHeight: CGFloat?
    /// The size measured last, taken over once nothing covers the page.
    @State private var measuredSize: CGSize?
    /// A form opened from the detail, or its chart on the whole screen,
    /// closes with the page that presents it. So the detail stays in the
    /// tree while one is open, whatever the window does.
    @Environment(\.hlSheetPresence) private var sheetPresence

    /// How many ranks the detail column's section headers step down.
    static var detailRankOffset: Int {
        1
    }

    /// `detailAvailable` is `false` while there is nothing to show beside the
    /// list (loading, empty, failed): the list then keeps the whole width.
    /// `kind` picks the rule (``HLListDetailKind``); a table by default.
    public init(
        kind: HLListDetailKind = .table,
        detailAvailable: Bool = true,
        @ViewBuilder primary: @escaping (HLListDetailLayout.Resolution) -> Primary,
        @ViewBuilder detail: @escaping () -> Detail
    ) {
        self.kind = kind
        self.detailAvailable = detailAvailable
        self.primary = primary
        self.detail = detail
    }

    /// With a width already measured, so a test can lay the container out at
    /// a known width in a single pass.
    init(
        measuredWidth: CGFloat,
        kind: HLListDetailKind = .table,
        @ViewBuilder primary: @escaping (HLListDetailLayout.Resolution) -> Primary,
        @ViewBuilder detail: @escaping () -> Detail
    ) {
        self.init(kind: kind, primary: primary, detail: detail)
        _width = State(initialValue: measuredWidth)
    }

    public var body: some View {
        let resolution = HLListDetailLayout.resolve(
            width: width,
            height: height,
            typeSize: dynamicTypeSize,
            detailAvailable: detailAvailable,
            kind: kind
        )
        let isBelow = resolution.placement == .below
        let listHeight = isBelow ? height.map { HLListDetailLayout.belowListHeight(page: $0, content: listContentHeight) } : nil
        let isCut = isBelow && (listContentHeight ?? .infinity) > (listHeight ?? 0)
        let arrangement = isBelow ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        arrangement {
            // One flexible frame in every form (the list keeps its identity);
            // beside the detail minimum and maximum are the width the rule
            // gives, so the stack cannot hand it half the room instead.
            primary(resolution)
                // Narrow beside its detail a name takes a second line before
                // it loses its end.
                .environment(\.hlRowTitleLines, resolution.isSideBySide && kind != .table ? 2 : 1)
                .frame(
                    minWidth: resolution.isSideBySide ? resolution.listWidth : 0,
                    maxWidth: resolution.isSideBySide ? resolution.listWidth : .infinity,
                    minHeight: listHeight,
                    maxHeight: listHeight ?? .infinity
                )
                .overlay(alignment: .bottom) { if isCut { HLListBottomFade() } }
                .onScrollGeometryChange(for: CGFloat.self) {
                    $0.contentSize.height + $0.contentInsets.top + $0.contentInsets.bottom
                } action: { _, newHeight in
                    listContentHeight = newHeight
                }
            if resolution.showsDetail {
                // No rule between the two: list and detail are one page on
                // one surface, each column with its page margin.
                // The detail is a part of this page: its own name is a column
                // header, its section headers step one rank down.
                detail()
                    .environment(\.hlIsDetailColumn, true)
                    .environment(\.hlSectionRankOffset, Self.detailRankOffset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
            measuredSize = newSize
            if HLPageSizeHold.takes(known: width != nil, pageSheetOpen: isPageSheetOpen) { take(newSize) }
        }
        .onChange(of: isPageSheetOpen) { _, isOpen in
            if !isOpen, let measuredSize { take(measuredSize) }
        }
    }

    private var isPageSheetOpen: Bool {
        sheetPresence?.isPageSheetOpen ?? false
    }

    private func take(_ size: CGSize) {
        width = size.width
        height = size.height
    }
}

/// The table fades into the page at its lower edge, so a row there reads as
/// scrolling on and not as cut.
private struct HLListBottomFade: View {
    var body: some View {
        LinearGradient(colors: [HLSurface.primary.opacity(0), HLSurface.primary], startPoint: .top, endPoint: .bottom)
            .frame(height: HLSpace.lg)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

public extension View {
    /// Holds a lockup (an empty or failed state) at the reading width and
    /// centres it, so on an iPad it stands in the middle of the page and not
    /// at the edge of the window.
    func hlCenteredOnReadableWidth() -> some View {
        frame(maxWidth: HLLayout.readableWidth)
            .frame(maxWidth: .infinity)
    }
}

public extension View {
    /// A row of a list beside its detail: on the recessed surface while its
    /// detail shows, and spoken as selected.
    func hlPaneRow(isSelected: Bool) -> some View {
        listRowBackground(isSelected ? HLSurface.tertiary : HLSurface.secondary)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct HLIsDetailColumnKey: EnvironmentKey {
    static let defaultValue = false
}

public extension EnvironmentValues {
    /// `true` in the detail column of an ``HLListDetail``: the page there
    /// heads itself with ``HLColumnHeader`` instead of ``HLTabHeader``.
    var hlIsDetailColumn: Bool {
        get { self[HLIsDetailColumnKey.self] }
        set { self[HLIsDetailColumnKey.self] = newValue }
    }
}

/// The head of a detail column beside a list: the name of the selection in
/// the column header role, an optional line under it, no actions.
///
/// Its top edge is the top edge of the list column's first element, because
/// both columns start at ``HLLayout/pageTop``. The actions of the selection
/// stand in the page's bar (`hlPageActions`). Pushed on its own, the same
/// page heads itself with ``HLTabHeader`` and its sections keep their rank.
public struct HLColumnHeader: View {
    private let title: Text
    private let subtitle: Text?
    private let titleIdentifier: String?

    public init(_ title: LocalizedStringKey, subtitle: LocalizedStringKey? = nil, titleIdentifier: String? = nil) {
        self.title = Text(title)
        self.subtitle = subtitle.map { Text($0) }
        self.titleIdentifier = titleIdentifier
    }

    /// For a title that is already a text.
    init(text title: Text) {
        self.title = title
        subtitle = nil
        titleIdentifier = nil
    }

    /// For a name made at run time (a marker, a document).
    public init(verbatim title: String, subtitle: String? = nil, titleIdentifier: String? = nil) {
        self.title = Text(verbatim: title)
        self.subtitle = subtitle.map { Text(verbatim: $0) }
        self.titleIdentifier = titleIdentifier
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HLTextRole.columnHeader.spec.after) {
            title
                .hlText(.columnHeader)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .modifier(HLOptionalIdentifier(identifier: titleIdentifier))
            if let subtitle {
                subtitle
                    .hlText(.pageSubtitle)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
