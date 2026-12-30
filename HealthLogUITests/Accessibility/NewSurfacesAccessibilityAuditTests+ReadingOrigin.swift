import XCTest

/// #294: a reading opens its origin on a tap, in the list of readings and
/// on "Last measurement" of the metric page, and leaves the tap to the
/// selection while the list is being selected from.
///
/// World: the weights of `-uitest-catchup-a`, from a Withings scale that wrote
/// into Apple Health.
extension NewSurfacesAccessibilityAuditTests {
    private static let opener = "measurement.background"

    func test_readingOriginInTheList() {
        boot(["-uitest-catchup-a"])
        guard openMoreRow("more.row.measurements") else { return }
        guard let weight = probe("measurements.picker.row.weight") else { return missing("measurements.picker.row.weight") }
        weight.tap()
        settle(3)
        let row = app.buttons.matching(identifier: Self.opener).firstMatch
        guard row.waitForExistence(timeout: 10) else {
            // Beside the list the picked reading shows its origin by itself.
            if element("measurements.list.pane.value").exists {
                XCTAssertTrue(element("measurement.origin").exists)
                return
            }
            return missing(Self.opener)
        }
        assertOpensAndCloses(row, surface: "reading-origin-list")

        let select = app.buttons["Auswählen"].firstMatch
        guard select.waitForExistence(timeout: 5) else { return missing("select") }
        select.tap()
        settle(1.5)
        XCTAssertFalse(app.buttons[Self.opener].exists, "the tap belongs to the selection")
        app.staticTexts.matching(NSPredicate(format: "label ENDSWITH ' kg'")).firstMatch.tap()
        settle(0.5)
        XCTAssertTrue(element("measurements.list.bulkDelete").isEnabled, "the tap did not select the reading")
    }

    func test_readingOriginOnTheMetricPage() {
        boot(["-uitest-catchup-a"])
        openDeepLink("healthlog://insights/weight")
        guard reach(Self.opener, bottomMargin: 100) else { return }
        let card = app.buttons.matching(identifier: Self.opener).firstMatch
        XCTAssertTrue(card.label.contains("78"), "the card is one element and names its reading")
        assertOpensAndCloses(card, surface: "reading-origin-metric", bottomChrome: 100)
    }

    /// Closed, open with the origin as its value and grown by the line inside
    /// it, closed again.
    private func assertOpensAndCloses(_ opener: XCUIElement, surface: String, bottomChrome: CGFloat = 0) {
        let closed = opener.value as? String
        let height = opener.frame.height
        XCTAssertFalse(closed?.contains("Withings") ?? true)
        opener.tap()
        settle(1)
        XCTAssertTrue((opener.value as? String)?.contains("Withings, Body+") ?? false)
        XCTAssertGreaterThan(opener.frame.height, height, "the line stands outside the row or card")
        audit(surface, owned: Self.opener, bottomChrome: bottomChrome)
        opener.tap()
        settle(1)
        XCTAssertEqual(opener.value as? String, closed)
        XCTAssertEqual(opener.frame.height, height, accuracy: 1)
    }
}
