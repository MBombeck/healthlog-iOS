import Foundation

/// The lifecycle of a single watch-originated write, as the watch sees it.
public enum WatchActionState: String, Codable, Sendable, Equatable {
    /// Sent, no answer yet.
    case pending
    /// The phone confirmed the write.
    case saved
    /// The phone keeps the write and sends it on later.
    case queued
    /// The phone could not accept the write.
    case failed

    public init(_ outcome: WatchAckOutcome) {
        switch outcome {
        case .saved: self = .saved
        case .queued: self = .queued
        case .failed: self = .failed
        }
    }
}

/// Where a dose stands in the watch app's list.
public enum WatchDoseDisplay: Sendable, Equatable {
    /// Still to take. `snoozedUntil` is the time it was moved to, while ahead.
    case open(snoozedUntil: Date?)
    /// Tapped here as taken or skipped, and the phone has not answered yet.
    /// Not offered again: a second tap could be a second dose.
    case sending
    /// The phone has not answered for so long that nobody can say here
    /// whether it was saved.
    case unsure
    /// The phone says so.
    case taken
    case skipped

    public var isOpen: Bool {
        if case .open = self { return true }
        return false
    }
}

/// **#364 (F1) — what the wearer chose per dose, until the phone's
/// snapshot says the same.**
///
/// The watch used to remember only that a dose was tapped, so "later" and
/// "skip" stood under "Taken" with a green check, and a snoozed dose could no
/// longer be confirmed. The chosen action is kept now, and only "taken" moves
/// a dose to the taken section.
///
/// #366 (F8): the watch app keeps it in the shared container, so the
/// watch face shows a tap at once and a restart of the app loses none.
public struct WatchDoseTracker: Codable, Sendable, Equatable {
    public struct Mark: Codable, Sendable, Equatable {
        public let actionID: String
        public let status: WatchIntakeStatus
        public let tappedAt: Date
        /// For a snooze: the time the phone will remind again.
        public let snoozedUntil: Date?
        public internal(set) var state: WatchActionState = .pending
        /// When the phone answered.
        public internal(set) var answeredAt: Date?
        /// Medication and slot. A dose of the next day travels under another
        /// id than the row the server makes of it (F9).
        public var medicationID: String?
        public var slot: Date?
        /// The dose as it was tapped, to name it when the day has turned and
        /// the phone has not answered yet.
        public var dose: WatchSnapshot.Dose?

        /// A take or a skip without the phone's answer.
        var isWaiting: Bool {
            state == .pending && status != .snoozed
        }

        /// The medication the tap was for, `nil` from an older build.
        var medication: String? {
            medicationID ?? dose?.medicationID
        }

        /// The dose is in the record by now. A take ends with a take only: a
        /// dose the phone has as skipped is still one the wearer says they
        /// took.
        func isSettled(by settled: [WatchSettledDose]) -> Bool {
            guard status != .snoozed, let medication, let slot = slot ?? dose?.scheduledAt else { return false }
            let ref = WatchDoseRef(medicationID: medication, slot: slot)
            return settled.contains { $0.dose.isSameSlot(as: ref) && ($0.isTaken || status == .skipped) }
        }

        /// A take or a skip the phone answered with "not saved".
        var isLost: Bool {
            state == .failed && status != .snoozed
        }
    }

    /// How long a tap may wait for the phone's answer before the wrist says
    /// that it does not know (P6).
    public static let answerWait: TimeInterval = 15 * 60
    /// #386 — how long an answer can still be expected. A tap nobody
    /// answered or saved is never forgotten by itself, however old it is; from
    /// this age on the wearer may put an unanswered one away as well.
    static let answerExpected: TimeInterval = 7 * 24 * 60 * 60

    /// The last choice per ``WatchSnapshot/Dose/id``.
    public private(set) var marks: [String: Mark] = [:]

    public init() {}

    /// Remembers a tap. A newer choice for the same dose replaces the older
    /// one, whose late answer then no longer counts.
    public mutating func record(
        doseID: String, actionID: String, status: WatchIntakeStatus, at tappedAt: Date, snoozeMinutes: Int,
        medicationID: String? = nil, slot: Date? = nil, dose: WatchSnapshot.Dose? = nil
    ) {
        marks[doseID] = Mark(
            actionID: actionID,
            status: status,
            tappedAt: tappedAt,
            snoozedUntil: status == .snoozed ? tappedAt.addingTimeInterval(TimeInterval(snoozeMinutes) * 60) : nil,
            medicationID: medicationID,
            slot: slot,
            dose: dose
        )
    }

    /// Applies the phone's answer. After a failure the dose is open again.
    public mutating func resolve(_ ack: WatchAck) {
        guard let doseID = marks.first(where: { $0.value.actionID == ack.id })?.key else { return }
        marks[doseID]?.state = WatchActionState(ack.outcome)
        marks[doseID]?.answeredAt = ack.at
    }

    /// Drops every choice `snapshot` has caught up with.
    public mutating func reconcile(with snapshot: WatchSnapshot) {
        let doses = snapshot.doses + (snapshot.extras?.upcomingDoses ?? [])
        var kept: [String: Mark] = [:]
        for (doseID, mark) in marks {
            guard let dose = Self.dose(of: mark, id: doseID, in: doses) else {
                // Recorded on the phone meanwhile, or there already when the
                // tap was refused: nothing is left to say about it.
                if mark.isSettled(by: snapshot.extras?.settledBefore ?? []) { continue }
                // The day is over, or the snapshot is older than the tap. A
                // tap nobody answered or saved stays: forgetting it would offer
                // the dose again, or hide that it is not in the record. One
                // without its dose, from an older build, has no row to show.
                let age = snapshot.generatedAt.timeIntervalSince(mark.tappedAt)
                let waits = (mark.isWaiting || mark.isLost) && (mark.dose != nil || age < Self.answerExpected)
                if waits || age <= 0 { kept[doseID] = mark }
                continue
            }
            // The slot may have a row with another id by now; the choice
            // follows it, so the dose is not offered a second time.
            if !isCaughtUp(dose, with: mark, at: snapshot.generatedAt) { kept[dose.id] = mark }
        }
        marks = kept
    }

    private static func dose(of mark: Mark, id: String, in doses: [WatchSnapshot.Dose]) -> WatchSnapshot.Dose? {
        if let same = doses.first(where: { $0.id == id }) { return same }
        guard let medicationID = mark.medicationID, let slot = mark.slot else { return nil }
        return doses.first { $0.medicationID == medicationID && abs($0.scheduledAt.timeIntervalSince(slot)) < 60 }
    }

    private func isCaughtUp(_ dose: WatchSnapshot.Dose, with mark: Mark, at generatedAt: Date) -> Bool {
        if Self.reflects(dose, mark) { return true }
        guard let answeredAt = mark.answeredAt, mark.state != .failed else { return false }
        // Snoozed on the phone, but its time has not come back yet.
        if mark.status == .snoozed, dose.phase == WatchSnapshot.Dose.snoozedPhase { return false }
        // Built after the answer and still different: changed on the phone.
        return generatedAt > answeredAt
    }

    private static func reflects(_ dose: WatchSnapshot.Dose, _ mark: Mark) -> Bool {
        switch mark.status {
        case .taken: return dose.isTaken
        case .skipped: return !dose.isActionable
        case .snoozed:
            if !dose.isActionable { return true }
            // This snooze, not an earlier one of the same dose.
            guard let phone = dose.snoozedUntil, let wrist = mark.snoozedUntil else { return false }
            return abs(phone.timeIntervalSince(wrist)) < 90
        }
    }

    /// Where `dose` stands at `now`: the phone's "taken" wins, then the
    /// choice made on the wrist unless it failed, then the snapshot. A choice
    /// the phone has not answered is neither taken nor open.
    public func display(of dose: WatchSnapshot.Dose, now: Date) -> WatchDoseDisplay {
        if dose.isTaken { return .taken }
        if let mark = marks[dose.id], mark.state != .failed {
            switch mark.status {
            case .taken, .skipped:
                if mark.state == .pending { return Self.isOverdue(mark, at: now) ? .unsure : .sending }
                return mark.status == .taken ? .taken : .skipped
            case .snoozed: return .open(snoozedUntil: mark.snoozedUntil.flatMap { $0 > now ? $0 : nil })
            }
        }
        guard dose.isActionable else { return .skipped }
        return .open(snoozedUntil: dose.snoozedUntil.flatMap { $0 > now ? $0 : nil })
    }

    private static func isOverdue(_ mark: Mark, at now: Date) -> Bool {
        now >= mark.tappedAt.addingTimeInterval(answerWait)
    }

    /// The doses tapped here that the phone has not answered and that are not
    /// among `doses` any more, because the day has turned.
    public func unanswered(besides doses: [WatchSnapshot.Dose]) -> [WatchSnapshot.Dose] {
        left(besides: doses, where: \.isWaiting)
    }

    /// The same for the ones that were not saved. Their day is over, so they
    /// are not offered again here; the row says so until it is put away.
    public func notSaved(besides doses: [WatchSnapshot.Dose]) -> [WatchSnapshot.Dose] {
        left(besides: doses, where: \.isLost)
    }

    private func left(besides doses: [WatchSnapshot.Dose], where isLeft: (Mark) -> Bool) -> [WatchSnapshot.Dose] {
        let listed = Set(doses.map(\.id))
        return marks
            .filter { !listed.contains($0.key) && isLeft($0.value) }
            .compactMap(\.value.dose)
            .sorted { $0.scheduledAt < $1.scheduledAt }
    }

    /// Whether the wearer may put the row of a dose away: it was not saved, or
    /// no answer is to be expected any more.
    public func canPutAway(doseID: String, now: Date) -> Bool {
        guard let mark = marks[doseID] else { return false }
        return mark.isLost || (mark.isWaiting && now.timeIntervalSince(mark.tappedAt) >= Self.answerExpected)
    }

    public mutating func forget(doseID: String, now: Date) {
        guard canPutAway(doseID: doseID, now: now) else { return }
        marks[doseID] = nil
    }

    /// The taps a widget set to one medication may speak of (#368). One
    /// that names no medication stays: nobody can say it was for another.
    func showing(medicationID: String) -> WatchDoseTracker {
        var mine = self
        mine.marks = marks.filter { ($0.value.medication ?? medicationID) == medicationID }
        return mine
    }

    /// The moments after `now` at which a tap has waited too long.
    public func moments(after now: Date) -> [Date] {
        marks.values.filter(\.isWaiting).map { $0.tappedAt.addingTimeInterval(Self.answerWait) }.filter { $0 > now }
    }

    /// The dose a tap on `tapped` is sent for: the one the phone has by now.
    /// `nil` when it was taken or skipped meanwhile, or already chosen here
    /// (P12). One that left the list is sent as it was; the phone answers.
    public func doseToSend(for tapped: WatchSnapshot.Dose, in snapshot: WatchSnapshot, now: Date) -> WatchSnapshot.Dose? {
        let known = snapshot.doses + (snapshot.extras?.upcomingDoses ?? [])
        let dose = known.first { $0.id == tapped.id } ?? known.first {
            $0.medicationID != nil && $0.medicationID == tapped.medicationID
                && abs($0.scheduledAt.timeIntervalSince(tapped.scheduledAt)) < 60
        } ?? tapped
        return display(of: dose, now: now).isOpen ? dose : nil
    }

    /// The state of the write behind `doseID`, `nil` when none is remembered.
    public func state(of doseID: String) -> WatchActionState? {
        marks[doseID]?.state
    }

    // MARK: - What the watch face makes of it (#366, F8)

    /// `doses` as the wearer left them: a tapped dose is no longer next, a
    /// snoozed one carries its new time. Never says "taken"; that is the
    /// phone's word.
    public func applied(to doses: [WatchSnapshot.Dose]) -> [WatchSnapshot.Dose] {
        doses.map { dose in
            guard let mark = marks[dose.id], mark.state != .failed, dose.isActionable else { return dose }
            return mark.status == .snoozed ? dose.with(isActionable: true, snoozedUntil: mark.snoozedUntil)
                : dose.with(isActionable: false, snoozedUntil: nil)
        }
    }

    /// Whether a take or skip of one of `doses` waits for the phone's answer.
    public func isSending(_ doses: [WatchSnapshot.Dose], now: Date) -> Bool {
        doses.contains { display(of: $0, now: now) == .sending }
    }

    /// Whether one of them has waited too long for it.
    public func isUnsure(_ doses: [WatchSnapshot.Dose], now: Date) -> Bool {
        doses.contains { display(of: $0, now: now) == .unsure }
    }
}

extension WatchSnapshot.Dose {
    func with(isTaken: Bool? = nil, isActionable: Bool, snoozedUntil: Date?) -> WatchSnapshot.Dose {
        WatchSnapshot.Dose(
            id: id, medicationName: medicationName, doseText: doseText, scheduledAt: scheduledAt,
            isTaken: isTaken ?? self.isTaken, isActionable: isActionable, isInjection: isInjection, openUntil: openUntil,
            snoozedUntil: snoozedUntil,
            phase: phase, isReminded: isReminded, medicationID: medicationID, isFromDayBefore: isFromDayBefore,
            asOf: asOf, isUnsynced: isUnsynced, takeableUntil: takeableUntil
        )
    }
}
