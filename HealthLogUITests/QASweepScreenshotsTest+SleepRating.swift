import XCTest

/// **The own night rating, photographed** (server 1.51, #236,
/// `-uitest-sleep-rating`, `SleepRatingFixtures`).
///
/// `test_23c_sleepRating`: Home with last night's ask on the ask card, the
/// sheet its "Rate" opens, then the night card of the hypnogram with its
/// five faces, unrated and after a tap.
///
/// Navigation is soft like the rest of the sweep. Only runs when
/// `HL_SWEEP_OUT` is set.
extension QASweepScreenshotsTest {
    private static let sleepRatingKeys = #""daily.asks\ndaily.morning\ndaily.scores-short-labels\nsleep.night-rating""#

    func test_23c_sleepRating() {
        boot(extra: [
            "-uitest-scores", "-uitest-home-d", SleepRatingSweep.argument,
            "-hl.server.featureKeys", Self.sleepRatingKeys
        ])
        let row = element("dashboard.asks.row.sleep_rating")
        for _ in 0 ..< 6 where !(row.exists && row.isHittable) {
            scrollDown()
        }
        guard row.exists else {
            note("23c: sleep ask not on the ask card")
            return
        }
        shot("23c-home-sleep-ask")
        // The primary button stands at the trailing edge, after "Later".
        let rate = row.buttons.element(boundBy: row.buttons.count - 1)
        if rate.exists { rate.tap() } else { note("23c: no Rate button on the ask") }
        settle(2)
        if element("sleep.rating.askSheet").exists || element("sleep.rating.faces").exists {
            shot("23c-ask-sheet")
        } else {
            note("23c: the faces sheet did not open")
        }
        let close = element("hl.sheet.close")
        if close.exists { close.tap() } else { app.swipeDown() }
        settle(2)

        openDeepLink("healthlog://insights/sleep")
        settle(6)
        let hypnogram = element("insights.metric.sleep.hypnogram")
        for _ in 0 ..< 12 where !(hypnogram.exists && hypnogram.isHittable) {
            scrollDown()
        }
        guard hypnogram.exists else {
            note("23c: hypnogram row not on the sleep page")
            return
        }
        hypnogram.tap()
        settle(4)
        let faces = element("sleep.rating.faces")
        if !faces.exists { note("23c: no faces on the night card") }
        shot("23c-night-unrated")
        let good = element("sleep.rating.face.4")
        if good.exists { good.tap() } else { note("23c: face 4 not found") }
        settle(2)
        shot("23c-night-rated")
    }
}

/// The overlay switch of the sleep rating fixtures (`SleepRatingFixtures`).
enum SleepRatingSweep {
    static let argument = "-uitest-sleep-rating"
}
