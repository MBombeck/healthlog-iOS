import XCTest

/// The workouts page on a 1.50 server (#203, `-uitest-workouts150`): the
/// summary on top with the served change, the sport filter from the
/// server's vocabulary and the page setting with the summary switch, each
/// dark and light; then the same rows from a server without the keys (the
/// page as before). Only runs when `HL_SWEEP_OUT` is set.
extension QASweepScreenshotsTest {
    func test_40_workouts150() {
        for (look, arguments) in [("dark", [String]()), ("light", HermeticAppearance.lightArguments)] {
            boot(extra: arguments + [
                Workouts150Sweep.argument,
                "-hl.server.featureKeys", Workouts150Sweep.keys
            ])
            guard openArea("workouts") else { return }
            settle(2)
            if !element("workouts.summary").waitForExistence(timeout: 8) {
                note("40: summary not shown (\(look))")
            }
            shot("40-workouts150-\(look)")

            if tap(element("workouts.settings"), "workouts settings menu") {
                settle(1.5)
                shot("40-workouts150-settings-\(look)")
                let toggle = app.buttons["workouts.settings.summary"].firstMatch
                if toggle.waitForExistence(timeout: 3) {
                    toggle.tap()
                    settle(2)
                    if element("workouts.summary").exists { note("40: summary still shown after the switch (\(look))") }
                    shot("40-workouts150-summary-off-\(look)")
                    // Back on, so the next look starts as the server keeps it.
                    if tap(element("workouts.settings"), "workouts settings menu again") {
                        settle(1)
                        app.buttons["workouts.settings.summary"].firstMatch.tap()
                        settle(1.5)
                    }
                } else {
                    dismissMenu()
                }
            }

            if tap(element("workouts.filter"), "workouts sport filter") {
                settle(1.5)
                shot("40-workouts150-filter-\(look)")
                dismissMenu()
            }
        }
        boot(extra: [Workouts150Sweep.argument, Workouts150Sweep.noKeysArgument])
        guard openArea("workouts") else { return }
        settle(2)
        if element("workouts.summary").exists { note("40: summary shown without the keys") }
        shot("40-workouts150-nokeys-dark")
    }

    private func dismissMenu() {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        settle(1)
    }
}

private enum Workouts150Sweep {
    static let argument = "-uitest-workouts150"
    static let noKeysArgument = "-uitest-workouts150-nokeys"
    /// A quoted plist string: the argument domain turns `\n` into the
    /// newline ``ServerFeatureKeys`` splits on.
    static let keys = #""activity.calendar-change\nsettings.workouts-summary-layout\nworkouts.list-vocabulary""#
}
