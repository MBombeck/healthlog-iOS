import CoreGraphics
@testable import HealthLog
import Testing

/// The band of every score row (plan 2.3, #333): one line, three
/// standing still at every width, from a fourth a swipe with at least three
/// in view, the ring role's minimum and cap, never a second row. Checked at
/// the programme's width list (plan 5.1).
@Suite("HLScoreRingBand line rule")
struct HLScoreRingBandTests {
    nonisolated static let widths: [CGFloat] = [
        320, 440, 466, 540, 600, 615, 616, 637, 669, 680, 712, 744, 781, 802, 858, 919,
        931, 932, 951, 967, 968, 1024, 1032, 1133, 1247, 1248, 1344, 1376, 1770
    ]

    @Test("up to three rings stand still and share the line at every width", arguments: widths)
    func threeStandStill(width: CGFloat) {
        for count in 1 ... HLScoreRingBandLayout.standardCount {
            let line = HLScoreRingBandLayout.arrangement(width: width, count: count)
            #expect(!line.scrolls)
            #expect(line.inView == count)
            #expect(line.tileWidth <= HLLayout.tileMaxWidth)
            // The line never runs past the band.
            #expect(line.tileWidth * CGFloat(count) + HLSpace.sm * CGFloat(count - 1) <= width + 0.001)
        }
    }

    @Test("from a fourth ring: one still line where each has the minimum, else a swipe with three or more in view", arguments: widths)
    func fromTheFourth(width: CGFloat) {
        for count in 4 ... 8 {
            let line = HLScoreRingBandLayout.arrangement(width: width, count: count)
            let share = (width - HLSpace.sm * CGFloat(count - 1)) / CGFloat(count)
            #expect(line.scrolls == (share < HLTileRole.ring.minimumWidth), "\(width) x \(count)")
            #expect(line.tileWidth <= HLLayout.tileMaxWidth)
            if line.scrolls {
                #expect(line.inView >= HLScoreRingBandLayout.standardCount)
                #expect(line.inView < count)
                // A part of the next tile shows at the edge, across the bleed.
                let visible = width + HLLayout.pageMargin
                let shown = visible - CGFloat(line.inView) * (line.tileWidth + HLSpace.sm)
                #expect(shown > 0, "\(width) x \(count)")
                #expect(shown < line.tileWidth, "\(width) x \(count)")
            } else {
                #expect(line.inView == count)
                #expect(line.tileWidth >= HLTileRole.ring.minimumWidth - 0.001)
            }
        }
    }

    @Test("a tile stops at the ring role's cap: a short line stands centred, the ring keeps its size")
    func capped() {
        #expect(HLScoreRingBandLayout.arrangement(width: 1248, count: 3).tileWidth == HLLayout.tileMaxWidth)
        #expect(HLScoreRingBandLayout.arrangement(width: 1770, count: 4).tileWidth == HLLayout.tileMaxWidth)
        // Five on a wide page share it below the cap.
        let five = HLScoreRingBandLayout.arrangement(width: 1024, count: 5)
        #expect(!five.scrolls)
        #expect(abs(five.tileWidth - (1024 - 4 * HLSpace.sm) / 5) < 0.001)
    }

    @Test("on the phone (440) the line is as before: three share it, four and more scroll with three in view")
    func phoneUnchanged() {
        let content: CGFloat = 408
        let three = HLScoreRingBandLayout.arrangement(width: content, count: 3)
        #expect(!three.scrolls)
        #expect(abs(three.tileWidth - (content - 2 * HLSpace.sm) / 3) < 0.001)
        for count in 4 ... 6 {
            let line = HLScoreRingBandLayout.arrangement(width: content, count: count)
            #expect(line.scrolls)
            #expect(line.inView == 3)
            #expect(abs(line.tileWidth - HLScoreRingBandLayout.scrollPlace(width: content, inView: 3)) < 0.001)
        }
    }

    @Test("no place is narrower than its ring, and nothing divides by nothing")
    func edges() {
        let narrow = HLScoreRingBandLayout.arrangement(width: 256, count: 5, narrowest: 84)
        #expect(narrow.scrolls)
        #expect(narrow.tileWidth >= 84)
        #expect(HLScoreRingBandLayout.arrangement(width: 0, count: 3) == .init(
            tileWidth: HLTileRole.ring.minimumWidth,
            scrolls: false,
            inView: 3
        ))
        #expect(HLScoreRingBandLayout.arrangement(width: 0, count: 5).inView == 3)
        #expect(HLScoreRingBandLayout.arrangement(width: 0, count: 5).scrolls)
        #expect(HLScoreRingBandLayout.arrangement(width: 400, count: 0).inView == 0)
    }
}
