import XCTest

/// The surfaces of wave C on iPad and the open Duo: the Insights overview in
/// two columns with its order editor (#348), settings beside their page
/// (#349), the medications' day, labs with the course under the table and
/// the narrow lists (#380), workouts, seizures and the illness journal
/// beside their detail (#269), the coach beside the data (#359). In a
/// compact window the same walks show the phone's pages. Navigation is soft
/// like the rest of the sweep. Only runs when `HL_SWEEP_OUT` is set.
extension QASweepScreenshotsTest {
    func test_52a_insightsColumns() {
        boot()
        tab("sparkles")
        waitFor("insights.page.header.title.overview", 20)
        settle(3)
        shotPair("52-insights-overview")
        scrollUpToTop()
        if tap(element("insights.header.customiseMenu"), "customise overview") {
            settle(2)
            shot("52-insights-order-top")
            if let vitals = deepProbe("settings.insights.section.vitals"), vitals.exists {
                shot("52-insights-order-sections")
            }
        }
    }

    func test_52b_settingsBeside() {
        boot()
        guard openSettings() else { return }
        shot("52-settings-first")
        if tap(element("settings.hub.dashboard"), "appearance") {
            settle(2.5)
            shot("52-settings-appearance")
        }
        leaveDetail(of: "settings.hub.dashboard")
        if let sources = probe("settings.hub.healthScore") {
            sources.tap()
            settle(2.5)
            shot("52-settings-healthscore")
            askBeforeDiscard()
        }
    }

    func test_52c_medicationsDay() {
        boot()
        tab("pills.fill")
        settle(4)
        shotPair("52-meds-day")
    }

    func test_52d_labsBelow() {
        boot(extra: ["-uitest-lab-doc", "-hl.healthkit.serverVersion", "1.47.0"])
        guard openArea("labs") else { return }
        shot("52-labs-first")
        if openLabMarker() != nil {
            settle(2)
            shot("52-labs-chosen")
        }
    }

    func test_52e_workoutsBeside() {
        boot(extra: ["-uitest-workouts150"])
        guard openArea("workouts") else { return }
        shot("52-workouts")
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'workouts.row.'"))
        if rows.count > 1, tap(rows.element(boundBy: 1), "second workout") {
            settle(3)
            shot("52-workouts-chosen")
        }
    }

    func test_52f_seizuresBeside() {
        boot(extra: ["-uitest-wo17"])
        guard openArea("seizures") else { return }
        shotPair("52-seizures")
    }

    func test_52g_illnessBeside() {
        boot(extra: ["-uitest-area-meds", "-uitest-symptom", "-hl.healthkit.serverVersion", "1.50.2"])
        guard openArea("illness") else { return }
        shot("52-illness")
        if tap(app.staticTexts["Influenza"].firstMatch, "second episode") {
            settle(3)
            shot("52-illness-chosen")
        }
        if openListMenu("illness.toolbar.more", beside: "illness.detail.menu") {
            settle(1)
            shot("52-illness-menu")
        }
    }

    func test_52h_coachBeside() {
        bootAcceptingAI(extra: ["-uitest-coach-r", "-uitest-citations"])
        openCoachSheet()
        shot("52-coach-overview")
        // Beside the page a list row stays in reach while the coach is open.
        if AdaptiveShell.isRegular(app), ShellNavigator.select(tab: .meds, in: app) {
            settle(3)
            shot("52-coach-medications")
        }
        // Turned upright and back the coach stays where it opened, with its
        // conversation.
        if display.wantsLandscape == true {
            XCUIDevice.shared.orientation = .portrait
            settle(3)
            shot("52-coach-turned-upright")
            XCUIDevice.shared.orientation = .landscapeLeft
            settle(3)
            shot("52-coach-turned-back")
        }
        if tap(element("hl.sheet.close"), "close the coach") { settle(1) }
        shot("52-coach-closed")
    }

    /// Beside the list a changed page is not swapped without a question.
    private func askBeforeDiscard() {
        guard AdaptiveShell.isRegular(app) else { return }
        let pillar = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH 'settings.healthScore.pillar.'")).firstMatch
        guard pillar.waitForExistence(timeout: 6) else {
            note("52b: no pillar switch")
            return
        }
        pillar.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        settle(1)
        guard tap(element("settings.hub.modules"), "another row") else { return }
        settle(1.5)
        if !app.alerts.firstMatch.exists { note("52b: no question before the change is lost") }
        // The picture clears the question with its first answer, "discard".
        shot("52-settings-discard")
        shot("52-settings-discarded")
    }
}
