import XCTest

extension AuthJourneyUITest {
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
