import XCTest

/// **The App Store pictures of 1.7** (raw frames for
/// `scripts/appstore-screenshots/compose.py`). Hermetic world, server 1.50
/// keys where a surface needs them, the sweep's language, display and
/// appearance. Each case boots its own world and writes one or two
/// `store-<n>-<motif>.png`. Run with `HL_SWEEP_OUT`, `HL_SWEEP_LANG`,
/// `HL_SWEEP_DISPLAY` (`iphone` or `ipad13-portrait`), and `HL_SWEEP_TZ` when
/// the capture runs after 20:00 (the fixture's evening dose then reads as late).
extension QASweepScreenshotsTest {
    /// Home D as the web's start page: three rings, the tiles, the charts.
    private static let homeKeys = #""daily.asks\ndaily.morning\ndaily.scores-short-labels""#
    private static let workoutKeys =
        #""activity.calendar-change\nsettings.workouts-summary-layout\nworkouts.list-vocabulary""#

    private func bootHome(extra: [String] = []) {
        boot(extra: [
            "-uitest-scores", "-uitest-home-d", "-uitest-tilerow", "-uitest-tilerow-store",
            "-hl.server.featureKeys", Self.homeKeys
        ] + extra)
    }

    func test_store17_1_home() {
        bootHome()
        // On the iPad the start page stands beside the open sidebar.
        if AdaptiveShell.isRegular(app), !ShellNavigator.sidebarIsOpen(in: app) {
            _ = ShellNavigator.toggleSidebar(in: app)
            settle(1.5)
        }
        // Let the rings finish drawing their bands.
        settle(8)
        shot("store-1-home-top")
        // The rings at the top, the tiles and their charts below.
        bringToTop("dashboard.scores", y: AdaptiveShell.isRegular(app) ? 90 : 62)
        settle(3)
        shot("store-1-home")
        // A ring sometimes stands without its arc when the shot is taken
        // (its draw-in animation restarted by a late reload). Three more
        // takes after leaving and re-entering Home; the composer keeps the
        // take with the most colour in it.
        for take in ["b", "c", "d"] {
            tab("pills.fill")
            settle(2)
            tab("house.fill")
            settle(2)
            // Pull to refresh: a fresh digest instead of the cached one.
            let window = app.windows.firstMatch
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.25))
                .press(forDuration: 0.1, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.75)))
            settle(6)
            bringToTop("dashboard.scores", y: AdaptiveShell.isRegular(app) ? 90 : 62)
            settle(3)
            shot("store-1-home-\(take)")
        }
    }

    /// Drags the page until the element's top edge stands at `y` points.
    private func bringToTop(_ identifier: String, y targetY: CGFloat) {
        let target = element(identifier)
        guard target.waitForExistence(timeout: 8) else {
            note("store: \(identifier) not found")
            return
        }
        let window = app.windows.firstMatch
        var lastY = CGFloat.infinity
        for _ in 0 ..< 6 {
            let minY = target.frame.minY
            let delta = minY - targetY
            if abs(delta) < 3 || abs(minY - lastY) < 1 { break }
            lastY = minY
            // From low on the right edge, away from charts that take a drag
            // as a scrub.
            let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: delta > 0 ? 0.85 : 0.3))
            let end = start.withOffset(CGVector(dx: 0, dy: -delta))
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: 150, thenHoldForDuration: 0.6)
            settle(1.5)
        }
        settle(1)
    }

    func test_store17_2_readiness() {
        boot(extra: [
            "-uitest-scores", "-uitest-scores-v2",
            "-hl.server.featureKeys", #""insights.score-detail-v2""#
        ])
        guard ShellNavigator.select(symbol: "sparkles", in: app, timeout: 10) else {
            note("store 2: no Insights tab")
            return
        }
        _ = element("insights.page.header.title.overview").waitForExistence(timeout: 30)
        settle(5)
        let card = element("insights.scoreCard.READINESS")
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
        guard tap(card, "readiness tile") else { return }
        settle(4)
        if !element("insights.scoreTimeline.READINESS").waitForExistence(timeout: 10) {
            note("store 2: the readiness page did not open")
        }
        settle(2)
        shot("store-2-readiness")
    }

    func test_store17_3_medications() {
        // The adherence fetch of one launch now and then never settles; a
        // fresh launch asks again.
        for launch in 0 ..< 3 {
            if launch > 0 {
                note("store 3: relaunch \(launch) for the adherence")
                app.terminate()
            }
            if medicationsShot() { return }
        }
        XCTFail("store 3: adherence placeholder still on screen")
    }

    private func medicationsShot() -> Bool {
        boot()
        tab("pills.fill")
        // The 30-day adherence loads after the list: wait it out, the
        // first seconds show its placeholder bar.
        let skeleton = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'medications.card.compliance.skeleton.'")).firstMatch
        for attempt in 0 ..< 2 {
            settle(8)
            if !skeleton.exists { break }
            // Still in flight: leave the tab and come back, which asks again.
            note("store 3: adherence still loading (attempt \(attempt))")
            tab("house.fill")
            settle(2)
            tab("pills.fill")
        }
        if skeleton.exists { return false }
        settle(2)
        shot("store-3-medications")
        return true
    }

    func test_store17_4_timeline() {
        boot(extra: [
            "-uitest-timeline",
            "-hl.healthkit.serverVersion", "1.47.1",
            "-hl.healthkit.rmssdReadRequested.hermetic-user", "true",
            "-hl.healthkit.waistReadRequested.hermetic-user", "true",
            "-timeline.values",
            #"("BLOOD_PRESSURE_SYS","BLOOD_PRESSURE_DIA","WEIGHT","RESTING_HEART_RATE","SLEEP_DURATION","symptom:sd_headache")"#
        ])
        openDeepLink("healthlog://timeline")
        let inCover = app.buttons["timeline.across.close"].waitForExistence(timeout: 8)
        settle(6)
        if inCover {
            // The store set is upright: hold the phone upright, the board
            // follows; then let the bar step aside.
            XCUIDevice.shared.orientation = .landscapeLeft
            settle(2)
            XCUIDevice.shared.orientation = .portrait
            settle(8)
        }
        shot("store-4-timeline")
    }

    func test_store17_5_imaging() {
        boot(extra: ["-uitest-imaging", "-hl.server.featureKeys", #""records.imaging""#])
        guard openArea("imaging") else { return }
        settle(2)
        let row = app.descendants(matching: .any).matching(identifier: "imaging.list.row").firstMatch
        if AdaptiveShell.isRegular(app) {
            if row.waitForExistence(timeout: 8) { row.tap() }
            settle(3)
            shot("store-5-imaging")
        } else {
            shot("store-5-imaging-list")
            if tap(row, "first exam") {
                settle(3)
                shot("store-5-imaging")
            }
        }
    }

    func test_store17_6_labs() {
        boot(extra: ["-uitest-lab-doc", "-uitest-wo17", "-hl.healthkit.serverVersion", "1.48.0"])
        guard openArea("labs") else { return }
        settle(3)
        if AdaptiveShell.isRegular(app), !ShellNavigator.sidebarIsOpen(in: app) {
            _ = ShellNavigator.toggleSidebar(in: app)
            settle(1.5)
        }
        shot("store-6-labs")
        let marker = app.buttons.matching(NSPredicate(format: "identifier == 'labs.byType.item'")).firstMatch
        if tap(marker, "first lab marker") {
            settle(3)
            shot("store-6-labs-marker")
        }
    }

    func test_store17_7_insights() {
        boot(extra: ["-uitest-scores"])
        guard ShellNavigator.select(symbol: "sparkles", in: app, timeout: 10) else {
            note("store 7: no Insights tab")
            return
        }
        _ = element("insights.page.header.title.overview").waitForExistence(timeout: 30)
        settle(6)
        shot("store-7-insights")
    }

    /// One calm course: the weight page of Insights.
    func test_store17_9_weight() {
        boot()
        openDeepLink("healthlog://insights/weight")
        settle(8)
        let page = app.scrollViews.matching(identifier: "insights.page.weight").firstMatch
        for _ in 0 ..< 12 where page.exists && abs(page.frame.minX) > 50 {
            if page.frame.minX > 0 { app.swipeLeft() } else { app.swipeRight() }
            settle(1)
        }
        settle(3)
        shot("store-9-weight")
    }

    /// Sharing with the doctor: More, the share glyph, everything chosen.
    func test_store17_5b_share() {
        boot()
        guard openMore(), tap(app.buttons["more.toolbar.share"], "share glyph") else { return }
        let produce = app.descendants(matching: .any)["sharing.unified.produce"]
        if !produce.waitForExistence(timeout: 15) { note("store 10: sharing did not hydrate") }
        let selectAll = app.descendants(matching: .any)["sharing.unified.selectAll"]
        if selectAll.waitForExistence(timeout: 4), selectAll.isHittable {
            selectAll.tap()
        }
        settle(4)
        shot("store-10-share")
    }

    func test_store17_8_workouts() {
        boot(extra: ["-uitest-workouts150", "-hl.server.featureKeys", Self.workoutKeys])
        guard openArea("workouts") else { return }
        settle(3)
        shot("store-8-workouts")
        let first = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'workouts.row.'")).firstMatch
        if tap(first, "first workout") {
            settle(3)
            shot("store-8-workout-detail")
        }
    }
}
