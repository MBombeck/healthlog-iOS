import Foundation
import UIKit

/// The preview pictures of the documents on screen, in memory only: the
/// server marks them `no-store`, and they show health records. They belong to
/// one record of one account. The documents store wipes them with everything
/// else at a sign-out or a change of record, and a picture still on its way
/// then is dropped (``epoch``).
@MainActor
final class DocumentThumbnails {
    /// The long edge in pixels: a page in the symbol column at its largest
    /// text size on a 3x screen.
    nonisolated static let maxPixelSize = 256
    private static let countLimit = 300

    private let cache = NSCache<NSString, UIImage>()
    /// Moves with every wipe. A load remembers it and may only keep its
    /// picture while it still holds.
    private(set) var epoch = 0

    init() {
        cache.countLimit = Self.countLimit
    }

    func image(id: String) -> UIImage? {
        cache.object(forKey: id as NSString)
    }

    /// Keeps `image` unless the pictures were wiped since `epoch`.
    /// Returns whether it was kept.
    @discardableResult
    func keep(_ image: UIImage, id: String, epoch: Int) -> Bool {
        guard epoch == self.epoch else { return false }
        cache.setObject(image, forKey: id as NSString)
        return true
    }

    func wipe() {
        epoch += 1
        cache.removeAllObjects()
    }
}

extension DocumentsStore {
    /// The preview picture of `document`, from memory or from the server;
    /// `nil` where there is none, so the row keeps its symbol. A failure is
    /// not remembered: the row asks again the next time it comes on screen.
    func thumbnail(for document: InboundDocument) async -> UIImage? {
        guard document.hasThumbnail else { return nil }
        if let held = thumbnails.image(id: document.id) { return held }
        guard let lease = captureAuthenticatedSessionLease() else { return nil }
        let epoch = thumbnails.epoch
        guard let data = try? await repository.thumbnail(id: document.id) else { return nil }
        let decoded = await Task.detached(priority: .utility) {
            ImageThumbnail.cgImage(from: data, maxPixelSize: DocumentThumbnails.maxPixelSize)
        }.value
        guard let decoded, lease.isCurrent else { return nil }
        let image = UIImage(cgImage: decoded)
        return thumbnails.keep(image, id: document.id, epoch: epoch) ? image : nil
    }
}
