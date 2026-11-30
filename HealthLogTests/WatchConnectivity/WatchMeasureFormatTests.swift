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
}
