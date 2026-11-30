import Foundation
@testable import HealthLog
import SwiftUI
import Testing

/// The full chart: how its rows share the height, when its floating
/// controls step aside, and the ways in and out.
@Suite("Timeline — the full chart")
@MainActor
struct TimelineFullChartTests {
    /// The names at the standard text size: 20 pt and 16 pt lines.
    static let lines = TimelineFullChartLayout.TextLines(title: 20, value: 16)

    private func fit(
        height: CGFloat,
        style: TimelineLayoutStyle = .board,
        lanes: [Int] = [3, 1, 1],
        values: Int = 4,
        typeSize: DynamicTypeSize = .large,
        lines: TimelineFullChartLayout.TextLines = TimelineFullChartTests.lines
    ) -> TimelineFullChartLayout {
        TimelineFullChartLayout.fit(
            height: height, style: style, lanes: lanes, values: values, typeSize: typeSize, lines: lines
        )
    }

    private func contentHeight(
        _ layout: TimelineFullChartLayout,
        style: TimelineLayoutStyle = .board,
        lanes: [Int] = [3, 1, 1],
        values: Int = 4,
        lines: TimelineFullChartLayout.TextLines = TimelineFullChartTests.lines
    ) -> CGFloat {
        TimelineFullChartLayout.contentHeight(
            density: layout.density, style: style, lanes: lanes, values: values, lines: lines
        )
    }

    // MARK: - Sharing the height

    @Test(
        "the rows fill the height and never ask for more, at every window the app runs in",
        arguments: [320, 381, 440, 466, 540, 669, 744, 834, 1032, 1133, 1376] as [CGFloat],
        [TimelineLayoutStyle.board, .stacked]
    )
    func fillsWithoutOverflow(height: CGFloat, style: TimelineLayoutStyle) {
        let layout = fit(height: height, style: style)
        let used = contentHeight(layout, style: style)
        if layout.scrolls {
            #expect(used > height)
        } else {
            #expect(used <= height)
            // Whole points per row: at most one point lost per value line.
            #expect(used > height - 4)
        }
    }

    @Test("with room the rows are the page's own; the value lines take what is left")
    func roomyRows() {
        let layout = fit(height: 834)
        #expect(!layout.scrolls)
        #expect(layout.density.laneRow == TimelineDensity.regular.laneRow)
        #expect(layout.density.rowPadding == HLSpace.xs)
        #expect(!layout.density.oneLineNames)
        #expect(layout.density.valueRow > TimelineDensity.regular.valueRow)
        #expect(layout.density.valuePlot == layout.density.valueRow - HLSpace.xs)
    }

    @Test("more value lines make every one lower, never unequal")
    func moreLinesAreLower() {
        let few = fit(height: 834, values: 2)
        let many = fit(height: 834, values: 8)
        #expect(many.density.valueRow < few.density.valueRow)
        #expect(!many.scrolls)
    }

    @Test("a phone held across: first tight bar rows, then name and value on one line, and only then scrolling")
    func tightensInSteps() {
        // 381 pt: a phone across without its home indicator's inset.
        let tight = fit(height: 381, lanes: [3, 1], values: 4)
        #expect(!tight.scrolls)
        #expect(tight.density.laneRow == TimelineDensity.short.laneRow)
        #expect(!tight.density.oneLineNames)

        let oneLine = fit(height: 381, lanes: [4, 1, 1], values: 8)
        #expect(!oneLine.scrolls)
        #expect(oneLine.density.oneLineNames)
        #expect(oneLine.density.valueRow >= TimelineFullChartLayout.minimumPlot)

        let scrolling = fit(height: 381, lanes: [6, 2, 2], values: 12)
        #expect(scrolling.scrolls)
        // A chart that scrolls keeps name and value under each other.
        #expect(!scrolling.density.oneLineNames)
        #expect(scrolling.density.valueRow == Self.lines.title + Self.lines.value + 2 * HLSpace.xxs)
    }

    @Test("names above their tracks keep a plot under every name")
    func stackedKeepsPlot() {
        let layout = fit(height: 812, style: .stacked, lanes: [2, 1], values: 3)
        #expect(!layout.scrolls)
        #expect(layout.density.stackedPlot >= TimelineMetrics.valuePlotHeight)
        let crowded = fit(height: 812, style: .stacked, lanes: [5, 2, 2, 1], values: 12)
        #expect(crowded.scrolls)
        #expect(crowded.density.stackedPlot == TimelineFullChartLayout.minimumPlot)
    }

    @Test("larger text needs higher rows, so the chart scrolls sooner; the fitted rows do not grow a second time")
    func textSize() {
        let large = fit(height: 500, lanes: [4, 1], values: 7)
        let bigLines = TimelineFullChartLayout.TextLines(title: 34, value: 28)
        let accessibility = fit(height: 500, style: .stacked, lanes: [4, 1], values: 7, typeSize: .accessibility3, lines: bigLines)
        #expect(!large.scrolls)
        #expect(accessibility.scrolls)
        #expect(accessibility.density.laneRow > large.density.laneRow)
        #expect(accessibility.density.scaled(for: .accessibility3) == accessibility.density)
    }

    @Test("only lanes, or only value lines, fit as well")
    func oneKindOnly() {
        let lanesOnly = fit(height: 600, lanes: [2, 1], values: 0)
        #expect(!lanesOnly.scrolls)
        let valuesOnly = fit(height: 600, lanes: [], values: 3)
        #expect(!valuesOnly.scrolls)
        #expect(valuesOnly.density.valueRow == ((600 - TimelineMetrics.axisHeight) / 3).rounded(.down))
    }

    @Test("the type ramp gives the names a line at every text size")
    func textLines() {
        let large = TimelineFullChartLayout.TextLines.at(.large)
        let huge = TimelineFullChartLayout.TextLines.at(.accessibility5)
        #expect(large.title >= large.value)
        #expect(huge.title > large.title)
    }

    @Test("the page's densities keep their card, their plot and their growth with the text")
    func pageDensitiesUnchanged() {
        #expect(TimelineDensity.regular.card)
        #expect(!TimelineDensity.short.card)
        #expect(TimelineDensity.regular.stackedPlot == TimelineMetrics.valuePlotHeight)
        #expect(TimelineDensity.short.stackedPlot == TimelineMetrics.valuePlotHeight)
        #expect(!TimelineDensity.regular.oneLineNames)
        let grown = TimelineDensity.short.scaled(for: .accessibility1)
        #expect(grown.laneRow > TimelineDensity.short.laneRow)
        #expect(!grown.card)
        // The board's columns as before: the card's inset on the page, none held across.
        #expect(TimelineBoardView.boardColumns(width: 800, density: .regular).inset == HLLayout.cardInset)
        #expect(TimelineBoardView.boardColumns(width: 800, density: .short).inset == 0)
    }

    // MARK: - Controls

    @Test("the floating controls hide at every height, never with an assistive technology, large text or without a board")
    func autoHides() {
        func hides(board: Bool = true, assistive: Bool = false, axText: Bool = false) -> Bool {
            TimelineChromeState.autoHidesFullChart(
                showsBoard: board, assistiveTechnology: assistive, accessibilityTextSize: axText
            )
        }
        #expect(hides())
        #expect(!hides(board: false))
        #expect(!hides(assistive: true))
        #expect(!hides(axText: true))
        // The page's own rule still needs the short window.
        #expect(!TimelineChromeState.autoHides(
            density: .regular, showsBoard: true, assistiveTechnology: false, accessibilityTextSize: false
        ))
        #expect(TimelineChromeState.autoHides(
            density: .short, showsBoard: true, assistiveTechnology: false, accessibilityTextSize: false
        ))
    }

    @Test("a touch on a floating control holds the controls; a touch anywhere else is the page")
    func touchesOnControls() {
        let close = CGRect(x: 16, y: 8, width: 44, height: 44)
        let period = CGRect(x: 40, y: 780, width: 320, height: 44)
        #expect(!TimelineChromeState.isOnPage(CGPoint(x: 30, y: 30), floatingControls: [close, period]))
        #expect(!TimelineChromeState.isOnPage(CGPoint(x: 200, y: 800), floatingControls: [close, period]))
        #expect(TimelineChromeState.isOnPage(CGPoint(x: 200, y: 30), floatingControls: [close, period]))
        // Away, the controls take no touch: the place they stood in is the page.
        #expect(TimelineChromeState.isOnPage(CGPoint(x: 30, y: 30), floatingControls: []))

        var chrome = TimelineChromeState()
        chrome.touchBegan(onPage: false)
        chrome.touchesEnded()
        chrome.restEnded(generation: chrome.generation, autoHides: true)
        #expect(!chrome.isHidden)
        chrome.touchBegan(onPage: true)
        chrome.touchesEnded()
        chrome.restEnded(generation: chrome.generation, autoHides: true)
        #expect(chrome.isHidden)
        chrome.touchBegan(onPage: true)
        #expect(!chrome.isHidden)
    }

    @Test("the period stands between the X and the menu from the board's width on, else at the foot")
    func periodPlacement() {
        #expect(!TimelineFullChart.periodOnTop(width: 402))
        #expect(!TimelineFullChart.periodOnTop(width: 466))
        #expect(TimelineFullChart.periodOnTop(width: 669))
        #expect(TimelineFullChart.periodOnTop(width: 874))
    }

    @Test("the chosen period is named with the controls and goes with them; VoiceOver always has it")
    func chosenPeriodLabel() {
        #expect(TimelineFullChart.namesChosenPeriod(picked: true, controlsHidden: false, voiceOver: false))
        #expect(!TimelineFullChart.namesChosenPeriod(picked: true, controlsHidden: true, voiceOver: false))
        #expect(!TimelineFullChart.namesChosenPeriod(picked: false, controlsHidden: false, voiceOver: false))
        #expect(TimelineFullChart.namesChosenPeriod(picked: false, controlsHidden: true, voiceOver: true))
    }

    @Test("the controls keep their own row above the chart, shown or stepped aside, so the X never covers a name")
    func topReserve() {
        #expect(TimelineFullChart.topReserve == TimelineFullChart.controlsClearance)
        // The row holds the X and its margins.
        #expect(TimelineFullChart.topReserve >= HLLayout.iconButton + HLSpace.sm)
    }

    // MARK: - In and out

    @Test("the chart is the session's: it opens once, closes once and a sign-out takes it down")
    func sessionHoldsTheChart() {
        let session = TimelineSession()
        #expect(!session.showsFullChart)
        session.openFullChart()
        session.openFullChart()
        #expect(session.showsFullChart)
        session.closeFullChart()
        #expect(!session.showsFullChart)
        session.openFullChart()
        session.reset()
        #expect(!session.showsFullChart)
    }

    @Test("leaving the chart leaves the turned full screen and its page alone; the X of the full screen takes the chart along")
    func chartOverTheTurnedFullScreen() {
        var allowed: [Bool] = []
        let session = TimelineSession()
        session.turns = TimelineTurns(allow: { allowed.append($0) }, requestAcross: {}, requestUpright: {})
        session.openAcross()
        session.openFullChart()
        session.closeFullChart()
        #expect(session.showsAcross)
        #expect(session.closeRequests == 0)
        // The phone may still turn: the full screen under the chart is up.
        #expect(allowed == [true])
        session.openFullChart()
        session.closeAcross()
        #expect(!session.showsFullChart)
        #expect(!session.showsAcross)
    }

    @Test("a link from outside takes the chart down, on the page and over the turned full screen")
    func linkClosesTheChart() {
        let router = AppRouter()
        router.timeline.openFullChart()
        router.apply(.dashboard, isAuthenticated: true)
        #expect(!router.timeline.showsFullChart)

        router.timeline.openAcross()
        router.timeline.openFullChart()
        router.apply(.dashboard, isAuthenticated: true)
        #expect(!router.timeline.showsFullChart)
        #expect(!router.timeline.showsAcross)
        #expect(router.timeline.closeRequests == 0)

        // A link parked until sign-in closes it the same way on arrival.
        router.apply(.dashboard, isAuthenticated: false)
        router.timeline.openFullChart()
        router.consumePendingRoute()
        #expect(!router.timeline.showsFullChart)
    }

    @Test("one presenter at a time: the turned full screen while it is up, else the page")
    func onePresenter() {
        #expect(TimelineSession.presentsFullChart(shown: true, acrossIsUp: false, fromAcross: false))
        #expect(!TimelineSession.presentsFullChart(shown: true, acrossIsUp: false, fromAcross: true))
        #expect(TimelineSession.presentsFullChart(shown: true, acrossIsUp: true, fromAcross: true))
        #expect(!TimelineSession.presentsFullChart(shown: true, acrossIsUp: true, fromAcross: false))
        #expect(!TimelineSession.presentsFullChart(shown: false, acrossIsUp: true, fromAcross: true))
        #expect(!TimelineSession.presentsFullChart(shown: false, acrossIsUp: false, fromAcross: false))
    }

    @Test("the keyboard command lives on the page in front, and only while the chart is down")
    func keyboardCommand() {
        #expect(TimelinePage.offersFullChartCommand(inCover: false, acrossIsUp: false, fullChartIsUp: false))
        #expect(TimelinePage.offersFullChartCommand(inCover: true, acrossIsUp: true, fullChartIsUp: false))
        #expect(!TimelinePage.offersFullChartCommand(inCover: false, acrossIsUp: true, fullChartIsUp: false))
        #expect(!TimelinePage.offersFullChartCommand(inCover: false, acrossIsUp: false, fullChartIsUp: true))
        #expect(TimelinePage.fullChartIdentifier(inCover: false) != TimelinePage.fullChartIdentifier(inCover: true))
    }

    @Test("the full screen action is the page's second symbol, with the expand arrows")
    func headerAction() {
        let action = HLTabHeaderAction.fullScreen(label: "timeline.fullChart.open") {}
        #expect(action.role == .fullScreen)
        #expect(action.systemImage == "arrow.up.left.and.arrow.down.right")
        let actions: HLTabHeaderActions = [action, .settingsMenu(label: "timeline.choices.title") { EmptyView() }]
        #expect(actions.items.map(\.role) == [.settings, .fullScreen])
    }

    @Test("a swipe down closes from far enough or with a flick; a short or slow one springs back")
    func swipeDown() {
        #expect(TimelineDownwardPan.closes(distance: 120, velocity: 0))
        #expect(TimelineDownwardPan.closes(distance: 40, velocity: 900))
        #expect(!TimelineDownwardPan.closes(distance: 80, velocity: 300))
        #expect(!TimelineDownwardPan.closes(distance: 10, velocity: 2000))
        #expect(TimelineDownwardPan.isDownward(CGPoint(x: 20, y: 300)))
        #expect(!TimelineDownwardPan.isDownward(CGPoint(x: 300, y: 100)))
        #expect(!TimelineDownwardPan.isDownward(CGPoint(x: 0, y: -300)))
        #expect(TimelineFullChart.pullOffset(100) == 50)
        #expect(TimelineFullChart.pullOffset(-30) == 0)
    }

    @Test("VoiceOver steps from period to period on the chart as on the summary, never out of the window or past today")
    func periodSteps() {
        let window = TimelineWindow(from: 1000, to: 1090)
        let next = TimelineSummaryCard.step(.increment, from: 1001, bucket: .week, window: window, today: 1080)
        #expect(next == TimelineDay.bucketAfter(1001, .week))
        #expect(TimelineSummaryCard.step(.decrement, from: 1001, bucket: .week, window: window, today: 1080) == 1000)
        #expect(TimelineSummaryCard.step(.increment, from: 1078, bucket: .week, window: window, today: 1078) == 1078)
    }
}
