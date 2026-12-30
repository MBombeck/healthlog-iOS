import SwiftUI

/// One access the person can end: a sign-in, a passkey, a token, a connected
/// assistant, a share link.
///
/// The row stands in an `HLCard(layout: .rows)` on an ``HLPage`` and ends in
/// the red sign that ends it. The same action hangs on a pull to the left and
/// on the long-press menu, where a rename stands beside it (pulled to the
/// right). Every way asks the question of its ``HLDeleteAction`` first, and
/// all of them through one ``HLDeleteRunner``: a row never asks twice at once
/// and never ends its access twice. The row stays until the store has taken
/// it away; while that runs, the sign gives way to a spinner.
///
/// Name, facts and state stand one under the other and wrap instead of being
/// cut: who has access is what the person came to read, so nothing but the
/// sign takes width from it.
struct HLAccessRow: View {
    private let title: Text
    private let detail: Text?
    private let status: HLRowStatus?
    private let isRevoking: Bool
    private let identifier: String
    private let edit: HLRowEdit?
    private let revoke: HLDeleteAction?
    @State private var runner = HLDeleteRunner()

    /// - Parameter revoke: `nil` for an access that has already ended; the
    ///   row then only says so in its status.
    /// - Parameter identifier: names the red sign for the UI tests.
    init(
        title: Text,
        detail: Text? = nil,
        status: HLRowStatus? = nil,
        isRevoking: Bool = false,
        identifier: String,
        edit: HLRowEdit? = nil,
        revoke: HLDeleteAction?
    ) {
        self.title = title
        self.detail = detail
        self.status = status
        self.isRevoking = isRevoking
        self.identifier = identifier
        self.edit = edit
        self.revoke = revoke
    }

    static var configuration: HLRowConfiguration {
        HLRowConfiguration(stacking: .always, limitsLines: false, keepsValueLine: false)
    }

    /// Whether the access is ending: the store says so, or the answer to the
    /// question is still being carried out. Not every store has a word for it.
    nonisolated static func isEnding(isRevoking: Bool, isRunning: Bool) -> Bool {
        isRevoking || isRunning
    }

    private var isEnding: Bool {
        Self.isEnding(isRevoking: isRevoking, isRunning: runner.isRunning)
    }

    var body: some View {
        HStack(spacing: HLSpace.xs) {
            HLRowLayout(title: title, subtitle: detail, indicator: .hidden, configuration: Self.configuration) {
                EmptyView()
            } trailing: {
                if let status {
                    status.badge
                }
            }
            Group {
                if isEnding {
                    HLInlineProgress()
                        .frame(width: HLHitTarget.minimum, height: HLHitTarget.minimum)
                } else if let revoke {
                    HLDeleteButton(form: .icon, action: revoke, runner: runner)
                        // The sign has no words: spoken, it says what it does
                        // and to which access.
                        .accessibilityValue(title)
                        .accessibilityIdentifier(identifier)
                }
            }
            // The sign ends on the card's inner edge like every row value;
            // the room of its hit area reaches past it.
            .padding(.trailing, -HLSpace.md)
        }
        .hlSwipeActions(
            isEnabled: !isEnding,
            leading: edit.map { edit in
                HLSwipeAction(Text(edit.title), systemImage: HLRowEdit.symbol, keepsRow: true, perform: edit.perform)
            },
            trailing: revoke.map { revoke in
                HLSwipeAction(revoke.wordText, systemImage: revoke.symbol, keepsRow: true) { runner.trigger(revoke) }
            }
        )
        .modifier(HLDeleteConfirmation(runner: runner))
    }
}

/// The accesses of one kind inside a card: rows, two placeholder rows while
/// the first read runs, one quiet line when there is none. The card and its
/// heading stand in every state.
struct HLAccessList<Item: Identifiable, Row: View>: View {
    enum Phase: Equatable {
        case loading, empty, rows
    }

    let items: [Item]
    let isLoading: Bool
    let empty: LocalizedStringKey
    let emptyIdentifier: String
    @ViewBuilder let row: (Item) -> Row

    /// Known rows stay visible through a reload.
    nonisolated static func phase(isEmpty: Bool, isLoading: Bool) -> Phase {
        if !isEmpty { return .rows }
        return isLoading ? .loading : .empty
    }

    var body: some View {
        switch Self.phase(isEmpty: items.isEmpty, isLoading: isLoading) {
        case .rows:
            ForEach(items) { row($0) }
        case .loading:
            HLBlockLoading(rows: 2)
        case .empty:
            HLEmptyNote(empty)
                .frame(maxWidth: .infinity, minHeight: HLLayout.rowMinHeight, alignment: .leading)
                .accessibilityIdentifier(emptyIdentifier)
        }
    }
}

#Preview("HLAccessRow") {
    HLPage {
        HLCard("settings.passkeys.registered", layout: .rows) {
            HLAccessRow(
                title: Text(verbatim: "iPhone"),
                detail: Text(verbatim: "12.11.2026"),
                identifier: "preview",
                revoke: .confirmed(title: "settings.passkeys.delete.title") {}
            )
        }
    }
}
