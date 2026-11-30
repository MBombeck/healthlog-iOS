import Foundation
@testable import HealthLog
import Testing

#if canImport(ActivityKit)
    /// **Review of build 331: one clock, and the "Check status" net is back.**
    ///
    /// Build 330 fixed "0:00 remaining" at 21:23 (Lisinopril, due 21:00) by
    /// putting the stale date on the due time. ActivityKit renders once at the
    /// stale date and not again, so a suspended app never reached `missedAfter`:
    /// a dose taken elsewhere whose `end` was lost kept counting "since due"
    /// with its "Taken" button. The clock now needs no render (one timer text
    /// and a caption that is true on both sides of the due time), and the stale
    /// date is `missedAfter` again.
    @Suite("Live Activity: one clock without a render, Check status from missedAfter")
    struct LiveActivityOverdueHandOverTests {
        private typealias LAState = MedicationActivityAttributes.ContentState

        /// 21:00 of the finding.
        private let due = Date(timeIntervalSince1970: 1_795_723_200)
        private var missedAfter: Date {
            due.addingTimeInterval(4 * 60 * 60)
        }

        private var band: ServerDoseState {
            ServerDoseState(
                state: "upcoming",
                dueAt: due,
                overdueSince: due.addingTimeInterval(1800),
                slotInstant: due,
                missedAfter: missedAfter
            )
        }

        private func open(verifiedUntil: Date? = nil, isOverdue: Bool = false) -> LAState {
            LAState(status: .pending, countdownTarget: due, isOverdue: isOverdue, verifiedUntil: verifiedUntil)
        }

        // MARK: The clock and its caption

        @Test("the clock is the due time and a caption that holds before and after it: nothing reads the render time")
        func clockNeedsNoRender() {
            let state = open(verifiedUntil: missedAfter)
            // One value for the whole life of the state: rendered ten minutes
            // before the due time it is still right 23 minutes after it.
            #expect(state.clock == DoseActivityClock(target: due, caption: .aroundDue))
            #expect(open(verifiedUntil: missedAfter, isOverdue: true).clock == DoseActivityClock(target: due, caption: .overdue))
        }

        @Test("21:23, no update since the start: open with clock and button, and neither 'remaining' nor 'Check status'")
        func findingAt2123() {
            let state = open(verifiedUntil: missedAfter)
            let surface = state.surface(now: due.addingTimeInterval(23 * 60), isStale: false, resolvedTaken: nil)
            #expect(surface == .open)
            #expect(surface.showsClock && surface.showsAction)
            #expect(state.clock?.caption == .aroundDue)
        }

        @Test("a snoozed, taken or confirmed dose has no clock")
        func hiddenStates() {
            #expect(LAState(status: .snoozed, countdownTarget: due).clock == nil)
            #expect(LAState(status: .taken, countdownTarget: due).clock == nil)
            #expect(LAState(status: .unknown, countdownTarget: due).clock == nil)
            #expect(LAState(status: .pending, countdownTarget: due, confirmed: true).clock == nil)
        }

        @Test("the relay's Activity has the same clock: a pending state says nothing that turns false at the due time")
        func relayClock() {
            let target = Int64(due.timeIntervalSince1970)
            func state(_ status: HealthLogDoseContentState.Status, overdue: Bool = false) -> HealthLogDoseContentState {
                HealthLogDoseContentState(status: status, countdownTarget: target, isOverdue: overdue)
            }
            // The due push stays out: the caption is the same one before and after.
            #expect(state(.pending).clock == DoseActivityClock(target: due, caption: .aroundDue))
            #expect(state(.pending, overdue: true).clock?.caption == .overdue)
            #expect(state(.due).clock == DoseActivityClock(target: due, caption: .due))
            #expect(state(.overdue).clock?.caption == .overdue)
            #expect(state(.snoozed).clock?.caption == .snoozed)
            #expect(state(.taken).clock == nil)
            #expect(state(.skipped).clock == nil)
            #expect(HealthLogDoseContentState(status: .pending, countdownTarget: target, confirmed: true).clock == nil)
            #expect(HealthLogDoseContentState(status: .pending, countdownTarget: 0).clock == nil)
            // A stale relay Activity asks to check the status and counts nothing.
            #expect(state(.pending).clock(isStale: true) == nil)
            #expect(state(.pending).clock(isStale: false) == state(.pending).clock)
        }

        @Test("both Activities render the one clock view, and no caption is picked from the time of a render")
        func widgetsShareTheClock() throws {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            func source(_ name: String) throws -> String {
                try String(contentsOf: root.appendingPathComponent("HealthLogWidgets/\(name)"), encoding: .utf8)
            }
            let own = try source("MedicationLiveActivityWidget.swift")
            let relay = try source("RelayDoseLiveActivityWidget.swift")
            let style = try source("LiveActivityStyle.swift")
            #expect(own.contains("LADoseClock(clock:"))
            #expect(relay.contains("LADoseClock(clock:"))
            // The clock view is shared with the app, so the tests lay it out.
            let clock = try String(
                contentsOf: root.appendingPathComponent("HealthLog/LiveActivity/DoseActivityClockView.swift"),
                encoding: .utf8
            )
            #expect(clock.components(separatedBy: "style: .timer").count == 2, "one timer text for both")
            // Only the clock's dimmed faces may be a timerInterval text
            // (`DoseActivityClock.Face`, `LiveActivityAlwaysOnTests`).
            #expect(clock.components(separatedBy: "Text(timerInterval:").count == 3)
            for text in [own, relay, style] {
                #expect(!text.contains("style: .timer"))
                #expect(!text.contains("timerInterval:"), "a timerInterval text stands at 0:00 past its range")
                #expect(!text.contains("now: .now"), "a caption read at render time is frozen until the next update")
                #expect(!text.contains("isPastDue"))
            }
        }

        // MARK: The stale date and "Check status"

        @Test("the stale date is missedAfter, before and after the due time; without a window an hour after it")
        func staleDateIsMissedAfter() {
            let before = due.addingTimeInterval(-7200)
            #expect(MedicationLiveActivityPlan.staleDate(countdownTarget: due, now: before, band: band) == missedAfter)
            #expect(MedicationLiveActivityPlan.staleDate(countdownTarget: due, now: due.addingTimeInterval(60), band: band) == missedAfter)
            let hour = due.addingTimeInterval(MedicationLiveActivityPlan.intakeWindow)
            #expect(MedicationLiveActivityPlan.staleDate(countdownTarget: due, now: before, band: nil) == hour)
            // Never in the past: an update after the window is stale at once.
            let late = missedAfter.addingTimeInterval(600)
            #expect(MedicationLiveActivityPlan.staleDate(countdownTarget: due, now: late, band: band) == late)
        }

        @Test("a local write of an open state carries the same stale date; a confirmed one none")
        func localStaleDate() {
            let state = open(verifiedUntil: missedAfter)
            #expect(state.localStaleDate == missedAfter)
            var confirmed = state
            confirmed.confirmed = true
            #expect(confirmed.localStaleDate == nil)
            #expect(LAState(status: .taken, countdownTarget: due, verifiedUntil: missedAfter).localStaleDate == nil)
        }

        @Test("taken elsewhere, the end lost, the app suspended: the stale render at missedAfter says 'Check status' and stops the clock")
        func checkStatusFromMissedAfter() {
            let state = open(verifiedUntil: missedAfter)
            // The one render the system gives without the app.
            let stale = state.surface(now: missedAfter, isStale: true, resolvedTaken: nil)
            #expect(stale == .unverified(canAct: true))
            #expect(!stale.showsClock)
            // Also when the system delivers it a moment early.
            #expect(state.surface(now: missedAfter.addingTimeInterval(-2), isStale: true, resolvedTaken: nil) == .unverified(canAct: true))
            // And by the clock alone, should a render come for another reason.
            #expect(state.surface(now: missedAfter, isStale: false, resolvedTaken: nil) == .unverified(canAct: true))
            // Up to then the state vouches for itself.
            #expect(state.surface(now: missedAfter.addingTimeInterval(-60), isStale: false, resolvedTaken: nil) == .open)
        }

        @Test("a stale flag always means 'Check status': no instant at which stale counts as open")
        func staleIsNeverOpen() {
            let state = open(verifiedUntil: missedAfter)
            let offsets: [TimeInterval] = [-3600, -30, 0, 60, 23 * 60, 2 * 3600]
            for offset in offsets {
                let surface = state.surface(now: due.addingTimeInterval(offset), isStale: true, resolvedTaken: nil)
                #expect(surface == .unverified(canAct: true), "offset \(offset)")
            }
        }

        @Test("the ledger still settles the slot before the stale date")
        func ledgerSettles() {
            let state = open(verifiedUntil: missedAfter)
            #expect(state.surface(now: due.addingTimeInterval(600), isStale: false, resolvedTaken: true) == .resolved(taken: true))
        }

        @Test("update path: a state without verifiedUntil (server push, Activity of an older build) keeps its stale rule")
        func legacyStateKeepsStaleMeaning() throws {
            let legacy = try JSONDecoder().decode(
                LAState.self,
                from: Data(#"{"status":"pending","countdownTarget":\#(due.timeIntervalSinceReferenceDate)}"#.utf8)
            )
            #expect(legacy.verifiedUntil == nil)
            #expect(legacy.surface(now: due.addingTimeInterval(60), isStale: true, resolvedTaken: nil) == .unverified(canAct: true))
            #expect(legacy.surface(now: due.addingTimeInterval(60), isStale: false, resolvedTaken: nil) == .open)
            #expect(legacy.clock == DoseActivityClock(target: due, caption: .aroundDue))
        }

        @Test(
            "update path: an Activity build 330 started (stale date on the due time) says 'Check status' once stale, never a frozen clock"
        )
        func activityOfBuild330() throws {
            // Its state carries verifiedUntil, its stale date was the due time.
            let running = open(verifiedUntil: due.addingTimeInterval(3600))
            let decoded = try JSONDecoder().decode(LAState.self, from: JSONEncoder().encode(running))
            #expect(decoded.surface(now: due.addingTimeInterval(60), isStale: true, resolvedTaken: nil) == .unverified(canAct: true))
        }

        @Test("verifiedUntil survives the ActivityKit round trip")
        func roundTrip() throws {
            let state = open(verifiedUntil: missedAfter)
            let decoded = try JSONDecoder().decode(LAState.self, from: JSONEncoder().encode(state))
            #expect(decoded == state)
            #expect(decoded.verifiedUntil == missedAfter)
        }
    }
#endif

/// **Build 330 — one Activity per dose, the relay's wins.** The relay started
/// an Activity for #1527 beside the app's own of the same dose. The app's own
/// gets no relay update (contract 1.6), so it froze at 0:00; the relay's would
/// have turned overdue. An Activity of the relay whose dose the server named
/// therefore stays, and the app ends its own and starts none beside it. One
/// the server has not named still yields to the app's (no name, no button).
@Suite("Live Activity: the relay's Activity wins the dose (build 330)")
struct RelayDoseWinsTests {
    typealias Audit = RelayDoseActivityAudit
    typealias Started = RelayCapability.Device.StartedDose

    let slot = Date(timeIntervalSince1970: 1_795_723_200)

    var pending: HealthLogDoseContentState {
        HealthLogDoseContentState(status: .pending, countdownTarget: Int64(slot.timeIntervalSince1970))
    }

    var row: Audit.Dose {
        Audit.Dose(
            medicationId: "lisinopril",
            slot: slot,
            dueAt: slot,
            missedAfter: slot.addingTimeInterval(4 * 3600)
        )
    }

    var key: Audit.DoseKey {
        Audit.DoseKey(medicationId: "lisinopril", slot: slot)
    }

    func verdict(isBound: Bool) -> Audit.Verdict {
        let knowledge = Audit.Knowledge(doses: [row], appOwned: [key])
        let assigned = isBound ? Started(medicationId: "lisinopril", slotInstant: slot) : nil
        return Audit.verdict(
            state: pending,
            firstSight: false,
            doses: Audit.doses(for: pending, assigned: assigned, knowledge: knowledge),
            knowledge: knowledge,
            now: slot.addingTimeInterval(-3600),
            isBound: isBound
        )
    }

    @Test("a relay Activity the server named stays beside the app's own of its dose; one it has not named ends")
    func boundRelayStays() {
        #expect(verdict(isBound: true) == .keep)
        #expect(verdict(isBound: false) == .end(.appOwned))
    }

    @Test("an open Activity the server named, or will name by its start id, holds its doses; an unnamed or ended one holds none")
    func relayHeld() {
        let other = Audit.DoseKey(medicationId: "other", slot: slot)
        let held = Audit.relayHeld(among: [
            .init(id: "named", doses: [key], isAssigned: true),
            .init(id: "awaiting", doses: [other], isAssigned: false, awaitsNaming: true),
            .init(id: "unnamed", doses: [other], isAssigned: false),
            .init(id: "ended", doses: [other], isAssigned: true, isOpen: false),
            .init(id: "nothing-shown", doses: [], isAssigned: false, awaitsNaming: true)
        ])
        #expect(held == ["named": [key], "awaiting": [other]])
    }

    @Test("an Activity whose name is on its way holds every dose it may turn out to be")
    func awaitingHoldsItsCandidates() {
        let other = Audit.DoseKey(medicationId: "other", slot: slot)
        let held = Audit.relayHeld(among: [.init(id: "awaiting", doses: [key, other], isAssigned: false, awaitsNaming: true)])
        #expect(held == ["awaiting": [key, other]])
        // Named, it holds that dose alone: the app's own of the other starts again.
        let named = Audit.relayHeld(among: [.init(id: "awaiting", doses: [key], isAssigned: true)])
        #expect(!Audit.yieldsToRelay(other, held: named.values.flatMap(\.self), rows: []))
    }

    @Test("the app's own Activity of a held dose yields, by planned time or through its row's slot")
    func appActivityYields() {
        #expect(Audit.yieldsToRelay(key, held: [key], rows: []))
        // Started for the planned 21:05, the server's slot is 21:00.
        let planned = Audit.DoseKey(medicationId: "lisinopril", slot: slot.addingTimeInterval(5 * 60))
        let rows = [(planned: planned, slot: slot)]
        #expect(Audit.yieldsToRelay(planned, held: [key], rows: rows))
        #expect(!Audit.yieldsToRelay(planned, held: [key], rows: []))
        // Another medication, another slot of the same one: no.
        #expect(!Audit.yieldsToRelay(Audit.DoseKey(medicationId: "other", slot: slot), held: [key], rows: []))
        #expect(!Audit.yieldsToRelay(
            Audit.DoseKey(medicationId: "lisinopril", slot: slot.addingTimeInterval(12 * 3600)),
            held: [key],
            rows: []
        ))
        #expect(!Audit.yieldsToRelay(key, held: [], rows: []))
    }

    /// Start id, server silent: `RelayDoseStartBinding` says the name is on
    /// its way.
    private static let startId = "las-0123456789abcdef0123456789abcdef"

    /// One pass of the observer's two rules for a relay Activity and the
    /// app's own of the same dose, as `endWhereDone` runs them: the verdict
    /// with `Running.isBound`, then `relayHeld` over what stayed.
    func survivors(isAssigned: Bool, awaitsNaming: Bool) -> (relay: Bool, app: Bool) {
        let knowledge = Audit.Knowledge(doses: [row], appOwned: [key])
        let assigned = isAssigned ? Started(medicationId: "lisinopril", slotInstant: slot) : nil
        let doses = Audit.doses(for: pending, assigned: assigned, knowledge: knowledge)
        let running = Audit.Running(id: "relay", doses: doses, isAssigned: isAssigned, awaitsNaming: awaitsNaming)
        let relayStays = Audit.verdict(
            state: pending, firstSight: false, doses: doses, knowledge: knowledge,
            now: slot.addingTimeInterval(-3600), isBound: running.isBound
        ) == .keep
        let held = relayStays ? Audit.relayHeld(among: [running]) : [:]
        let appStays = !Audit.yieldsToRelay(key, held: held.values.flatMap(\.self), rows: [])
        return (relayStays, appStays)
    }

    @Test("exactly one Activity per dose stays: named, name on its way, or unnamed")
    func exactlyOne() {
        for (isAssigned, awaitsNaming) in [(true, false), (false, true), (true, true), (false, false)] {
            let stays = survivors(isAssigned: isAssigned, awaitsNaming: awaitsNaming)
            #expect([stays.relay, stays.app].filter(\.self).count == 1, "assigned \(isAssigned), awaiting \(awaitsNaming)")
            #expect(stays.relay == (isAssigned || awaitsNaming), "the relay's wins as soon as it is, or will be, named")
        }
    }

    @Test("start id, server silent: the relay's Activity stays and the app's own ends, not both")
    func startIdBeforeTheAnswer() {
        // The binding rule the observer reads: a start id, no list yet.
        #expect(RelayDoseStartBinding.binding(startId: Self.startId, starts: nil) == .unchanged)
        #expect(RelayDoseStartBinding.awaitsNaming(startId: Self.startId, starts: nil))
        #expect(!RelayDoseStartBinding.awaitsNaming(startId: nil, starts: nil), "no start id: the countdown rule of 1.49")
        #expect(!RelayDoseStartBinding.awaitsNaming(startId: Self.startId, starts: []), "the server answered: nothing is on its way")

        let stays = survivors(isAssigned: false, awaitsNaming: true)
        #expect(stays.relay)
        #expect(!stays.app, "the app's own of that dose ends, and none is started beside the relay's")
    }

    @Test("the server answers without this start: the relay's Activity yields again and the app's own stays")
    func startUnknownToTheServer() {
        let awaits = RelayDoseStartBinding.awaitsNaming(startId: Self.startId, starts: [])
        let stays = survivors(isAssigned: false, awaitsNaming: awaits)
        #expect(!stays.relay && stays.app)
    }
}
