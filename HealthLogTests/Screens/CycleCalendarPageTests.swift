import Foundation
@testable import HealthLog
import Testing

/// #287: the way to the calendar subscription, which only the browser can set up.
@Suite("Cycle calendar page")
struct CycleCalendarPageTests {
    @Test("The row opens the cycle settings of the configured server", arguments: [
        ("https://health.example.org", "https://health.example.org/cycle?tab=settings"),
        ("https://example.org/healthlog/", "https://example.org/healthlog/cycle?tab=settings")
    ])
    func address(server: String, expected: String) {
        let url = CycleCalendarPage.url(server: URL(string: server), access: .ownerOnly)
        #expect(url?.absoluteString == expected)
    }

    @Test("No row without a server or on a record that is not the person's own")
    func hidden() {
        let server = URL(string: "https://health.example.org")
        #expect(CycleCalendarPage.url(server: nil, access: .ownerOnly) == nil)
        for kind in [AccountRecordKind.shared, .managed, .unknown] {
            let access = AccountAccess(accounts: [], active: nil, recordKind: kind, canSwitch: true)
            #expect(CycleCalendarPage.url(server: server, access: access) == nil)
        }
    }
}
