import XCTest

/// One "+" per page in a regular window, as on the phone (screenshot run of
/// 1.7.0, 323: three "+" side by side at the top of Medications). Every main
/// place and a section with an add of its own are opened from the sidebar in
/// turn, so the pages visited before stay mounted behind the chosen one, the
/// case that showed their "+" as well. Each page is photographed; with
/// `HL_NZ_SHOTS` set the frames also land in `/tmp/nz-shots-<tag>/`.
@MainActor
final class ToolbarPlusUITests: XCTestCase {
    private var app: XCUIApplication!

    private static let labsTitle = "Laborwerte"
    private static let tag = ProcessInfo.processInfo.environment["HL_NZ_SHOTS"]

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    func test_everyPageCarriesAtMostOnePlus() {
        app = AdaptiveShell.launch(language: .de)
        guard AdaptiveShell.sidebarToggle(in: app).waitForExistence(timeout: 15) else {
            XCTAssertFalse(AdaptiveShell.deviceIsPad, "the pad must run the regular branch")
            return
        }
        check("1-home", expectingPlus: true)
        visit(.meds, "2-medications")
        visit(.insights, "3-insights")
        visit(.more, "4-more")
        if ShellNavigator.select(section: Self.labsTitle, in: app) {
            _ = app.navigationBars[Self.labsTitle].waitForExistence(timeout: 15)
            check("5-labs", expectingPlus: true)
        } else {
            XCTFail("the lab list is not reachable from the sidebar")
        }
        visit(.home, "6-home-again")
        visit(.meds, "7-medications-again")
    }

    private func visit(_ tab: ShellNavigator.Tab, _ name: String) {
        XCTAssertTrue(ShellNavigator.select(tab: tab, in: app), "\(tab) is not reachable")
        check(name, expectingPlus: tab != .more)
    }

    /// The "+" in the top bar: the shell's Log and the page's own add.
    private func check(_ name: String, expectingPlus: Bool) {
        closeSidebarIfOverlaying()
        Thread.sleep(forTimeInterval: 3)
        let pluses = plusButtons()
        let listing = pluses.map { "\($0.identifier) [\($0.label)] x=\(Int($0.frame.midX))" }.joined(separator: "\n")
        let note = XCTAttachment(string: listing.isEmpty ? "(none)" : listing)
        note.name = "\(name)-plus"
        note.lifetime = .keepAlways
        add(note)
        capture(name)
        XCTAssertLessThanOrEqual(pluses.count, 1, "\(name) shows \(pluses.count) \"+\":\n\(listing)")
        if expectingPlus {
            XCTAssertEqual(pluses.count, 1, "\(name) has no \"+\"")
        }
    }

    /// Hittable buttons in the top bar that add: the shell's Log ("+" of a
    /// main place) and every page add (`*.add*`, `*.addButton`, `*.upload`).
    private func plusButtons() -> [XCUIElement] {
        let predicate = NSPredicate(
            format: "identifier == 'shell.capture.button' OR identifier CONTAINS[c] '.add' OR identifier CONTAINS[c] 'toolbar.upload'"
        )
        let window = AdaptiveShell.windowFrame(in: app)
        return app.buttons.matching(predicate).allElementsBoundByIndex.filter { button in
            button.exists && button.isHittable && button.frame.minY < window.minY + 140
        }
    }

    /// Under the sidebar line (968 pt, `HLLayout.sidebarBesideMinimum`) the
    /// sidebar slides over the page; it is put away for the photo.
    private func closeSidebarIfOverlaying() {
        guard ShellNavigator.sidebarIsOpen(in: app), AdaptiveShell.windowFrame(in: app).width < 968 else { return }
        let toggle = AdaptiveShell.sidebarToggle(in: app)
        if toggle.exists, toggle.isHittable { toggle.tap() }
        Thread.sleep(forTimeInterval: 1)
    }

    private func capture(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let tag = Self.tag, !tag.isEmpty else { return }
        let directory = TestOutput.directory("nz-shots-\(tag)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: directory.appendingPathComponent("\(name).png"))
    }
}
