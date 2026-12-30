import XCTest

/// The widgets where the person sees them: placed on the Home Screen of the
/// simulator, out of the snapshot the app wrote. A picture run, not a gate;
/// only runs when `HL_SWEEP_OUT` is set, on a simulator of its own (it
/// rearranges the Home Screen).
///
/// `test_1_placeRings` puts the small "My rings" down, `test_2_afterUpdate`
/// photographs what stands there. Between the two another build can be
/// installed over the app, which is how an update meets a placed widget.
/// The two `...InTheQueue` cases start the app without its fixture world: the
/// session and a reading that waits have to be there on both sides of the
/// update.
@MainActor
final class WidgetPlacementShotsTest: XCTestCase {
    private nonisolated static let env = ProcessInfo.processInfo.environment
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private var folder: URL {
        URL(fileURLWithPath: Self.env["HL_SWEEP_OUT"] ?? "", isDirectory: true)
    }

    override func setUpWithError() throws {
        try XCTSkipIf((Self.env["HL_SWEEP_OUT"] ?? "").isEmpty, "HL_SWEEP_OUT not set: the widget pictures only run on request")
        continueAfterFailure = false
    }

    func test_1_placeRings() throws {
        writeSnapshot()
        try place(page: Int(Self.env["HL_WIDGET_PAGE"] ?? "") ?? 0)
        shot("placed")
    }

    /// Before the update: a reading typed without a server waits.
    func test_1_putsAReadingInTheQueue() {
        writeSnapshot()
        let app = launchAsInstalled()
        XCTAssertTrue(app.staticTexts["dashboard.greeting"].waitForExistence(timeout: 60), "not signed in")
        XCTAssertTrue(ShellNavigator.select(tab: .log, in: app, timeout: 10), "Log")
        let row = app.descendants(matching: .any)["capture.picker.row.measurement"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no capture picker")
        row.tap()
        let weight = app.descendants(matching: .any)["measure-sheet.recent-row.weight"].firstMatch
        XCTAssertTrue(weight.waitForExistence(timeout: 10), "no weight to log")
        weight.tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no value field")
        field.tap()
        field.typeText("71")
        shot("queue-typed")
        let save = app.buttons.matching(NSPredicate(format: "label IN %@", ["Sichern", "Speichern", "Save"])).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5), "nothing to save with")
        save.tap()
        settle(8)
        shot("queue-before")
    }

    /// Before the update: a medication archived without a server waits. Builds
    /// up to 1.7.3 queued a delete for it, which the next build must send as an
    /// archiving (the request log of `test_3_sendsTheQueue` says which it was).
    func test_1_putsAnArchivingInTheQueue() {
        let app = launchAsInstalled()
        XCTAssertTrue(app.staticTexts["dashboard.greeting"].waitForExistence(timeout: 60), "not signed in")
        XCTAssertTrue(ShellNavigator.select(tab: .meds, in: app, timeout: 10), "medications")
        let card = app.descendants(matching: .any)["medications.card.mkshot-med-lisinopril"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), "the medication is not on the page")
        card.press(forDuration: 1.5)
        let archive = NSPredicate(format: "label IN %@", ["Archivieren", "Archive"])
        let item = app.buttons.matching(archive).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10), "nothing to archive with")
        item.tap()
        let confirm = app.alerts.buttons.matching(archive).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "no question before archiving")
        confirm.tap()
        settle(8)
        shot("archived-offline")
    }

    /// After the update: still signed in, and the start leaves the queue alone.
    func test_2_keepsTheSessionAndTheQueue() {
        let app = launchAsInstalled()
        XCTAssertTrue(app.staticTexts["dashboard.greeting"].waitForExistence(timeout: 60), "the update signed out")
        settle(6)
        shot("queue-after")
    }

    /// The fixture server answers the updated app under the old session, so the
    /// request log says what became of each waiting row.
    func test_3_sendsTheQueue() {
        let app = launchAsInstalled(extra: ["-uitest-hermetic", "-uitest-keep-session", "-uitest-marketing", "-uitest-sweep"])
        XCTAssertTrue(app.staticTexts["dashboard.greeting"].waitForExistence(timeout: 60), "the update signed out")
        settle(15)
        shot("queue-sent")
    }

    func test_2_afterUpdate() {
        writeSnapshot()
        XCUIDevice.shared.press(.home)
        settle(6)
        shot("after-update")
    }

    /// The app as a person starts it: no fixture world, the address of the
    /// signed-in server does not answer.
    private func launchAsInstalled(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = UITestLanguage.de.launchArguments + ["-uitest-ack-disclaimer", "-uitest-disable-biometric-lock"] + extra
        app.launch()
        return app
    }

    /// The hermetic app signs in on its second start and writes the snapshot.
    private func writeSnapshot() {
        for _ in 0 ..< 2 {
            let app = XCUIApplication()
            app.launchArguments = UITestLanguage.de.launchArguments + [
                "-uitest-hermetic", "-uitest-ack-disclaimer", "-uitest-disable-biometric-lock",
                "-uitest-phase8", "insightsAccessibility", "-uitest-marketing", "-uitest-sweep",
                "-hl.healthkit.requestedAt.hermetic-user", "true"
            ]
            app.launch()
            settle(8)
            app.terminate()
        }
    }

    /// Long press, the editing menu, the gallery, the app, the `page`-th size.
    private func place(page: Int) throws {
        XCUIDevice.shared.press(.home)
        settle(2)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72)).press(forDuration: 2.5)
        settle(2)
        dump("1-editing")
        try tapFirst(["Bearbeiten", "Edit"])
        dump("2-menu")
        try tapFirst(["Widget hinzufügen", "Add Widget"])
        settle(3)
        dump("3-gallery")
        let search = springboard.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), "the gallery has no search")
        search.tap()
        search.typeText("HealthLog")
        settle(3)
        dump("4-search")
        let hit = springboard.collectionViews.cells.matching(NSPredicate(format: "label CONTAINS 'HealthLog'")).firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 10), "HealthLog is not in the gallery")
        hit.tap()
        settle(3)
        for index in 0 ..< page {
            shot("gallery-\(index)")
            springboard.swipeLeft()
            settle(1)
        }
        dump("5-size")
        try tapFirst(["Widget hinzufügen", "Add Widget", " Widget hinzufügen", " Add Widget"])
        settle(2)
        XCUIDevice.shared.press(.home)
        settle(4)
    }

    private func tapFirst(_ labels: [String]) throws {
        for label in labels {
            let button = springboard.buttons[label].firstMatch
            if button.waitForExistence(timeout: 3) {
                button.tap()
                settle(1.5)
                return
            }
        }
        dump("missing")
        XCTFail("none of \(labels) on screen")
    }

    private func dump(_ name: String) {
        shot(name)
        try? springboard.debugDescription.write(to: folder.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
    }

    private func shot(_ name: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appendingPathComponent("\(name).png"))
    }

    private func settle(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }
}
