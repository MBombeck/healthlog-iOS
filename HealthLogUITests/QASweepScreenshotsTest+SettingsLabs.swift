import UIKit
import XCTest

/// **iOS 1.4 B2-c — Settings, labs, records and the coach, photographed whole.**
///
/// The before-and-after pictures of the B2-c area: every Settings screen the
/// hub reaches (and the sub-screens behind them), the labs, documents and
/// records screens from More, the share screen and the coach sheet. Each screen
/// is shot from the top to its end, then its info sheet when the screen has one
/// (any navigation-bar button whose identifier ends in `.info`). Navigation is
/// soft like the rest of the sweep: a missing row is a line in `_notes.txt`.
/// Only runs when `HL_SWEEP_OUT` is set.
extension QASweepScreenshotsTest {
    /// The first half of the Settings walk (hub to integrations). Split from
    /// the second half so neither runs into the 900 s test allowance.
    func test_17a_settingsArea() {
        boot()
        guard openSettings() else { return }
        walkToEnd("14-hub")
        visit("settings.hub.account", "14-account") {
            self.visit("settings.account.profileRow", "14-account-profile")
            self.visit("settings.account.securityRow", "14-account-security") {
                self.visit("settings.security.passkeysRow", "14-account-passkeys")
                self.visit("settings.security.twoFactorManageRow", "14-account-2fa")
                self.visit("settings.security.sessionsRow", "14-account-sessions")
            }
        }
        visit("settings.hub.dashboard", "14-appearance") {
            self.visit("settings.dashboard.customizeRow", "14-appearance-tiles")
            self.visit("settings.dashboard.insightsCustomizeRow", "14-appearance-insights")
        }
        visit("settings.hub.integrations", "14-integrations") {
            self.visit("settings.integrations.appleHealthRow", "14-applehealth") {
                self.visit("settings.integrations.appleHealthImportRow", "14-ahimport")
                self.visit("settings.integrations.healthAccessRow", "14-healthaccess")
                self.visit("settings.integrations.hkDiagnosticsRow", "14-syncdiag") {
                    self.visit("settings.hkdiag.supportDiagnosticsEntry", "14-syncdiag-support")
                }
            }
            self.visit("settings.integrations.vendorMonitorRow", "14-vendormonitor")
            self.visit("settings.integrations.withingsRow", "14-withings")
            self.visit("settings.integrations.whoopRow", "14-whoop")
        }
    }

    /// The second half of the Settings walk (Siri to about).
    func test_17a2_settingsAreaRest() {
        boot()
        tab("ellipsis")
        guard tap(app.buttons["more.toolbar.gear"], "settings gear") else { return }
        settle(2)
        for (row, name) in [
            ("siri", "14-siri"), ("widgets", "14-widgets"), ("mcp", "14-mcp"), ("apiTokens", "14-apitokens")
        ] {
            visit("settings.hub.\(row)", name)
        }
        visit("settings.hub.sources", "14-sources") {
            self.visit("settings.sources.priority.edit", "14-sources-editor")
        }
        visit("settings.hub.ai", "14-ai") {
            self.visit("SettingsAIScreen.coach.row", "14-coachsettings") {
                self.visit("settings.coach.conversationsRow", "14-coach-conversations")
                self.visit("settings.coach.memoryRow", "14-coach-memory")
                self.visit("settings.coach.aboutMeRow", "14-coach-aboutme")
            }
        }
        visit("settings.hub.serverSync", "14-server")
        visit("settings.hub.export", "14-export") {
            self.visit("settings.export.importRow", "14-export-import")
        }
        for (row, name) in [("healthScore", "14-healthscore"), ("modules", "14-modules"), ("advanced", "14-advanced")] {
            visit("settings.hub.\(row)", name)
        }
        visit("settings.hub.about", "14-about") {
            self.visit("settings.about.medicalSourcesLink", "14-medicalsources")
        }
    }

    func test_17b_recordsArea() {
        boot(extra: ["-uitest-citations"])
        openMore()
        visitArea("labs", "14-labs") {
            guard let opening = self.openLabMarker() else {
                self.note("labs: no biomarker row")
                return
            }
            self.walkToEnd("14-labs-biomarker")
            self.infoSheet("14-labs-biomarker", identifier: "biomarker.detail.info")
            // Beside the table nothing was pushed; the bar's first button
            // there is the list's menu, not a way back.
            if opening == .pushed { self.goBack() }
        }
        visitArea("documents", "14-documents")
        visit("more.row.about_me", "14-aboutme") {
            self.visit("aboutMe.row.anamnesis", "14-anamnesis")
            self.visit("aboutMe.injectionSitesRow", "14-injectionsites")
        }
        visit("more.row.allergies", "14-allergies")
        visit("more.row.family_history", "14-familyhistory")
        visitArea("measurements", "14-measurements") {
            self.visit("measurements.picker.customMetrics", "14-custommetrics")
        }
        scrollUpToTop()
        if openMore(), tap(app.buttons["more.toolbar.share"], "share glyph") {
            settle(4)
            walkToEnd("14-share")
            infoSheet("14-share")
            visit("sharing.unified.manageLinks", "14-share-links")
            goBack()
        }
    }

    func test_17c_coach() {
        boot()
        openDeepLink("healthlog://coach")
        settle(5)
        // The link lands on Insights before its sheet listens; the header's
        // sparkle opens the coach (or, without consent, its choice).
        for id in ["InsightsScreen.askCoachCollapsedCoin.header", "InsightsScreen.enableCoachCoin.header"] {
            let coin = app.buttons[id]
            if coin.waitForExistence(timeout: 3), coin.isHittable {
                coin.tap()
                settle(3)
                break
            }
        }
        walkToEnd("14-coach")
        dismissSheet()
    }

    /// **The Dynamic Type pass.** Today and the Settings pages
    /// this unit reworked, at the large text sizes: by default XXL (the
    /// largest standard size) and AX-XXXL (the largest accessibility size),
    /// each a fresh launch, pictures prefixed `18-xxl-` and `18-ax5-`.
    /// `HL_SWEEP_DT_SIZES` (comma-separated content size category names)
    /// narrows the set. Runs only with `HL_SWEEP_DT=1`, so the area walks
    /// above do not pay for it.
    func test_18_dynamicTypeTodaySettings() {
        guard env["HL_SWEEP_DT"] == "1" else {
            expectsNoPicture = true
            return
        }
        let sizes = (env["HL_SWEEP_DT_SIZES"] ?? "UICTContentSizeCategoryXXL,UICTContentSizeCategoryAccessibilityXXXL")
            .split(separator: ",").map(String.init)
        for size in sizes {
            let tag = size.contains("Accessibility") ? "18-ax5" : "18-xxl"
            boot(extra: ["-UIPreferredContentSizeCategoryName", size])
            walkToEnd("\(tag)-today")
            tab("ellipsis")
            guard tap(app.buttons["more.toolbar.gear"], "settings gear") else { continue }
            settle(2)
            walkToEnd("\(tag)-hub")
            visit("settings.hub.account", "\(tag)-account")
            visit("settings.hub.dashboard", "\(tag)-appearance")
            visit("settings.hub.integrations", "\(tag)-integrations") {
                self.visit("settings.integrations.appleHealthRow", "\(tag)-applehealth") {
                    self.visit("settings.integrations.hkDiagnosticsRow", "\(tag)-syncdiag")
                }
                self.visit("settings.integrations.withingsRow", "\(tag)-withings")
            }
            visit("settings.hub.ai", "\(tag)-ai") {
                self.visit("SettingsAIScreen.coach.row", "\(tag)-coachsettings")
            }
            visit("settings.hub.export", "\(tag)-export")
            visit("settings.hub.about", "\(tag)-about")
            app.terminate()
        }
    }

    // MARK: - Account and Apple Health walks of `test_06_settings`

    func profileWalk() {
        guard let profile = probe("settings.account.profileRow") else {
            note("Account: profile row missing")
            return
        }
        profile.tap()
        settle(3)
        shot("06-profile-top")
        // Units sit at the end of the form — walk down to them.
        for step in 1 ... 5 {
            scrollDown()
            shot("06-profile-scroll\(step)")
        }
        goBack()
        settle(1)
    }

    /// About > Licenses (1.7): the list, then the first package's full text.
    func licensesWalk() {
        guard let licenses = probe("settings.about.licensesLink") else {
            note("About: licenses row missing")
            return
        }
        licenses.tap()
        settle(2.5)
        shotPair("06-licenses")
        scrollUpToTop()
        if let package = probe("settings.licenses.package.fhirmodels") {
            package.tap()
            settle(2.5)
            shotPair("06-license-detail")
            goBack()
            settle(1)
        } else {
            note("Licenses: first package row missing")
        }
        goBack()
        settle(1)
    }

    func appleHealthWalk() {
        guard let appleHealth = probe("settings.integrations.appleHealthRow") else {
            note("Integrations: Apple Health row missing")
            return
        }
        appleHealth.tap()
        settle(3)
        shotPair("06-applehealth")
        scrollUpToTop()
        if let diag = probe("settings.integrations.hkDiagnosticsRow") {
            diag.tap()
            settle(3)
            shotPair("06-sync-diagnostics")
            for step in 2 ... 4 {
                scrollDown()
                shot("06-sync-diagnostics-scroll\(step)")
            }
            // The walk ended past the refusal card; `probe` only scrolls down.
            scrollUpToTop()
            if let list = probe("settings.hkdiag.skippedList") {
                list.tap()
                settle(2)
                shotPair("06-sync-diagnostics-rejected")
                goBack()
            } else {
                note("Sync diagnostics: no rejection list (register empty)")
            }
            goBack()
        } else {
            note("Apple Health: diagnostics row missing")
        }
        goBack()
        settle(1)
    }

    // MARK: - Walk primitives

    /// Opens the row `identifier` (scrolling to it), photographs the screen to
    /// its end and its info sheet, runs `then` on it, and goes back.
    /// Like `visit` for a More row, but for an area that is a sidebar tab in
    /// a regular window: opened there, walked, and More opened again for the
    /// rows that follow.
    private func visitArea(_ row: String, _ name: String, then: (() -> Void)? = nil) {
        guard sectionTitle(forMoreRow: row) != nil, AdaptiveShell.isRegular(app) else {
            visit("more.row.\(row)", name, then: then)
            return
        }
        guard openArea(row) else { return }
        walkToEnd(name)
        infoSheet(name)
        if let then {
            then()
        }
        openMore()
    }

    func visit(_ identifier: String, _ name: String, then: (() -> Void)? = nil) {
        scrollUpToTop()
        guard let row = deepProbe(identifier) else {
            note("row not present: \(identifier)")
            return
        }
        row.tap()
        settle(3)
        walkToEnd(name)
        infoSheet(name)
        if let then {
            then()
        }
        leaveDetail(of: identifier)
        settle(1)
    }

    /// The screen from where it stands down to its end: one shot, then one per
    /// scroll until a scroll leaves the picture unchanged (at most sixteen).
    private func walkToEnd(_ name: String) {
        shot("\(name)-top")
        var previous = contentSignature()
        for step in 1 ... 16 {
            scrollDown()
            var current = contentSignature()
            if current == previous {
                // A drag that started on a large button did not scroll; one
                // drag along the margin decides whether this is really the end.
                marginScroll()
                current = contentSignature()
            }
            if current == previous { break }
            previous = current
            shot("\(name)-scroll\(step)")
        }
        scrollUpToTop()
    }

    /// The page between the bars, without the scroll indicator and the left
    /// margin: a whole-screen comparison never matched at the end of a page
    /// after a margin drag, so every walk ran its sixteen steps.
    private func contentSignature() -> Data? {
        guard let image = XCUIScreen.main.screenshot().image.cgImage else { return nil }
        let width = Double(image.width)
        let height = Double(image.height)
        let band = CGRect(x: width * 0.06, y: height * 0.2, width: width * 0.84, height: height * 0.6)
        return image.cropping(to: band).flatMap { UIImage(cgImage: $0).pngData() }
    }

    /// The screen's (i), when it has one: the sheet's top and one scroll.
    private func infoSheet(_ name: String, identifier: String? = nil) {
        // A page with its title in the header (the biomarker) carries the (i)
        // there, outside the navigation bar.
        let info = identifier.map { app.buttons[$0] }
            ?? app.navigationBars.buttons.matching(NSPredicate(format: "identifier ENDSWITH '.info'")).firstMatch
        guard info.waitForExistence(timeout: 2), info.isHittable else { return }
        info.tap()
        settle(2.5)
        shot("\(name)-info-top")
        scrollDown()
        shot("\(name)-info-scroll1")
        dismissSheet()
    }
}
