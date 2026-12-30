import XCTest

/// **The award matrix** (#350): the twelve screens every display is held
/// against, one case per screen, named by its number so the contact sheets
/// keep the order. `scripts/award-matrix.py` runs them on nine surfaces,
/// checks the pictures and lays the sheets. In a wide window a list stands
/// beside its detail, on the phone the same tap pushes it.
///
/// Unlike the sweep, a case fails when it does not reach its screen: a
/// picture that is missing, or shows another page, would pass for a clean one.
///
/// A display tagged `-thin` shows the account with two rings and three tiles.
/// Only runs when `HL_SWEEP_OUT` is set.
extension QASweepScreenshotsTest {
    /// Brings the window to the pose or the width the display names; a tag
    /// that names neither leaves it as it is. A window that does not get
    /// there fails the case: its picture would stand under the wrong name.
    func bringWindowToDisplay() {
        let step: WindowGeometry.Step
        switch (display.pose, display.windowWidth) {
        case (.folded?, _): step = .fold
        case (.flat?, _): step = .open
        case (.book?, _): step = .book
        case let (nil, width?): step = .width(CGFloat(width))
        case (nil, nil): return
        }
        WindowGeometry.foldFile = record.map { FoldFile(folder: $0.folder) }
        guard !WindowGeometry.apply(step, to: app) else { return }
        let width = Int(AdaptiveShell.windowFrame(in: app).width)
        note("the window did not reach \(step): \(width) pt")
        XCTFail("the window did not reach \(step), it is \(width) pt wide (HL_GEOMETRY_DIR names the operator's folder)")
    }

    /// Taps `target`, scrolling to it where a large text size pushed it below
    /// the window; a tap that does not land fails the case.
    private func reach(_ target: XCUIElement, _ what: String) -> Bool {
        _ = target.waitForExistence(timeout: 8)
        for _ in 0 ..< 8 where !(target.exists && target.isHittable) {
            scrollDown()
        }
        if tap(target, what, timeout: 1) { return true }
        XCTFail("\(what) was not reached")
        return false
    }

    /// Waits until `identifier` stands inside the window. The pager keeps
    /// pages beside the one on screen, so existing alone says nothing.
    private func arrive(at identifier: String, _ timeout: TimeInterval = 30) -> Bool {
        let target = element(identifier)
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if target.exists {
                let (window, frame) = (AdaptiveShell.windowFrame(in: app), target.frame)
                if !frame.isEmpty, window.contains(CGPoint(x: frame.midX, y: frame.midY)) { return true }
            }
            settle(0.5)
        } while Date() < deadline
        note("not on screen: \(identifier)")
        XCTFail("\(identifier) did not come on screen")
        return false
    }

    // MARK: - The twelve screens

    func test_60_01_home() {
        let keys = #""daily.asks\ndaily.morning\ndaily.scores-short-labels\ndashboard.hero-rings""#
        boot(extra: [
            "-uitest-scores", "-uitest-home-d", "-uitest-tilerow",
            "-uitest-hero-rings", display.isThin ? "2" : "3",
            "-hl.server.featureKeys", keys
        ] + (display.isThin ? ["-uitest-tilerow-thin"] : []))
        settle(4)
        shotPair("01-home")
    }

    func test_60_02_insights() {
        boot()
        tab("sparkles")
        guard arrive(at: "insights.page.header.title.overview") else { return }
        settle(3)
        shotPair("02-insights")
    }

    func test_60_03_bloodPressure() {
        metricPage("blood-pressure", "bloodPressure", as: "03-blood-pressure")
    }

    func test_60_04_sleep() {
        metricPage("sleep", "sleep", as: "04-sleep")
    }

    func test_60_05_medications() {
        boot(extra: ["-uitest-area-meds"])
        tab("pills.fill")
        settle(2)
        shot("05-medications")
        guard reach(element("medications.card.mkshot-med-lisinopril"), "medication card") else { return }
        settle(3.5)
        shot("05-medications-detail")
    }

    func test_60_06_measurements() {
        boot()
        guard openArea("measurements") else { return }
        shot("06-measurements")
        guard reach(element("measurements.picker.row.weight"), "weight row") else { return }
        settle(3)
        shot("06-measurements-weight")
    }

    func test_60_07_labs() {
        boot(extra: ["-uitest-lab-doc", "-hl.healthkit.serverVersion", "1.47.0"])
        guard openArea("labs") else { return }
        shot("07-labs-type")
        let order = app.segmentedControls.firstMatch.buttons
        guard reach(order.element(boundBy: 1), "chronological order") else { return }
        settle(2)
        shot("07-labs-chronological")
    }

    func test_60_08_visits() {
        boot(extra: ["-uitest-visits"])
        guard openArea("visits") else { return }
        shot("08-visits")
        guard reach(element("visits.list.row"), "first visit") else { return }
        settle(2.5)
        shot("08-visits-detail")
    }

    func test_60_09_documents() {
        boot(extra: ["-uitest-lab-doc", "-hl.healthkit.serverVersion", "1.47.0"])
        guard openArea("documents") else { return }
        shot("09-documents")
        guard reach(app.staticTexts["Laborbefund Oktober"].firstMatch, "document") else { return }
        settle(4)
        shot("09-documents-detail")
    }

    func test_60_10_settings() {
        boot()
        guard openSettings() else { return }
        shot("10-settings")
        guard reach(element("settings.hub.dashboard"), "appearance") else { return }
        settle(2.5)
        shot("10-settings-appearance")
    }

    /// Signed out, so this case starts the app itself.
    func test_60_11_onboarding() {
        app = XCUIApplication()
        app.launchArguments = baseArguments + ["-uitest-skip-bootstrap"]
        if isLightAppearance { app.launchArguments += HermeticAppearance.lightArguments }
        if isXXL { app.launchArguments += ["-UIPreferredContentSizeCategoryName", xxlCategory] }
        app.launch()
        let start = app.buttons["onboarding.welcome.cta"]
        XCTAssertTrue(start.waitForExistence(timeout: 30), "the welcome page did not come up")
        bringWindowToDisplay()
        settle(2)
        shot("11-onboarding-welcome")
        start.tap()
        // Existing is enough: with large text the field stands below the window.
        XCTAssertTrue(element("onboarding.serverCustom").waitForExistence(timeout: 30), "the server page did not come up")
        settle(1.5)
        shot("11-onboarding-server")
    }

    func test_60_12_capture() {
        boot()
        guard tapLogTab() else { return XCTFail("the Log tab was not reached") }
        settle(2)
        shot("12-capture")
        guard reach(element("capture.picker.row.measurement"), "measurement") else { return }
        settle(2.5)
        shot("12-capture-measurement")
    }

    private func metricPage(_ slug: String, _ kind: String, as name: String) {
        boot()
        scrollColumn = 0.97 // Past the chart's scrub.
        openDeepLink("healthlog://insights/\(slug)")
        guard arrive(at: "insights.page.header.title.\(kind)") else { return }
        settle(5)
        shotPair(name)
    }
}
