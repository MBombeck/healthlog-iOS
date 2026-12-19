import XCTest

/// The questionnaire text from the server, per language: the SCI start page
/// with HealthLog's own translation (note and the centred switch), its first
/// question, the same question after the switch to the English original, and
/// the PHQ-9 start page with its stem and its first question. Runs with the
/// sweep's language, appearance and text size.
extension QASweepScreenshotsTest {
    func test_16w_mentalHealthWording() {
        boot(extra: ["-uitest-area-meds"])
        // A More row on the iPhone, a sidebar section in a regular window.
        guard openArea("mental_wellbeing") else { return }

        if let sci = probe("mentalHealth.choose.sci") {
            sci.tap()
            settle(2)
            shotToEnd("16w-sci-intro")
            if tap(element("mentalHealth.intro.continue"), "SCI start page") {
                settle(1.5)
            }
            shotToEnd("16w-sci-form")
            if let toggle = probe("mentalHealth.wording.toggle") {
                toggle.tap()
                settle(1.5)
                shotToEnd("16w-sci-original")
            } else {
                note("no wording switch on the SCI form (validated in this language)")
            }
            if tap(element("mentalHealth.abort"), "abort SCI") {
                settle(1.5)
            }
        }

        scrollUpToTop()
        guard let phq9 = probe("mentalHealth.choose.phq9") else { return }
        phq9.tap()
        settle(2)
        shotToEnd("16w-phq9-intro")
        if tap(element("mentalHealth.intro.continue"), "PHQ-9 start page") {
            settle(1.5)
        }
        shotToEnd("16w-phq9-form")
    }
}
