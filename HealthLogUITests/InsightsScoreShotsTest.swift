import XCTest

/// **Pictures of every score on the Insights tab and of its detail.**
///
/// On request only: writes PNGs into the folder `HL_SHOT_DIR` names (set as
/// `TEST_RUNNER_HL_SHOT_DIR`), each name prefixed with `HL_SHOT_TAG`
/// ("vorher-iphone"). Light and dark in one run; the world is the marketing
/// sweep with the six scores of `-uitest-scores`, and a second pass with
/// `-uitest-scores-device` for a device's own recovery and strain. Without
/// the folder the walk still runs and checks that every score opens a detail.
@MainActor
final class InsightsScoreShotsTest: XCTestCase {
    private var app = XCUIApplication()

    private nonisolated var shotDirectory: String {
        ProcessInfo.processInfo.environment["HL_SHOT_DIR"] ?? ""
    }

    private nonisolated var shotTag: String {
        ProcessInfo.processInfo.environment["HL_SHOT_TAG"] ?? "shot"
    }

    private static let scores = ["READINESS", "SLEEP_SCORE", "HEALTH_SCORE", "RECOVERY_SCORE", "STRAIN_SCORE", "STRESS_SCORE"]

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    func test_scorePictures_light() {
        walk(appearance: "light", extra: HermeticAppearance.lightArguments)
    }

    func test_scorePictures_dark() {
        walk(appearance: "dark", extra: [])
    }

    func test_scorePictures_device() {
        boot(extra: HermeticAppearance.lightArguments + ["-uitest-scores-device"])
        openInsights()
        shot("device-light-overview")
        for score in ["RECOVERY_SCORE", "STRAIN_SCORE"] {
            openDetail(score, name: "device-light-detail-\(score)")
        }
    }

    func test_scoreRow_light() {
        scoreRowWalk(appearance: "hell", extra: HermeticAppearance.lightArguments)
    }

    func test_scoreRow_dark() {
        scoreRowWalk(appearance: "dunkel", extra: [])
    }

    /// The row at an accessibility text size, where it becomes a grid.
    func test_scoreRow_accessibility() {
        scoreRowWalk(
            appearance: "ax3",
            extra: HermeticAppearance.lightArguments
                + ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"],
            details: false
        )
    }

    /// The compact score row with every state a tile has: a band, a score
    /// that is not from today, a device's own value and the cycle. Then the
    /// row swiped to its end and one score's page with its course.
    private func scoreRowWalk(appearance: String, extra: [String], details: Bool = true) {
        boot(extra: extra + [
            "-uitest-scores-device", "-uitest-scores-stale",
            "-uitest-area-meds", "-hl.settings.cycleTracking.optIn", "YES"
        ])
        // A wide window on request (`HL_SHOT_LANDSCAPE=1`, the iPad).
        if ProcessInfo.processInfo.environment["HL_SHOT_LANDSCAPE"] == "1" {
            XCUIDevice.shared.orientation = .landscapeLeft
            settle(2)
        }
        openInsights()
        shot("\(appearance)-reihe")
        let row = element("insights.scoreHead")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no score row on the overview")
        // To the row's end: the device's value and the cycle.
        for _ in 0 ..< 3 {
            row.swipeLeft()
        }
        settle(1.5)
        shot("\(appearance)-reihe-gewischt")
        guard details else { return }
        openDetail("STRESS_SCORE", name: "\(appearance)-detail-STRESS_SCORE")
        openDetail("HEALTH_SCORE", name: "\(appearance)-detail-HEALTH_SCORE")
    }

    func test_scoreTimeline_light() {
        timelineWalk(appearance: "hell", extra: HermeticAppearance.lightArguments)
    }

    func test_scoreTimeline_dark() {
        timelineWalk(appearance: "dunkel", extra: [])
    }

    /// The score page "Verlauf" (`insights.score-detail-v2`): readiness with
    /// the day before picked, the week, "Berechnung" and "Alle Werte"; then
    /// the sleep score and the health score as they open.
    private func timelineWalk(appearance: String, extra: [String]) {
        boot(extra: extra + ["-uitest-scores-v2", "-hl.server.featureKeys", "insights.score-detail-v2"])
        if ProcessInfo.processInfo.environment["HL_SHOT_LANDSCAPE"] == "1" {
            XCUIDevice.shared.orientation = .landscapeLeft
            settle(2)
        }
        openInsights()
        guard openTimeline("READINESS") else { return }
        shot("\(appearance)-verlauf-READINESS")
        let previous = element("insights.scoreTimeline.day.previous")
        if previous.exists, previous.isHittable {
            previous.tap()
            settle(2.5)
            shot("\(appearance)-verlauf-READINESS-vortag")
        } else {
            XCTFail("no day picker on the score page")
        }
        let window = element("insights.scoreTimeline.window")
        if window.exists {
            let week = window.buttons.element(boundBy: 0)
            if week.exists, week.isHittable { week.tap() }
            settle(1.5)
            shot("\(appearance)-verlauf-READINESS-7T")
        }
        scrollDown()
        shot("\(appearance)-verlauf-READINESS-2")
        let method = element("insights.scoreTimeline.method")
        if method.exists, method.isHittable {
            method.tap()
            settle(2)
            XCTAssertTrue(element("insights.scoreTimeline.methodPage").waitForExistence(timeout: 5), "Berechnung did not open")
            shot("\(appearance)-verlauf-READINESS-berechnung")
            app.navigationBars.buttons.element(boundBy: 0).tap()
            settle(1.5)
        }
        closeSheet()
        if openTimeline("SLEEP_SCORE") {
            shot("\(appearance)-verlauf-SLEEP_SCORE")
            closeSheet()
        }
        if openTimeline("HEALTH_SCORE") {
            shot("\(appearance)-verlauf-HEALTH_SCORE")
            closeSheet()
        }
    }

    func test_scoreUnify_light() {
        unifyWalk(appearance: "hell", extra: HermeticAppearance.lightArguments)
    }

    func test_scoreUnify_dark() {
        unifyWalk(appearance: "dunkel", extra: [])
    }

    /// Every score page side by side: the three pages "Verlauf" with their
    /// parts, the device's recovery and strain and the estimated stress with
    /// their rings, then the device values (the first page, the next one and
    /// the pill's menu).
    private func unifyWalk(appearance: String, extra: [String]) {
        boot(extra: extra + [
            "-uitest-scores-v2", "-uitest-scores-device", "-uitest-recovery", "-uitest-scores-withheld",
            "-hl.server.featureKeys", "insights.score-detail-v2"
        ])
        openInsights()
        for score in ["READINESS", "SLEEP_SCORE", "HEALTH_SCORE", "STRAIN_SCORE", "STRESS_SCORE"] where openTimeline(score) {
            shot("\(appearance)-verlauf-\(score)")
            scrollDown()
            shot("\(appearance)-verlauf-\(score)-2")
            if score == "READINESS" || score == "STRESS_SCORE" {
                for (row, name) in [("insights.scoreTimeline.allValues", "alle-werte"), ("insights.scoreTimeline.method", "berechnung")] {
                    let link = element(row)
                    guard link.exists, link.isHittable else { continue }
                    link.tap()
                    settle(2.5)
                    shot("\(appearance)-verlauf-\(score)-\(name)")
                    app.navigationBars.buttons.element(boundBy: 0).tap()
                    settle(1.5)
                }
            }
            closeSheet()
        }
        openDetail("RECOVERY_SCORE", name: "\(appearance)-detail-RECOVERY_SCORE")
        open("healthlog://insights/recovery")
        settle(5)
        shot("\(appearance)-geraetewerte-1")
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.1))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.1)))
        settle(3)
        shot("\(appearance)-geraetewerte-2")
        let pill = element("insights.tabStrip.pill.group.recovery")
        if pill.exists, pill.isHittable {
            pill.tap()
            settle(1.5)
            shot("\(appearance)-geraetewerte-menue")
        }
    }

    private func openTimeline(_ score: String) -> Bool {
        let card = element("insights.scoreCard.\(score)")
        scrollUpToTop()
        let row = element("insights.scoreHead")
        if row.exists {
            for _ in 0 ..< 3 {
                row.swipeRight()
            }
            for _ in 0 ..< 4 where !(card.exists && card.isHittable) {
                row.swipeLeft()
                settle(0.6)
            }
        }
        guard card.exists, card.isHittable else {
            XCTFail("no tile for \(score) on the overview")
            return false
        }
        card.tap()
        settle(4)
        let page = element("insights.scoreTimeline.\(score)")
        XCTAssertTrue(page.waitForExistence(timeout: 10), "\(score) did not open the page Verlauf")
        return page.exists
    }

    private func closeSheet() {
        let close = app.buttons["hl.sheet.close"]
        if close.exists, close.isHittable {
            close.tap()
        } else {
            let window = app.windows.firstMatch
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        }
        settle(1.5)
    }

    func test_ringColour_light() {
        ringWalk(appearance: "light", extra: HermeticAppearance.lightArguments)
    }

    func test_ringColour_dark() {
        ringWalk(appearance: "dark", extra: [])
    }

    /// The three places a score ring stands: the start page, the head of
    /// Insights and one score's detail.
    private func ringWalk(appearance: String, extra: [String]) {
        boot(extra: extra)
        shot("\(appearance)-home")
        openInsights()
        shot("\(appearance)-insights-head")
        scrollDown()
        shot("\(appearance)-insights-head-2")
        scrollUpToTop()
        openDetail("READINESS", name: "\(appearance)-detail-READINESS")
        openDetail("HEALTH_SCORE", name: "\(appearance)-detail-HEALTH_SCORE")
    }

    private func walk(appearance: String, extra: [String]) {
        boot(extra: extra)
        openInsights()
        shot("\(appearance)-overview-1")
        scrollDown()
        shot("\(appearance)-overview-2")
        scrollDown()
        shot("\(appearance)-overview-3")
        scrollUpToTop()
        for score in Self.scores {
            openDetail(score, name: "\(appearance)-detail-\(score)")
        }
        open("healthlog://insights/recovery")
        settle(5)
        shot("\(appearance)-device-scores-page")
        open("healthlog://insights/sleep")
        settle(5)
        shot("\(appearance)-strip-sleep")
    }

    // MARK: - Helpers

    /// Brings the score's tile into reach (the row at the head scrolls
    /// sideways; the grid further down stands lower on the page), opens its
    /// detail, takes the picture (and a second one further down) and closes.
    private func openDetail(_ score: String, name: String) {
        let card = element("insights.scoreCard.\(score)")
        scrollUpToTop()
        let row = element("insights.scoreHead")
        if row.exists {
            // Back to the row's start, then along it until the tile is in reach.
            for _ in 0 ..< 3 {
                row.swipeRight()
            }
            for _ in 0 ..< 4 where !(card.exists && card.isHittable) {
                row.swipeLeft()
                settle(0.6)
            }
        }
        for _ in 0 ..< 8 where !(card.exists && card.isHittable) {
            scrollDown(fraction: 0.3)
        }
        guard card.exists, card.isHittable else {
            XCTFail("no tile for \(score) on the overview")
            return
        }
        card.tap()
        settle(3)
        shot(name)
        scrollDown()
        shot(name + "-2")
        let close = app.buttons["hl.sheet.close"]
        if close.exists, close.isHittable {
            close.tap()
        } else {
            let window = app.windows.firstMatch
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        }
        settle(1.5)
    }

    private func boot(extra: [String]) {
        app = XCUIApplication()
        app.launchHermeticAndWaitForDashboard(
            extraArguments: [
                "-AppleLanguages", "(de)", "-AppleLocale", "de_DE",
                "-uitest-phase8", "insightsAccessibility",
                "-uitest-marketing",
                "-uitest-sweep",
                "-uitest-scores",
                "-hl.healthkit.requestedAt.hermetic-user", "true",
                "-hl.healthkit.workoutReadMigrated.hermetic-user", "true"
            ] + extra,
            timeout: 120
        )
        settle(6)
        for label in ["Decline", "Ablehnen"] {
            let button = app.buttons[label]
            if button.exists, button.isHittable {
                button.tap()
                settle(1)
            }
        }
    }

    private func openInsights() {
        XCTAssertTrue(ShellNavigator.select(symbol: "sparkles", in: app, timeout: 10), "no Insights tab")
        XCTAssertTrue(
            element("insights.page.header.title.overview").waitForExistence(timeout: 30),
            "the Insights overview did not open"
        )
        settle(6)
    }

    private func scrollDown(fraction: CGFloat = 0.5) {
        let window = app.windows.firstMatch
        let low = window.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.8))
        let high = window.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.8 - fraction))
        low.press(forDuration: 0.01, thenDragTo: high, withVelocity: .slow, thenHoldForDuration: 0.1)
        settle(1.2)
    }

    private func scrollUpToTop() {
        let window = app.windows.firstMatch
        for _ in 0 ..< 4 {
            let high = window.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.3))
            let low = window.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.85))
            high.press(forDuration: 0.01, thenDragTo: low, withVelocity: .fast, thenHoldForDuration: 0)
        }
        settle(1.2)
    }

    private func open(_ link: String) {
        if let url = URL(string: link) { XCUIDevice.shared.system.open(url) }
    }

    private func shot(_ name: String) {
        let directory = shotDirectory
        guard !directory.isEmpty else { return }
        let data = XCUIScreen.main.screenshot().pngRepresentation
        let url = URL(fileURLWithPath: directory).appendingPathComponent("\(shotTag)-\(name).png")
        try? data.write(to: url)
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func settle(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }
}
