import Foundation
@testable import HealthLog
import Testing

/// The calm "sync disrupted" line names a start time only for a relay that is
/// actually not `ok`, and a start that is not today carries its date. Device
/// test 23.11.: relay `ok` since yesterday 09:23, intake sync degraded → the
/// line read "seit 09:23" at 07:15, a time later than now and no date.
@MainActor
@Suite("Relay degraded line: honest start time")
struct RelayDegradedLineTests {
    private func capability(state: RelayCapability.State, since: Date?) -> RelayCapability {
        var capability = RelayCapability()
        capability.state = state
        capability.since = since
        return capability
    }

    @Test("an ok relay names no start, whatever its since")
    func okRelayHasNoTime() {
        let now = Date()
        let since = now.addingTimeInterval(-22 * 3600)
        #expect(PushRelayCopy.degradedSinceLabel(capability: capability(state: .ok, since: since), now: now) == nil)
    }

    @Test("a degraded relay since earlier today names the time only")
    func todayNamesTime() {
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
        let since = now.addingTimeInterval(-3600)
        let label = PushRelayCopy.degradedSinceLabel(capability: capability(state: .degraded, since: since), now: now)
        #expect(label == HLTimeFormat.time(since))
    }

    @Test("a degraded relay since yesterday names the date too")
    func yesterdayNamesDate() {
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(7 * 3600)
        let since = now.addingTimeInterval(-22 * 3600)
        let label = PushRelayCopy.degradedSinceLabel(capability: capability(state: .degraded, since: since), now: now)
        #expect(label == HLDateFormat.dateTime(since))
        #expect(label != HLTimeFormat.time(since))
    }

    @Test("a start in the future is never shown")
    func futureStartHidden() {
        let now = Date()
        #expect(PushRelayCopy.degradedSinceLabel(capability: capability(state: .down, since: now.addingTimeInterval(600)), now: now) == nil)
    }
}
