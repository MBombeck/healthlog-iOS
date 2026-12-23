import Foundation
@testable import HealthLog
import Testing

/// Bughunt #23: a load stamped the data-change count from its end. An
/// invalidation that landed while it read (a write somewhere else) was then
/// counted as seen, and the page skipped its load for up to five minutes with
/// the old data. It now stamps the count from its start plus its own bumps:
/// the pre-load of a cumulative chart invalidates the series it reads again,
/// and that must not make the page load on every return (#204).
@MainActor
@Suite("LoadFreshness — own and foreign data changes during a load", .serialized)
struct LoadFreshnessOwnBumpsTests {
    @Test("a change by someone else during the load opens it again")
    func foreignBumpDuringLoadReopens() async {
        let freshness = LoadFreshness()
        var runs = 0
        await freshness.run("chart") {
            runs += 1
            // Another writer, not the load: a detached task carries no task
            // locals.
            await Task.detached { DataChangeEpoch.bump() }.value
            return true
        }
        #expect(!freshness.isFresh("chart"), "the load did not read what changed while it ran")
        await freshness.run("chart") {
            runs += 1
            return true
        }
        #expect(runs == 2)
    }

    @Test("a change the load made itself does not open it again")
    func ownBumpDuringLoadStaysFresh() async {
        let freshness = LoadFreshness()
        var runs = 0
        await freshness.run("steps") {
            runs += 1
            // The pre-load invalidates the series it is about to read again.
            DataChangeEpoch.bump()
            await Task { DataChangeEpoch.bump() }.value
            return true
        }
        #expect(freshness.isFresh("steps"))
        await freshness.run("steps") {
            runs += 1
            return true
        }
        #expect(runs == 1)
    }

    @Test("work a load hands to a detached task counts as its own when it carries the owner")
    func reboundOwnerCountsAsOwn() async {
        let freshness = LoadFreshness()
        await freshness.run("energy") {
            // What `refreshHealthKitDailyStatsForToday` does for its detached pass.
            let owner = DataChangeEpoch.ownBumps
            await Task.detached {
                DataChangeEpoch.$ownBumps.withValue(owner) { DataChangeEpoch.bump() }
            }.value
            return true
        }
        #expect(freshness.isFresh("energy"))
    }

    @Test("an outer load hears the bumps of a load it awaits")
    func nestedLoadBumpsReachTheOuterLoad() async {
        let outer = LoadFreshness()
        let inner = LoadFreshness()
        await outer.run("page") {
            await inner.run("card") {
                DataChangeEpoch.bump()
                return true
            }
            return true
        }
        #expect(outer.isFresh("page"))
        #expect(inner.isFresh("card"))
    }

    @Test("a change after the load stays a change")
    func bumpAfterLoadReopens() async {
        let freshness = LoadFreshness()
        await freshness.run("page") { true }
        DataChangeEpoch.bump()
        #expect(!freshness.isFresh("page"))
    }
}
