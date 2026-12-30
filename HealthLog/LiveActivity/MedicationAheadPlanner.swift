import Foundation

/// What the plan ahead needs from ActivityKit and the store, so its order can
/// be tested without either.
@MainActor
protocol MedicationAheadHost: AnyObject {
    /// The relay starts this device's Activities itself.
    var relayStartsActivities: Bool { get }
    /// The dose as it may be shown; `nil` once it is settled or the relay holds it.
    func plannable(_ dose: MedicationLiveActivityPlan.DoseActivity) -> MedicationLiveActivityPlan.Shown?
    /// What iOS holds back until its start date.
    func plannedActivities() -> [MedicationLiveActivityPlan.Planned]
    /// Whether an Activity of this dose stands on the Lock Screen.
    func runs(_ shown: MedicationLiveActivityPlan.Shown) -> Bool
    func endPlanned(id: String) async
    /// `false` when iOS refused, as it does from the background.
    func requestPlanned(_ shown: MedicationLiveActivityPlan.Shown) -> Bool
}

/// **#321: one pass of the plan ahead, and which pass counts.**
///
/// A pass reads the store, then waits for ActivityKit before it plans. In
/// between the person can sign out or change the plan. So a pass takes its
/// number at the moment it reads (``begin()``), and one that is no longer the
/// newest does nothing: the newer one knows more, whichever gets here first.
@MainActor
final class MedicationAheadPlanner {
    private var newest: UInt64 = 0

    func begin() -> UInt64 {
        newest &+= 1
        return newest
    }

    func plan(_ ahead: MedicationLiveActivityPlan.Ahead, on host: any MedicationAheadHost) async {
        guard ahead.pass == newest else { return }
        // Where the relay starts Activities the app plans none beside it, and
        // what it had planned goes.
        let relayStarts = host.relayStartsActivities
        let next = relayStarts ? nil : ahead.next.flatMap(host.plannable)
        let surfaced = relayStarts ? nil : ahead.surfaced.flatMap(host.plannable)
        let decision = MedicationLiveActivityPlan.aheadDecision(
            planned: host.plannedActivities(),
            next: next,
            surfaced: surfaced,
            surfacedRuns: surfaced.map(host.runs) ?? false,
            open: relayStarts ? [] : ahead.open.compactMap(host.plannable),
            mayPlan: ahead.mayPlan
        )
        for id in decision.end {
            await host.endPlanned(id: id)
        }
        // Looked at once more after the wait. From here to the request nothing
        // suspends, so two passes never plan the same dose.
        guard decision.requests, let next, ahead.pass == newest,
              ahead.next.flatMap(host.plannable) == next,
              next.slot > .now, !host.runs(next),
              !host.plannedActivities().contains(where: { $0.shown == next }) else { return }
        guard host.requestPlanned(next) else { return }
        for id in decision.replaced {
            await host.endPlanned(id: id)
        }
    }

    /// Takes back everything planned, e.g. because the name on it must go.
    func forgetAll(on host: any MedicationAheadHost) async {
        _ = begin()
        for planned in host.plannedActivities() {
            await host.endPlanned(id: planned.id)
        }
    }
}
