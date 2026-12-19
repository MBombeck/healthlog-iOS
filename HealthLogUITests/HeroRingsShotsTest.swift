import XCTest

/// **Pictures of Home's score row with three, five and every ring** (server
/// 1.51, #232): the rings the person chose, in their order, from
/// `-uitest-hero-rings` behind `dashboard.hero-rings`.
///
/// On request only: writes PNGs into the folder `HL_SHOT_DIR` names (set as
/// `TEST_RUNNER_HL_SHOT_DIR`), each name prefixed with `HL_SHOT_TAG`
/// ("iphone", "ipad"). Without the folder the walk still runs and checks
/// that the row stands with as many rings as chosen.
@MainActor
final class HeroRingsShotsTest: XCTestCase {
    private var app = XCUIApplication()

    private nonisolated var shotDirectory: String {
        ProcessInfo.processInfo.environment["HL_SHOT_DIR"] ?? ""
    }

    private nonisolated var shotTag: String {
        ProcessInfo.processInfo.environment["HL_SHOT_TAG"] ?? "shot"
    }

    /// Quoted, because a launch argument is read as a property list and an
    /// unquoted value ends at the first line break.
    private static let features = #""daily.asks\ndaily.morning\ndaily.scores-short-labels\ndashboard.hero-rings""#

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    func test_threeRings() {
        capture(count: "3", rings: 3)
    }

    func test_fiveRings() {
        capture(count: "5", rings: 5)
    }

    func test_allRings() {
        capture(count: "all", rings: 6)
    }

    // MARK: - Helpers

    private func capture(count: String, rings: Int) {
        app = XCUIApplication()
        app.launchHermeticAndWaitForDashboard(
            extraArguments: [
                "-AppleLanguages", "(de)", "-AppleLocale", "de_DE",
                "-uitest-phase8", "insightsAccessibility",
                "-uitest-marketing",
                "-uitest-sweep",
                "-uitest-scores",
                "-uitest-home-d",
                "-uitest-hero-rings", count,
                "-hl.server.featureKeys", Self.features,
                "-hl.healthkit.requestedAt.hermetic-user", "true",
                "-hl.healthkit.workoutReadMigrated.hermetic-user", "true"
            ] + HermeticAppearance.lightArguments,
            timeout: 120
        )
        Thread.sleep(forTimeInterval: 6)
        for label in ["Decline", "Ablehnen"] {
            let button = app.buttons[label]
            if button.exists, button.isHittable {
                button.tap()
                Thread.sleep(forTimeInterval: 1)
            }
        }
        let row = app.descendants(matching: .any).matching(identifier: "dashboard.scores").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30), "no score row with dashboard.hero-rings")
        let faces = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'dashboard.scores.' AND identifier != 'dashboard.scores.notFromToday'"))
        XCTAssertEqual(faces.count, rings, "the row does not show the chosen rings")
        shot("ringe-\(count)")
    }

    private func shot(_ name: String) {
        let directory = shotDirectory
        guard !directory.isEmpty else { return }
        let data = XCUIScreen.main.screenshot().pngRepresentation
        let url = URL(fileURLWithPath: directory).appendingPathComponent("\(shotTag)-\(name).png")
        try? data.write(to: url)
    }
}
