import CoreGraphics
import Foundation
import ImageIO

/// A picture decoded once, to the size it is shown at. ImageIO reads only the
/// pixels the bound needs, so a large file never becomes a large bitmap.
enum ImageThumbnail {
    /// `nil` for bytes that are no picture.
    static func cgImage(from data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
