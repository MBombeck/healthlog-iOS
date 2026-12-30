import SwiftUI

/// What the document page opens over itself. Beside the list the documents
/// screen presents it, so an open question or a half-made choice of
/// conditions stays when the window narrows and the column goes.
///
/// It holds the document it was opened on, so a reload of the list under it
/// cannot empty it. The conversation belongs to it too: the questions move
/// between their column and a sheet while they are open, and what was asked,
/// typed and is being answered goes on in the other form.
@MainActor
struct DocumentPageSheet: Identifiable {
    enum Page: String {
        case chat
        case conditions
        /// The review of what was read from the document (#291).
        case facts
    }

    let page: Page
    let document: InboundDocument
    let chat: DocumentChatStore?

    nonisolated let id: String

    private init(page: Page, document: InboundDocument, chat: DocumentChatStore?) {
        self.page = page
        self.document = document
        self.chat = chat
        id = page.rawValue + document.id
    }

    /// The questions about `document`.
    static func questions(about document: InboundDocument, repository: DocumentsRepository) -> DocumentPageSheet {
        DocumentPageSheet(
            page: .chat,
            document: document,
            chat: DocumentChatStore(repository: repository, documentId: document.id)
        )
    }

    /// The conditions `document` is linked to.
    static func conditions(of document: InboundDocument) -> DocumentPageSheet {
        DocumentPageSheet(page: .conditions, document: document, chat: nil)
    }

    /// Whether it leaves the page free: the questions in their column do, a
    /// sheet does not. One sheet at a time, so what else wants to open waits
    /// for the latter only.
    nonisolated static func leavesPageFree(_ page: Page?, showsColumn: Bool) -> Bool {
        page == nil || (page == .chat && showsColumn)
    }

    /// The review of what was read from `document`.
    static func facts(of document: InboundDocument) -> DocumentPageSheet {
        DocumentPageSheet(page: .facts, document: document, chat: nil)
    }
}

extension DocumentDetailScreen {
    /// The bar of the document page. Asking the document sits on the place of
    /// the coach; sharing and deleting wait in the more menu, outermost. The
    /// documents screen puts the same actions into its own bar while the page
    /// stands beside the list.
    static func actions(
        document: InboundDocument,
        shareFile: DocumentShareFile,
        canAsk: Bool,
        ask: @escaping () -> Void,
        delete: @escaping @MainActor () async -> Void
    ) -> HLTabHeaderActions {
        var items: [HLTabHeaderAction] = []
        if canAsk {
            items.append(HLTabHeaderAction(
                role: .coach,
                systemImage: "bubble.left.and.text.bubble.right",
                label: "documents.chat.open",
                identifier: "documents.chat.open",
                isSelected: false,
                kind: .button(ask)
            ))
        }
        items.append(.more(label: "documents.action.more", identifier: "documents.detail.menu") {
            ShareLink(item: shareFile, preview: SharePreview(shareFile.filename)) {
                Label("documents.detail.download", systemImage: "square.and.arrow.down")
            }
            // #187: the original in the archive it came from, in the browser.
            if let source = document.sourceLink {
                Link(destination: source.url) {
                    Label {
                        Text("documents.detail.openInSource \(source.archive.displayName)")
                    } icon: {
                        Image(systemName: "arrow.up.right")
                    }
                }
                .accessibilityIdentifier("documents.detail.openInSource")
            }
            HLDeleteMenuItem(.confirmed(title: "documents.detail.deleteConfirm.title") { await delete() })
        })
        return HLTabHeaderActions(items)
    }

    /// The AI actions on documents: the server offers them, the person agreed
    /// to them, and the server's `documentAi` capability is on. An unknown
    /// container (previews) reads as available, like the module reads.
    static func aiAssistEnabled(store: DocumentsStore, container: AppContainer?) -> Bool {
        store.assistAvailable
            && (container?.documentExternalAIConsentGranted ?? false)
            && (container?.aiCapabilityGate.isAvailable(.documentAi) ?? true)
    }
}

/// The chrome of the document page: title, bar and sheets when it is pushed;
/// nothing when it stands beside the list, whose screen carries them.
struct DocumentPageChrome: ViewModifier {
    let isEmbedded: Bool
    let title: String
    let actions: HLTabHeaderActions
    @Binding var sheet: DocumentPageSheet?
    let store: DocumentsStore
    let commitLinks: (Set<String>) -> Void

    func body(content: Content) -> some View {
        if isEmbedded {
            content
        } else {
            content
                .navigationTitle(Text(verbatim: title))
                .navigationBarTitleDisplayMode(.inline)
                .hlPageActions(actions)
                // Asks for the delete entry of the bar's menu.
                .hlDeleteConfirmation()
                .modifier(DocumentPagePresentation(sheet: $sheet) { sheet in
                    DocumentPagePresented(sheet: sheet, store: store, commitLinks: commitLinks)
                })
        }
    }
}

/// Presents what a document page opened: the questions beside the document in
/// a regular window (#359), its conditions and the review of what was read
/// from it as a sheet everywhere.
struct DocumentPagePresentation<Presented: View>: ViewModifier {
    @Binding var sheet: DocumentPageSheet?
    var onDismiss: (() -> Void)?
    @ViewBuilder let presented: (DocumentPageSheet) -> Presented

    func body(content: Content) -> some View {
        content
            .hlBeside(item: only(.chat), scope: .page, onDismiss: onDismiss, content: presented)
            .sheet(item: only(.conditions, .facts), onDismiss: onDismiss, content: presented)
    }

    /// The slot of the pages shown one way: it reads and clears only its own.
    private func only(_ pages: DocumentPageSheet.Page...) -> Binding<DocumentPageSheet?> {
        Binding(
            get: { sheet.flatMap { pages.contains($0.page) ? $0 : nil } },
            set: { next in
                guard next != nil || sheet.map({ pages.contains($0.page) }) == true else { return }
                sheet = next
            }
        )
    }
}

/// Picks the sheet of a ``DocumentPageSheet``: the questions about the
/// document, its conditions or the review, each with its own scaffold.
struct DocumentPagePresented: View {
    @Environment(\.appContainer) private var container

    let sheet: DocumentPageSheet
    let store: DocumentsStore
    let commitLinks: (Set<String>) -> Void

    var body: some View {
        switch sheet.page {
        case .chat:
            if let chat = sheet.chat {
                DocumentChatSheet(store: chat, title: sheet.document.resolvedTitle ?? String(localized: "documents.card.untitled"))
            }
        case .conditions:
            DocumentConditionLinkEditor(
                linkedEpisodeIds: Set(sheet.document.conditionLinks.map(\.episodeId)),
                available: container?.illnessStore.episodes ?? [],
                onCommit: commitLinks
            )
        case .facts:
            DocumentFactsReviewSheet(document: sheet.document, store: store)
        }
    }
}
