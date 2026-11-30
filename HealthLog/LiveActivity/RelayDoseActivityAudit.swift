import Foundation

// **Server 1.49.0 — which Activities of the relay stay on this device.**
//
// The relay starts an Activity that carries nothing about its dose
// (``HealthLogDoseAttributes``), and the server ends it on every device but
// the one that recorded the dose (contract 1.6, part 2 (10)): that push would
// show the relay and Apple the moment of every dose taken on the phone itself.
// So this device ends its own. The same pass is the guard against a start
// that should never have come (device test 22.11.: an Activity for a
// medication without the opt-in, for a dose 1.5 hours overdue).
//
// Everything here is pure: the observer hands in what runs, the store what is
// known about today's doses, and gets back what to end.

public enum RelayDoseActivityAudit {
    /// One dose of today as the app knows it.
    public struct Dose: Sendable, Equatable {
        public let medicationId: String
        /// The server's canonical slot (`slotInstant`), else the planned time.
        public let slot: Date
        /// Taken, skipped or missed.
        public let resolved: Bool
        /// The medication's opt-in (`liveActivityEnabled`, default `false`).
        public let liveActivityEnabled: Bool
        public let dueAt: Date?
        public let overdueSince: Date?
        public let missedAfter: Date?
        public let snoozedUntil: Date?

        public init(
            medicationId: String,
            slot: Date,
            resolved: Bool = false,
            liveActivityEnabled: Bool = true,
            dueAt: Date? = nil,
            overdueSince: Date? = nil,
            missedAfter: Date? = nil,
            snoozedUntil: Date? = nil
        ) {
            self.medicationId = medicationId
            self.slot = slot
            self.resolved = resolved
            self.liveActivityEnabled = liveActivityEnabled
            self.dueAt = dueAt
            self.overdueSince = overdueSince
            self.missedAfter = missedAfter
            self.snoozedUntil = snoozedUntil
        }
    }

    /// What the app knows when it looks at the running Activities. Without
    /// one (medications not loaded yet) only the rules that need no dose run.
    public struct Knowledge: Sendable, Equatable {
        public var doses: [Dose]
        /// Doses resolved outside today's rows: the ledger's entries newer
        /// than the last server answer (own writes, confirmation pushes).
        public var resolved: [ResolvedDose]
        /// The doses an Activity the app started itself shows right now
        /// (``MedicationActivityAttributes``).
        public var appOwned: [DoseKey]

        public init(doses: [Dose] = [], resolved: [ResolvedDose] = [], appOwned: [DoseKey] = []) {
            self.doses = doses
            self.resolved = resolved
            self.appOwned = appOwned
        }
    }

    public enum EndReason: String, Sendable, Equatable {
        /// The dose is taken, skipped or missed.
        case resolved
        /// The medication has no Live Activity opt-in.
        case notOptedIn
        /// The slot lies far outside its window.
        case outsideWindow
        /// The Activity arrived already overdue; the server never starts one.
        case startedOverdue
        /// An Activity the app started shows the same dose, and the server has
        /// not named this one's dose: it has neither name nor button, so the
        /// app's stays. One the server named wins instead
        /// (``relayHeld(among:)``, build 330).
        case appOwned
        /// Another Activity of the relay shows the same dose.
        case duplicate
    }

    public enum Verdict: Sendable, Equatable {
        case keep
        case end(EndReason)
    }

    /// The server matches a slot within a minute (contract 1.6).
    public static let slotTolerance: TimeInterval = 60
    /// The server starts at most 2 hours before the slot; a countdown to a
    /// due time further ahead than this is not a start of this rule.
    public static let farAhead: TimeInterval = 150 * 60
    /// Without a `missedAfter` from the server: this long after the window
    /// closed nothing is open any more.
    public static let farBehind: TimeInterval = 6 * 60 * 60

    /// Today's rows the Activity's countdown points at: `pending` counts to
    /// `dueAt`, `due` and `overdue` to `overdueSince`, `snoozed` to the end
    /// of the snooze. Two medications planned for the same minute both match.
    ///
    /// A row that does not carry that instant is matched by where the instant
    /// can lie for its slot. That is the answered row above all: once a dose
    /// is taken the app's row keeps `dueAt` but no `overdueSince`, and it is
    /// exactly this row the Activity has to be found for after a relaunch.
    public static func candidates(for state: HealthLogDoseContentState, in doses: [Dose]) -> [Dose] {
        guard let target = state.countdownDate else { return [] }
        return doses.filter { dose in
            let offset = target.timeIntervalSince(dose.slot)
            switch state.status {
            case .pending:
                return abs((dose.dueAt ?? dose.slot).timeIntervalSince(target)) <= slotTolerance
            case .due, .overdue:
                if let overdueSince = dose.overdueSince { return abs(overdueSince.timeIntervalSince(target)) <= slotTolerance }
                let end = dose.missedAfter?.timeIntervalSince(dose.slot) ?? farBehind
                return offset >= -slotTolerance && offset <= end
            case .snoozed:
                if let snoozedUntil = dose.snoozedUntil { return abs(snoozedUntil.timeIntervalSince(target)) <= slotTolerance }
                // An open row without a snooze is not the snoozed dose.
                return dose.resolved && offset > 0 && offset <= RelayLiveActivityLabel.snoozeReach
            case .taken, .skipped, .unknown:
                return false
            }
        }
    }

    /// Whether the dose the server named (`push.device.liveActivityStarted`)
    /// is the one this Activity shows: its row is among the candidates, or,
    /// when no row matches and nothing else runs, the countdown lies where
    /// the label rule would still show the name.
    public static func names(
        _ started: RelayCapability.Device.StartedDose?,
        state: HealthLogDoseContentState,
        isOnlyActivity: Bool,
        doses: [Dose]
    ) -> Bool {
        guard let started else { return false }
        let matching = candidates(for: state, in: doses)
        if !matching.isEmpty {
            return matching.contains { isSame($0, as: started) }
        }
        guard isOnlyActivity else { return false }
        guard state.isOpen, let target = state.countdownDate else { return true }
        guard let slot = started.slotInstant else { return false }
        let offset = target.timeIntervalSince(slot)
        if abs(offset) <= RelayLiveActivityLabel.slotTolerance { return true }
        return state.status == .snoozed && offset > 0 && offset <= RelayLiveActivityLabel.snoozeReach
    }

    private static func isSame(_ dose: Dose, as started: RelayCapability.Device.StartedDose) -> Bool {
        guard dose.medicationId == started.medicationId else { return false }
        guard let slot = started.slotInstant else { return true }
        return abs(dose.slot.timeIntervalSince(slot)) <= slotTolerance
    }

    /// The doses one Activity may show, to be remembered by the caller: the
    /// dose the server named for it, else the rows its countdown points at.
    /// Empty when nothing matches now (the caller keeps what it had: a row
    /// loses its window once the dose is answered, and the server clears
    /// `liveActivityStarted` then).
    public static func doses(
        for state: HealthLogDoseContentState,
        assigned: RelayCapability.Device.StartedDose?,
        knowledge: Knowledge?
    ) -> [DoseKey] {
        let rows = knowledge?.doses ?? []
        let matching = candidates(for: state, in: rows)
        guard let assigned else { return matching.map(DoseKey.init) }
        // An older server names the medication without the slot: then the
        // countdown picks the slot among that medication's rows.
        guard let slot = assigned.slotInstant else {
            return matching.filter { $0.medicationId == assigned.medicationId }.map(DoseKey.init)
        }
        if let row = rows.first(where: { isSame($0, as: assigned) }) { return [DoseKey(row)] }
        return [DoseKey(medicationId: assigned.medicationId, slot: slot)]
    }

    /// Medication and slot, the identity of a dose.
    public struct DoseKey: Sendable, Hashable {
        public let medicationId: String
        public let slot: Date

        public init(medicationId: String, slot: Date) {
            self.medicationId = medicationId
            self.slot = slot
        }

        init(_ dose: Dose) {
            self.init(medicationId: dose.medicationId, slot: dose.slot)
        }
    }

    /// Whether one running Activity stays.
    ///
    /// - `firstSight`: the app sees this Activity for the first time, so its
    ///   state is the one it was started with (an update needs the token the
    ///   app registers only after this).
    /// - `doses`: what ``doses(for:assigned:knowledge:)`` said for this
    ///   Activity, now or earlier.
    /// - `isBound`: ``Running/isBound``. Such an Activity never yields to the
    ///   app's own: it gets the relay's updates, the app's does not (build
    ///   330), and the app's own ends instead (``relayHeld(among:)``).
    public static func verdict(
        state: HealthLogDoseContentState,
        firstSight: Bool,
        doses: [DoseKey],
        knowledge: Knowledge?,
        now: Date,
        isBound: Bool = false
    ) -> Verdict {
        // An end is on its way or already shown; nothing to guard.
        guard state.isOpen else { return .keep }
        // `overdue`, `missed`, `taken`, `skipped` never get a start.
        if firstSight, state.status == .overdue || state.isOverdue { return .end(.startedOverdue) }
        if let target = state.countdownDate {
            if state.status == .pending, target.timeIntervalSince(now) > farAhead { return .end(.outsideWindow) }
            if state.status != .snoozed, now.timeIntervalSince(target) > farBehind { return .end(.outsideWindow) }
        }
        guard let knowledge, !doses.isEmpty else { return .keep }
        // Several medications share the minute: the Activity stays while one
        // of them could still be its dose.
        let reasons = doses.map { reason(toEnd: $0, knowledge: knowledge, now: now, isBound: isBound) }
        guard !reasons.contains(nil) else { return .keep }
        return .end(reasons.compactMap(\.self).first ?? .resolved)
    }

    private static func reason(toEnd key: DoseKey, knowledge: Knowledge, now: Date, isBound: Bool) -> EndReason? {
        // One owner per dose (device test 23.11.: the same dose stood on the
        // Lock Screen twice). An Activity the server named stays; the app's
        // own of that dose ends (``relayHeld(among:)``).
        if !isBound, knowledge.appOwned.contains(where: { isSame($0, as: key) }) { return .appOwned }
        let inLedger = knowledge.resolved.contains {
            $0.medicationId == key.medicationId && abs($0.slotAt.timeIntervalSince(key.slot)) <= slotTolerance
        }
        let row = knowledge.doses.first {
            $0.medicationId == key.medicationId && abs($0.slot.timeIntervalSince(key.slot)) <= slotTolerance
        }
        // No row today (a slot of yesterday): only the ledger knows.
        guard let row else { return inLedger ? .resolved : nil }
        if row.resolved || inLedger { return .resolved }
        if !row.liveActivityEnabled { return .notOptedIn }
        if let missedAfter = row.missedAfter, now >= missedAfter { return .outsideWindow }
        return nil
    }
}

// MARK: - One Activity per dose

public extension RelayDoseActivityAudit {
    /// One running Activity of the relay as the duplicate rule reads it.
    struct Running: Sendable, Equatable {
        public let id: String
        /// What ``doses(for:assigned:knowledge:)`` said for it.
        public let doses: [DoseKey]
        /// The server named its dose (`push.device.liveActivityStarted`).
        public let isAssigned: Bool
        /// It carries a start id the server has not answered for yet
        /// (``RelayDoseStartBinding/awaitsNaming(startId:starts:)``): the
        /// name is on its way.
        public let awaitsNaming: Bool
        public let isOpen: Bool

        public init(id: String, doses: [DoseKey], isAssigned: Bool, awaitsNaming: Bool = false, isOpen: Bool = true) {
            self.id = id
            self.doses = doses
            self.isAssigned = isAssigned
            self.awaitsNaming = awaitsNaming
            self.isOpen = isOpen
        }

        /// **The one word on who owns the dose.** The server named this
        /// Activity's dose, or will by its start id. Both sides of "one
        /// Activity per dose" read exactly this: such an Activity never yields
        /// to the app's own (``verdict(state:firstSight:doses:knowledge:now:isBound:)``),
        /// and it holds its doses so the app's own ends
        /// (``relayHeld(among:)``). Read from two rules that differed, a
        /// relay Activity whose name was still on its way did not yield and
        /// did not hold: the dose stood on the Lock Screen twice.
        public var isBound: Bool {
            isAssigned || awaitsNaming
        }
    }

    /// Whether the dose the server named may be bound to this Activity: it
    /// is the one the Activity shows (``names(_:state:isOnlyActivity:doses:)``)
    /// and no other Activity holds it already. Two medications planned for
    /// the same minute count to the same instant, and in 1.7.0 (322) both
    /// Activities were bound to the dose named last.
    static func mayAssign(
        _ started: RelayCapability.Device.StartedDose?,
        state: HealthLogDoseContentState,
        isOnlyActivity: Bool,
        doses: [Dose],
        held: [RelayCapability.Device.StartedDose]
    ) -> Bool {
        guard let started, !held.contains(where: { isSame($0, as: started) }) else { return false }
        return names(started, state: state, isOnlyActivity: isOnlyActivity, doses: doses)
    }

    /// The ids of the open Activities that show a dose another one shows
    /// already (a start the server repeated). Only where each of them can be
    /// nothing but that one dose; the one the server named stays, else the
    /// first by id.
    static func duplicates(among running: [Running]) -> [String] {
        var kept: [(key: DoseKey, id: String)] = []
        var ended: [String] = []
        let certain = running
            .filter { $0.isOpen && $0.doses.count == 1 }
            .sorted { ($0.isAssigned ? 0 : 1, $0.id) < ($1.isAssigned ? 0 : 1, $1.id) }
        for entry in certain {
            guard let key = entry.doses.first else { continue }
            if kept.contains(where: { isSame($0.key, as: key) }) {
                ended.append(entry.id)
            } else {
                kept.append((key, entry.id))
            }
        }
        return ended
    }

    /// **Build 330 — the relay's Activity wins.** The doses an open, bound
    /// Activity of the relay holds (``Running/isBound``): the app's own
    /// Activity of such a dose ends and none is started beside it, because
    /// only the relay's gets the server's updates (contract 1.6: relay
    /// updates reach relay-started Activities only), and it has the same
    /// "Taken" button.
    ///
    /// An Activity whose name is still on its way holds every dose its
    /// countdown points at: it will be one of them, and until the server says
    /// which, exactly one Activity stays for each. Once it is named it holds
    /// that dose alone, and the app starts its own again for any other.
    /// By Activity id.
    static func relayHeld(among running: [Running]) -> [String: [DoseKey]] {
        var held: [String: [DoseKey]] = [:]
        for entry in running where entry.isOpen && entry.isBound && !entry.doses.isEmpty {
            held[entry.id] = entry.doses
        }
        return held
    }

    /// Whether the app's own Activity of `activity` (keyed by its planned
    /// time) shows a dose in `held`, read through today's rows like
    /// ``appOwned(_:rows:)``.
    static func yieldsToRelay(
        _ activity: DoseKey,
        held: [DoseKey],
        rows: [(planned: DoseKey, slot: Date)]
    ) -> Bool {
        let keys = [activity] + appOwned([activity], rows: rows)
        return held.contains { held in keys.contains { isSame($0, as: held) } }
    }

    /// **This device recorded a dose (device test 27.11.).** The Activities
    /// that show exactly it, by id: `shown` is what each running Activity of
    /// the relay may show, `slots` every instant the write named the dose by
    /// (the planned time it sent, the pin, the slot the server answered).
    /// An Activity that could still be another medication of the same minute
    /// is left to the pass, which reads the ledger.
    static func activities(
        showing medicationId: String,
        slots: [Date],
        among shown: [String: [DoseKey]]
    ) -> [String] {
        shown.filter { _, doses in
            guard doses.count == 1, let dose = doses.first, dose.medicationId == medicationId else { return false }
            return slots.contains { abs($0.timeIntervalSince(dose.slot)) <= slotTolerance }
        }.keys.sorted()
    }

    /// The same for the app's own Activities, each keyed by the planned time
    /// it was started for.
    static func ownActivities(
        showing medicationId: String,
        slots: [Date],
        among running: [(id: String, dose: DoseKey)]
    ) -> [String] {
        running.filter { entry in
            entry.dose.medicationId == medicationId
                && slots.contains { abs($0.timeIntervalSince(entry.dose.slot)) <= slotTolerance }
        }.map(\.id)
    }

    internal static func isSame(_ lhs: DoseKey, as rhs: DoseKey) -> Bool {
        lhs.medicationId == rhs.medicationId && abs(lhs.slot.timeIntervalSince(rhs.slot)) <= slotTolerance
    }

    private static func isSame(
        _ lhs: RelayCapability.Device.StartedDose,
        as rhs: RelayCapability.Device.StartedDose
    ) -> Bool {
        guard lhs.medicationId == rhs.medicationId else { return false }
        guard let left = lhs.slotInstant, let right = rhs.slotInstant else { return lhs.slotInstant == rhs.slotInstant }
        return abs(left.timeIntervalSince(right)) <= slotTolerance
    }

    /// The doses the app's own Activities show, as keys of today's rows: an
    /// Activity is started for a row's planned time (`planned`), the audit
    /// reads the server's `slotInstant` (`slot`).
    static func appOwned(_ activities: [DoseKey], rows: [(planned: DoseKey, slot: Date)]) -> [DoseKey] {
        activities.map { activity in
            let row = rows.first {
                isSame($0.planned, as: activity) || isSame(DoseKey(medicationId: $0.planned.medicationId, slot: $0.slot), as: activity)
            }
            return DoseKey(medicationId: activity.medicationId, slot: row?.slot ?? activity.slot)
        }
    }
}

/// **Which Activities of the relay this install has seen before.**
///
/// An Activity the app sees for the first time still shows the state it was
/// started with. One that is already `overdue` then was started overdue, which
/// the server's rule excludes. After a relaunch every running Activity would
/// look new, so the ids are kept; and the first run of a build that keeps
/// them counts whatever runs at that moment as seen, so an update never ends
/// an Activity that turned overdue under the previous build.
public struct RelayDoseActivitySightings {
    public static let defaultsKey = "hl.pushRelay.laSeenActivities"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// `true` when `id` was never seen. `running` is every Activity running
    /// now, `id` included; ids no longer running are forgotten.
    public func isFirstSight(of id: String, running: [String]) -> Bool {
        guard let known = defaults.stringArray(forKey: Self.defaultsKey) else {
            defaults.set(Array(Set(running + [id])).sorted(), forKey: Self.defaultsKey)
            return false
        }
        let first = !known.contains(id)
        let kept = Set(known).intersection(running).union([id])
        if first || kept.count != known.count { defaults.set(kept.sorted(), forKey: Self.defaultsKey) }
        return first
    }
}
