import XCTest

/// **Server 1.50 B, photographed** (`-uitest-s150b`, `Server150BFixtures`).
///
/// - `test_23b_vorsorgeSeries`: Vorsorge with the next visit as "Sitzung 4
///   von 6" and its series choice, then the series section below the reminders.
/// - `test_23b_seriesDetail`: one series with its counts and sessions.
/// - `test_23b_sleepOverlays`: the hypnogram with pulse and room temperature
///   switched on (two lines, each with its range) and the night's single
///   values under the switches.
///
/// Navigation is soft like the rest of the sweep. Only runs when
/// `HL_SWEEP_OUT` is set.
extension QASweepScreenshotsTest {
    func test_23b_vorsorgeSeries() {
        boot(extra: [Server150BSweep.argument])
        guard openVorsorge150() else { return }
        if probe("visit.next.series") == nil { note("23b: session line not on the next visit") }
        shot("23b-vorsorge-next-visit")
        let section = element("series.section")
        for _ in 0 ..< 8 where !(section.exists && section.isHittable) {
            scrollDown()
        }
        if !section.exists { note("23b: series section not shown") }
        shot("23b-vorsorge-series")
    }

    func test_23b_seriesDetail() {
        boot(extra: [Server150BSweep.argument])
        guard openVorsorge150() else { return }
        let card = element("series.card.ser_physio")
        for _ in 0 ..< 8 where !(card.exists && card.isHittable) {
            scrollDown()
        }
        guard card.exists else {
            note("23b: series card not shown")
            return
        }
        card.tap()
        settle(4)
        shot("23b-series-detail")
        scrollDown()
        shot("23b-series-detail-sessions")
    }

    func test_23b_sleepOverlays() {
        boot(extra: [Server150BSweep.argument])
        openDeepLink("healthlog://insights/sleep")
        settle(6)
        let row = element("insights.metric.sleep.hypnogram")
        for _ in 0 ..< 12 where !(row.exists && row.isHittable) {
            scrollDown()
        }
        guard row.exists else {
            note("23b: hypnogram row not on the sleep page")
            return
        }
        row.tap()
        settle(4)
        shot("23b-sleep-overlays-off")
        for kind in ["pulse", "roomTemperature"] {
            let chip = element("sleep.overlay.\(kind)")
            for _ in 0 ..< 4 where !(chip.exists && chip.isHittable) {
                scrollDown()
            }
            if chip.exists { chip.tap() } else { note("23b: switch \(kind) not shown") }
            settle(1)
        }
        scrollUpToTop()
        shot("23b-sleep-overlays-two")
        scrollDown()
        shot("23b-sleep-overlays-values")
    }

    /// More, then the Vorsorge row.
    private func openVorsorge150() -> Bool {
        tab("ellipsis")
        guard let row = probe("more.row.vorsorge") else {
            note("23b: Vorsorge row not present")
            return false
        }
        row.tap()
        settle(5)
        scrollUpToTop()
        return true
    }
}

private enum Server150BSweep {
    static let argument = "-uitest-s150b"
}
