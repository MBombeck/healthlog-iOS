import XCTest

/// The lists with their detail beside them in a wide window (#339, #340,
/// #341): the readings of one metric before and after a row is chosen, the
/// documents, and the labs in both orders. In a compact window the same taps
/// push the detail. Only runs when `HL_SWEEP_OUT` is set.
extension QASweepScreenshotsTest {
    func test_50_listPanes() {
        boot()
        if openArea("measurements"), tap(element("measurements.picker.row.weight"), "weight row") {
            settle(3)
            shot("50-measurements-weight")
            let rows = app.descendants(matching: .any).matching(identifier: "measurements.list.row")
            if AdaptiveShell.isRegular(app), rows.count > 2, tap(rows.element(boundBy: 2), "third reading") {
                settle(2)
                shot("50-measurements-weight-chosen")
            }
        }

        boot(extra: ["-uitest-lab-doc", "-hl.healthkit.serverVersion", "1.47.0"])
        if openArea("labs") {
            shot("50-labs-type")
            let order = app.segmentedControls.firstMatch.buttons
            if order.count > 1, tap(order.element(boundBy: 1), "chronological order") {
                settle(2)
                shot("50-labs-chronological")
            }
        }
        if openArea("documents") {
            shot("50-documents")
            if tap(app.staticTexts["Laborbefund Oktober"].firstMatch, "document") {
                settle(4)
                shot("50-document-chosen")
            }
        }
    }
}
