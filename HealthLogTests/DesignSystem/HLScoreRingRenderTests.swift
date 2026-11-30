@testable import HealthLog
import SwiftUI
import Testing
import UIKit

/// **The ring's arc is on the picture at first paint, in its band's colour.**
///
/// The fill once depended on an appear animation that does not run in a lazy
/// grid or in a snapshot, so the ring showed an empty track whatever its
/// value. The arc is seeded from the fraction; these render the ring once,
/// without any animation, and count the pixels in the arc's colour.
@MainActor
@Suite("HLScoreRing — fill arc renders on first paint (no animation)")
struct HLScoreRingRenderTests {
    /// The pixels of a light-mode ring that are within `tolerance` of `hex`.
    private func pixelCount(
        near hex: UInt32,
        fraction: Double,
        tone: HLScoreRingTone,
        tolerance: Int = 24
    ) throws -> Int {
        let view = HLScoreRing(fraction: fraction, tone: tone)
            .frame(width: 100, height: 100)
            .background(Color.white)
            .environment(\.colorScheme, .light)

        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.uiImage, "ring failed to render")
        let cg = try #require(image.cgImage, "no cgImage")

        let width = cg.width
        let height = cg.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let ctx = try #require(CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

        let target = [Int((hex >> 16) & 0xFF), Int((hex >> 8) & 0xFF), Int(hex & 0xFF)]
        var hits = 0
        for index in stride(from: 0, to: pixels.count, by: 4)
            where (0 ..< 3).allSatisfy({ abs(Int(pixels[index + $0]) - target[$0]) <= tolerance })
        {
            hits += 1
        }
        return hits
    }

    private let low = HLScoreBandPalette.low.light

    @Test("a non-zero fraction paints a substantial fill arc on first paint")
    func nonZeroFractionDraws() throws {
        // The arc stroke alone is hundreds of px at 100×100; the regression
        // rendered exactly 0.
        #expect(try pixelCount(near: low, fraction: 0.72, tone: .band(.low)) > 200)
    }

    @Test("a larger fraction paints a longer arc than a smaller one")
    func largerFractionDrawsMore() throws {
        let small = try pixelCount(near: low, fraction: 0.20, tone: .band(.low))
        let large = try pixelCount(near: low, fraction: 0.90, tone: .band(.low))
        #expect(small > 0)
        #expect(large > small)
    }

    @Test("fraction 0 paints no fill arc (the calm/insufficient gate)")
    func zeroFractionDrawsNothing() throws {
        #expect(try pixelCount(near: low, fraction: 0, tone: .band(.low)) == 0)
    }

    @Test("each tone paints its own token, and only its own")
    func tonePaintsItsToken() throws {
        let cases: [(HLScoreRingTone, HLScoreBandPalette.Token)] = [
            (.band(.good), HLScoreBandPalette.good),
            (.band(.fair), HLScoreBandPalette.fair),
            (.band(.low), HLScoreBandPalette.low),
            (.neutral, HLScoreBandPalette.ink)
        ]
        for (tone, token) in cases {
            #expect(try pixelCount(near: token.light, fraction: 0.72, tone: tone) > 200, "\(tone)")
            for (_, other) in cases where other != token {
                #expect(try pixelCount(near: other.light, fraction: 0.72, tone: tone, tolerance: 8) == 0, "\(tone)")
            }
        }
    }

    @Test("an empty ring and one that is not from today are the track alone, whatever fraction they are handed")
    func emptyRingIsTrackOnly() throws {
        for tone in [HLScoreRingTone.empty, .notToday] {
            for token in [HLScoreBandPalette.good, HLScoreBandPalette.fair, HLScoreBandPalette.low, HLScoreBandPalette.ink] {
                #expect(try pixelCount(near: token.light, fraction: 0.9, tone: tone, tolerance: 8) == 0, "\(tone)")
            }
            // The whole track: as many track pixels as a ring without any arc draws.
            let track = try pixelCount(near: HLScoreBandPalette.track.light, fraction: 0.9, tone: tone)
            #expect(track > 200, "\(tone)")
            #expect(try track == pixelCount(near: HLScoreBandPalette.track.light, fraction: 0, tone: tone), "\(tone)")
        }
    }
}
