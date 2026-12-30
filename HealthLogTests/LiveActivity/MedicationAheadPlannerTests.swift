import Foundation
@testable import HealthLog
import Testing

/// #321: the order of a plan ahead. A pass reads the store and then waits
/// for ActivityKit; whatever happens meanwhile, the newest reading decides.
@Suite("The plan ahead: only the newest reading of the store plans")
@MainActor
struct MedicationAheadPlannerTests {
    private typealias Plan = MedicationLiveActivityPlan

    private static let evening = Date.now.addingTimeInterval(3600)
    private static let later = Date.now.addingTimeInterval(7200)

    private static func dose(_ id: String, _ slot: Date) -> Plan.DoseActivity {
        Plan.DoseActivity(medicationId: id, medicationName: "Name \(id)", doseText: "5 mg", scheduledFireDate: slot)
    }

    private static func ahead(_ dose: Plan.DoseActivity?, pass: UInt64) -> Plan.Ahead {
        Plan.Ahead(next: dose, open: dose.map { [$0] } ?? [], pass: pass)
    }

    @Test("one pass plans its dose once, a second one leaves it")
    func plansOnce() async {
        let host = AheadHostDouble(), planner = MedicationAheadPlanner()
        for _ in 0 ..< 2 {
            await planner.plan(Self.ahead(Self.dose("a", Self.evening), pass: planner.begin()), on: host)
        }
        #expect(host.log == ["request a"])
    }

    @Test("read before the sign-out, handed over after it: nothing is planned")
    func olderPassArrivesLast() async {
        let host = AheadHostDouble(), planner = MedicationAheadPlanner()
        let before = Self.ahead(Self.dose("a", Self.evening), pass: planner.begin())
        let signedOut = Self.ahead(nil, pass: planner.begin())
        await planner.plan(signedOut, on: host)
        await planner.plan(before, on: host)
        #expect(host.log.isEmpty)
    }

    @Test("a sign-out while the old Activity is still being ended stops the request")
    func newerPassDuringTheWait() async {
        let host = AheadHostDouble(), planner = MedicationAheadPlanner()
        await planner.plan(Self.ahead(Self.dose("a", Self.evening), pass: planner.begin()), on: host)
        host.duringEnd = { _ = planner.begin() }
        await planner.plan(Self.ahead(Self.dose("a", Self.later), pass: planner.begin()), on: host)
        #expect(host.log == ["request a", "end a"], "the new time is the newer pass's to plan")
    }

    @Test("a dose taken while the pass waits is not planned")
    func settledDuringTheWait() async {
        let host = AheadHostDouble(), planner = MedicationAheadPlanner()
        await planner.plan(Self.ahead(Self.dose("a", Self.evening), pass: planner.begin()), on: host)
        host.duringEnd = { host.settled = ["b"] }
        await planner.plan(Self.ahead(Self.dose("b", Self.later), pass: planner.begin()), on: host)
        #expect(host.log == ["request a", "end a"])
    }

    @Test("the old time goes before the new one comes")
    func movedDose() async {
        let host = AheadHostDouble(), planner = MedicationAheadPlanner()
        await planner.plan(Self.ahead(Self.dose("a", Self.evening), pass: planner.begin()), on: host)
        await planner.plan(Self.ahead(Self.dose("a", Self.later), pass: planner.begin()), on: host)
        #expect(host.log == ["request a", "end a", "request a"])
        #expect(host.planned.map(\.shown.slot) == [Self.later])
    }

    @Test("an earlier dose turns up: in the background the planned one stays, on the next open it is replaced")
    func earlierDoseInTheBackground() async {
        let host = AheadHostDouble(), planner = MedicationAheadPlanner()
        await planner.plan(Self.ahead(Self.dose("a", Self.later), pass: planner.begin()), on: host)
        func both() -> Plan.Ahead {
            let open = [Self.dose("b", Self.evening), Self.dose("a", Self.later)]
            return Plan.Ahead(next: open[0], open: open, pass: planner.begin())
        }
        host.isInBackground = true
        await planner.plan(both(), on: host)
        #expect(host.planned.map(\.shown.medicationId) == ["a"], "a refused request takes nothing away")
        host.isInBackground = false
        await planner.plan(both(), on: host)
        #expect(host.log == ["request a", "refused b", "request b", "end a"])
        #expect(host.planned.map(\.shown.medicationId) == ["b"])
    }

    @Test("where the relay starts Activities the planned one goes and none comes")
    func relayTakesOver() async {
        let host = AheadHostDouble(), planner = MedicationAheadPlanner()
        await planner.plan(Self.ahead(Self.dose("a", Self.evening), pass: planner.begin()), on: host)
        host.relayStartsActivities = true
        await planner.plan(Self.ahead(Self.dose("a", Self.evening), pass: planner.begin()), on: host)
        #expect(host.log == ["request a", "end a"])
    }

    @Test("names hidden: everything goes, and a pass that read the old name plans nothing")
    func forgetsAll() async {
        let host = AheadHostDouble(), planner = MedicationAheadPlanner()
        await planner.plan(Self.ahead(Self.dose("a", Self.evening), pass: planner.begin()), on: host)
        let readBefore = Self.ahead(Self.dose("b", Self.later), pass: planner.begin())
        await planner.forgetAll(on: host)
        await planner.plan(readBefore, on: host)
        #expect(host.planned.isEmpty)
        #expect(host.log == ["request a", "end a"])
    }
}

/// What iOS would hold, without ActivityKit.
@MainActor
final class AheadHostDouble: MedicationAheadHost {
    var relayStartsActivities = false
    var isInBackground = false
    var settled: Set<String> = []
    var duringEnd: (() -> Void)?
    private(set) var planned: [MedicationLiveActivityPlan.Planned] = []
    private(set) var log: [String] = []

    func plannable(_ dose: MedicationLiveActivityPlan.DoseActivity) -> MedicationLiveActivityPlan.Shown? {
        guard !settled.contains(dose.medicationId) else { return nil }
        return MedicationLiveActivityPlan.Shown(
            medicationId: dose.medicationId, slot: dose.scheduledFireDate, name: dose.medicationName, dose: dose.doseText
        )
    }

    func plannedActivities() -> [MedicationLiveActivityPlan.Planned] {
        planned
    }

    func runs(_: MedicationLiveActivityPlan.Shown) -> Bool {
        false
    }

    func endPlanned(id: String) async {
        await Task.yield()
        duringEnd?()
        log.append("end \(planned.first { $0.id == id }?.shown.medicationId ?? "?")")
        planned.removeAll { $0.id == id }
    }

    func requestPlanned(_ shown: MedicationLiveActivityPlan.Shown) -> Bool {
        guard !isInBackground else {
            log.append("refused \(shown.medicationId)")
            return false
        }
        log.append("request \(shown.medicationId)")
        planned.append(.init(id: UUID().uuidString, shown: shown))
        return true
    }
}
