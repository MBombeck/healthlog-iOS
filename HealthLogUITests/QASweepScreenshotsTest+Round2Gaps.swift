import XCTest

/// The surfaces of ticket round 2, the small gaps: side effects on a
/// medication outside the GLP-1 class (#302), the sign-in's end as an ask
/// row (#307), the row for new Apple Health types (#374, #377), the marker of a scanned row (#362).
/// Navigation is soft like the rest of the sweep. Only runs when `HL_SWEEP_OUT` is set.
extension QASweepScreenshotsTest {
    func test_52a_sideEffectsForEveryMedication() {
        boot(extra: ["-uitest-area-meds"])
        tab("pills.fill")
        guard tap(element("medications.card.mkshot-med-lisinopril"), "Lisinopril card") else { return }
        settle(3)
        let add = element("glp1.sideEffect.add")
        for _ in 0 ..< 10 where !(add.exists && add.isHittable) {
            scrollDown()
        }
        shot("52-side-effects-empty")
        guard tap(add, "log side effect") else { return }
        settle(2)
        shotPair("52-side-effects-sheet")
        if tap(app.navigationBars.buttons["glp1.sheet.save"], "save side effect") {
            settle(2)
            shot("52-side-effects-logged")
        }
    }

    func test_52b_signInEnding() {
        boot(extra: ["-uitest-session-ending"])
        if !element("dashboard.asks.row.session_ending").waitForExistence(timeout: 8) { note("52b: no sign-in notice") }
        shotPair("52-sign-in-ending")
    }

    func test_52c_newHealthTypes() {
        boot(extra: ["-uitest-health-new-types"])
        if !element("dashboard.asks.row.health_new_types").waitForExistence(timeout: 8) { note("52c: no new-types row") }
        shotPair("52-health-new-types")
    }

    func test_52d_labScanMarker() {
        boot(extra: ["-uitest-lab-ocr", "-uitest-lab-ocr-review"])
        guard openArea("labs"), tap(element("labs.toolbar.more"), "labs more"),
              tap(element("labs.menu.scan"), "scan report") else { return }
        settle(3)
        let marker = element("labs.scan.review.marker")
        for _ in 0 ..< 4 where !(marker.exists && marker.isHittable) {
            scrollDown()
        }
        shot("52-lab-scan-row")
        if tap(marker, "marker of the row") {
            settle(2)
            shotPair("52-lab-scan-markers")
        }
    }
}
