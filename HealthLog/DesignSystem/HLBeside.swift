import SwiftUI

/// Something a person uses together with the page under it (the coach, the
/// questions about a document): in a regular window with room for both it
/// stands in a column beside the page, else it is the sheet it always was
/// (#359). A form or a choice stays a sheet everywhere.
public extension View {
    /// Shows `content` beside the page while there is an `item`, as a sheet
    /// where there is no room beside it. `content` brings an
    /// ``HLSheetScaffold`` that leaves through
    /// ``SwiftUI/EnvironmentValues/hlCloseBeside`` and draws its head in the
    /// column (``HLBesideHeader``).
    ///
    /// The window can turn the column into a sheet and back while it is open.
    /// That builds the content anew, so what must last (a half-typed
    /// question, a running answer) belongs into a store or into the item, and
    /// ends only when ``HLCloseBeside/stillShows`` says no.
    ///
    /// `scope` says what the content belongs to: ``HLBesideScope/shared(_:)``
    /// for one thing every page opens (the coach), ``HLBesideScope/page`` for
    /// something about this page alone.
    func hlBeside<Item: Identifiable>(
        item: Binding<Item?>,
        scope: HLBesideScope,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (Item) -> some View
    ) -> some View where Item.ID: Sendable {
        modifier(HLBesideItemModifier(item: item, scope: scope, onDismiss: onDismiss, beside: content))
    }
}

/// What the content beside a page belongs to.
public enum HLBesideScope: Equatable, Sendable {
    /// One thing under this name that several pages open: another page, or
    /// another item of the same page, hands it a new subject and what stands
    /// there stays. It also stays while the person looks at another place.
    case shared(String)
    /// About this page alone: another item replaces it, and it goes with the
    /// page and comes back with it.
    case page
}

public extension EnvironmentValues {
    /// Closes what stands beside the page, for the content that stands there:
    /// it is a column of the window, so `dismiss` would leave the page
    /// instead. `nil` in a sheet.
    @Entry var hlCloseBeside: HLCloseBeside?
}

/// The way out of what stands beside the page, in its column or in the sheet
/// it became for want of room.
public struct HLCloseBeside: Sendable {
    /// In the column of the window; else in that sheet.
    let standsInColumn: Bool
    /// Whether the content still stands there in one of the two forms: a view
    /// that disappears while this holds only moved.
    let stillShows: @MainActor @Sendable () -> Bool
    let close: @MainActor @Sendable () -> Void

    @MainActor
    public func callAsFunction() {
        close()
    }
}

/// The "more" menu in the head of the column beside the page.
public struct HLBesideMenu {
    let label: LocalizedStringKey
    let entries: AnyView

    public init(label: LocalizedStringKey, @ViewBuilder entries: () -> some View) {
        self.label = label
        self.entries = AnyView(entries())
    }
}

/// The head of the column beside the page: the cross, the name, "more", in
/// the places a sheet's bar gives them.
struct HLBesideHeader: View {
    let title: Text
    let closeIdentifier: String
    var isBusy = false
    var menu: HLBesideMenu?
    let close: () -> Void

    var body: some View {
        HStack(spacing: HLSpace.sm) {
            HLIconButton(systemImage: "xmark", label: HLControlWord.close.key, action: close)
                .accessibilityIdentifier(closeIdentifier)
                .disabled(isBusy)
            title
                .hlText(.areaHeader)
                .lineLimit(1)
                .minimumScaleFactor(HLHeadingLine.minimumScale)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
            if let menu {
                HLIconButton(systemImage: "ellipsis", label: menu.label, menu: { menu.entries })
            } else {
                Color.clear.frame(width: HLHitTarget.minimum, height: HLHitTarget.minimum)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, HLSpace.xs)
    }
}

extension EnvironmentValues {
    /// The regular shell's one place beside its pages; `nil` in the compact
    /// shell, where everything is a sheet.
    @Entry var hlBesideHost: HLBesideHost?
}

/// Whether the shell's host shows something or the page its own sheet. Pure, so the rule is
/// tested without a view.
enum HLBesideRule {
    /// Beside only in the regular shell, which alone has a host, and never
    /// from inside a sheet: the column would open under it. The window's
    /// class does not count: the shell stays regular while something stands
    /// beside a page (``HLSheetPresence``), and handing over to the page's
    /// own sheet then would lose what the host still shows.
    nonisolated static func standsBeside(hasHost: Bool, inSheet: Bool) -> Bool {
        hasHost && !inSheet
    }

    /// The least width of the page beside the column: two modules of content
    /// between the page margins. From there on a list keeps its detail beside
    /// it (``HLListDetailLayout``), so the document stays while its questions
    /// stand there.
    nonisolated static let pageMinimum: CGFloat = HLLayout.moduleRun(2) + 2 * HLLayout.pageMargin

    /// Room for the page and the column. In less the host shows the same
    /// content as a sheet.
    nonisolated static func hasRoom(width: CGFloat) -> Bool {
        width >= pageMinimum + HLBesideColumn.width
    }
}

/// What stands beside the pages of the regular shell: one thing at a time.
@MainActor
@Observable
final class HLBesideHost {
    struct Entry {
        let id: String
        /// The page that shows it.
        let owner: UUID
        /// The identity of the view: the same for one shared thing whoever
        /// opens it (``HLBesideScope/shared(_:)``).
        let viewID: String
        let content: AnyView
        let onClose: @MainActor () -> Void
    }

    private(set) var isOpen = false
    /// Whether the page keeps its room beside the column (``HLBesideRule/hasRoom(width:)``).
    var hasRoom = false
    /// Kept while the column slides away, so it does not go blank; then let
    /// go, which ends whatever its content still does.
    private(set) var entry: Entry?

    /// How long the column takes to slide away.
    static let slideDuration: Duration = .milliseconds(400)

    /// Whether the column stands now, not the sheet.
    var showsColumn: Bool {
        isOpen && hasRoom
    }

    /// Whether the view `viewID` stands beside the page, in either form.
    func shows(viewID: String) -> Bool {
        isOpen && entry?.viewID == viewID
    }

    /// Shows `content`. What another page had there before is closed and that
    /// page hears of it; a page that shows its next item knows already.
    func show(
        id: String,
        owner: UUID,
        viewID: String? = nil,
        content: AnyView,
        onClose: @escaping @MainActor () -> Void
    ) {
        let previous = isOpen ? entry : nil
        entry = Entry(id: id, owner: owner, viewID: viewID ?? id, content: content, onClose: onClose)
        isOpen = true
        if let previous, previous.owner != owner { previous.onClose() }
    }

    /// Closes the column if `id` still stands in it. `notifies` is `false`
    /// when only the page went out of sight: it keeps its item and shows the
    /// same again when it comes back.
    func close(id: String, notifies: Bool) {
        guard entry?.id == id else { return }
        close(notifies: notifies)
    }

    /// The page `owner` left the screen, and what is about it goes with it.
    func close(owner: UUID) {
        guard entry?.owner == owner else { return }
        close(notifies: false)
    }

    func close(notifies: Bool = true) {
        guard isOpen, let closing = entry else { return }
        isOpen = false
        if notifies { closing.onClose() }
        Task {
            try? await Task.sleep(for: Self.slideDuration)
            guard !isOpen, entry?.id == closing.id else { return }
            entry = nil
        }
    }
}

/// The column itself, around the detail of the regular shell.
///
/// Not the system's inspector: turned upright it closed on its own, and
/// turned back it left an empty strip beside the page. Here the page and the
/// column share the width in one row, and a window that loses the room moves
/// the same content into a sheet and back.
struct HLBesideColumn: ViewModifier {
    @State private var host = HLBesideHost()
    /// The room measured last, taken over once no sheet of the page or of
    /// the column is open (``HLPageSizeHold``): a consent opened from the
    /// column would close with it.
    @State private var measuredRoom: Bool?
    @Environment(\.hlSheetPresence) private var sheetPresence
    /// Holds the shell while something stands here, also in the moment
    /// between the column and its sheet: a window that gets narrow at once
    /// would else tear the page and the question down with it.
    @State private var presenceID = UUID()

    /// The column's width: a phone's text width, a little more than a module.
    nonisolated static let width: CGFloat = 360

    private var isPageSheetOpen: Bool {
        sheetPresence?.isPageSheetOpen ?? false
    }

    func body(content: Content) -> some View {
        let showsColumn = host.showsColumn
        let entry = host.entry
        HStack(spacing: 0) {
            content
                .environment(\.hlBesideHost, host)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if showsColumn, let entry {
                HLBesideEdge()
                standing(entry, inColumn: true)
                    .frame(width: Self.width)
            }
        }
        // The page takes its new width in one step: a width that runs through
        // an animation left the pages of the Insights pager at an old one.
        .transaction(value: showsColumn) { $0.animation = nil }
        .background(HLSurface.primary.ignoresSafeArea())
        .onGeometryChange(for: Bool.self) { HLBesideRule.hasRoom(width: $0.size.width) } action: { hasRoom in
            let isKnown = measuredRoom != nil
            measuredRoom = hasRoom
            if HLPageSizeHold.takes(known: isKnown, pageSheetOpen: isPageSheetOpen) { host.hasRoom = hasRoom }
        }
        .onChange(of: isPageSheetOpen) { _, isOpen in
            if !isOpen, let measuredRoom { host.hasRoom = measuredRoom }
        }
        .onChange(of: host.isOpen, initial: true) { _, isOpen in
            if isOpen { sheetPresence?.opened(presenceID, isBeside: true) } else { sheetPresence?.closed(presenceID) }
        }
        .onDisappear { sheetPresence?.closed(presenceID) }
        .sheet(isPresented: Binding(
            get: { host.isOpen && !host.hasRoom },
            set: { if !$0, !host.hasRoom { host.close() } }
        )) {
            if let entry { standing(entry, inColumn: false) }
        }
    }

    /// The content in one of its two forms.
    private func standing(_ entry: HLBesideHost.Entry, inColumn: Bool) -> some View {
        let viewID = entry.viewID
        return entry.content
            .environment(\.hlCloseBeside, HLCloseBeside(
                standsInColumn: inColumn,
                stillShows: { [weak host] in host?.shows(viewID: viewID) ?? false },
                close: { [weak host] in host?.close() }
            ))
            .id(viewID)
    }
}

/// The edge between the page and the column: one hairline over the whole
/// height, as beside the system's inspector. What scrolls sideways on the
/// page ends at a line and not in the column.
private struct HLBesideEdge: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        HLColor.separator
            .frame(width: 1 / max(displayScale, 1))
            .ignoresSafeArea(edges: .vertical)
            .accessibilityHidden(true)
    }
}

private struct HLBesideItemModifier<Item: Identifiable, Beside: View>: ViewModifier where Item.ID: Sendable {
    @Binding var item: Item?
    let scope: HLBesideScope
    let onDismiss: (() -> Void)?
    let beside: (Item) -> Beside

    @Environment(\.hlBesideHost) private var host
    @Environment(\.hlPresentedInSheet) private var inSheet
    @Environment(\.hlShellPlaceIsFront) private var placeIsFront
    /// `false` while another page lies over this one, or it is gone.
    @State private var isOnScreen = true
    /// Tells this page's entry from another page's.
    @State private var owner = UUID()

    private var standsBeside: Bool {
        HLBesideRule.standsBeside(hasHost: host != nil, inSheet: inSheet)
    }

    /// The entry this page wants beside it now.
    private var wantedID: String? {
        guard standsBeside, let item, scope != .page || (isOnScreen && placeIsFront) else { return nil }
        return "\(owner.uuidString)|\(item.id)"
    }

    private var viewID: String? {
        guard case let .shared(name) = scope else { return nil }
        return name
    }

    func body(content: Content) -> some View {
        content
            .sheet(
                item: Binding(get: { standsBeside ? nil : item }, set: { if $0 == nil, !standsBeside { item = nil } }),
                onDismiss: onDismiss,
                content: beside
            )
            .onChange(of: wantedID, initial: true) { previous, wanted in
                if let wanted, let item {
                    host?.show(id: wanted, owner: owner, viewID: viewID, content: AnyView(beside(item))) {
                        self.item = nil
                        onDismiss?()
                    }
                } else if let previous {
                    host?.close(id: previous, notifies: item == nil)
                }
            }
            .onAppear { isOnScreen = true }
            .onDisappear {
                isOnScreen = false
                // A page that was taken off the stack hears of no change.
                if scope == .page { host?.close(owner: owner) }
            }
    }
}
