import XCTest

/// Resizing and folding keep what the person was doing (#337, plan A9).
///
/// Each case sets up one kind of state in the wide window, changes the window
/// and checks after every step that the state is still there: the chosen
/// place and its page, a section opened from the sidebar, the scroll position
/// of Dashboard, and an open sheet with the note typed into it.
///
/// On the iPad the window goes from 1376 pt (the 13-inch iPad across) to
/// 620 pt and back. 620 is the free window just above the pair line (616,
/// `HLLayout.pairMinimum`) and a compact window, so the shell changes from
/// the sidebar to the tab bar and back: the change where state is easiest to
/// lose. On the iPhone Duo the phone is folded and opened again, which moves
/// the app from the inner to the outer display and back.
///
/// How the window is changed is `WindowGeometry`'s business. The iPad cases
/// need the simulator in windowed apps; the Duo cases need an operator
/// (`HL_GEOMETRY_DIR`) and are skipped without one. On a device whose window
/// neither resizes nor folds (every other iPhone, the smaller iPads) the
/// cases are skipped.
@MainActor
final class ResizeStateUITests: XCTestCase {
    private var app: XCUIApplication!

    private static let labsTitle = "Laborwerte"
    private static let typedNote = "Notiz vor dem Fensterwechsel"
    private static let resizing: [WindowGeometry.Step] = [.width(620), .wide]
    private static let folding: [WindowGeometry.Step] = [.fold, .open]
    /// The plain fixture's Dashboard fits the 13-inch iPad whole. With the
    /// sweep's readings and this text size it is longer than any window, so
    /// there is a position to keep.
    private static let longPage = [
        "-uitest-marketing", "-uitest-sweep",
        "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"
    ]

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    override func tearDownWithError() throws {
        XCUIDevice.shared.orientation = .portrait
    }

    // MARK: - iPad: 1376 to 620 and back

    func test_resizeKeepsThePlaceAndItsPage() throws {
        try startWide()
        keepsTheInsightsPage(through: Self.resizing)
    }

    func test_resizeKeepsTheOpenedSection() throws {
        try startWide()
        keepsTheOpenedSection(through: Self.resizing)
    }

    func test_resizeKeepsTheScrollPosition() throws {
        try startWide(extra: Self.longPage)
        keepsTheScrollPosition(through: Self.resizing)
    }

    func test_resizeKeepsTheOpenSheetAndItsInput() throws {
        try startWide()
        keepsTheOpenSheet(through: Self.resizing)
    }

    // MARK: - Duo: folded and opened again

    func test_foldingKeepsThePlaceAndItsPage() throws {
        try startOpen()
        keepsTheInsightsPage(through: Self.folding)
    }

    func test_foldingKeepsTheOpenedSection() throws {
        try startOpen()
        keepsTheOpenedSection(through: Self.folding)
    }

    func test_foldingKeepsTheScrollPosition() throws {
        try startOpen(extra: Self.longPage)
        keepsTheScrollPosition(through: Self.folding)
    }

    func test_foldingKeepsTheOpenSheetAndItsInput() throws {
        try startOpen()
        keepsTheOpenSheet(through: Self.folding)
    }

    // MARK: - Starts

    /// The 13-inch iPad across, the window filling the screen.
    private func startWide(extra: [String] = []) throws {
        try XCTSkipUnless(AdaptiveShell.deviceIsPad, "resizing a window needs the iPad")
        let screen = WindowGeometry.screenSize
        try XCTSkipIf(
            max(screen.width, screen.height) < WindowGeometry.wideWidth - WindowGeometry.widthTolerance,
            "a window of 1376 pt needs the 13-inch iPad (this screen is \(Int(screen.width)) by \(Int(screen.height)) pt)"
        )
        XCUIDevice.shared.orientation = .landscapeLeft
        app = AdaptiveShell.launch(extra: extra, language: .de)
        XCTAssertTrue(
            WindowGeometry.apply(.wide, to: app),
            "the window does not reach 1376 pt; the simulator must run windowed apps (Settings, Multitasking & Gestures)"
        )
    }

    /// The Duo open, with an operator to fold it.
    private func startOpen(extra: [String] = []) throws {
        try XCTSkipIf(
            WindowGeometry.operatorDirectory == nil,
            "folding the Duo needs an operator: set HL_GEOMETRY_DIR (see WindowGeometry)"
        )
        app = AdaptiveShell.launch(extra: extra, language: .de)
        try XCTSkipUnless(WindowGeometry.deviceIsDuo(app), "folding needs the iPhone Duo")
        XCTAssertTrue(WindowGeometry.apply(.open, to: app), "the Duo was not opened for the start")
    }

    // MARK: - What has to survive

    /// The chosen place and its page: Insights on a page past the overview,
    /// opened with its pill. A swipe over the wide overview can land on a row
    /// that scrolls sideways itself and leave the page where it is.
    private func keepsTheInsightsPage(through steps: [WindowGeometry.Step]) {
        XCTAssertTrue(ShellNavigator.select(tab: .insights, in: app), "Insights is not reachable")
        let pager = app.descendants(matching: .any).matching(identifier: "insights.pager").firstMatch
        XCTAssertTrue(pager.waitForExistence(timeout: 20), "the Insights pager did not come up")
        guard let pill = firstPillPastTheOverview() else {
            XCTFail("the strip shows no pill past the overview")
            return
        }
        pill.tap()
        Thread.sleep(forTimeInterval: 2)
        guard let page = visibleInsightsPage(), page != "insights.page.overview" else {
            XCTFail("the pill did not leave the overview")
            return
        }
        walk(steps, keeping: "Insights on \(page)") {
            let now = self.visibleInsightsPage()
            return now == page ? nil : "Insights shows \(now ?? "no page")"
        }
    }

    /// A section from the sidebar: the lab list. Compact it stands under
    /// More, wide again it is still the page on screen.
    private func keepsTheOpenedSection(through steps: [WindowGeometry.Step]) {
        XCTAssertTrue(ShellNavigator.select(section: Self.labsTitle, in: app), "the lab list is not reachable")
        let bar = app.navigationBars[Self.labsTitle]
        XCTAssertTrue(bar.waitForExistence(timeout: 15), "the lab list did not open")
        walk(steps, keeping: "the lab list") {
            bar.waitForExistence(timeout: 10) && bar.isHittable ? nil : "the lab list is no longer on screen"
        }
    }

    /// Dashboard scrolled away from its top: the greeting stays out of view,
    /// and at least one of the parts that were on screen before the first step
    /// still is after each. A page as wide as two columns shows more at once
    /// than the narrow one, so not all of them can stay.
    private func keepsTheScrollPosition(through steps: [WindowGeometry.Step]) {
        XCTAssertTrue(ShellNavigator.select(tab: .home, in: app), "Dashboard is not reachable")
        let greeting = app.staticTexts["dashboard.greeting"]
        XCTAssertTrue(greeting.waitForExistence(timeout: 10), "Dashboard did not open")
        for _ in 0 ..< 3 where greeting.isHittable {
            app.swipeUp()
            Thread.sleep(forTimeInterval: 1)
        }
        XCTAssertFalse(greeting.isHittable, "Dashboard did not scroll; the case needs a page taller than the window")
        let before = landmarksOnScreen()
        XCTAssertFalse(before.isEmpty, "no part of Dashboard on screen marks the scroll position")
        walk(steps, keeping: "the scroll position of Dashboard") {
            if greeting.isHittable { return "Dashboard is back at its top" }
            let kept = before.contains { id in
                let part = self.app.descendants(matching: .any)[id].firstMatch
                return part.exists && part.isHittable
            }
            return kept ? nil : "\(self.landmarksOnScreen()) on screen instead of \(before)"
        }
    }

    /// The measurement sheet with a note typed into it.
    private func keepsTheOpenSheet(through steps: [WindowGeometry.Step]) {
        XCTAssertTrue(ShellNavigator.select(tab: .log, in: app), "Log is not reachable")
        let row = app.descendants(matching: .any)["capture.picker.row.measurement"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the capture picker did not open")
        row.tap()
        let picker = app.descendants(matching: .any)["measure-sheet.recordedAt.picker"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 15), "the measurement sheet did not open")
        let note = noteField()
        XCTAssertTrue(note.waitForExistence(timeout: 5), "the note field is missing")
        note.tap()
        note.typeText(Self.typedNote)
        XCTAssertTrue(noteHoldsTheTypedText(), "the note did not take the typed text")
        walk(steps, keeping: "the measurement sheet") {
            guard picker.waitForExistence(timeout: 10) else { return "the sheet is closed" }
            return self.noteHoldsTheTypedText() ? nil : "the note lost its text (\(String(describing: self.noteField().value)))"
        }
    }

    // MARK: - Steps

    /// Changes the window step by step and checks the state after each.
    /// `check` returns what was lost, `nil` when everything is still there.
    private func walk(_ steps: [WindowGeometry.Step], keeping what: String, check: () -> String?) {
        attachShot("before")
        for step in steps {
            let reached = WindowGeometry.apply(step, to: app)
            let width = Int(AdaptiveShell.windowFrame(in: app).width)
            attachShot("after-\(step)")
            XCTAssertTrue(reached, "the window did not reach \(step) (it is \(width) pt wide)")
            if let lost = check() {
                AdaptiveShell.attachTree(of: app, named: "lost-after-\(step)", to: self)
                XCTFail("\(what) did not survive \(step) at \(width) pt: \(lost)")
            }
        }
    }

    /// The first pill of the Insights strip that opens another page.
    private func firstPillPastTheOverview() -> XCUIElement? {
        let pills = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'insights.tabStrip.pill.' AND NOT (identifier CONTAINS '.group.') "
                + "AND identifier != 'insights.tabStrip.pill.overview'"
        ))
        guard pills.firstMatch.waitForExistence(timeout: 10) else { return nil }
        return pills.allElementsBoundByIndex.first { $0.exists && $0.isHittable }
    }

    /// The identifier of the Insights page on screen. A page's heading carries
    /// `insights.page.header.title.…` and is no page of its own. The page is
    /// the one that stands where the pager stands: its neighbours are built too,
    /// and a page's middle can lie under a chart, so hittable says nothing.
    private func visibleInsightsPage() -> String? {
        let isPage = NSPredicate(format: "identifier BEGINSWITH 'insights.page.' AND NOT identifier BEGINSWITH 'insights.page.header.'")
        let pages = app.descendants(matching: .any).matching(isPage).allElementsBoundByIndex
        let pager = app.descendants(matching: .any).matching(identifier: "insights.pager").firstMatch.frame
        return pages.first { page in
            let frame = page.frame
            return frame.width > pager.width * 0.5 && abs(frame.midX - pager.midX) < pager.width * 0.25
        }?.identifier
    }

    /// The parts of Dashboard on screen that mark where it is scrolled to.
    private func landmarksOnScreen() -> [String] {
        guard let tree = try? app.snapshot() else { return [] }
        var elements: [ScrollLandmarks.Element] = []
        var rest: [any XCUIElementSnapshot] = [tree]
        while let next = rest.popLast() {
            if !next.identifier.isEmpty { elements.append(.init(id: next.identifier, frame: next.frame)) }
            rest += next.children
        }
        return ScrollLandmarks.visible(among: elements, in: AdaptiveShell.windowFrame(in: app)).filter { id in
            app.descendants(matching: .any)[id].firstMatch.isHittable
        }
    }

    /// The sheet's note: a text field, or a text view once it grows.
    private func noteField() -> XCUIElement {
        let field = app.textFields["measure-sheet.note"].firstMatch
        return field.exists ? field : app.textViews["measure-sheet.note"].firstMatch
    }

    private func noteHoldsTheTypedText() -> Bool {
        (noteField().value as? String)?.contains(Self.typedNote) == true
    }

    private func attachShot(_ label: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = label
        shot.lifetime = .keepAlways
        add(shot)
    }
}
