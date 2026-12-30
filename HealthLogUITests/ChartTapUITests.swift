import XCTest

/// A tap on the plot of a chart, which the scrub of the same plot shares
/// (#254, #267): it opens the chart on the whole screen, and on the course
/// of a score it picks the day under it. Sliding over the plot only reads.
@MainActor
final class ChartTapUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    func test_tapInTheMiddleOfTheChartOpensItFullScreen() throws {
        app = AdaptiveShell.launch()
        AdaptiveShell.open("healthlog://insights/blood-pressure")
        let window = AdaptiveShell.windowFrame(in: app)
        let cards = app.descendants(matching: .any).matching(identifier: "chart.card")
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 30), "the metric page did not open")
        func cardOnScreen() -> XCUIElement? {
            cards.allElementsBoundByIndex.first {
                $0.frame.midX > 0 && $0.frame.midX < window.width && $0.frame.midY > 0 && $0.frame.midY < window.height * 0.8
            }
        }
        for _ in 0 ..< 3 where cardOnScreen() == nil {
            app.swipeUp()
        }
        let card = try XCTUnwrap(cardOnScreen(), "no chart card on screen")
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(
            app.buttons["chartDetail.fullscreen.dismiss"].waitForExistence(timeout: 8),
            "a tap on the plot did not open the chart full screen"
        )
    }

    func test_tapOnAScoreBarPicksItsDayAndSlidingDoesNot() {
        app = AdaptiveShell.launch(extra: [
            "-uitest-scores", "-uitest-scores-v2", "-hl.server.featureKeys", "insights.score-detail-v2"
        ])
        AdaptiveShell.open("healthlog://insights")
        let tile = element("insights.scoreCard.READINESS")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "no readiness on the overview")
        tile.tap()
        // The card's own name covers the chart in it; the bars fill its lower
        // two thirds.
        let bars = element("insights.scoreTimeline.card")
        XCTAssertTrue(bars.waitForExistence(timeout: 15), "the score page has no course")
        let next = element("insights.scoreTimeline.day.next")
        XCTAssertTrue(next.waitForExistence(timeout: 5), "no day picker")
        XCTAssertFalse(next.isEnabled, "the page opens on the latest day")

        let start = bars.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.7))
        start.press(forDuration: 0.4, thenDragTo: bars.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.7)))
        XCTAssertFalse(next.isEnabled, "sliding over the bars changed the day")

        bars.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.7)).tap()
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: next)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 8), .completed, "a tap on a bar did not pick its day")
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
