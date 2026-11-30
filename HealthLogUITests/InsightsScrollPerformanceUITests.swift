import XCTest

/// **How smoothly Insights pages sideways and scrolls down, as numbers.**
///
/// An on-request measurement, not a gate: the hitch numbers of a shared
/// simulator only mean something next to the same test run against another
/// build on the same simulator. It stays out of the release run.
///
/// World: the hermetic sweep boot with the marketing fixture (recovery family,
/// heart pages, every chart block), German, so the pager holds the pages a
/// real account holds.
///
/// On the simulator only the scroll duration and the app's CPU work come
/// back; the hitch numbers need a device.
///
/// Both cases drag where no chart sits: sideways over the page title, down
/// and up in the right gutter, so a chart never takes a drag as a scrub.
///
/// Late frames on the simulator: the app writes the gap between its frames
/// (`HitchProbe`, `-uitest-hitch-probe`) and the test marks the start and
/// end of every gesture beside it (`<case>.frames`, `<case>.marks` in
/// `TEST_RUNNER_HL_HITCH_DIR`, else `/tmp/hl-hitch-probe`), so a script can
/// count the late frames of each gesture on any build.
@MainActor
final class InsightsScrollPerformanceUITests: XCTestCase {
    private var app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Paging sideways: three pages forward, three back, per iteration,
    /// from Gewicht, so the pages passed are the same metric pages on
    /// every build (the block before it changed with the recovery category).
    func test_01_pagingSideways() {
        boot()
        openInsights()
        open("healthlog://insights/weight")
        XCTAssertTrue(
            element("insights.page.weight").waitForExistence(timeout: 30),
            "the weight page did not open"
        )
        settle(5)
        let window = app.windows.firstMatch
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        var iteration = 0
        measure(metrics: metrics, options: options) {
            iteration += 1
            let right = window.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.1))
            let left = window.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.1))
            mark("begin swipe \(iteration)")
            for _ in 0 ..< 3 {
                right.press(forDuration: 0.01, thenDragTo: left, withVelocity: .fast, thenHoldForDuration: 0)
                settle(0.8)
            }
            for _ in 0 ..< 3 {
                left.press(forDuration: 0.01, thenDragTo: right, withVelocity: .fast, thenHoldForDuration: 0)
                settle(0.8)
            }
            mark("end swipe \(iteration)")
        }
        XCTAssertTrue(element("insights.pager").exists, "the pager left the screen during the measurement")
    }

    /// Scrolling a heavy metric page down past the strip and back up, so the
    /// strip pins and unpins once per direction.
    func test_02_scrollingMetricPage() {
        boot()
        openInsights()
        open("healthlog://insights/pulse")
        XCTAssertTrue(
            element("insights.page.pulse").waitForExistence(timeout: 30),
            "the pulse page did not open"
        )
        settle(5)
        measureVerticalScroll()
    }

    /// Scrolling the overview down past the strip and back up.
    func test_03_scrollingOverview() {
        boot()
        openInsights()
        measureVerticalScroll()
        XCTAssertTrue(element("insights.page.overview").exists, "the overview left the screen during the measurement")
    }

    /// Tapping strip pills: out along the first plain pills and back, per
    /// iteration, the way a person jumps between categories.
    func test_04_tappingPills() {
        boot()
        openInsights()
        let pills = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'insights.tabStrip.pill.' AND NOT (identifier CONTAINS '.group.')")
        ).allElementsBoundByIndex
        // The plain pills the strip shows without scrolling.
        let identifiers = pills.filter { onScreen($0) }.map(\.identifier)
            .filter { $0 != "insights.tabStrip.pill.overview" }
        XCTAssertGreaterThanOrEqual(identifiers.count, 2, "the strip shows fewer than two plain pills: \(identifiers)")
        // Out along the first plain pills and back, so the strip stays where
        // it starts and every pill of the round stays on screen.
        let out = Array(identifiers.prefix(3))
        let targets = out + out.dropLast().reversed()
        // A first round builds the pages, so every build is measured warm,
        // and notes where each pill of the round stands when it is tapped.
        // The measured rounds tap those points without asking the app for
        // its elements: every query snapshots the app's accessibility tree on
        // its main thread, and those snapshots were most of the late frames
        // the first version of this case counted.
        let points = targets.map { tapPill($0) }
        print("INSIGHTS-TAPS \(targets)")
        let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
        // The same time with no tap, so the round's own floor is known.
        mark("begin idle 0")
        settle(Double(targets.count) * 1.2)
        mark("end idle 0")
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        var iteration = 0
        measure(metrics: metrics, options: options) {
            iteration += 1
            mark("begin tap \(iteration)")
            for point in points {
                origin.withOffset(CGVector(dx: point.x, dy: point.y)).tap()
                settle(1.2)
            }
            mark("end tap \(iteration)")
        }
        XCTAssertTrue(element("insights.pager").exists, "the pager left the screen during the measurement")
    }

    // MARK: - Helpers

    /// Taps the pill of the strip with this identifier that stands on
    /// screen (a page's own copy of an identifier may sit off screen).
    @discardableResult
    private func tapPill(_ identifier: String) -> CGPoint {
        var pill = app.buttons.matching(identifier: identifier).allElementsBoundByIndex.first { onScreen($0) }
        if pill == nil {
            // The strip slid with the selection; back to its start.
            element("insights.tabStrip").swipeRight()
            settle(0.8)
            pill = app.buttons.matching(identifier: identifier).allElementsBoundByIndex.first { onScreen($0) }
        }
        XCTAssertNotNil(pill, "no pill \(identifier) on screen")
        let frame = pill?.frame ?? .zero
        pill?.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        settle(1.2)
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    private func onScreen(_ element: XCUIElement) -> Bool {
        let frame = element.frame
        return !frame.isEmpty && app.windows.firstMatch.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    /// The directory the app's frame log and the marks go into.
    private static var hitchDirectory: String {
        ProcessInfo.processInfo.environment["HL_HITCH_DIR"] ?? "/tmp/hl-hitch-probe"
    }

    private var hitchBase: String {
        let name = name.components(separatedBy: " ").last?.trimmingCharacters(in: CharacterSet(charactersIn: "]")) ?? "case"
        return "\(Self.hitchDirectory)/\(name)"
    }

    /// Notes the wall time of a step of the gesture beside the app's frames.
    private func mark(_ label: String) {
        let line = String(format: "%.4f %@\n", Date().timeIntervalSince1970, label)
        let path = hitchBase + ".marks"
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            handle.closeFile()
        } else {
            FileManager.default.createFile(atPath: path, contents: Data(line.utf8))
        }
    }

    /// The scroll signposts, and the app's own CPU work during the gesture.
    /// The simulator reports no hitch numbers; the instructions the app
    /// retires for the same gesture barely depend on the machine's load, so
    /// they carry the comparison there.
    private var metrics: [any XCTMetric] {
        [XCTOSSignpostMetric.scrollingAndDecelerationMetric, XCTCPUMetric(application: app)]
    }

    /// The app's frame log (`HitchProbe.argument`).
    private static let probeArgument = "uitest-hitch-probe"

    private func boot() {
        try? FileManager.default.createDirectory(atPath: Self.hitchDirectory, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(atPath: hitchBase + ".marks")
        app = XCUIApplication()
        app.launchHermeticAndWaitForDashboard(
            extraArguments: [
                "-AppleLanguages", "(de)", "-AppleLocale", "de_DE",
                "-uitest-phase8", "insightsAccessibility",
                "-uitest-marketing",
                "-uitest-sweep",
                "-\(Self.probeArgument)", hitchBase + ".frames",
                "-hl.healthkit.requestedAt.hermetic-user", "true",
                "-hl.healthkit.workoutReadMigrated.hermetic-user", "true"
            ],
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

    private func openInsights() {
        XCTAssertTrue(ShellNavigator.select(symbol: "sparkles", in: app, timeout: 10), "no Insights tab")
        XCTAssertTrue(
            element("insights.page.header.title.overview").waitForExistence(timeout: 30),
            "the Insights overview did not open"
        )
        settle(5)
    }

    private func measureVerticalScroll() {
        let window = app.windows.firstMatch
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        measure(metrics: metrics, options: options) {
            let low = window.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.8))
            let high = window.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.25))
            low.press(forDuration: 0.01, thenDragTo: high, withVelocity: .fast, thenHoldForDuration: 0)
            settle(1.5)
            high.press(forDuration: 0.01, thenDragTo: low, withVelocity: .fast, thenHoldForDuration: 0)
            settle(1.5)
        }
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func open(_ string: String) {
        guard let url = URL(string: string) else { return }
        XCUIDevice.shared.system.open(url)
    }

    private func settle(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }
}
