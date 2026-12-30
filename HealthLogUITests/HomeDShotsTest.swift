import XCTest

/// **Pictures of the top of Home against a server with the ask card**
/// (server 1.50, #203): before (the morning read of build 327, from
/// `daily.morning` alone) and after (the ask card and the score row behind
/// `daily.asks`), from the same two answers of `-uitest-home-d`.
///
/// On request only: writes PNGs into the folder `HL_SHOT_DIR` names (set as
/// `TEST_RUNNER_HL_SHOT_DIR`), each name prefixed with `HL_SHOT_TAG`
/// ("iphone", "ipad"). Without the folder the walk still runs and checks
/// that the ask card and the score row stand, and that neither does without
/// the key.
@MainActor
final class HomeDShotsTest: XCTestCase {
    private var app = XCUIApplication()

    private nonisolated var shotDirectory: String {
        ProcessInfo.processInfo.environment["HL_SHOT_DIR"] ?? ""
    }

    private nonisolated var shotTag: String {
        ProcessInfo.processInfo.environment["HL_SHOT_TAG"] ?? "shot"
    }

    /// The remembered feature keys, newline-joined as the app stores them.
    /// Quoted, because a launch argument is read as a property list and an
    /// unquoted value ends at the first line break.
    private static let after = #""daily.asks\ndaily.morning\ndaily.scores-short-labels""#
    private static let attention =
        #""daily.asks\ndaily.morning\ndaily.scores-short-labels\ndashboard.tile-comparison-bands""#
    private static let before = "daily.morning"
    private static let largeText = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL"]

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    func test_after_light() {
        boot(features: Self.after, extra: HermeticAppearance.lightArguments)
        expectHomeD()
        walk("nachher-hell")
    }

    /// Home D as the web's start page (Alex, 29 Nov 2026): the row of the
    /// chosen tiles, the charts under it, no "Alle Werte". With
    /// `-uitest-tilerow` the snapshot carries `tiles.order`.
    func test_after_webHome_light() {
        boot(features: Self.attention, extra: HermeticAppearance.lightArguments + ["-uitest-tilerow"])
        expectHomeD()
        XCTAssertTrue(element("dashboard.charts").waitForExistence(timeout: 20), "no charts under the tiles")
        XCTAssertFalse(element("dashboard.tiles.allValues").exists, "Home D shows \"Alle Werte\"")
        shot("web-startseite-1")
        for page in 2 ... 6 {
            scrollDown(fraction: 0.7)
            shot("web-startseite-\(page)")
        }
        XCTAssertTrue(element("dashboard.charts").exists, "no charts under the tiles")
    }

    func test_after_dark() {
        boot(features: Self.after, extra: [])
        expectHomeD()
        walk("nachher-dunkel")
    }

    func test_after_largeText() {
        boot(features: Self.after, extra: HermeticAppearance.lightArguments + Self.largeText)
        expectHomeD()
        walk("nachher-hell-grosse-schrift", pages: 3)
    }

    /// The accessibility exception of the ask card: the rows stack in order.
    func test_after_accessibilityText() {
        boot(
            features: Self.after,
            extra: HermeticAppearance.lightArguments
                + ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        )
        expectHomeD()
        walk("nachher-hell-ax-schrift", pages: 3)
    }

    /// A long language at the largest standard text size: the state line
    /// must stand whole, on one line.
    func test_after_spanish() {
        boot(features: Self.after, extra: HermeticAppearance.lightArguments, language: "es")
        expectHomeD()
        shot("nachher-hell-es")
        boot(
            features: Self.after,
            extra: HermeticAppearance.lightArguments
                + ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"],
            language: "es"
        )
        expectHomeD()
        shot("nachher-hell-es-xxxl")
    }

    /// The sentences a server words today: the card stacks, nothing is cut.
    func test_after_sentences() {
        boot(features: Self.after, extra: HermeticAppearance.lightArguments + ["-uitest-home-d-sentences"])
        expectHomeD()
        shot("nachher-hell-saetze")
    }

    func test_after_stale() {
        boot(features: Self.after, extra: HermeticAppearance.lightArguments + ["-uitest-home-d-stale"])
        expectHomeD()
        shot("nachher-hell-nicht-von-heute")
    }

    /// The morning (#361): the sleep score and readiness stand before the
    /// health score, for the other hours behind it.
    func test_after_morning() {
        boot(features: Self.after, extra: HermeticAppearance.lightArguments + ["-uitest-morning"])
        expectHomeD()
        expectRings(["sleep", "readiness", "health"])
        shot("nachher-hell-morgens")
        boot(features: Self.after, extra: HermeticAppearance.lightArguments)
        expectHomeD()
        expectRings(["health", "sleep", "readiness"])
        shot("nachher-hell-tagsueber")
    }

    /// The tile row with a blood pressure above its range (`tiles.attention`).
    func test_attention_light() {
        boot(
            features: Self.attention,
            extra: HermeticAppearance.lightArguments + ["-uitest-tilerow"]
        )
        expectHomeD()
        walk("auffaellig-hell", pages: 3)
        XCTAssertTrue(
            app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'tile.bloodPressure'"))
                .firstMatch.exists,
            "no blood pressure tile on Home"
        )
    }

    func test_before_light() {
        boot(features: Self.before, extra: HermeticAppearance.lightArguments)
        expectNoHomeD()
        walk("vorher-hell")
    }

    func test_before_dark() {
        boot(features: Self.before, extra: [])
        expectNoHomeD()
        walk("vorher-dunkel")
    }

    // MARK: - Helpers

    private func expectHomeD() {
        XCTAssertTrue(element("dashboard.asks").waitForExistence(timeout: 30), "no ask card with daily.asks")
        XCTAssertTrue(element("dashboard.scores").exists, "no score row with daily.asks")
        XCTAssertFalse(element("dashboard.morning.lead").exists, "the morning sentence still stands")
        XCTAssertFalse(element("dashboard.morning.toDo").exists, "\"To do today\" still stands")
    }

    /// The rings from the leading edge on, by the place they stand in.
    private func expectRings(_ names: [String]) {
        let places = names.map { element("dashboard.scores.\($0)").frame.minX }
        XCTAssertEqual(places, places.sorted(), "the rings do not stand as \(names)")
        XCTAssertEqual(Set(places).count, names.count, "the rings do not stand side by side")
    }

    private func expectNoHomeD() {
        XCTAssertTrue(element("dashboard.morning.lead").waitForExistence(timeout: 30), "no morning read without daily.asks")
        XCTAssertFalse(element("dashboard.asks").exists, "the ask card stands without the key")
        XCTAssertFalse(element("dashboard.scores").exists, "the score row stands without the key")
    }

    private func walk(_ name: String, pages: Int = 2) {
        shot("\(name)-1")
        for page in 2 ... max(2, pages) {
            scrollDown()
            shot("\(name)-\(page)")
        }
    }

    private func boot(features: String, extra: [String], language: String = "de") {
        app = XCUIApplication()
        app.launchHermeticAndWaitForDashboard(
            extraArguments: [
                "-AppleLanguages", "(\(language))", "-AppleLocale", language == "de" ? "de_DE" : "\(language)_\(language.uppercased())",
                "-uitest-phase8", "insightsAccessibility",
                "-uitest-marketing",
                "-uitest-sweep",
                "-uitest-scores",
                "-uitest-home-d",
                "-hl.server.featureKeys", features,
                "-hl.healthkit.requestedAt.hermetic-user", "true",
                "-hl.healthkit.workoutReadMigrated.hermetic-user", "true"
            ] + extra,
            timeout: 120
        )
        settle(6)
        for label in ["Decline", "Ablehnen"] {
            let button = app.buttons[label]
            if button.exists, button.isHittable {
                button.tap()
                settle(1)
            }
        }
    }

    private func scrollDown(fraction: CGFloat = 0.55) {
        let window = app.windows.firstMatch
        let low = window.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.8))
        let high = window.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.8 - fraction))
        low.press(forDuration: 0.01, thenDragTo: high, withVelocity: .slow, thenHoldForDuration: 0.1)
        settle(1.2)
    }

    private func shot(_ name: String) {
        let directory = shotDirectory
        guard !directory.isEmpty else { return }
        let data = XCUIScreen.main.screenshot().pngRepresentation
        let url = URL(fileURLWithPath: directory).appendingPathComponent("\(shotTag)-\(name).png")
        try? data.write(to: url)
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func settle(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }
}
