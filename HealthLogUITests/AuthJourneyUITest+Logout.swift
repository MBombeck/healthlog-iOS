import XCTest

extension AuthJourneyUITest {
    @MainActor
    func testLogoutReturnsToOnboarding() {
        signOut(launchSignedIn())
    }

    /// The usual case: the session is from an earlier start. The sign-out hung
    /// there on a badge iOS never confirmed, with the account's data gone and
    /// its page still up.
    @MainActor
    func testLogoutAfterARestartReturnsToOnboarding() {
        launchSignedIn().terminate()
        signOut(launchSignedIn())
    }

    @MainActor
    private func launchSignedIn() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-uitest-hermetic",
            "-uitest-ack-disclaimer",
            "-uitest-disable-biometric-lock"
        ]
        app.launch()
        let dashboardAppeared = app.staticTexts["dashboard.greeting"].waitForExistence(timeout: 30)
        if !dashboardAppeared { attachFailureDiagnostics(app: app, label: "logout-dashboard-missing") }
        XCTAssertTrue(dashboardAppeared, "Hermetic boot did not reach the Dashboard")
        return app
    }

    @MainActor
    private func signOut(_ app: XCUIApplication) {
        // More tab → gear → Account → Sign out.
        let moreTab = tabBarButton(app, symbol: "ellipsis")
        let moreTabAppeared = moreTab.waitForExistence(timeout: 15)
        if !moreTabAppeared { attachFailureDiagnostics(app: app, label: "logout-more-tab-missing") }
        XCTAssertTrue(moreTabAppeared, "More tab missing")
        AdaptiveShell.open(.more, in: app, button: moreTab, until: app.buttons["more.toolbar.gear"])

        let gear = app.buttons["more.toolbar.gear"]
        XCTAssertTrue(gear.waitForExistence(timeout: 15), "Settings gear missing on More")
        gear.tap()

        let accountRow = anyElement(app, "settings.hub.account")
        XCTAssertTrue(accountRow.waitForExistence(timeout: 15), "Account row missing in Settings")
        accountRow.tap()

        let signOut = anyElement(app, "more.row.sign_out")
        XCTAssertTrue(signOut.waitForExistence(timeout: 15), "Sign-out row missing on the Account screen")
        signOut.tap()

        answerLogoutConfirmation(app)

        // Logout drops the session → RootView swaps back to onboarding.
        let welcome = app.buttons["onboarding.welcome.cta"]
        let welcomeAppeared = welcome.waitForExistence(timeout: 25)
        if !welcomeAppeared { attachLogoutState(app) }
        XCTAssertTrue(welcomeAppeared, "Logout should return to the onboarding welcome screen")
    }

    /// Where a sign-out that never reached the welcome screen stopped.
    ///
    /// The hierarchy dump alone cannot tell the three ways it can stop apart:
    /// the confirmation still up (the answer never landed), the row disabled
    /// (the sign-out is still running), or the row enabled again under an
    /// intact session (the sign-out ended without ending the session). One line
    /// names which, so the next red run is read from the result bundle.
    @MainActor
    func attachLogoutState(_ app: XCUIApplication) {
        attachFailureDiagnostics(app: app, label: "logout-welcome-missing")
        let row = app.descendants(matching: .any).matching(identifier: "more.row.sign_out").firstMatch
        let state = [
            "confirmation on screen: \(app.alerts.firstMatch.exists || app.sheets.firstMatch.exists)",
            "sign-out row present: \(row.exists)",
            "sign-out row enabled: \(row.exists && row.isEnabled)",
            "dashboard greeting present: \(app.staticTexts["dashboard.greeting"].exists)"
        ].joined(separator: "\n")
        let attachment = XCTAttachment(string: state)
        attachment.name = "logout-welcome-missing-state"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
