import XCTest

/// Alex's walk of 28 Nov 2026 over the start page against a server without
/// `daily.asks` (the morning read): the first card, the bottom of the page and
/// the capture sheet of the tab bar's "+". Each place is photographed; with
/// `HL_MF_SHOTS` set to a directory the frames also land there as PNG files.
@MainActor
final class MarcFeedbackHomeUITests: XCTestCase {
    private static let shotsDirectory = ProcessInfo.processInfo.environment["HL_MF_SHOTS"]

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    func test_homeWithoutAsksAndTheCaptureSheet() {
        let app = XCUIApplication()
        app.launchHermeticAndWaitForDashboard(
            extraArguments: [
                "-uitest-sweep", "-uitest-home-d", "-uitest-home-d-long-lead",
                "-hl.server.featureKeys", "daily.morning",
                "-hl.settings.appearance", "light",
                "-AppleLanguages", "(de)", "-AppleLocale", "de_DE"
            ],
            timeout: 60
        )
        let night = app.descendants(matching: .any).matching(identifier: "dashboard.morning.card.night").firstMatch
        XCTAssertTrue(night.waitForExistence(timeout: 20), "the morning read did not show")
        Thread.sleep(forTimeInterval: 2)
        capture(app, "startseite")

        // Nothing stands under the health score's ring any more.
        XCTAssertFalse(
            app.descendants(matching: .any).matching(identifier: "dashboard.todayHero.scoreSetter").firstMatch.exists,
            "a line stands under the health score's ring"
        )

        app.swipeUp()
        Thread.sleep(forTimeInterval: 1.5)
        capture(app, "startseite-mitte")
        for _ in 0 ..< 3 {
            app.swipeUp()
        }
        Thread.sleep(forTimeInterval: 1.5)
        capture(app, "startseite-unten")
        XCTAssertFalse(
            app.descendants(matching: .any).matching(identifier: "dashboard.quickAction.symptom").firstMatch.exists,
            "Home still offers \"Log a symptom\""
        )

        let plus = ShellNavigator.button(symbol: "plus.circle.fill", in: app)
        XCTAssertTrue(plus.waitForExistence(timeout: 10), "the + of the tab bar is missing")
        plus.tap()
        let row = app.descendants(matching: .any).matching(identifier: "capture.picker.row.measurement").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8), "the capture sheet did not open")
        Thread.sleep(forTimeInterval: 1.5)
        capture(app, "erfassen")

        // The sheet closes by a swipe down; no close button stands in its bar.
        let close = app.buttons.matching(identifier: "hl.sheet.close").firstMatch
        XCTAssertFalse(close.exists, "the capture sheet still has a close button")
        let top = row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -1.5))
        top.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)))
        XCTAssertTrue(waitForAbsence(of: row, timeout: 5), "the capture sheet does not close by a swipe down")
    }

    // MARK: - Helpers

    private func waitForAbsence(of element: XCUIElement, timeout: TimeInterval) -> Bool {
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: element)
        return XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = app.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let directory = Self.shotsDirectory else { return }
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }
}
