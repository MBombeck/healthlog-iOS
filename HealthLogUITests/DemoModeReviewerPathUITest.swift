import XCTest

/// **The App Review path through the demonstration mode.**
///
/// Apple rejected 1.7.1 twice under 2.1: the reviewer's device reached none
/// of our servers. This walks exactly what the reviewer does, from a fresh
/// start with no server and no credentials: "Try without a server", the
/// start page with data, Medications, Insights with scores, Log, More, "End
/// demo", and back on the onboarding.
///
/// No hermetic launch argument: the demo is the release path and needs
/// none. `-uitest-skip-bootstrap` only clears what an earlier run left on
/// the simulator, and `-uitest-offline` blocks every request the app could
/// still make outside the demo, so the offline case proves the path needs
/// no network at all.
///
/// With `HL_DEMO_SHOTS` (`TEST_RUNNER_HL_DEMO_SHOTS`) the core steps are
/// also written there as PNG files, for the App Review notes.
final class DemoModeReviewerPathUITest: XCTestCase {
    private var app: XCUIApplication!
    private var language = UITestLanguage.en
    private var shotPrefix = ""

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func test_reviewerPath_en() {
        walkReviewerPath(language: .en, offline: false)
    }

    @MainActor
    func test_reviewerPath_de() {
        walkReviewerPath(language: .de, offline: false)
    }

    @MainActor
    func test_reviewerPath_offline() {
        walkReviewerPath(language: .en, offline: true)
    }

    // MARK: - The path

    @MainActor
    private func walkReviewerPath(language: UITestLanguage, offline: Bool) {
        self.language = language
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        shotPrefix = "\(device)-\(language.tag)\(offline ? "-offline" : "")"
        app = XCUIApplication()
        app.launchArguments = language.launchArguments + HermeticAppearance.lightArguments
            + ["-uitest-skip-bootstrap"] + (offline ? ["-uitest-offline"] : [])
        app.launch()

        // 1. Fresh start: the welcome, then the server address step.
        let welcome = app.buttons["onboarding.welcome.cta"]
        XCTAssertTrue(welcome.waitForExistence(timeout: 20), "welcome missing")
        welcome.tap()
        let tryDemo = app.buttons["onboarding.tryDemo"]
        XCTAssertTrue(tryDemo.waitForExistence(timeout: 10), "\"Try without a server\" missing on the server step")
        shot("01-server-step")

        // 2. Try without a server: the start page with data.
        tryDemo.tap()
        let banner = element("demo.banner")
        XCTAssertTrue(banner.waitForExistence(timeout: 30), "the demo did not reach the shell")
        // The assistant consent comes up over the shell, as for every account
        // whose server offers the assistant. The reviewer accepts it, so the
        // prepared assistant texts show.
        let accept = app.buttons.matching(NSPredicate(format: "label IN %@", ["Accept", "Akzeptieren"])).firstMatch
        if accept.waitForExistence(timeout: 10) {
            shot("02a-assistant-consent")
            accept.tap()
            _ = accept.waitForNonExistence(timeout: 5)
        }
        // The start page of server 1.50: the score rings (Home D).
        let scores = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == 'dashboard.scores' OR identifier == 'dashboard.todayHero.scoreRing'"
        )).firstMatch
        XCTAssertTrue(scores.waitForExistence(timeout: 30), "start page without its scores")
        settle(4)
        shot("02-home")

        walkTabs()

        // 6. More: the demo section and its way out.
        XCTAssertTrue(ShellNavigator.select(tab: .more, in: app, timeout: 10), "More tab")
        let end = app.buttons["more.demo.end"]
        XCTAssertTrue(end.waitForExistence(timeout: 10), "\"End demo\" missing in More")
        settle(1)
        shot("07-more")

        // 7. End demo: back on the onboarding, nothing of the demo left.
        end.tap()
        XCTAssertTrue(
            app.buttons["onboarding.welcome.cta"].waitForExistence(timeout: 20)
                || app.buttons["onboarding.tryDemo"].waitForExistence(timeout: 5),
            "ending the demo did not return to the onboarding"
        )
        XCTAssertFalse(element("demo.banner").exists, "demo banner outlived the demo")
        settle(1)
        shot("08-back-in-onboarding")
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Medications, Insights and Log, each with its data.
    @MainActor
    private func walkTabs() {
        // 3. Medications with doses.
        XCTAssertTrue(ShellNavigator.select(tab: .meds, in: app, timeout: 10), "Medications tab")
        let medication = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'medications.card.'")).firstMatch
        XCTAssertTrue(medication.waitForExistence(timeout: 20), "no medication in the demo")
        settle(2)
        shot("03-medications")

        // 4. Insights with scores.
        XCTAssertTrue(ShellNavigator.select(tab: .insights, in: app, timeout: 10), "Insights tab")
        let scoreCard = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'insights.scoreCard.'")).firstMatch
        XCTAssertTrue(scoreCard.waitForExistence(timeout: 30), "Insights without scores")
        settle(3)
        shot("04-insights")
        // A score's own page.
        let readiness = element("insights.scoreCard.READINESS")
        if readiness.exists, readiness.isHittable {
            readiness.tap()
            settle(3)
            shot("04b-score-readiness")
            // The score page is a sheet: its close button, else a pull down.
            let close = app.buttons.matching(NSPredicate(
                format: "identifier == 'hl.sheet.close' OR label IN %@", ["Close", "Schließen"]
            )).firstMatch
            if close.waitForExistence(timeout: 3), close.isHittable { close.tap() } else { dismissSheet() }
            settle(1.5)
        }

        // 5. Log: the capture picker and the measurement form.
        XCTAssertTrue(ShellNavigator.select(tab: .log, in: app, timeout: 10), "Log")
        let measurement = element("capture.picker.row.measurement")
        XCTAssertTrue(measurement.waitForExistence(timeout: 10), "capture picker missing")
        settle(1)
        shot("05-log")
        measurement.tap()
        XCTAssertTrue(element("measure-sheet.recordedAt.picker").waitForExistence(timeout: 10), "measurement form missing")
        settle(1)
        shot("06-log-measurement")
        dismissSheet()
    }

    // MARK: - Helpers

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func settle(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    /// Pulls the sheet down from its grabber.
    private func dismissSheet() {
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        settle(1.5)
        if element("measure-sheet.recordedAt.picker").exists || element("capture.picker.row.measurement").exists {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
            settle(1.5)
        }
    }

    private func shot(_ name: String) {
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "\(shotPrefix)-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["HL_DEMO_SHOTS"], !folder.isEmpty {
            let url = URL(fileURLWithPath: folder).appendingPathComponent("\(shotPrefix)-\(name).png")
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try? screenshot.pngRepresentation.write(to: url)
        }
    }
}
