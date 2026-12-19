import CoreGraphics
@testable import HealthLog
import Testing

/// The period bar answers a finger that slides along it, like the system's
/// segmented control (Alex, 13 Dec 2026): the segment under the finger is
/// found from its position, the whole width of a segment counts, a finger
/// past either end keeps the end segment, and a mirrored layout needs nothing
/// of its own because the touch is tested against the segments' frames.
@Suite("The period bar picks the segment under the finger")
struct HLPeriodBarDragSelectTests {
    typealias Segments = HLGlassPeriodSegments<HLTimeRange>

    /// Five segments of 60 pt side by side, left to right.
    static let ltr: [CGRect] = (0 ..< 5).map { CGRect(x: CGFloat($0) * 60, y: 0, width: 60, height: 44) }

    @Test("every point of a segment's width selects it, label or not")
    func wholeWidthCounts() {
        #expect(Segments.segment(at: 0, in: Self.ltr) == 0)
        #expect(Segments.segment(at: 59.9, in: Self.ltr) == 0)
        #expect(Segments.segment(at: 60, in: Self.ltr) == 1)
        #expect(Segments.segment(at: 150, in: Self.ltr) == 2)
        #expect(Segments.segment(at: 299, in: Self.ltr) == 4)
    }

    @Test("a finger past either end keeps the end segment")
    func clampsAtTheEnds() {
        #expect(Segments.segment(at: -40, in: Self.ltr) == 0)
        #expect(Segments.segment(at: 300, in: Self.ltr) == 4)
        #expect(Segments.segment(at: 900, in: Self.ltr) == 4)
    }

    @Test("a mirrored bar: the frames stand right to left and the touch follows them")
    func rightToLeft() {
        let rtl = Array(Self.ltr.reversed())
        #expect(Segments.segment(at: 10, in: rtl) == 4)
        #expect(Segments.segment(at: 290, in: rtl) == 0)
        #expect(Segments.segment(at: -5, in: rtl) == 4)
    }

    @Test("a gap between segments goes to the nearer one")
    func gapsGoToTheNearest() {
        let gapped = [CGRect(x: 0, y: 0, width: 50, height: 44), CGRect(x: 60, y: 0, width: 50, height: 44)]
        #expect(Segments.segment(at: 52, in: gapped) == 0)
        #expect(Segments.segment(at: 58, in: gapped) == 1)
    }

    @Test("before the bar is laid out no segment is picked")
    func unknownFrames() {
        #expect(Segments.segment(at: 10, in: []) == nil)
        #expect(Segments.segment(at: 10, in: [Self.ltr[0], .null]) == nil)
    }

    @Test("the rim is a hairline, not a frame")
    func rimIsAHairline() {
        #expect(HLFloatingCapsuleEdge.lineWidth == 0.5)
        #expect(HLFloatingCapsuleEdge.highlightOpacity <= 0.6)
        #expect(HLFloatingCapsuleEdge.aquaOpacity <= 0.2)
    }
}
