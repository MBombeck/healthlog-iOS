import XCTest

/// The visit list (HealthLog#2043, `-uitest-visits`): the list with a booked
/// and two past visits, then the booked visit with its checklist and the done
/// one with reason and outcome (beside the list in a wide window), each dark
/// and light. Only runs when `HL_SWEEP_OUT` is set.
extension QASweepScreenshotsTest {
    func test_44_visits() {
        // The rows by the practice that titles them, in the fixture's words.
        let practices: [(String, [UITestLanguage: String])] = [
            ("booked", [.de: "Hautpraxis am Markt", .en: "Market Square Skin Clinic"]),
            ("done", [.de: "Hausarztpraxis Lindenstraße", .en: "Linden Street Family Practice"])
        ]
        for (look, arguments) in [("dark", [String]()), ("light", HermeticAppearance.lightArguments)] {
            boot(extra: arguments + ["-uitest-visits"])
            guard openArea("visits") else { return }
            settle(2)
            shot("44-visits-list-\(look)")
            // The form of a new visit and the address book under the list.
            if tap(app.buttons["visits.toolbar.add"].firstMatch, "add a visit") {
                settle(2)
                shot("44-visits-form-\(look)")
                app.buttons["hl.sheet.close"].firstMatch.tap()
                settle(1.5)
            }
            if tap(app.descendants(matching: .any)["visits.practitioners"].firstMatch, "address book") {
                settle(2)
                shot("44-visits-practitioners-\(look)")
                app.navigationBars.buttons.firstMatch.tap()
                settle(1.5)
            }
            for (name, titles) in practices {
                guard let title = titles[language] ?? titles[.en] else { continue }
                let row = app.descendants(matching: .any)
                    .matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
                if tap(row, "visit \(name)") {
                    settle(2)
                    shot("44-visits-detail-\(name)-\(look)")
                    if !AdaptiveShell.isRegular(app) {
                        app.navigationBars.buttons.firstMatch.tap()
                        settle(1.5)
                    }
                }
            }
        }
    }
}
