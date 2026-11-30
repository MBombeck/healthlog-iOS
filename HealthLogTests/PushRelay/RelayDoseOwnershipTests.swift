import Foundation
@testable import HealthLog
import Testing

/// Device test 23.11. (1.7.0 (322) against server 1.49.0): "Test Medication
/// B", due at 12:30, stood on the Lock Screen twice, both entries "overdue
/// 1 h 8 min", and neither could be answered there. The server held one row
/// for the slot. Three ways led to two Live Activities for one dose, and none
/// of them was guarded:
///
/// - the app started its own Activity beside the one the relay had started,
/// - the server started the same dose a second time,
/// - one name was kept for every Activity of the relay, so a second Activity
///   whose countdown lay near the named slot wore that name as well.
///
/// One dose has one owner now. Build 330: an Activity of the relay whose dose
/// the server named wins, because only it gets the server's updates; the
/// app's own of that dose ends. One the server has not named yields to the
/// app's own, which has the button.
@Suite("Live Activity: one owner per dose (device test 23.11.)")
struct RelayDoseOwnershipTests {
    typealias Audit = RelayDoseActivityAudit
    typealias Started = RelayCapability.Device.StartedDose

    /// 23.11.2026 11:30Z, the slot of the device test; 12:38Z is "now".
    let slot = Date(timeIntervalSince1970: 1_795_433_400)
    var now: Date {
        slot.addingTimeInterval(68 * 60)
    }

    var missedAfter: Date {
        slot.addingTimeInterval(4 * 60 * 60)
    }

    func dose(_ id: String, at slot: Date? = nil) -> Audit.Dose {
        let slot = slot ?? self.slot
        return Audit.Dose(
            medicationId: id,
            slot: slot,
            dueAt: slot.addingTimeInterval(-30 * 60),
            overdueSince: slot,
            missedAfter: slot.addingTimeInterval(4 * 60 * 60)
        )
    }

    /// The relay's Activity of the device test: overdue, counting up from 12:30.
    var overdue: HealthLogDoseContentState {
        HealthLogDoseContentState(status: .overdue, countdownTarget: Int64(slot.timeIntervalSince1970), isOverdue: true)
    }

    func verdict(doses: [Audit.Dose], appOwned: [Audit.DoseKey], assigned: Started? = nil) -> Audit.Verdict {
        let knowledge = Audit.Knowledge(doses: doses, appOwned: appOwned)
        return Audit.verdict(
            state: overdue,
            firstSight: false,
            doses: Audit.doses(for: overdue, assigned: assigned, knowledge: knowledge),
            knowledge: knowledge,
            now: now,
            isBound: assigned != nil
        )
    }

    func temporaryURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString).json")
    }

    func label(_ medicationId: String, title: String, slot: Date?) -> RelayLiveActivityLabel {
        RelayLiveActivityLabel(medicationId: medicationId, slotInstant: slot, title: title, detail: "1")
    }

    // MARK: The app's own Activity owns the dose

    @Test("the relay's Activity ends once the app's own shows the same dose; without one it stays")
    func appOwnedDoseEndsTheRelayActivity() {
        let own = Audit.DoseKey(medicationId: "b", slot: slot)
        #expect(verdict(doses: [dose("b")], appOwned: [own]) == .end(.appOwned))
        #expect(verdict(doses: [dose("b")], appOwned: []) == .keep, "no Activity of the app: the relay's is the only one")
        // The app shows the evening dose: the noon dose is not owned.
        let evening = Audit.DoseKey(medicationId: "b", slot: slot.addingTimeInterval(5.5 * 3600))
        #expect(verdict(doses: [dose("b")], appOwned: [evening]) == .keep)
    }

    @Test(
        "another medication at the same minute may be the relay's dose: it stays; once the server names the app's dose for it, it wins (build 330)"
    )
    func sameMinuteOtherMedication() {
        let own = Audit.DoseKey(medicationId: "b", slot: slot)
        let rows = [dose("b"), dose("c")]
        #expect(verdict(doses: rows, appOwned: [own]) == .keep)
        #expect(verdict(doses: rows, appOwned: [own], assigned: Started(medicationId: "c", slotInstant: slot)) == .keep)
        // Build 330: named for the app's dose, the relay's Activity stays and
        // the app's own yields (``RelayDoseWinsTests``).
        #expect(verdict(doses: rows, appOwned: [own], assigned: Started(medicationId: "b", slotInstant: slot)) == .keep)
    }

    @Test("the app's Activity is keyed by the planned time, the audit by the server's slot: still the same dose")
    func appActivityFoundThroughItsRow() {
        let planned = slot.addingTimeInterval(5 * 60)
        let window = ServerDoseState(state: "overdue", dueAt: slot, overdueSince: slot, slotInstant: slot, missedAfter: missedAfter)
        let intakes = [MedicationIntake(id: "i1", medicationId: "b", scheduledAt: planned, status: .pending, doseState: window)]
        let medications = [RelayDoseActivityAuditTests.medication("b", liveActivity: true)]
        let knowledge = AppContainer.relayActivityKnowledge(
            intakes: intakes,
            medications: medications,
            resolved: [],
            appActivities: [Audit.DoseKey(medicationId: "b", slot: planned)]
        )
        #expect(knowledge.appOwned == [Audit.DoseKey(medicationId: "b", slot: slot)])
        let shown = Audit.doses(for: overdue, assigned: nil, knowledge: knowledge)
        #expect(Audit.verdict(state: overdue, firstSight: false, doses: shown, knowledge: knowledge, now: now) == .end(.appOwned))
        // Update path: a build that hands in no app Activities decides as before.
        let before = AppContainer.relayActivityKnowledge(intakes: intakes, medications: medications, resolved: [])
        #expect(before.appOwned.isEmpty)
        #expect(Audit.verdict(state: overdue, firstSight: false, doses: shown, knowledge: before, now: now) == .keep)
    }

    // MARK: A start the server repeated

    @Test("two Activities of the relay for one dose: one stays, the one the server named")
    func repeatedStartEndsOne() {
        let key = Audit.DoseKey(medicationId: "b", slot: slot)
        let near = Audit.DoseKey(medicationId: "b", slot: slot.addingTimeInterval(20))
        #expect(Audit.duplicates(among: [
            .init(id: "a1", doses: [key], isAssigned: false),
            .init(id: "a2", doses: [near], isAssigned: true)
        ]) == ["a1"])
        #expect(Audit.duplicates(among: [
            .init(id: "a2", doses: [key], isAssigned: false),
            .init(id: "a1", doses: [key], isAssigned: false)
        ]) == ["a2"], "none named: the first by id stays")
        #expect(Audit.duplicates(among: [.init(id: "a1", doses: [key], isAssigned: true)]).isEmpty)
    }

    @Test("Activities that may show different doses are never taken for duplicates")
    func differentDosesAreNoDuplicates() {
        let b = Audit.DoseKey(medicationId: "b", slot: slot)
        let c = Audit.DoseKey(medicationId: "c", slot: slot)
        // Two medications at the same minute: each Activity could be either.
        #expect(Audit.duplicates(among: [
            .init(id: "a1", doses: [b], isAssigned: true),
            .init(id: "a2", doses: [b, c], isAssigned: false)
        ]).isEmpty)
        #expect(Audit.duplicates(among: [
            .init(id: "a1", doses: [b], isAssigned: true),
            .init(id: "a2", doses: [c], isAssigned: true)
        ]).isEmpty)
        // The evening dose of the same medication is another dose.
        let evening = Audit.DoseKey(medicationId: "b", slot: slot.addingTimeInterval(5.5 * 3600))
        #expect(Audit.duplicates(among: [
            .init(id: "a1", doses: [b], isAssigned: false),
            .init(id: "a2", doses: [evening], isAssigned: false)
        ]).isEmpty)
        // An answered Activity shows its last frame and is on its way out.
        #expect(Audit.duplicates(among: [
            .init(id: "a1", doses: [b], isAssigned: true),
            .init(id: "a2", doses: [b], isAssigned: false, isOpen: false)
        ]).isEmpty)
        // Nothing known about an Activity: nothing is ended.
        #expect(Audit.duplicates(among: [
            .init(id: "a1", doses: [], isAssigned: false),
            .init(id: "a2", doses: [], isAssigned: false)
        ]).isEmpty)
    }

    // MARK: One Activity per named dose

    @Test("the dose the server named is bound to one Activity, not to every one with that countdown")
    func startedDoseBindsOnce() {
        let started = Started(medicationId: "b", slotInstant: slot)
        let rows = [dose("b"), dose("c")]
        #expect(Audit.mayAssign(started, state: overdue, isOnlyActivity: false, doses: rows, held: []))
        // 1.7.0 (322) bound it to the second Activity as well.
        #expect(Audit.names(started, state: overdue, isOnlyActivity: false, doses: rows))
        #expect(!Audit.mayAssign(started, state: overdue, isOnlyActivity: false, doses: rows, held: [started]))
        let other = Started(medicationId: "c", slotInstant: slot)
        #expect(Audit.mayAssign(other, state: overdue, isOnlyActivity: false, doses: rows, held: [started]))
        #expect(!Audit.mayAssign(nil, state: overdue, isOnlyActivity: true, doses: rows, held: []))
        // A dose the countdown does not point at is not bound either.
        let evening = Started(medicationId: "b", slotInstant: slot.addingTimeInterval(5.5 * 3600))
        #expect(!Audit.mayAssign(evening, state: overdue, isOnlyActivity: false, doses: rows, held: []))
    }

    // MARK: The name and the dose of exactly one Activity

    @Test("the name stands on its own Activity only; a second one with the same countdown stays neutral")
    func nameOnlyOnItsOwnActivity() {
        let url = temporaryURL("labels")
        let legacy = temporaryURL("label")
        let named = label("b", title: "Test Medication B", slot: slot)
        // 1.7.0 (322): one label for all, shown wherever the countdown fits.
        #expect(RelayLiveActivityLabel.shown(named, for: overdue, hideNames: false) == named)

        RelayActivityLabels.write(["a1": named], url: url, legacyURL: legacy)
        let first = RelayActivityLabels.named("a1", url: url, legacyURL: legacy)
        let second = RelayActivityLabels.named("a2", url: url, legacyURL: legacy)
        #expect(RelayLiveActivityLabel.shown(first, for: overdue, hideNames: false) == named)
        #expect(RelayLiveActivityLabel.shown(second, for: overdue, hideNames: false) == nil)
        #expect(RelayActivityLabels.bound(to: "a1", url: url) == named)
        #expect(RelayActivityLabels.bound(to: "a2", url: url) == nil)
        #expect(RelayActivityLabels.read(url: url) == ["a1": named], "the slot survives the file")
    }

    @Test("update from 322: its single label names the running Activity until the entries are written, and never gives a button")
    func updatePathKeepsTheNameOfARunningActivity() {
        let url = temporaryURL("labels")
        let legacy = temporaryURL("label")
        let old = label("b", title: "Test Medication B", slot: slot)
        RelayLiveActivityLabel.write(old, url: legacy)

        #expect(RelayActivityLabels.read(url: url) == nil)
        #expect(RelayActivityLabels.named("a1", url: url, legacyURL: legacy) == old)
        #expect(RelayActivityLabels.bound(to: "a1", url: url) == nil)
        #expect(RelayActivityLabels.take(RelayActivityLabels.bound(to: "a1", url: url), for: overdue) == nil)

        // The first write of this build replaces it for good.
        RelayActivityLabels.write([:], url: url, legacyURL: legacy)
        #expect(RelayLiveActivityLabel.read(url: legacy) == nil)
        #expect(RelayActivityLabels.read(url: url) == [:])
        #expect(RelayActivityLabels.named("a1", url: url, legacyURL: legacy) == nil)
    }

    // MARK: The button

    @Test("the button records the dose of its own Activity; without a resolved dose there is none")
    func buttonOnlyWithAResolvedDose() {
        let bound = label("b", title: "Test Medication B", slot: slot)
        #expect(RelayActivityLabels.take(bound, for: overdue) == RelayDoseTake(medicationId: "b", slot: slot))
        #expect(RelayActivityLabels.take(nil, for: overdue) == nil, "the server named no dose for this Activity")
        #expect(RelayActivityLabels.take(label("b", title: "B", slot: nil), for: overdue) == nil, "an older server names no slot")
        let taken = HealthLogDoseContentState(status: .taken, countdownTarget: 0, confirmed: true)
        #expect(RelayActivityLabels.take(bound, for: taken) == nil)
        // The countdown points at another dose than the entry: no button.
        let evening = HealthLogDoseContentState(
            status: .due,
            countdownTarget: Int64(slot.addingTimeInterval(6 * 3600).timeIntervalSince1970)
        )
        #expect(RelayActivityLabels.take(bound, for: evening) == nil)
        // A snoozed dose counts to the end of its snooze and keeps its button.
        let snoozed = HealthLogDoseContentState(
            status: .snoozed,
            countdownTarget: Int64(slot.addingTimeInterval(3 * 3600).timeIntervalSince1970)
        )
        #expect(RelayActivityLabels.take(bound, for: snoozed) == RelayDoseTake(medicationId: "b", slot: slot))
    }

    @Test("with names off the lock screen the entry keeps the dose and the button, not the name")
    func hiddenNameKeepsTheButton() {
        let hidden = label("b", title: "Test Medication B", slot: slot).withoutName
        #expect(hidden.title.isEmpty)
        #expect(hidden.detail == nil)
        #expect(RelayLiveActivityLabel.shown(hidden, for: overdue, hideNames: false) == nil)
        #expect(RelayActivityLabels.take(hidden, for: overdue) == RelayDoseTake(medicationId: "b", slot: slot))
    }

    @Test("the tap finds the Activity bound to its dose and turns an open dose into a taken one, once")
    func tapConfirmsOnce() throws {
        let labels = [
            "a1": label("b", title: "B", slot: slot),
            "a2": label("c", title: "C", slot: slot),
            "a3": label("b", title: "B", slot: slot.addingTimeInterval(5.5 * 3600))
        ]
        #expect(RelayActivityLabels.activityID(medicationId: "c", slot: slot, in: labels) == "a2")
        #expect(RelayActivityLabels.activityID(medicationId: "b", slot: slot.addingTimeInterval(5.5 * 3600), in: labels) == "a3")
        #expect(RelayActivityLabels.activityID(medicationId: "d", slot: slot, in: labels) == nil)

        let confirming = try #require(MarkRelayDoseTakenIntent.confirming(overdue))
        #expect(confirming.status == .taken)
        #expect(confirming.confirmed)
        #expect(!confirming.isOverdue)
        #expect(!confirming.isOpen)
        #expect(confirming.countdownTarget == overdue.countdownTarget)
        #expect(MarkRelayDoseTakenIntent.confirming(confirming) == nil, "a second tap records nothing")
    }

    @Test("logout removes the entries with the other dose files")
    @MainActor
    func logoutRemovesTheEntries() {
        #expect(AppContainer.accountDoseFilenames.contains(RelayActivityLabels.filename))
    }
}
