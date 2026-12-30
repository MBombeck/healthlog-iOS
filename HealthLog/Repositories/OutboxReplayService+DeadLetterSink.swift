import Foundation

/// **The dead-letter surface of `OutboxReplayService`.**
///
/// Split out of `OutboxReplayService.swift` for the same reason
/// `OutboxQueue+WriteAhead.swift` was: `file_length` and `type_body_length`
/// discipline. Nothing here changed isolation — every member is still on the
/// actor — and the four members it reaches (`outbox`, `maxAttempts`,
/// `deadLetterMinAge`, `onDeadLettered`, `deadLetteredBeforeSink`) are
/// `internal` rather than `private` for exactly this file, mirroring the
/// `measurementsRepo` / `illnessRepo` seams the dispatch extensions already use.
///
/// **The ordering this file exists to make true.**
/// `runOnce` is reachable from three production routes, and only one of them is
/// the bootstrap task that attaches the sink:
///
/// * `AppContainer.startOutboxReplayBootstrap` — attaches, *then* replays;
/// * `AppContainer.wireOutboxBGDrainHook` — a `BGProcessingTask` wake, which
///   calls `runOnce` directly;
/// * `AppContainer.foregroundDrainOutboxIfReachable` — the A7-M2 re-drain,
///   likewise direct.
///
/// The last two can win the race against a composition that has only just
/// started its detached bootstrap. A pass that wins it used to hand its
/// dead-letter count to `nil`, and that count was gone for good: the rows are
/// flagged on disk by the same pass, so no later pass ever reports them "newly"
/// dead again, and `SyncStateStore` went on showing a drained success that never
/// happened. The count is now retained until a sink exists.
/// **One write the replay gave up on, in the vocabulary a surface
/// can render.** Before this existed, a non-retriable reply deleted the row with
/// nothing but a log line: the dead-letter lane was counted and visible, the
/// immediate discard was not, and a validation change on the server (422) or a
/// resource deleted elsewhere (404) silently ate every offline edit for it.
///
/// Carries the operation KIND and a machine REASON — never the payload, never an
/// entity id, never server prose. The count reaches the same honest footer as a
/// dead-letter (`SyncStateStore.noteDiscarded`), so there is one surface for
/// "writes that did not make it", not two.
public struct OutboxDiscardNotice: Sendable, Equatable {
    /// Why the replay stopped carrying this write.
    public enum Reason: String, Sendable, Equatable {
        /// The server refused it permanently (400/404/409/422 …). Retained
        /// as a dead-letter, removed only when that loses nothing (a delete).
        case serverRejected
        /// v1.42 — `422 medication.intake.notTracked`: the dose belongs to a
        /// medication kept as a record only. Final, so never re-sent; retained
        /// as a dead-letter like every other refusal of a create.
        case intakeNotTracked
        /// Its response could not be read within the server's idempotency
        /// window. Retained as a dead-letter, never sent again blind.
        case responseUnreadable
        /// This build could not decode its OWN stored payload. Not a server
        /// verdict, so the row is RETAINED as a recoverable dead-letter. The
        /// one exception is a row whose outbox key is gone: nothing can open
        /// it again, so it is removed and reported under this reason.
        case payloadUnreadable
        /// The op could not be dispatched at all by this build (an unwired
        /// repository, a kind no arm claims). Retained as a dead-letter.
        case unroutable
    }

    /// `OutboxQueue.Operation.Kind.rawValue` — a finite, operator-grade name.
    public let kind: String
    public let reason: Reason

    public init(kind: String, reason: Reason) {
        self.kind = kind
        self.reason = reason
    }
}

public extension OutboxReplayService {
    /// Whether an honest DLQ sink is installed. The launch-order contract is a
    /// statement about this flag at a moment in time: the bootstrap owner must
    /// have attached before it awaits anything else.
    var isDeadLetterSinkAttached: Bool {
        onDeadLettered != nil
    }

    /// Composition-root wiring — attach the honest DLQ sink after construction
    /// (the `SyncStateStore` is built after this service). Idempotent.
    ///
    /// Also the flush point for anything a pass dead-lettered before a sink
    /// existed, so the first replay of a launch cannot outrun its observer. The
    /// retained count is cleared **before** the `await`, so a second attach
    /// racing the first cannot publish the same rows twice.
    ///
    /// The retained value is a running total rather than a queue of events: the
    /// sink's contract is "N rows were newly abandoned", and two publications of
    /// 1 say the same thing to it as one publication of 2.
    func attachDeadLetterSink(_ sink: @escaping @Sendable (Int) async -> Void) async {
        onDeadLettered = sink
        let buffered = deadLetteredBeforeSink
        deadLetteredBeforeSink = 0
        guard buffered > 0 else { return }
        await sink(buffered)
    }

    /// Composition-root wiring for the discard surface, mirroring
    /// ``attachDeadLetterSink(_:)`` down to the pre-sink flush: a pass that beat
    /// the bootstrap (a `BGProcessingTask` wake, the foreground re-drain) must
    /// not be the reason a lost write goes unreported. Idempotent.
    func attachDiscardSink(_ sink: @escaping @Sendable ([OutboxDiscardNotice]) async -> Void) async {
        onDiscarded = sink
        let buffered = discardedBeforeSink
        discardedBeforeSink = []
        guard !buffered.isEmpty else { return }
        await sink(buffered)
    }

    /// Hand one discard to the surface, or retain it until a sink
    /// exists. `internal`: the per-op outcome helpers in `+CoreDispatch` call it.
    internal func publishDiscard(_ notice: OutboxDiscardNotice) async {
        guard let sink = onDiscarded else {
            discardedBeforeSink.append(notice)
            return
        }
        await sink([notice])
    }

    /// **1.7 (F2)** — an intake leaves the queue: landed keeps its entry in
    /// the resolved-dose ledger, given up removes it ("open again"). A dose
    /// that was never saved must not stay resolved on any surface.
    internal func settleOwnDose(_ op: OutboxQueue.Operation, landed: Bool) async {
        noteDoseSettled(op)
        guard Self.doseKinds.contains(op.kind) else { return }
        await medicationsRepo.settleOwnDose(writeKey: op.idempotencyKey, landed: landed, replacedTake: replacedTake(op))
    }

    /// Reports what the store had to delete unread, typically every queued
    /// row after a move to a new iPhone: the outbox file travels, its
    /// device-only key does not. The content is gone either way; the count
    /// reaches the same footer as a dead-letter. Only the owner hears of it.
    internal func reportUnreadableRows() async {
        guard let user = currentUserProvider() else { return }
        for row in await outbox.takeUnreadableDiscards(ownedBy: user) {
            await publishDiscard(.init(kind: row.kindRaw, reason: .payloadUnreadable))
        }
    }

    /// audit-v0162 H1 (Opt 3 + Opt 1) — gated dead-letter sweep: flag (never
    /// delete) rows that have BOTH exhausted the retry budget AND aged past
    /// `deadLetterMinAge`. Flagged rows stay recoverable (count + re-submit);
    /// surface an HONEST failure count so the footer never fakes success.
    ///
    /// Split out of `runOnce` when Phase 07 added the quarantine gate, so the
    /// pass loop stays inside its complexity budget.
    internal func sweepDeadLetters(now: Date) async {
        // A HealthKit page that would age out goes to the skip register
        // first (see `transferUnconfirmedHealthKitRows`).
        await transferUnconfirmedHealthKitRows(now: now)
        guard let newlyDead = try? await outbox.markDeadLetters(
            maxAttempts: maxAttempts, minAge: deadLetterMinAge, now: now
        ), !newlyDead.isEmpty else { return }
        for op in newlyDead {
            await settleOwnDose(op, landed: false)
            HLLog.outbox.error(
                "Op \(op.kind.rawValue, privacy: .public) dead-lettered after \(op.attempts, privacy: .public) attempts (recoverable)"
            )
        }
        guard let sink = onDeadLettered else {
            deadLetteredBeforeSink += newlyDead.count
            return
        }
        await sink(newlyDead.count)
    }
}
