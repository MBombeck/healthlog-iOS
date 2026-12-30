import XCTest

/// The surfaces of ticket round 1: the refused notification action above the
/// ask card, the emergency data card (#280), the setup's address step
/// with paste and scan unfolded (#314), the vaccination form with its
/// booster reminder (#292), the person's symptom list (#285), the
/// timeline with its plus (#288) and the calendar row of the cycle
/// settings (#287). Navigation is soft like the rest of the sweep. Only
/// runs when `HL_SWEEP_OUT` is set.
extension QASweepScreenshotsTest {
    func test_51a_refusedAction() {
        boot(extra: [
            "-uitest-scores", "-uitest-home-d", "-uitest-relay-refused",
            "-hl.server.featureKeys", #""daily.asks\ndaily.morning\ndaily.scores-short-labels""#
        ])
        if !element("dashboard.asks.row.refused_action").waitForExistence(timeout: 8) { note("51a: no refused-action card") }
        shotPair("51-refused-action")
    }

    func test_51b_emergencyData() {
        boot()
        guard openArea("about_me") else { return }
        guard probe("aboutMe.emergencyProfile.edit") != nil else {
            note("51b: emergency data card not reached")
            return
        }
        shot("51-emergency-card")
        if tap(element("aboutMe.emergencyProfile.edit"), "edit emergency data") {
            settle(2)
            shotPair("51-emergency-edit")
        }
    }

    func test_51c_addressFromLink() {
        app = XCUIApplication()
        app.launchArguments = baseArguments + ["-uitest-skip-bootstrap"]
            + (isLightAppearance ? HermeticAppearance.lightArguments : [])
        app.launch()
        guard tap(app.buttons["onboarding.welcome.cta"], "welcome button", timeout: 20) else { return }
        settle(2)
        dropKeyboard()
        shot("51-address-folded")
        if tap(app.buttons["onboarding.serverurl.link"], "paste or scan link") {
            settle(2)
            shot("51-address-link")
        }
    }

    func test_51d_vaccinationBooster() {
        boot(extra: ["-uitest-vaccinations"])
        guard openArea("vaccinations"), tap(element("vaccinations.toolbar.add"), "add dose") else { return }
        settle(2)
        if tap(element("vaccinations.field.vaccine"), "vaccine field") {
            settle(1.5)
            shot("51-vaccination-choices")
            // A vaccine with a usual interval, so the form offers the reminder.
            let choice = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'FSME'")).firstMatch
            _ = tap(choice, "FSME")
            settle(1.5)
        }
        shot("51-vaccination-form")
        let booster = app.switches["vaccinations.field.booster"].firstMatch
        for _ in 0 ..< 3 where !(booster.exists && booster.isHittable) {
            scrollDown()
        }
        if booster.exists {
            // The row carries the identifier, the switch inside takes the tap.
            booster.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            settle(1.5)
        } else {
            note("51d: no booster switch")
        }
        shot("51-vaccination-booster")
    }

    func test_51e_symptomList() {
        boot(extra: ["-uitest-area-meds", "-uitest-symptom", "-hl.healthkit.serverVersion", "1.50.2"])
        guard openArea("illness"), openListMenu("illness.toolbar.more", beside: "illness.detail.menu") else { return }
        settle(1)
        shot("51-illness-menu")
        if tap(element("illness.toolbar.symptoms"), "your symptoms") {
            settle(3)
            shotPair("51-symptoms")
        }
    }

    func test_51f_timelinePlus() {
        boot(extra: [
            "-uitest-timeline",
            "-hl.healthkit.serverVersion", "1.50.2",
            "-hl.healthkit.rmssdReadRequested.hermetic-user", "true",
            "-hl.healthkit.waistReadRequested.hermetic-user", "true"
        ])
        openDeepLink("healthlog://timeline")
        settle(6)
        app.revealTimelineControls()
        settle(1)
        shot("51-timeline-across")
        // Let the bar step aside first: one about to fade is gone at the tap.
        // Tapped at its centre, as in the timeline walk: an app that turned
        // itself leaves the test's idea of hittable behind.
        settle(7)
        let plusIdentifier = "timeline.across.addLifeEvent"
        if app.revealTimelineControls(waitingFor: plusIdentifier) {
            app.buttons[plusIdentifier].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            settle(2)
            shot("51-life-event")
            dismissSheet()
            settle(1)
        } else {
            note("51f: no plus on the turned timeline")
        }
        if let gaps = probe("timeline.gaps") {
            gaps.tap()
            settle(1.5)
            scrollDown()
            shot("51-timeline-gaps")
        } else {
            note("51f: no gaps link")
        }
    }

    func test_51g_cycleCalendarRow() {
        boot(extra: ["-uitest-area-meds", "-hl.settings.cycleTracking.optIn", "YES"])
        for _ in 0 ..< 4 {
            answerHealthAccess()
            settle(1.5)
        }
        guard openArea("cycle") else { return }
        answerHealthAccess()
        if tap(element("cycle.home.advancedSettings"), "cycle settings") {
            settle(2)
            guard probe("cycle.settings.calendar") != nil else {
                note("51g: no calendar row")
                return
            }
            shot("51-cycle-calendar-row")
        }
    }
}
