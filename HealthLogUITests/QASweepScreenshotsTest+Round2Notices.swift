import XCTest

/// Round 2, the notices: every notice of the start page as the one row
/// (#250) and the blocks of a page while they load or after they failed
/// (#252). Navigation is soft like the rest of the sweep. Only runs when
/// `HL_SWEEP_OUT` is set.
extension QASweepScreenshotsTest {
    /// The Apple Health notice, the relay question and a refused action, one
    /// under the other: one form, one width, one button column.
    func test_52a_homeNotices() {
        boot(extra: [
            "-uitest-relay-offer", "-uitest-relay-refused",
            // Never asked for Apple Health, so its notice stands too.
            "-hl.healthkit.requestedAt.hermetic-user", "false"
        ])
        // Waited for, not scrolled for: all of them stand at the head of Home.
        for kind in ["refused_action", "apple_health"] where !element("dashboard.asks.row.\(kind)").waitForExistence(timeout: 6) {
            note("52a: no notice \(kind)")
        }
        let question = element("dashboard.asks.row.relay_question")
        if !question.waitForExistence(timeout: 6) { note("52a: no relay question") }
        shotPair("52-home-notices")
        if tap(question.buttons["hl.compactAction.primary"], "set up notifications") {
            settle(2)
            shot("52-relay-question-sheet")
        }
    }

    /// A block that did not load: the sentence and "Try again" in the card
    /// that stays, on the pulse page and on a medication.
    func test_52b_failedBlocks() {
        boot(extra: ["-uitest-fail", "/intraday"])
        openDeepLink("healthlog://insights/pulse")
        settle(5)
        if probe("insights.metric.pulse.intraday.retry") != nil {
            shotPair("52-failed-pulse-day")
        } else {
            note("52b: no failed day curve")
        }
        boot(extra: ["-uitest-fail", "/ecg"])
        openDeepLink("healthlog://insights/ecg")
        settle(5)
        shot("52-failed-ecg")
    }
}
