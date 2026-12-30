import XCTest

/// The series pages of ticket round 2: one head, one hero, one chart with its
/// whole-screen form on a lab marker, an own metric and a nutrient (#251,
/// #266, #267), the energy balance, the sleep stages with the hour axis and
/// the shared legend (#255, #256), the score course with the floating
/// period bar (#254), and the metric page at its full width (#347).
/// Navigation is soft like the rest of the sweep. Only runs when
/// `HL_SWEEP_OUT` is set.
extension QASweepScreenshotsTest {
    func test_52m_a_metricPage() {
        boot()
        openDeepLink("healthlog://insights/blood-pressure")
        settle(6)
        shotPair("52m-blood-pressure")
        scrollDown()
        shot("52m-blood-pressure-chart")
        openDeepLink("healthlog://insights/pulse")
        settle(6)
        shot("52m-pulse")
        for _ in 0 ..< 3 {
            scrollDown()
        }
        shot("52m-pulse-day-curve")
    }

    func test_52m_b_labMarker() {
        boot(extra: ["-uitest-citations"])
        guard openArea("labs"), let opening = openLabMarker() else {
            note("52m: no lab marker")
            return
        }
        settle(2)
        shotPair("52m-lab-marker")
        openChart("52m-lab-marker-full")
        if opening == .pushed { goBack() }
    }

    func test_52m_c_customMetric() {
        boot()
        // The row stands at the end of the kinds.
        guard openArea("measurements"), let own = probe("measurements.picker.customMetrics") else {
            note("52m: no way to the own metrics")
            return
        }
        own.tap()
        settle(2)
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'customMetrics.row.'"))
        guard tap(rows.firstMatch, "own metric") else { return }
        settle(3)
        shotPair("52m-own-metric")
        if tap(element("customMetric.detail.info"), "own metric info") {
            settle(1.5)
            shot("52m-own-metric-info")
            dismissSheet()
        }
        openChart("52m-own-metric-full")
    }

    func test_52m_d_nutrient() {
        boot(extra: ["-uitest-server148"])
        guard openArea("nutrition"), let row = probe("nutrients.row.magnesium") else {
            note("52m: no nutrient row")
            return
        }
        row.tap()
        settle(3)
        shotPair("52m-nutrient")
        if tap(element("nutrients.detail.personalTarget.edit"), "nutrient target") {
            settle(2)
            shot("52m-nutrient-target")
            dismissSheet()
            settle(1)
        }
        openChart("52m-nutrient-full")
    }

    func test_52m_e_energyBalance() {
        boot(extra: ["-uitest-catchup-b"])
        guard openArea("nutrition"), let row = probe("nutrients.energyBalance.row") else {
            note("52m: no energy balance row")
            return
        }
        row.tap()
        settle(3)
        shotPair("52m-energy-balance")
    }

    func test_52m_f_sleepStages() {
        // Catch-up A serves a night with its stages.
        boot(extra: ["-uitest-catchup-a"])
        openDeepLink("healthlog://insights/sleep")
        settle(6)
        let row = element("insights.metric.sleep.hypnogram")
        for _ in 0 ..< 12 where !(row.exists && row.isHittable) {
            scrollDown()
        }
        guard tap(row, "sleep stages") else { return }
        settle(4)
        shotPair("52m-sleep-stages")
        scrollDown()
        shot("52m-sleep-stages-legend")
    }

    func test_52m_g_scoreCourse() {
        boot(extra: ["-uitest-scores", "-uitest-scores-v2", "-hl.server.featureKeys", "insights.score-detail-v2"])
        openDeepLink("healthlog://insights")
        settle(5)
        guard tap(element("insights.scoreCard.READINESS"), "readiness") else { return }
        settle(4)
        shotPair("52m-score-course")
        scrollUpToTop()
        // A tap on a bar chooses its day, beside the scrub of the same plot.
        let card = element("insights.scoreTimeline.card")
        if card.exists {
            card.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.7)).tap()
            settle(3)
            shot("52m-score-tapped-day")
        } else {
            note("52m: no score chart")
        }
        if let all = probe("insights.scoreTimeline.allValues") {
            all.tap()
            settle(2)
            shot("52m-score-all-values")
        } else {
            note("52m: no row to all values")
        }
    }

    /// The legends of the medication and cycle pages beside the charts' own.
    func test_52m_h_legends() {
        boot(extra: ["-uitest-area-meds", "-hl.settings.cycleTracking.optIn", "YES"])
        guard openArea("cycle") else { return }
        answerHealthAccess()
        settle(2)
        shot("52m-cycle-legend")
    }

    /// Opens the chart card of the page on screen by a tap in the middle of
    /// its plot, upright and turned.
    private func openChart(_ name: String) {
        let card = element("chart.card")
        for _ in 0 ..< 6 where !(card.exists && card.isHittable) {
            scrollDown()
        }
        guard card.exists else {
            note("no chart card: \(name)")
            return
        }
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let close = app.buttons["chartDetail.fullscreen.dismiss"]
        guard close.waitForExistence(timeout: 6) else {
            note("the chart did not open: \(name)")
            return
        }
        settle(1.5)
        shot(name)
        XCUIDevice.shared.orientation = .landscapeLeft
        settle(2)
        shot("\(name)-across")
        XCUIDevice.shared.orientation = .portrait
        settle(1.5)
        close.tap()
        settle(1.5)
    }
}
