import XCTest

/// The small parts of ticket round 2 (#257 to #273), each on its screen
/// and side by side on the parts page. Navigation is soft like the rest of
/// the sweep. Only runs when `HL_SWEEP_OUT` is set.
extension QASweepScreenshotsTest {
    func test_52a_partsPage() {
        bootBuildingBlocks(extra: ["-uitest-building-blocks-parts"])
        shotToEnd("52-parts")
    }

    /// #257: the mood calendar and the adherence calendar on one grid.
    func test_52b_heatmaps() {
        boot(extra: ["-uitest-area-meds"])
        openDeepLink("healthlog://insights/mood")
        settle(5)
        shotToEnd("52-heatmap-mood")
        openDeepLink("healthlog://insights/medications")
        settle(5)
        shotToEnd("52-heatmap-medications")
    }

    /// #260: three medallions across on a phone, up to five on an iPad.
    func test_52d_achievements() {
        boot()
        guard openMore(), let row = probe("more.row.achievements") else {
            note("52d: no achievements row")
            return
        }
        row.tap()
        settle(3)
        shotToEnd("52-achievements")
    }

    /// #262: the pages that list who has access. The fixtures hold no
    /// access, so the rows themselves stand on the parts page (52a).
    func test_52e_accessPages() {
        boot()
        guard openSettings() else { return }
        for (row, slug) in [("mcp", "mcp"), ("apiTokens", "tokens"), ("devices", "devices")] {
            scrollUpToTop()
            guard let target = deepProbe("settings.hub.\(row)") else {
                note("52e: settings row not present: \(row)")
                continue
            }
            target.tap()
            settle(3)
            shotPair("52-access-\(slug)")
            goBack()
        }
        scrollUpToTop()
        guard let account = deepProbe("settings.hub.account") else {
            note("52e: no account row")
            return
        }
        account.tap()
        settle(2)
        guard let security = deepProbe("settings.account.securityRow") else {
            note("52e: no security row")
            return
        }
        security.tap()
        settle(2)
        for row in ["sessionsRow", "passkeysRow"] {
            guard let target = probe("settings.security.\(row)") else {
                note("52e: \(row) not reached")
                continue
            }
            target.tap()
            settle(3)
            shotPair("52-access-\(row)")
            goBack()
        }
    }

    /// #271: a past conversation in reading width, where the account
    /// holds one; the bubbles themselves stand on the parts page (52a).
    func test_52f_pastConversation() {
        boot()
        guard openSettings(), let assistant = deepProbe("settings.hub.ai") else {
            note("52f: no assistant row")
            return
        }
        assistant.tap()
        settle(2)
        guard let coach = deepProbe("SettingsAIScreen.coach.row") else {
            note("52f: no coach row")
            return
        }
        coach.tap()
        settle(2)
        guard let past = deepProbe("settings.coach.conversationsRow") else {
            note("52f: no row for past conversations")
            return
        }
        past.tap()
        settle(3)
        let first = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'coachConversations.row.'")).firstMatch
        if tap(first, "past conversation") {
            settle(3)
            shotPair("52-past-conversation")
        }
    }

    /// #272: the timeline and the medical sources with the head of the
    /// other sections; in a regular window both stand in the sidebar.
    func test_52g_sectionHeads() {
        boot(extra: ["-uitest-timeline"])
        openDeepLink("healthlog://timeline")
        settle(6)
        shotPair("52-head-timeline")
        // On the phone the timeline stands on its side over More; only the
        // regular window has both as sections.
        if AdaptiveShell.isRegular(app), openArea("medical_sources") {
            shotPair("52-head-sources")
        }
    }

    /// #273: the cycle ring; on the Duo's outer screen and the small
    /// iPhone it stands in 320 points.
    func test_52h_cycleRing() {
        boot(extra: ["-uitest-area-meds", "-hl.settings.cycleTracking.optIn", "YES"])
        for _ in 0 ..< 4 {
            answerHealthAccess()
            settle(1.5)
        }
        guard openArea("cycle") else { return }
        answerHealthAccess()
        settle(2)
        shotPair("52-cycle-ring")
    }

    /// #259: the figures of a workout, of a night and of the same-time
    /// comparison in the statistic raster.
    func test_52c_figures() {
        boot(extra: ["-uitest-area-meds"])
        if openArea("workouts") {
            let first = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH 'workouts.row.'")).firstMatch
            if tap(first, "workout row") {
                settle(3)
                shotPair("52-figures-workout")
                goBack()
            }
        }
        openDeepLink("healthlog://insights/sleep")
        settle(5)
        shotToEnd("52-figures-sleep")
        scrollUpToTop()
        if let night = probe("insights.metric.sleep.hypnogram") {
            night.tap()
            settle(3)
            shotPair("52-figures-night")
            goBack()
        } else {
            note("52c: no night row")
        }
        openDeepLink("healthlog://insights/steps")
        settle(5)
        shotToEnd("52-figures-same-time")
    }
}
