import SwiftUI

/// The edit entry of a row: its words and what it opens.
public struct HLRowEdit {
    /// The sign beside the words, on the swipe and in the menu.
    public static let symbol = "pencil"

    let title: LocalizedStringKey
    let perform: () -> Void

    /// `title` is the row's own word where it names the thing ("Edit
    /// vaccination"); without one the row says the control word.
    public init(_ title: LocalizedStringKey = HLControlWord.edit.key, perform: @escaping () -> Void) {
        self.title = title
        self.perform = perform
    }
}

/// The share entry of a row's menu: the system's share sheet for a link or
/// a text the row already holds, or for its file. It brings the system's words and sign.
public struct HLRowShare {
    let link: AnyView

    public init(url: URL) {
        link = AnyView(ShareLink(item: url))
    }

    public init(text: String) {
        link = AnyView(ShareLink(item: text))
    }

    /// A file that loads once a target asks for it, shown under `name` in the
    /// share sheet.
    public init(file: some Transferable, named name: String) {
        link = AnyView(ShareLink(item: file, preview: SharePreview(name)))
    }
}

/// A row's actions from one place: delete and edit on the trailing swipe,
/// and the same with share in the row's context menu, which the pointer
/// opens with a secondary click and a finger with a long press. Edit, share,
/// then delete at the foot, apart, as the system's menus order them.
/// Deleting runs through one ``HLDeleteRunner`` for both, so a confirmed
/// deletion asks the same question from either and never runs twice.
private struct HLRowActions: ViewModifier {
    let delete: HLDeleteAction
    let edit: HLRowEdit?
    let share: HLRowShare?
    @State private var runner = HLDeleteRunner()

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .trailing, allowsFullSwipe: delete.allowsFullSwipe) {
                if delete.requiresConfirmation {
                    // Without the destructive role: the system would clear
                    // the row away before the question is answered.
                    Button { runner.trigger(delete) } label: { deleteLabel }
                        .tint(HLColor.statusBad)
                } else {
                    Button(role: .destructive) { runner.trigger(delete) } label: { deleteLabel }
                        .tint(HLColor.statusBad)
                }
                if let edit {
                    Button(edit.title, systemImage: HLRowEdit.symbol, action: edit.perform)
                        .tint(HLAccent.userBrandTint)
                }
            }
            .contextMenu {
                if let edit {
                    Button(edit.title, systemImage: HLRowEdit.symbol, action: edit.perform)
                }
                share?.link
                if edit != nil || share != nil {
                    Divider()
                }
                // A menu removes no row on its own, so the role only paints
                // the entry red, for both kinds of deletion.
                Button(role: .destructive) { runner.trigger(delete) } label: { deleteLabel }
                    .disabled(runner.isRunning)
            }
            .modifier(HLDeleteConfirmation(runner: runner))
    }

    private var deleteLabel: some View {
        Label(delete.word, systemImage: delete.symbol)
    }
}

public extension View {
    /// The actions of a list row: delete, and edit where the row can be
    /// edited, on the trailing swipe and in the context menu; share only in
    /// the menu. Takes the place of ``hlSwipeDelete(_:also:)`` with an edit
    /// button, so every row offers the pointer the same menu as the finger
    /// its swipe.
    func hlRowActions(delete: HLDeleteAction, edit: HLRowEdit? = nil, share: HLRowShare? = nil) -> some View {
        modifier(HLRowActions(delete: delete, edit: edit, share: share))
    }
}
