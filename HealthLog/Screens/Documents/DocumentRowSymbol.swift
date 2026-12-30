import SwiftUI

/// The leading edge of a document row, wherever documents are listed: the
/// preview picture the server holds, or the symbol of the document's kind
/// until it is there and where there is none.
struct DocumentRowSymbol: View {
    @Environment(\.appContainer) private var container

    let document: InboundDocument
    @State private var picture: UIImage?

    var body: some View {
        // A stack, not a `Group`: a task on a group starts again whenever its
        // content changes between picture and symbol.
        ZStack {
            if let shown = picture ?? container?.documentsStore.thumbnails.image(id: document.id) {
                HLRowPicture(Image(uiImage: shown))
            } else {
                HLRowGlyph(symbol: DocumentKindMeta.icon(document.kind))
            }
        }
        .task(id: document.hasThumbnail ? document.id : nil) {
            guard let loaded = await container?.documentsStore.thumbnail(for: document) else { return }
            picture = loaded
        }
    }
}
