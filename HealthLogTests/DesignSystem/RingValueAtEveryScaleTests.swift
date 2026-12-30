// The rings are app symbols the SPM library leaves out; its test build skips
// this file.
#if !SWIFT_PACKAGE

    import CoreGraphics
    import Foundation
    @testable import HealthLog
    import SwiftUI
    import Testing

    /// The number in a ring has one size on every screen.
    ///
    /// The size once came from a share of 0.22 kept as a `@ScaledMetric`. The
    /// system rounds such a value to whole pixels: 1/3 at three pixels a point
    /// (iPhone), 0 at two (iPad). The score stood at half its size there and
    /// the dose count had no size at all, and every picture taken on an iPhone
    /// looked right. So the same ring is drawn for both screens here and its
    /// digits are measured in points. The lint rule `hl_no_scaled_share` keeps
    /// a share out of `@ScaledMetric`.
    @MainActor
    @Suite("The number in a ring has one size on every screen")
    struct RingValueAtEveryScaleTests {
        private static let side: CGFloat = 96

        /// The height of the ink in points, for a ring drawn on a screen of
        /// `displayScale` pixels a point. The bitmap itself always has three,
        /// so only the ring's own arithmetic can differ. Nothing but the
        /// digits is darker than the threshold: no arc is asked for, and the
        /// track is far lighter.
        private func digitHeight(of ring: some View, displayScale: CGFloat) throws -> CGFloat {
            let renderer = ImageRenderer(content: ring
                .frame(width: Self.side, height: Self.side)
                .background(Color.white)
                .environment(\.colorScheme, .light)
                .environment(\.displayScale, displayScale))
            renderer.scale = 3
            let image = try #require(renderer.cgImage)
            let width = image.width
            let height = image.height
            var pixels = [UInt8](repeating: 0, count: width * height)
            let context = try #require(CGContext(
                data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let inked = (0 ..< height).filter { row in
                pixels[(row * width) ..< ((row + 1) * width)].contains { $0 < 110 }
            }
            guard let top = inked.first, let bottom = inked.last else { return 0 }
            return CGFloat(bottom - top + 1) / 3
        }

        @Test("the score ring", arguments: [2.0, 3.0])
        func scoreRing(displayScale: CGFloat) throws {
            let height = try digitHeight(of: HLScoreRing(fraction: 0, value: "78"), displayScale: displayScale)
            #expect(height > 20, "the digits are \(height) pt high at \(displayScale) pixels a point")
        }

        @Test("the ring of the day's doses", arguments: [2.0, 3.0])
        func doseRing(displayScale: CGFloat) throws {
            let height = try digitHeight(of: HLRing(progress: 0, value: "2/3", tint: .clear), displayScale: displayScale)
            #expect(height > 20, "the digits are \(height) pt high at \(displayScale) pixels a point")
        }
    }

#endif
