import Foundation
import Testing
#if canImport(UIKit) && !SWIFT_PACKAGE
    @testable import HealthLog
    import UIKit

    /// **Document photos are shrunk to 3000 pixels, never enlarged.**
    ///
    /// `UIGraphicsImageRenderer(size:)` counts in points and takes the screen
    /// scale, so the old downscale turned a 4032 x 3024 photo into a 9000 x
    /// 6750 bitmap on a 3x iPhone (and the simulator this runs on). The cap is
    /// the web client's `IMAGE_MAX_EDGE`; the server's per-file default is
    /// 25 MiB and its thumbnail/OCR pass refuses sources above 60 MP, which the
    /// enlarged bitmap crossed.
    @Suite("Dokumente: Fotos werden verkleinert, nicht vergrößert")
    struct DocumentImageEncoderTests {
        /// A scale-1 image of `width` x `height` pixels, like a photo decoded
        /// from the library with `UIImage(data:)`.
        private static func photo(width: Int, height: Int) -> UIImage {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
            return renderer.image { context in
                UIColor.systemTeal.setFill()
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                UIColor.black.setFill()
                context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
            }
        }

        @Test("a 4032 x 3024 photo becomes a 3000 x 2250 JPEG, off the main actor")
        func photoIsDownscaledToTheCapInPixels() async throws {
            let original = try #require(Self.photo(width: 4032, height: 3024).jpegData(compressionQuality: 0.9))
            let encoded = try #require(await DocumentImageEncoder.jpeg(from: original))
            let decoded = try #require(UIImage(data: encoded)?.cgImage)
            #expect(decoded.width == 3000)
            #expect(decoded.height == 2250)
            // Smaller than the source, not larger: the old path produced a JPEG
            // bigger than the 12 MP original.
            #expect(encoded.count < original.count)
            #expect(encoded.count < 25 * 1024 * 1024)
        }

        @Test("a photo already under the cap keeps its pixel size")
        func smallPhotoIsNotUpscaled() async throws {
            let original = try #require(Self.photo(width: 1200, height: 900).jpegData(compressionQuality: 0.9))
            let encoded = try #require(await DocumentImageEncoder.jpeg(from: original))
            let decoded = try #require(UIImage(data: encoded)?.cgImage)
            #expect(decoded.width == 1200)
            #expect(decoded.height == 900)
        }

        @Test("a scale-3 image is capped by its pixels, not its points")
        func screenScaleImageIsCappedInPixels() {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            let image = UIGraphicsImageRenderer(size: CGSize(width: 1344, height: 1008), format: format)
                .image { _ in }
            let scaled = DocumentImageEncoder.downscaled(image)
            #expect(scaled.cgImage?.width == 3000)
            #expect(scaled.cgImage?.height == 2250)
        }

        @Test("every scanned page lands in the PDF at the capped size")
        func scanPagesAreCappedOneByOne() async throws {
            let pages = [Self.photo(width: 4032, height: 3024), Self.photo(width: 2000, height: 2800)]
            let data = try #require(await DocumentImageEncoder.pdf(from: pages))
            let provider = try #require(CGDataProvider(data: data as CFData))
            let document = try #require(CGPDFDocument(provider))
            #expect(document.numberOfPages == 2)
            let first = try #require(document.page(at: 1)?.getBoxRect(.mediaBox))
            #expect(first.width == 3000)
            #expect(first.height == 2250)
            let second = try #require(document.page(at: 2)?.getBoxRect(.mediaBox))
            #expect(second.width == 2000)
            #expect(second.height == 2800)
        }
    }
#endif
