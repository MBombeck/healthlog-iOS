import XCTest

/// **Pictures of the server 1.50 setup** (#203, feature key
/// `setup.resolved-state`): the setup flow resumed on the screen the server
/// names, and the "Finish setting up" card with a row of every state, from
/// the invented state of `-uitest-setup150`.
///
/// On request only: writes PNGs into the folder `HL_SHOT_DIR` names (set as
/// `TEST_RUNNER_HL_SHOT_DIR`), each name prefixed with `HL_SHOT_TAG`. Without
/// the folder the walk still runs and checks that the flow and the card stand.
@MainActor
final class SetupShotsTest: XCTestCase {
    private var app = XCUIApplication()

    private nonisolated var shotDirectory: String {
        ProcessInfo.processInfo.environment["HL_SHOT_DIR"] ?? ""
    }

    private nonisolated var shotTag: String {
        ProcessInfo.processInfo.environment["HL_SHOT_TAG"] ?? "shot"
    }

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    func test_flow_light() {
        boot(extra: HermeticAppearance.lightArguments)
        XCTAssertTrue(element("setup.units.system").waitForExistence(timeout: 60), "the flow does not stand on the units screen")
        shot("einrichtung-fortgesetzt-hell")
    }

    func test_flow_dark() {
        boot(extra: [])
        XCTAssertTrue(element("setup.units.system").waitForExistence(timeout: 60), "the flow does not stand on the units screen")
        shot("einrichtung-fortgesetzt-dunkel")
    }

    func test_card_light() {
        boot(extra: ["-uitest-setup150-card"] + HermeticAppearance.lightArguments)
        XCTAssertTrue(element("setup.card.hide").waitForExistence(timeout: 60), "no setup card")
        shot("karte-hell")
        unfoldDone()
        shot("karte-erledigte-hell")
    }

    func test_card_dark() {
        boot(extra: ["-uitest-setup150-card"])
        XCTAssertTrue(element("setup.card.hide").waitForExistence(timeout: 60), "no setup card")
        shot("karte-dunkel")
        unfoldDone()
        shot("karte-erledigte-dunkel")
    }

    func test_profile_light() {
        boot(extra: ["-uitest-setup150-profile"] + HermeticAppearance.lightArguments)
        XCTAssertTrue(element("setup.step.continue").waitForExistence(timeout: 60), "the flow does not stand on the profile screen")
        XCTAssertFalse(element("setup.step.skip").exists, "the profile screen offers a skip")
        shot("profil-hell")
    }

    func test_settingsRow_light() {
        boot(extra: ["-uitest-setup150-settings"] + HermeticAppearance.lightArguments)
        XCTAssertTrue(element("settings.account.showSetupCardRow").waitForExistence(timeout: 60), "no row to show the card again")
        shot("einstellungen-karte-wieder-anzeigen-hell")
    }

    // MARK: - Helpers

    private func unfoldDone() {
        let toggle = element("setup.card.toggleDone")
        guard toggle.exists, toggle.isHittable else { return }
        toggle.tap()
        Thread.sleep(forTimeInterval: 1)
    }

    private func boot(extra: [String]) {
        app = XCUIApplication()
        app.launchArguments = [
            "-AppleLanguages", "(de)", "-AppleLocale", "de_DE",
            "-uitest-hermetic",
            "-uitest-ack-disclaimer",
            "-uitest-disable-biometric-lock",
            "-uitest-setup150"
        ] + extra
        app.launch()
        Thread.sleep(forTimeInterval: 2)
    }

    private func shot(_ name: String) {
        let directory = shotDirectory
        guard !directory.isEmpty else { return }
        Thread.sleep(forTimeInterval: 1)
        let data = XCUIScreen.main.screenshot().pngRepresentation
        let url = URL(fileURLWithPath: directory).appendingPathComponent("\(shotTag)-\(name).png")
        try? data.write(to: url)
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
