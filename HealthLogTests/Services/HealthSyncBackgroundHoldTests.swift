@testable import HealthLog
import Testing

/// Which of iOS's limits the Apple Health page names (#299).
@Suite("Background sync hold")
struct HealthSyncBackgroundHoldTests {
    typealias Conditions = HealthSyncBackgroundHold.Conditions

    @Test("a denied or restricted refresh is named, an available or unknown one is not")
    func refresh() {
        #expect(Conditions(refresh: .available, isLowPowerMode: false).hold == nil)
        #expect(Conditions(refresh: .unknown, isLowPowerMode: false).hold == nil)
        #expect(Conditions(refresh: .denied, isLowPowerMode: false).hold == .refreshOff)
        #expect(Conditions(refresh: .restricted, isLowPowerMode: false).hold == .refreshRestricted)
    }

    @Test("Low Power Mode is the one line, whatever the switch says", arguments: [
        Conditions.Refresh.available, .denied, .restricted, .unknown
    ])
    func lowPowerWins(refresh: Conditions.Refresh) {
        #expect(Conditions(refresh: refresh, isLowPowerMode: true).hold == .lowPowerMode)
    }
}
