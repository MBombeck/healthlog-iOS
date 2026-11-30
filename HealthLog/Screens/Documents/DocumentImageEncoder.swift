import Foundation
#if canImport(UIKit)
    import UIKit
#endif

/// On-device image encoding for uploads — re-encodes picked photos to inline
/// JPEG and combines scanned pages into a single inline PDF. Nothing leaves the
/// device here; the encoded bytes are what the store-only upload sends. Mirrors
/// the web client's downscale-before-send (inline-previewable output, HEIC
/// avoided).
enum DocumentImageEncoder {
    #if canImport(UIKit)
        /// Longest-edge cap before JPEG re-encode, in **pixels** (web parity:
        /// `IMAGE_MAX_EDGE = 3000` in the server's `use-document-upload.ts`).
        /// A 3000 x 2250 JPEG at 0.85 lands around 1 to 3 MB, far inside the
        /// server's default per-file cap of 25 MiB (`documentMaxFileBytes`),
        /// and at 6.75 MP well inside both the 20 MP image ceiling of its PDF
        /// reader and the 60 MP source cap of its thumbnail and OCR pass.
        static let maxEdge: CGFloat = 3000

        /// Re-encode arbitrary image bytes to a downscaled JPEG (quality 0.85).
        /// Returns `nil` when the bytes aren't a decodable image.
        ///
        /// `@concurrent`: decoding and redrawing a 12 MP photo takes long
        /// enough to stall the interface, so callers on the main actor hop to
        /// the cooperative pool for the work and only the bytes come back.
        @concurrent nonisolated static func jpeg(from data: Data) async -> Data? {
            encodeJPEG(from: data)
        }

        /// Combine scanned page images into a single PDF (one page per image), so
        /// a multi-page scan stores as one inline-previewable document.
        @concurrent nonisolated static func pdf(from images: [UIImage]) async -> Data? {
            encodePDF(from: images)
        }

        /// Synchronous body of ``jpeg(from:)``, for tests and the off-main hop.
        nonisolated static func encodeJPEG(from data: Data) -> Data? {
            guard let image = UIImage(data: data) else { return nil }
            return autoreleasepool {
                downscaled(image).jpegData(compressionQuality: 0.85)
            }
        }

        /// Synchronous body of ``pdf(from:)``. Each page is scaled inside the
        /// drawing block and released before the next one is made, so a long
        /// scan holds one scaled page at a time instead of all of them.
        nonisolated static func encodePDF(from images: [UIImage]) -> Data? {
            guard !images.isEmpty else { return nil }
            let renderer = UIGraphicsPDFRenderer()
            return renderer.pdfData { context in
                for image in images {
                    autoreleasepool {
                        let page = downscaled(image)
                        let bounds = CGRect(origin: .zero, size: page.size)
                        context.beginPage(withBounds: bounds, pageInfo: [:])
                        page.draw(in: bounds)
                    }
                }
            }
        }

        /// The size ``downscaled(_:)`` produces for `image`, in pixels.
        nonisolated static func targetPixelSize(of image: UIImage) -> CGSize {
            let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
            let longest = max(pixels.width, pixels.height)
            guard longest > maxEdge else { return pixels }
            let factor = maxEdge / longest
            return CGSize(width: (pixels.width * factor).rounded(), height: (pixels.height * factor).rounded())
        }

        /// Downscale so the longest edge is at most ``maxEdge`` pixels (no
        /// upscaling).
        ///
        /// The renderer format pins `scale = 1`. `UIGraphicsImageRenderer(size:)`
        /// otherwise takes the screen's scale, so a 3000-point target became a
        /// 9000-pixel bitmap on a 3x iPhone: a 4032 x 3024 photo was *enlarged*
        /// to about 61 MP. `preferredRange = .standard` keeps it at 8 bits per
        /// channel on wide-colour screens, where the default would double it.
        /// Same rule as `AvatarImageProcessor` and `LabServerScanFlow`.
        nonisolated static func downscaled(_ image: UIImage) -> UIImage {
            let pixelSize = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
            guard max(pixelSize.width, pixelSize.height) > maxEdge else { return image }
            let target = targetPixelSize(of: image)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            let renderer = UIGraphicsImageRenderer(size: target, format: format)
            return renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: target))
            }
        }
    #else
        nonisolated static func jpeg(from _: Data) async -> Data? {
            nil
        }

        nonisolated static func pdf(from _: [Any]) async -> Data? {
            nil
        }
    #endif
}
