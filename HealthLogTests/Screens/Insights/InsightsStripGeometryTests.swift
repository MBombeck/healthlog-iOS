import CoreGraphics
@testable import HealthLog
import Testing

/// **The strip stays in place and its one indicator travels with the pager.**
///
/// Before, every page change slid the whole strip so the chosen pill came to
/// its middle, and the fill changed pill by a fade. Now the strip moves only
/// when the chosen pill would stand out of view, and then only as far as it
/// must; the indicator's place is a pure function of where the pager stands.
@MainActor
@Suite("Insights strip geometry")
struct InsightsStripGeometryTests {
    // MARK: - The strip scrolls only when it must

    @Test("a pill in view leaves the strip where it is")
    func visiblePillDoesNotMoveTheStrip() {
        // A 400 pt strip over 1200 pt of pills, scrolled to 300.
        #expect(InsightsStripGeometry.offsetToShow(pillMinX: 420, pillMaxX: 520, offset: 300, viewport: 400, content: 1200) == nil)
        // Right at the peek on either side still counts as in view.
        let peek = InsightsStripGeometry.peek
        #expect(InsightsStripGeometry
            .offsetToShow(pillMinX: 300 + peek, pillMaxX: 400, offset: 300, viewport: 400, content: 1200) == nil)
        #expect(InsightsStripGeometry
            .offsetToShow(pillMinX: 500, pillMaxX: 700 - peek, offset: 300, viewport: 400, content: 1200) == nil)
    }

    @Test("a pill past an edge brings the strip just far enough, with a peek of its neighbour")
    func pillOutOfViewScrollsTheMinimum() {
        let peek = InsightsStripGeometry.peek
        // Past the trailing edge: its end, plus the peek, comes to the edge.
        #expect(InsightsStripGeometry
            .offsetToShow(pillMinX: 720, pillMaxX: 820, offset: 300, viewport: 400, content: 1200) == 820 + peek - 400)
        // Past the leading edge: its start, less the peek, comes to the edge.
        #expect(InsightsStripGeometry
            .offsetToShow(pillMinX: 150, pillMaxX: 250, offset: 300, viewport: 400, content: 1200) == 150 - peek)
        // Never to the middle: a pill just past the edge moves the strip by little.
        let nudge = InsightsStripGeometry.offsetToShow(pillMinX: 640, pillMaxX: 710, offset: 300, viewport: 400, content: 1200)
        #expect(nudge == 710 + peek - 400)
        #expect((nudge ?? 0) - 300 < 100)
    }

    @Test("the strip never scrolls past its ends, and not at all when everything fits")
    func clampedToTheContent() {
        // The first pill: back to the very start, not to a negative offset.
        #expect(InsightsStripGeometry.offsetToShow(pillMinX: 16, pillMaxX: 110, offset: 300, viewport: 400, content: 1200) == 0)
        // The last pill: the end of the content at the edge.
        #expect(InsightsStripGeometry.offsetToShow(pillMinX: 1100, pillMaxX: 1184, offset: 300, viewport: 400, content: 1200) == 800)
        // Content that fits has nowhere to go.
        #expect(InsightsStripGeometry.offsetToShow(pillMinX: 300, pillMaxX: 380, offset: 0, viewport: 400, content: 390) == nil)
        // Not measured yet.
        #expect(InsightsStripGeometry.offsetToShow(pillMinX: 300, pillMaxX: 380, offset: 0, viewport: 0, content: 0) == nil)
    }

    @Test("a pill wider than the strip stands with its middle in the middle")
    func widePill() {
        #expect(InsightsStripGeometry.offsetToShow(pillMinX: 400, pillMaxX: 800, offset: 0, viewport: 400, content: 1200) == 400)
    }

    // MARK: - The indicator follows the pager

    private static let order: [InsightsTabSelection] = [
        .overview, .metric(.weight), .metric(.spo2), .metric(.bodyTemperature), .metric(.sleep)
    ]

    @Test("every page maps to its pill; the pages of a folded category share one")
    func pagesMapToPills() {
        let entries = InsightsStripEntry.strip(from: Self.order)
        let map = InsightsStripGeometry.entryIndexByPage(order: Self.order, entries: entries)
        #expect(map.count == Self.order.count)
        #expect(map.first == 0)
        // As many different pills as the strip draws, in rising order.
        #expect(Set(map).count == entries.count)
        #expect(map == map.sorted())
        // Weight and sleep are pills of their own; SpO2 and body temperature
        // fold into Vitals.
        #expect(map == [0, 1, 2, 2, 3])
        // Two members of one category stand on the same pill.
        for (index, entry) in entries.enumerated() {
            guard case let .group(_, members) = entry else { continue }
            let pages = members.compactMap { Self.order.firstIndex(of: $0) }
            #expect(pages.allSatisfy { map[$0] == index })
        }
    }

    @Test("at rest the indicator is the pill's frame, half way it is half way")
    func indicatorInterpolates() {
        let frames: [Int: CGRect] = [
            0: CGRect(x: 16, y: 8, width: 100, height: 36),
            1: CGRect(x: 124, y: 8, width: 140, height: 36),
            2: CGRect(x: 272, y: 8, width: 80, height: 36)
        ]
        let map = [0, 1, 1, 2]
        #expect(InsightsStripGeometry.indicatorFrame(progress: 0, entryIndexByPage: map, frames: frames) == frames[0])
        #expect(InsightsStripGeometry.indicatorFrame(progress: 3, entryIndexByPage: map, frames: frames) == frames[2])
        let half = InsightsStripGeometry.indicatorFrame(progress: 0.5, entryIndexByPage: map, frames: frames)
        #expect(half == CGRect(x: 70, y: 8, width: 120, height: 36))
        // Between two pages of one category the indicator rests on their pill.
        #expect(InsightsStripGeometry.indicatorFrame(progress: 1.4, entryIndexByPage: map, frames: frames) == frames[1])
        // A rubber-band past either end stays on the end pill.
        #expect(InsightsStripGeometry.indicatorFrame(progress: -0.3, entryIndexByPage: map, frames: frames) == frames[0])
        #expect(InsightsStripGeometry.indicatorFrame(progress: 3.4, entryIndexByPage: map, frames: frames) == frames[2])
        // Not laid out yet: nothing to draw, never a guess.
        #expect(InsightsStripGeometry.indicatorFrame(progress: 1, entryIndexByPage: map, frames: [:]) == nil)
        #expect(InsightsStripGeometry.indicatorFrame(progress: 1, entryIndexByPage: [], frames: frames) == nil)
    }

    @Test("a swipe is drawn as reported, a jump across the strip travels on its own")
    func slideOrJump() {
        #expect(!InsightsStripIndicatorModel.isJump(from: nil, to: 4))
        #expect(!InsightsStripIndicatorModel.isJump(from: 2, to: 2.04))
        #expect(!InsightsStripIndicatorModel.isJump(from: 2, to: 3))
        #expect(InsightsStripIndicatorModel.isJump(from: 1, to: 5))
        #expect(InsightsStripIndicatorModel.isJump(from: 5, to: 0))

        let model = InsightsStripIndicatorModel()
        #expect(model.progress == nil)
        model.report(2)
        #expect(model.progress == 2)
        // Rounding is no movement.
        model.report(2.0004)
        #expect(model.progress == 2)
        model.report(2.5)
        #expect(model.progress == 2.5)
        #expect(model.jumps == 0)
        // Only a jump is counted, and with it animated.
        model.report(6)
        #expect(model.jumps == 1)
    }

    @Test("the pager reports its place as a fraction of pages")
    func pageProgress() {
        #expect(InsightsPagedScroll<Never>.pageProgress(offset: 0, pageWidth: 402) == 0)
        #expect(InsightsPagedScroll<Never>.pageProgress(offset: 804, pageWidth: 402) == 2)
        #expect(InsightsPagedScroll<Never>.pageProgress(offset: 603, pageWidth: 402) == 1.5)
        // Not laid out: the first page.
        #expect(InsightsPagedScroll<Never>.pageProgress(offset: 300, pageWidth: 0) == 0)
    }

    @Test("the strip slides to a pill out of view only with motion allowed")
    func slideRule() {
        #expect(InsightsMetricTabStrip.slidesToSelection(isOnVisiblePage: true, reduceMotion: false))
        #expect(!InsightsMetricTabStrip.slidesToSelection(isOnVisiblePage: true, reduceMotion: true))
    }
}
