import XCTest

/// **Server 1.50, the small alignments, photographed** (`-uitest-s150-pack`,
/// `Server150PackFixtures`).
///
/// - `test_24_integrationsOverview`: Settings, Integrations with the rows of
///   `GET /api/integrations/overview`: sources, channels, then what can be
///   added.
/// - `test_24_medicationDetail`: a medication page with the Today card, the
///   adherence from the server's long window, and the menu in the bar.
///
/// Each walk runs twice, dark and light, and names its pictures after the
/// look. Navigation is soft like the rest of the sweep. Only runs when
/// `HL_SWEEP_OUT` is set.
extension QASweepScreenshotsTest {
    func test_24_integrationsOverview() {
        // A first launch lets the app remember the server's feature keys, as
        // on an installation that has met this server before.
        boot(extra: [Server150PackSweep.argument])
        app.terminate()
        for look in Server150PackSweep.looks {
            boot(extra: [Server150PackSweep.argument] + look.arguments)
            tab("ellipsis")
            if tap(app.buttons["more.toolbar.gear"], "settings gear") {
                settle(2)
                if tap(element("settings.hub.integrations"), "integrations") {
                    settle(4)
                    if probe("settings.integrations.overview.sources") == nil { note("24: overview sources card not shown") }
                    shotToEnd("24-integrations-overview-\(look.name)")
                }
            }
            app.terminate()
        }
    }

    /// The connection page in its shapes (#286): a key form, a sign-in
    /// that needs the person's own app, a connection that asks for a new
    /// sign-in, and one with a home place, each with "Advanced" open.
    func test_24_connections() {
        boot(extra: [Server150PackSweep.argument])
        app.terminate()
        for look in Server150PackSweep.looks {
            boot(extra: [Server150PackSweep.argument] + look.arguments)
            tab("ellipsis")
            if tap(app.buttons["more.toolbar.gear"], "settings gear") {
                settle(2)
                visit("settings.hub.integrations", "24-connections-list-\(look.name)") {
                    self.visit("settings.integrations.overview.row.withings", "24-connection-withings-\(look.name)") {
                        self.openAdvanced("24-connection-withings-advanced-\(look.name)")
                    }
                    self.visit("settings.integrations.overview.row.dawarich", "24-connection-dawarich-\(look.name)") {
                        self.openAdvanced("24-connection-dawarich-advanced-\(look.name)")
                    }
                    self.visit("settings.integrations.overview.add.garmin", "24-connection-garmin-\(look.name)")
                    self.visit("settings.integrations.overview.add.google-health", "24-connection-google-\(look.name)")
                }
            }
            app.terminate()
        }
    }

    private func openAdvanced(_ name: String) {
        if tap(element("connection.advanced"), "advanced") { shotToEnd(name) }
    }

    /// The answers to the pack: the overview on a device that cannot
    /// connect Apple Health, and the email channel on Notifications.
    func test_25_appleHealthWithoutDevice() {
        boot(extra: [Server150PackSweep.argument])
        app.terminate()
        boot(extra: [Server150PackSweep.argument, "-uitest-s150-no-healthkit"] + HermeticAppearance.lightArguments)
        tab("ellipsis")
        if tap(app.buttons["more.toolbar.gear"], "settings gear") {
            settle(2)
            if tap(element("settings.hub.integrations"), "integrations") {
                settle(4)
                if probe("settings.integrations.overview.row.apple-health") == nil { note("25: apple-health row not shown") }
                scrollUpToTop()
                shotToEnd("25-integrations-no-healthkit-hell")
            }
        }
        app.terminate()
    }

    func test_25_emailChannel() {
        boot(extra: [Server150PackSweep.argument])
        app.terminate()
        boot(extra: [Server150PackSweep.argument] + HermeticAppearance.lightArguments)
        tab("ellipsis")
        if tap(app.buttons["more.toolbar.gear"], "settings gear") {
            settle(2)
            if tap(element("settings.hub.notifications"), "notifications") {
                settle(4)
                if probe("notifications.email.card") == nil { note("25: email card not shown") }
                shot("25-notifications-email-hell")
            }
        }
        app.terminate()
    }

    func test_24_medicationDetail() {
        for look in Server150PackSweep.looks {
            boot(extra: ["-uitest-area-meds", Server150PackSweep.argument] + look.arguments)
            tab("pills.fill")
            for (id, slug) in [("mkshot-med-lisinopril", "daily"), ("mkshot-med-trulicity", "weekly")] {
                scrollUpToTop()
                guard let card = probe("medications.card.\(id)") else {
                    note("24: medication card not found: \(id)")
                    continue
                }
                card.tap()
                settle(4)
                if probe("MedicationDetail.today") == nil { note("24: Today card not shown on \(slug)") }
                shotToEnd("24-med-detail-\(slug)-\(look.name)")
                scrollUpToTop()
                if slug == "daily", tap(app.buttons["MedicationDetail.menu"], "menu in the bar") {
                    settle(1.5)
                    shot("24-med-detail-menu-\(look.name)")
                    // Close the menu without choosing.
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap()
                    settle(1)
                }
                goBack()
            }
            app.terminate()
        }
    }
}

private enum Server150PackSweep {
    static let argument = "-uitest-s150-pack"

    /// Dark and light in one run, whatever look the sweep itself was
    /// started with: the light arguments set the app's own choice.
    static let looks: [(name: String, arguments: [String])] = [
        ("dunkel", []),
        ("hell", HermeticAppearance.lightArguments)
    ]
}
