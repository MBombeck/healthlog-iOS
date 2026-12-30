import SwiftUI

/// How an anchored presentation shows: a popover at the control that opened
/// it in a regular window, today's sheet in a compact one.
///
/// For a short choice or an explanation (the ring picker, the (i), a target
/// range, a badge). A task with a longer form stays a form sheet.
public enum HLAnchoredStyle: Equatable, Sendable {
    case sheet
    case popover

    /// The style a presentation opens in. A window without a size class is
    /// treated as compact, as ``HLSheetSizing`` does.
    public nonisolated static func opening(sizeClass: UserInterfaceSizeClass?) -> HLAnchoredStyle {
        sizeClass == .regular ? .popover : .sheet
    }

    /// The style in force: the one it opened in while it is open, so a resize
    /// or a fold never swaps one presentation for the other and drops what was
    /// typed. A popover in a window that turns compact becomes a sheet by
    /// itself; a sheet in a window that turns regular stays a form sheet.
    public nonisolated static func current(
        opened: HLAnchoredStyle?,
        sizeClass: UserInterfaceSizeClass?
    ) -> HLAnchoredStyle {
        opened ?? opening(sizeClass: sizeClass)
    }
}

/// The measures of an anchored popover. A scrolling page has no height of its
/// own to offer, so the popover gets one; the system never makes it taller
/// than the room beside its anchor.
public enum HLAnchoredPopover {
    /// The narrowest a popover's rows still read well.
    public static let minimumWidth: CGFloat = 320
    public static let idealWidth: CGFloat = 400
    /// The height for a page that did not measure itself, and the tallest a
    /// measured one gets: a longer explanation scrolls instead of filling
    /// the window from top to bottom.
    public static let idealHeight: CGFloat = 560

    /// The height the popover asks for at the content's own size: a measured
    /// content keeps its height up to ``idealHeight``, everything else takes
    /// that.
    public nonisolated static func idealHeight(for size: HLSheetSize) -> CGFloat {
        switch size {
        case let .fitted(height): min(height, idealHeight)
        case let .formMeasured(height): min(height ?? idealHeight, idealHeight)
        case let .anchored(compact): idealHeight(for: compact)
        case .standard, .compact, .form, .cover, .wide: idealHeight
        }
    }

    /// Whether the sheet's bar carries the cross. A popover that only shows
    /// something closes by a tap beside it; one that holds input keeps its
    /// way out, and so does one whose caller wants to hear of the close.
    public nonisolated static func showsClose(
        kind: HLSheetActionKind,
        isPopover: Bool,
        reportsClose: Bool
    ) -> Bool {
        !isPopover || kind != .closeOnly || reportsClose
    }
}

public extension EnvironmentValues {
    /// Whether this content was opened as an anchored popover. Its sheet
    /// presentation then resolves ``HLSheetSize/anchored(compact:)``. Reset
    /// inside the presentation, so a sheet opened from it is a sheet.
    @Entry var hlOpenedAsPopover: Bool = false
}

public extension View {
    /// Presents `content` at this control: a popover in a regular window, the
    /// sheet it always was in a compact one. Put it on the control that opens
    /// it, not on the page: the popover points at the view it hangs on.
    ///
    /// The content brings its own ``HLSheetScaffold``. `onDismiss` runs once
    /// per close, whichever way it closed.
    func hlAnchored(
        isPresented: Binding<Bool>,
        attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds),
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> some View
    ) -> some View {
        modifier(HLAnchoredPresentation(
            item: Binding(
                get: { isPresented.wrappedValue ? HLAnchoredFlag() : nil },
                set: { isPresented.wrappedValue = $0 != nil }
            ),
            attachmentAnchor: attachmentAnchor,
            onDismiss: onDismiss,
            presented: { _ in content() }
        ))
    }

    /// The same for a chosen item, on a control of its own.
    func hlAnchored<Item: Identifiable>(
        item: Binding<Item?>,
        attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds),
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (Item) -> some View
    ) -> some View {
        modifier(HLAnchoredPresentation(
            item: item,
            attachmentAnchor: attachmentAnchor,
            onDismiss: onDismiss,
            presented: content
        ))
    }

    /// The same for one element of a list or grid that shares its selection
    /// with the others: only the chosen element presents.
    func hlAnchored<Item: Identifiable>(
        item: Binding<Item?>,
        for element: Item,
        attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds),
        @ViewBuilder content: @escaping (Item) -> some View
    ) -> some View {
        hlAnchored(
            item: HLAnchoredSelection.binding(item, for: element.id),
            attachmentAnchor: attachmentAnchor,
            content: content
        )
    }
}

/// The share one element has in a list's selection.
enum HLAnchoredSelection {
    /// The selection as the element `id` sees it: its own item or nothing.
    /// Closing clears the selection only while it is still this element's.
    @MainActor
    static func binding<Item: Identifiable>(_ selection: Binding<Item?>, for id: Item.ID) -> Binding<Item?> {
        Binding(
            get: { selection.wrappedValue.flatMap { $0.id == id ? $0 : nil } },
            set: { next in
                if let next {
                    selection.wrappedValue = next
                } else if selection.wrappedValue?.id == id {
                    selection.wrappedValue = nil
                }
            }
        )
    }
}

/// The one item of a presentation that is only on or off.
private struct HLAnchoredFlag: Identifiable {
    let id = 0
}

private struct HLAnchoredPresentation<Item: Identifiable, Presented: View>: ViewModifier {
    @Binding var item: Item?
    let attachmentAnchor: PopoverAttachmentAnchor
    let onDismiss: (() -> Void)?
    let presented: (Item) -> Presented

    @Environment(\.hlPresentingSizeClass) private var presentingSizeClass
    @Environment(\.horizontalSizeClass) private var ownSizeClass
    /// The style the open presentation started in; `nil` while closed.
    @State private var opened: HLAnchoredStyle?

    private var style: HLAnchoredStyle {
        .current(opened: opened, sizeClass: presentingSizeClass ?? ownSizeClass)
    }

    private func binding(_ wanted: HLAnchoredStyle) -> Binding<Item?> {
        let shows = style == wanted
        return Binding(
            get: { shows ? item : nil },
            set: { if shows { item = $0 } }
        )
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: binding(.sheet), onDismiss: onDismiss, content: presented)
            .popover(item: binding(.popover), attachmentAnchor: attachmentAnchor) { item in
                presented(item)
                    .environment(\.hlOpenedAsPopover, true)
                    .presentationCompactAdaptation(.sheet)
            }
            .onChange(of: item != nil, initial: true) { _, isOpen in
                if isOpen {
                    opened = style
                } else {
                    // A popover has no dismiss callback; the sheet has its own.
                    if opened == .popover { onDismiss?() }
                    opened = nil
                }
            }
    }
}
