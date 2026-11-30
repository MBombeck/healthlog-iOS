import XCTest

/// Imaging exams on a 1.50 server (#203, `-uitest-imaging`): the list,
/// one exam (beside the list in a wide window), the edit sheet and the add
/// sheet, each dark and light. Only runs when `HL_SWEEP_OUT` is set.
extension QASweepScreenshotsTest {
    func test_43_imaging() {
        for (look, arguments) in [("dark", [String]()), ("light", HermeticAppearance.lightArguments)] {
            // The feature key also as an argument: the version probe may not have
            // run when More is drawn (the workouts walk does the same).
            boot(extra: arguments + ["-uitest-imaging", "-hl.server.featureKeys", #""records.imaging""#])
            guard openArea("imaging") else { return }
            settle(2)
            let rows = app.buttons.matching(identifier: "imaging.list.row")
            if !rows.firstMatch.waitForExistence(timeout: 8),
               !app.descendants(matching: .any)["imaging.list.row"].firstMatch.waitForExistence(timeout: 2)
            {
                note("43: no exam rows (\(look))")
            }
            shot("43-imaging-list-\(look)")

            let row = app.descendants(matching: .any).matching(identifier: "imaging.list.row").firstMatch
            if tap(row, "first exam") {
                settle(2)
                shot("43-imaging-detail-\(look)")
                if tap(element("imaging.detail.menu"), "exam menu") {
                    settle(1)
                    if tap(element("imaging.detail.edit"), "edit") {
                        settle(2)
                        shot("43-imaging-edit-\(look)")
                        app.swipeUp()
                        settle(1)
                        shot("43-imaging-edit-files-\(look)")
                        app.navigationBars.buttons.firstMatch.tap()
                        settle(1.5)
                    }
                }
                // Back to the list on a phone (beside it on a wide window
                // the list's bar already holds the plus).
                if !AdaptiveShell.isRegular(app) {
                    app.navigationBars.buttons.firstMatch.tap()
                    settle(1.5)
                }
            }
            if tap(element("imaging.toolbar.add"), "add exam") {
                settle(2)
                shot("43-imaging-add-\(look)")
            }
        }
    }
}
