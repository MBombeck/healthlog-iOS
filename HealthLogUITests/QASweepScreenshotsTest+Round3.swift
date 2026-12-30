import XCTest

/// The pages of ticket round 3: a visit added and edited (#279), a
/// medication's plan with the plans before it (#283), the blood pressure
/// week (#308) and a workout's heart rate zones (#372). One look per
/// run, the sweep's own. Only runs when `HL_SWEEP_OUT` is set.
extension QASweepScreenshotsTest {
    func test_53a_visitForms() {
        boot(extra: ["-uitest-visits"])
        guard openArea("visits") else { return }
        settle(2)
        shot("53a-visits-list")
        if tap(app.buttons["visits.toolbar.add"].firstMatch, "add a visit") {
            settle(2)
            shot("53a-visit-new")
            scrollDown()
            scrollDown()
            shot("53a-visit-new-end")
            app.buttons["hl.sheet.close"].firstMatch.tap()
            settle(1.5)
        }
        let row = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'Hautpraxis' OR label BEGINSWITH 'Market Square'")).firstMatch
        guard tap(row, "the booked visit") else { return }
        settle(2)
        shot("53a-visit-detail")
        if tap(element("visits.detail.menu"), "the visit's menu"), tap(element("visits.detail.edit"), "edit the visit") {
            settle(2)
            shot("53a-visit-edit")
        }
    }

    func test_53b_planHistory() {
        boot(extra: ["-uitest-area-meds", "-uitest-med-plus", "-uitest-plan-rows"])
        tab("pills.fill")
        guard let card = probe("medications.card.mkshot-med-lisinopril") else {
            note("53b: medication card not found")
            return
        }
        card.tap()
        settle(3.5)
        shot("53b-plan-detail")
        if let advanced = deepProbe("med.courses.advanced") {
            advanced.tap()
            settle(2.5)
            if deepProbe("med.plan.history") == nil { note("53b: no earlier plans") }
            scrollDown()
            shot("53b-plan-history")
        } else {
            note("53b: no advanced section")
        }
        scrollUpToTop()
        guard app.openMedicationEditFromDetail() else {
            note("53b: Edit not found")
            return
        }
        settle(2)
        for _ in 0 ..< 2 where app.keyboards.firstMatch.exists {
            app.typeText("\n")
            settle(0.8)
        }
        shot("53b-plan-edit")
        if let planRow = deepProbe("med.plan.row.0") {
            shot("53b-plan-edit-rows")
            planRow.tap()
            settle(2)
            shot("53b-plan-row")
        } else {
            note("53b: no plan row in the editor")
        }
    }

    func test_53c_bloodPressureWeek() {
        for state in ["running", "finished"] {
            openBloodPressure("-uitest-bp-week-\(state)")
            if deepProbe("bpWeek.section") == nil { note("53c: no week (\(state))") }
            shot("53c-week-\(state)")
            scrollDown()
            shot("53c-week-\(state)-below")
            app.terminate()
        }
        openBloodPressure("-uitest-bp-week")
        let advanced = app.buttons.matching(NSPredicate(format: "label IN {'Erweitert', 'Advanced'}")).firstMatch
        for _ in 0 ..< 8 where !(advanced.exists && advanced.isHittable) {
            scrollDown()
        }
        _ = tap(advanced, "advanced")
        settle(1)
        guard let start = deepProbe("bpWeek.option.start") else {
            note("53c: no start option")
            shot("53c-week-none")
            return
        }
        shot("53c-week-option")
        start.tap()
        settle(2)
        shot("53c-week-start")
    }

    func test_53d_trainingZones() {
        boot(extra: ["-uitest-catchup-a"])
        guard openArea("workouts") else { return }
        let first = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'workouts.row.'")).firstMatch
        guard first.waitForExistence(timeout: 6) else {
            note("53d: no workout row")
            shot("53d-workouts")
            return
        }
        first.tap()
        settle(3)
        shot("53d-workout-top")
        scrollDown()
        shot("53d-workout-middle")
        scrollDown()
        shot("53d-workout-end")
    }

    private func openBloodPressure(_ argument: String) {
        // The key as the first foreground probe records it; the walk does not wait for it.
        boot(extra: [argument, "-hl.healthkit.serverVersion", "1.51.0", "-hl.server.featureKeys", "measurements.bp-home-week"])
        openDeepLink("healthlog://insights/blood-pressure")
        settle(6)
        // The chart takes a drag in the middle as a scrub.
        scrollColumn = 0.96
    }
}
