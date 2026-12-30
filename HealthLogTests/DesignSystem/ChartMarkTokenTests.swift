import CoreGraphics
@testable import HealthLog
import Testing

/// The marks of every chart come from one set of sizes (#253).
@MainActor
@Suite("Chart mark tokens")
struct ChartMarkTokenTests {
    @Test("the point on a line is the blood pressure page's, and a point that stands out is larger")
    func pointSizes() {
        #expect(HLChartStyle.pointSymbolSize == 20)
        #expect(HLChartStyle.scatterSymbolSize > HLChartStyle.pointSymbolSize)
        #expect(HLChartStyle.latestPointSymbolSize > HLChartStyle.scatterSymbolSize)
        // The touched point is never in doubt.
        #expect(HLChartScrubber.selectionSymbolSize > HLChartStyle.latestPointSymbolSize)
    }

    @Test("the line widths step down from the series to the line behind it")
    func lineWidths() {
        #expect(HLChartStyle.lineWidth == 2)
        #expect(HLChartStyle.denseLineWidth < HLChartStyle.lineWidth)
        #expect(HLChartStyle.secondaryLineWidth < HLChartStyle.denseLineWidth)
        #expect(HLChartStyle.secondaryLineWidth > HLChartGrid.lineWidth)
    }

    @Test("a limit and a context line keep different dashes")
    func dashes() {
        #expect(HLChartGrid.contextDash != HLChartGrid.thresholdDash)
        #expect(ChartContextChartContent.lineStyle.dash == HLChartGrid.contextDash)
        #expect(ChartContextChartContent.lineStyle.lineWidth == HLChartStyle.secondaryLineWidth)
    }
}
