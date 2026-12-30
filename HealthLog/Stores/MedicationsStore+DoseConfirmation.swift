import Foundation

/// **1.7 — what the screens may say about today's doses on opening.**
///
/// The first frame after a cold start, a return from the background or a tab
/// switch used to paint today's doses from whatever the store held: the SWR
/// row on disk or the state in memory, hours old. A dose taken on the web, the
/// pill box or Telegram meanwhile stood there as due, with its Take button,
/// until the reload landed, and longer when it did not.
///
/// `asOf` is the instant the shown dose state last matched the server: a fresh
/// answer, or the write time of the cached row. Within
/// ``MedicationsStore/doseConfirmationWindow`` it counts as current. Older, the
/// store raises `isPending`, the surfaces show the dose neutrally (its time, no
/// due or overdue accent, no live Take button), and the reload runs. The hold
/// ends with the server's answer, with the end of the reload (offline, failed)
/// or after ``MedicationsStore/doseConfirmationHoldCap`` at the latest, so an
/// offline phone still offers its doses.
public struct DoseStateConfirmation: Equatable, Sendable {
    /// When the dose state in the store last matched the server.
    public internal(set) var asOf: Date?
    /// The shown dose state is not confirmed yet and the reload is running.
    public internal(set) var isPending = false
    /// When the current hold began (for the log line that measures it).
    var pendingSince: Date?
    /// Raised while a hold kept `onIntakesDidChange` back.
    var heldEffects = false
    /// Bumped per hold, so a cap timer of an earlier hold ends nothing.
    var holdGeneration: UInt64 = 0
    /// **F2** — the hold ended without the server's answer (its cap, or the
    /// reload failed) on a state older than the window. The doses are shown
    /// and can be marked, but without a due or overdue accent, next to the
    /// time they are from, until the server answers.
    public internal(set) var isStale = false

    public init() {}

    /// Pure: is a dose state from `asOf` current at `now`?
    public static func isCurrent(asOf: Date?, now: Date, window: TimeInterval) -> Bool {
        guard let asOf else { return false }
        return now.timeIntervalSince(asOf) <= window && asOf <= now.addingTimeInterval(window)
    }
}

extension MedicationsStore {
    /// How old a dose state may be and still be shown as it is.
    nonisolated static let doseConfirmationWindow: TimeInterval = 120
    /// The longest the surfaces wait for the reload before they show the
    /// state they have (offline, a hanging request).
    nonisolated static let doseConfirmationHoldCap: TimeInterval = 8

    /// `true` while the surfaces show today's open doses neutrally.
    public var isDoseStateUnconfirmed: Bool {
        doseConfirmation.isPending
    }

    /// **F2** — "As of 18:12" while the shown dose state waits for the server
    /// after the hold ran out, else `nil`. A surface that gets a label shows
    /// open doses neutral (no due or overdue accent) but keeps them tappable:
    /// a dose taken elsewhere meanwhile must never read as overdue.
    public var doseStateAsOfLabel: String? {
        guard doseConfirmation.isStale, !doseConfirmation.isPending, let asOf = doseConfirmation.asOf else { return nil }
        return String(localized: "med.doseState.asOf \(HLTimeFormat.time(asOf))")
    }

    // MARK: Entry points

    /// **Foreground, tab switch, scene activation.** Re-reads the App Group
    /// ledger the notification extension fills, folds it into the state on
    /// screen, and, when that state is older than the window, holds the open
    /// doses neutral and starts the reload. Synchronous up to the reload, so
    /// the next frame is already neutral.
    public func refreshDoseStateIfStale(now: Date = .now) {
        guard captureAuthenticatedSessionLease() != nil else { return }
        // Server 1.49.0: a slot a push reported open again proves the rows
        // older than the server, however recent they are. The reminders of
        // the slot are planned again and the reload runs.
        let reopened = foldResolvedDoseLedger(now: now)
        if reopened { onIntakesDidChange?() }
        guard hasDoseStateToConfirm,
              reopened || !DoseStateConfirmation.isCurrent(asOf: doseConfirmation.asOf, now: now, window: Self.doseConfirmationWindow) else { return }
        beginDoseHold(now: now)
        if startForegroundRevalidation(now: now) == nil {
            // Inside the throttle a reload has just answered; nothing to wait for.
            settleDoseHold(reason: "throttled")
        }
    }

    /// Whether there is anything a hold would hide.
    var hasDoseStateToConfirm: Bool {
        !todayIntakes.isEmpty || !medications.isEmpty
    }

    // MARK: The load's view of it

    /// `load` begins: nothing is known in this process yet, so the first
    /// cached rows are held until they prove current.
    func beginDoseHoldIfUnknown(now: Date = .now) {
        guard doseConfirmation.asOf == nil, !doseConfirmation.isPending else { return }
        beginDoseHold(now: now)
    }

    /// Whether a cached today row may replace what the store shows. A row
    /// older than the state in memory never does: the disk write of the last
    /// answer may still be pending, and the older row would paint a dose open
    /// that the server already closed.
    func acceptsCachedTodayIntakes(cachedAt: Date) -> Bool {
        guard let asOf = doseConfirmation.asOf else { return true }
        return cachedAt >= asOf
    }

    /// A cached today row was applied. Returns whether the surfaces may act on
    /// it right away (it is current); otherwise the hold stays up.
    @discardableResult
    func noteCachedTodayIntakes(cachedAt: Date, now: Date = .now) -> Bool {
        doseConfirmation.asOf = max(doseConfirmation.asOf ?? cachedAt, cachedAt)
        if DoseStateConfirmation.isCurrent(asOf: doseConfirmation.asOf, now: now, window: Self.doseConfirmationWindow) {
            doseConfirmation.isStale = false
            if doseConfirmation.isPending { settleDoseHold(reason: "cache-current") }
            return true
        }
        beginDoseHold(now: now)
        return false
    }

    /// The server answered today's intakes. `listAsOf` is the answer's
    /// `HealthLog-As-Of` (server 1.49.0), `nil` when it carried none.
    func noteFreshTodayIntakes(now: Date = .now, listAsOf: Date? = nil) {
        doseConfirmation.asOf = now
        doseConfirmation.isStale = false
        doseConfirmation.heldEffects = false
        // R1 #2: the answer supersedes every ledger entry recorded before the
        // request left; a take deleted on the web is open again for the
        // widget, Siri and the banners too. With `listAsOf` an entry that
        // carries the push's `asOf` is cut on the server's clock instead of
        // by the time this phone received it.
        resolvedDoseLedger.prune(recordedBefore: Self.ledgerCutoff(freshAt: now), listAsOf: listAsOf)
        if doseConfirmation.isPending { settleDoseHold(reason: "fresh", now: now) }
    }

    /// A fresh today answer. Folded before the prune: an entry written during
    /// the request's flight still counts once.
    ///
    /// **N1** — an answer the generation guard drops (a mark ran while it was
    /// in flight) is not on screen, so it confirms nothing and cuts nothing:
    /// `asOf`, the ledger and its `listAsOf` stay as they were. It used to
    /// count as confirmed for the window and prune the ledger, which lost a
    /// dose taken elsewhere that only this answer carried. Returns whether it
    /// was applied; the caller then runs `onIntakesDidChange`. `asked` is
    /// the day the load asked for, and when it began.
    @discardableResult
    func applyFreshTodayIntakes(
        _ value: [MedicationIntake],
        asked: (day: String, at: Date)? = nil,
        loadGeneration: UInt64,
        freshAt: Date,
        listAsOf: Date?
    ) -> Bool {
        let applied = applyTodayIntakes(
            value, day: asked?.day, loadGeneration: loadGeneration, asOf: Self.ledgerCutoff(freshAt: freshAt),
            listAsOf: listAsOf, notify: false
        )
        guard applied else { return false }
        settleBeyondToday(byListAskedAt: asked?.at ?? freshAt)
        noteFreshTodayIntakes(now: freshAt, listAsOf: listAsOf)
        return true
    }

    /// How long before a fresh answer a ledger entry may have been written
    /// without the answer knowing it yet (the request's flight).
    nonisolated static let ledgerFlightMargin: TimeInterval = 15

    /// The instant a fresh answer at `freshAt` speaks for.
    nonisolated static func ledgerCutoff(freshAt: Date) -> Date {
        freshAt.addingTimeInterval(-ledgerFlightMargin)
    }

    /// The today stream ended without a fresh answer it could use (offline,
    /// failed). The surfaces show what the store has.
    func noteTodayIntakesStreamEnded() {
        guard doseConfirmation.isPending, !Task.isCancelled else { return }
        settleDoseHold(reason: "stream-ended", answered: false)
    }

    /// Applies a today payload: the generation guard, the resolved doses of the
    /// App Group ledger recorded after `asOf`, and `onIntakesDidChange` unless
    /// a hold keeps it back. Returns `true` when applied. `listAsOf` is the
    /// payload's `HealthLog-As-Of` when it is known; it becomes the instant
    /// the rows on screen are held against. `day` is the account day the
    /// payload was asked for, today when the caller does not say.
    @discardableResult
    func applyTodayIntakes(
        _ value: [MedicationIntake],
        day: String? = nil,
        loadGeneration: UInt64,
        asOf: Date?,
        listAsOf: Date? = nil,
        notify: Bool
    ) -> Bool {
        guard mutationGeneration == loadGeneration else { return false }
        let day = day ?? accountDayKey
        keepDayBefore(newList: day)
        foldDayBefore()
        contract.todayListDay = day
        contract.droppedTodayAnswer = false
        contract.todayListAsOf = listAsOf
        todayIntakes = Self.foldingResolvedDoses(
            ledgerDoses, into: value, asOf: asOf,
            listAsOf: listAsOf, reopenings: resolvedDoseLedger.reopenings()
        )
        if notify {
            onIntakesDidChange?()
        } else {
            doseConfirmation.heldEffects = true
        }
        return true
    }

    /// Logout: the next account starts unknown.
    func resetDoseConfirmation() {
        contract.doseHold?.cancel()
        contract.doseHold = nil
        contract.todayListAsOf = nil
        contract.todayListDay = nil
        contract.droppedTodayAnswer = false
        contract.changeAwaitsList = false
        contract.dayBefore = nil
        contract.reopenedSlots = []
        contract.lastTakeAtUndo = [:]
        contract.waitingDeletes = []
        contract.takesWithoutSlot = []
        contract.undoingWriteKeys = []
        contract.doseDays?.clear()
        doseConfirmation = DoseStateConfirmation()
        forgetTodayRead()
    }

    // MARK: Hold

    /// Without an answer (the cap, a failed reload) nobody confirmed the
    /// state, so one older than the window is shown as stale (F2). The cap's
    /// call site passes only its reason word.
    func settleDoseHold(reason: StaticString, answered: Bool? = nil, now: Date = .now) {
        contract.doseHold?.cancel()
        contract.doseHold = nil
        let wasAnswered = answered ?? ("\(reason)" != "cap")
        doseConfirmation.isStale = !wasAnswered
            && !DoseStateConfirmation.isCurrent(asOf: doseConfirmation.asOf, now: now, window: Self.doseConfirmationWindow)
        let since = doseConfirmation.pendingSince
        doseConfirmation.isPending = false
        doseConfirmation.pendingSince = nil
        if let since {
            let elapsed = Int((now.timeIntervalSince(since) * 1000).rounded())
            // A duration and a fixed reason word, no account data.
            // swiftlint:disable:next hllog_public_privacy_interpolation
            HLLog.cache.notice("dose-state settled reason=\(reason, privacy: .public) ms=\(elapsed, privacy: .public)")
        }
        if doseConfirmation.heldEffects {
            doseConfirmation.heldEffects = false
            onIntakesDidChange?()
        }
    }

    // MARK: Ledger

    /// **1.7 — what the Live Activity reconciles from.** Today's rows with
    /// the ledger the notification extension filled folded in: a background
    /// wake or a scheduled local change must not render a dose as due that a
    /// confirmation push already resolved. #366: past midnight the
    /// doses of the day before go along, or the one taken at 23:30 would be
    /// counted as due again until its time is over.
    func liveActivityIntakes() -> [MedicationIntake] {
        foldResolvedDoseLedger()
        // A ledger entry without a today row (a cold wake) still resolves
        // its slot for the Live Activity.
        return todayIntakes + resolvedDosesOfOtherDays() + ledgerOnlyResolvedDoses.map { dose in
            MedicationIntake(
                id: "ledger:\(dose.medicationId):\(Int(dose.slotAt.timeIntervalSince1970))",
                medicationId: dose.medicationId,
                scheduledAt: dose.slotAt,
                takenAt: dose.wasTaken ? (dose.takenAt ?? dose.recordedAt) : nil,
                status: dose.wasTaken ? .taken : .skipped,
                takenVia: dose.wasTaken ? dose.source : nil
            )
        }
    }

    /// What the ledger holds, without an own take that is being undone: its
    /// row is open already, and the ledger lets go of it only at the end.
    /// Whatever shows or plans a dose reads this and never the ledger itself
    /// (`LedgerReadGuardTests`).
    var ledgerDoses: [ResolvedDose] {
        resolvedDoseLedger.read().filter { !($0.writeKey.map(contract.undoingWriteKeys.contains) ?? false) }
    }

    /// Folds the App Group ledger into the state on screen, against the
    /// instant that state matched the server. Returns whether a slot that a
    /// push reported open again turned a taken or skipped row back to open.
    @discardableResult
    func foldResolvedDoseLedger(now: Date = .now) -> Bool {
        let reopenings = resolvedDoseLedger.reopenings()
        let folded = Self.foldingResolvedDoses(
            ledgerDoses, into: todayIntakes, asOf: doseConfirmation.asOf,
            listAsOf: contract.todayListAsOf, reopenings: reopenings, now: now
        )
        guard folded != todayIntakes else { return false }
        let reopened = !reopenings.isEmpty && zip(folded, todayIntakes).contains { new, old in
            new.status == .pending && (old.status == .taken || old.status == .skipped)
        }
        todayIntakes = folded
        return reopened
    }

    /// **Pure: a dose resolved elsewhere, applied to today's rows.** An open
    /// row (pending, snoozed, missed) of the same medication whose slot lies
    /// within ``ResolvedReminderPlan/driftTolerance`` of a ledger entry, or
    /// whose id the entry names, becomes taken or skipped, but only when the
    /// entry was recorded after `asOf`: a server answer newer than the push
    /// already says what is true, an undo included. Without `asOf` every entry
    /// counts.
    ///
    /// **Server 1.49.0.** With `listAsOf` (the rows' `HealthLog-As-Of`) an
    /// entry that carries the push's `asOf` is ordered on the server's clock
    /// instead: a confirmation delivered late does not outvote rows read
    /// after it. And the other way round: a taken or skipped row whose slot a
    /// newer push reported open again (`reopenings`) is open again at once,
    /// before the reload brings the server's row.
    nonisolated static func foldingResolvedDoses(
        _ ledger: [ResolvedDose],
        into intakes: [MedicationIntake],
        asOf: Date?,
        listAsOf: Date? = nil,
        reopenings: [ResolvedDose] = [],
        now: Date = .now
    ) -> [MedicationIntake] {
        // An own write still in the outbox speaks whatever the state's age (F2).
        let entries = ledger.filter { !$0.isReopened && $0.speaks(after: asOf, listAsOf: listAsOf) }
        let reopened = reopenings.filter { $0.isReopened && $0.isNewer(than: asOf, listAsOf: listAsOf) }
        guard !entries.isEmpty || !reopened.isEmpty else { return intakes }
        return intakes.map { intake in
            let slot = intake.doseState?.slotInstant ?? intake.scheduledAt
            let names: (ResolvedDose) -> Bool = { dose in
                dose.medicationId == intake.medicationId
                    && (dose.intakeId == intake.id
                        || abs(dose.slotAt.timeIntervalSince(slot)) <= ResolvedReminderPlan.driftTolerance)
            }
            switch intake.status {
            case .pending, .snoozed, .missed:
                return entries.last(where: names).map { resolved(intake, by: $0) } ?? intake
            case .taken, .skipped:
                // A take or skip the ledger still vouches for (an own write
                // in the outbox, a newer confirmation) is not reopened.
                guard reopened.contains(where: names), !entries.contains(where: names) else { return intake }
                return reopenedRow(intake, now: now)
            case .unknown:
                return intake
            }
        }
    }

    nonisolated static func resolved(_ intake: MedicationIntake, by dose: ResolvedDose) -> MedicationIntake {
        let state = dose.wasTaken ? "taken" : "skipped"
        return MedicationIntake(
            id: intake.id,
            medicationId: intake.medicationId,
            scheduledAt: intake.scheduledAt,
            takenAt: dose.wasTaken ? (dose.takenAt ?? dose.recordedAt) : nil,
            status: dose.wasTaken ? .taken : .skipped,
            takenVia: dose.wasTaken ? dose.source : nil,
            syncVersion: intake.syncVersion,
            idempotencyKey: intake.idempotencyKey,
            doseState: intake.doseState.map {
                ServerDoseState(state: state, dueAt: $0.dueAt, slotInstant: $0.slotInstant, missedAfter: $0.missedAfter)
            }
        )
    }

    /// The row of a slot that is open again: no take, no source, and the
    /// state the server's own instants give at `now`. The row's version and
    /// key are dropped: the take they named is gone.
    nonisolated static func reopenedRow(_ intake: MedicationIntake, now: Date) -> MedicationIntake {
        MedicationIntake(
            id: intake.id,
            medicationId: intake.medicationId,
            scheduledAt: intake.scheduledAt,
            status: .pending,
            doseState: intake.doseState.map { state in
                let word = switch state.phase(at: now) {
                case .pending: "upcoming"
                case .overdue: "overdue"
                case .missed: "missed"
                case .due, nil: (state.slotInstant ?? intake.scheduledAt) > now ? "upcoming" : "due"
                }
                return ServerDoseState(
                    state: word, dueAt: state.dueAt, overdueSince: state.overdueSince,
                    slotInstant: state.slotInstant, missedAfter: state.missedAfter
                )
            }
        )
    }

    // MARK: Background
}

extension MedicationsStore {
    /// **1.7 (F2) — the app's own mark of a server row, in the shared
    /// ledger.** Taken or skipped notes the dose as resolved (`awaitsUpload`
    /// while the write sits in the outbox); any other status (an undo back to
    /// pending, a snooze) takes this device's entry of the slot away again.
    /// The own write under `writeKey` was undone: its ledger entry goes.
    func forgetOwnWrite(_ writeKey: String?) {
        guard let writeKey else { return }
        resolvedDoseLedger.settleOwnWrite(writeKey: writeKey, landed: false)
    }

    func noteOwnMark(_ row: MedicationIntake, status: IntakeStatus, takenAt: Date, writeKey: String, awaitsUpload: Bool) {
        let slot = row.doseState?.slotInstant ?? row.scheduledAt
        guard status == .taken || status == .skipped else {
            resolvedDoseLedger.removeOwnWrites(medicationId: row.medicationId, slotAt: slot)
            return
        }
        resolvedDoseLedger.record(ResolvedDose(
            medicationId: row.medicationId,
            slotAt: slot,
            takenAt: status == .taken ? takenAt : nil,
            source: "IOS",
            intakeId: row.id,
            outcome: status == .taken ? .taken : .skipped,
            origin: ResolvedDose.ownWriteOrigin,
            writeKey: writeKey,
            awaitsUpload: awaitsUpload ? true : nil
        ))
    }
}

extension MedicationsStore {
    /// `/api/sync/state` named the stamp of the loaded data: it is current,
    /// unless it is another day's list. That one says nothing about today.
    func noteDoseStateConfirmedBySync(now: Date = .now) {
        guard captureAuthenticatedSessionLease() != nil, !hasListOfAnotherDay else { return }
        doseConfirmation.asOf = now
        doseConfirmation.isStale = false
        if doseConfirmation.isPending { settleDoseHold(reason: "sync-state", now: now) }
    }
}

extension MedicationsStore {
    /// **1.7 (R1 #8)** — the row of a slot the server reported as already
    /// taken: taken, with the server's `takenAt` and `takenVia`.
    nonisolated static func alreadyTakenRow(_ original: MedicationIntake, _ already: MedicationAlreadyTaken) -> MedicationIntake {
        MedicationIntake(
            id: original.id,
            medicationId: original.medicationId,
            scheduledAt: original.scheduledAt,
            takenAt: already.takenAt ?? original.takenAt,
            status: .taken,
            takenVia: already.source,
            syncVersion: original.syncVersion,
            idempotencyKey: original.idempotencyKey,
            doseState: original.doseState.map {
                ServerDoseState(state: "taken", dueAt: $0.dueAt, slotInstant: $0.slotInstant, missedAfter: $0.missedAfter)
            }
        )
    }
}
