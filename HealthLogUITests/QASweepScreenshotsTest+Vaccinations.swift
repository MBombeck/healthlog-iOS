import XCTest

/// The vaccinations (HealthLog#2057, `-uitest-vaccinations`): the list, the
/// flu shot with lot, batch expiry and practice (beside the list in a wide
/// window), the edit sheet with "Advanced" open (the dose has a site), and the add sheet, each dark
/// and light. Only runs when `HL_SWEEP_OUT` is set.
extension QASweepScreenshotsTest {
    func test_45_vaccinations() {
        for (look, arguments) in [("dark", [String]()), ("light", HermeticAppearance.lightArguments)] {
            boot(extra: arguments + ["-uitest-vaccinations"])
            guard openArea("vaccinations") else { return }
            settle(2)
            let row = app.descendants(matching: .any).matching(identifier: "vaccinations.list.row").firstMatch
            if !row.waitForExistence(timeout: 8) {
                note("45: no vaccination rows (\(look))")
            }
            shot("45-vaccinations-list-\(look)")
            if tap(row, "first dose") {
                settle(2)
                shot("45-vaccinations-detail-\(look)")
                if tap(element("vaccinations.detail.menu"), "dose menu") {
                    settle(1)
                    if tap(element("vaccinations.detail.edit"), "edit") {
                        settle(2)
                        shot("45-vaccinations-edit-\(look)")
                        // The flu shot has a site, so "Advanced" opens by itself.
                        app.swipeUp()
                        settle(1)
                        app.swipeUp()
                        settle(1)
                        shot("45-vaccinations-edit-advanced-\(look)")
                        app.navigationBars.buttons.firstMatch.tap()
                        settle(1.5)
                    }
                }
                if !AdaptiveShell.isRegular(app) {
                    app.navigationBars.buttons.firstMatch.tap()
                    settle(1.5)
                }
            }
            if tap(element("vaccinations.toolbar.add"), "add dose") {
                settle(2)
                shot("45-vaccinations-add-\(look)")
            }
        }
    }
}
