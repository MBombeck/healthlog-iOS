import Foundation
@testable import HealthLog
import Testing

/// **Bughunt 5, N9 — the watch crown readout follows the locale.**
@Suite("Bughunt 5 — watch measure readout (N9)")
struct WatchMeasureFormatTests {
    @Test("weight on a German watch reads 70,5, on an English one 70.5")
    func decimalSeparatorFollowsLocale() {
        #expect(WatchMeasureFormat.displayValue(70.5, step: 0.1, locale: Locale(identifier: "de_DE")) == "70,5")
        #expect(WatchMeasureFormat.displayValue(70.5, step: 0.1, locale: Locale(identifier: "en_US")) == "70.5")
    }

    @Test("whole-number kinds stay whole, without grouping")
    func integerKinds() {
        #expect(WatchMeasureFormat.displayValue(119.6, step: 1, locale: Locale(identifier: "de_DE")) == "120")
        #expect(WatchMeasureFormat.displayValue(1200, step: 1, locale: Locale(identifier: "de_DE")) == "1200")
    }

    @Test("a VoiceOver swipe moves the readout by one step (#305)")
    func adjustableStepsByOne() {
        #expect(WatchMeasureFormat.adjusted(120, step: 1, increment: true, in: 60 ... 260) == 121)
        #expect(WatchMeasureFormat.adjusted(120, step: 1, increment: false, in: 60 ... 260) == 119)
    }

    @Test("swipes stop at the ends of the crown range (#305)")
    func adjustableClampsToRange() {
        #expect(WatchMeasureFormat.adjusted(260, step: 1, increment: true, in: 60 ... 260) == 260)
        #expect(WatchMeasureFormat.adjusted(60, step: 1, increment: false, in: 60 ... 260) == 60)
    }

    @Test("fractional steps stay on the grid after many swipes (#305)")
    func adjustableStaysOnGrid() {
        var value = 70.0
        for _ in 0 ..< 10 {
            value = WatchMeasureFormat.adjusted(value, step: 0.1, increment: true, in: 20 ... 300)
        }
        #expect(WatchMeasureFormat.displayValue(value, step: 0.1, locale: Locale(identifier: "en_US")) == "71.0")
        #expect(abs(value - 71) < 0.000_001)
    }
}
