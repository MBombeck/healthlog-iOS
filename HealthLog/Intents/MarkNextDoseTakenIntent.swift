import AppIntents
import Foundation
import WidgetKit

/// "Nächste Dosis – Genommen" control intent.
///
/// Bound to the Control Center / Lock-Screen / Action-Button
/// ``MarkNextDoseControl``. One tap marks the *next due dose* taken without
/// opening the app (`openAppWhenRun = false`) — the same one-tap "Genommen"
/// the notification action, the Live Activity, and the next-dose widget
/// expose, reached from a hardware/Control-Center surface.
///
/// **Why a dedicated intent and not the shared ``MarkMedicationTakenIntent``
/// directly:** a `ControlWidgetButton` needs a *parameterless* intent it can
/// fire on tap — there is no per-tap UI to resolve a `MedicationEntity`. This
/// intent reads which dose is next from the App Group ``WidgetSnapshot`` (the
/// same snapshot the next-dose widget paints from, written by the app), then
/// records the intake through the **identical** server-first path
/// `MedicationsRepository.recordFromReminder(...)` — no parallel write path,
/// idempotency-keyed, Outbox-on-failure, exactly like every other "taken"
/// surface. The snapshot already carries `medicationId` + name, which is all
/// the recordFromReminder path needs (it keys the idempotent insert on
/// `(medicationId, scheduledFor)`), so **no `WidgetSnapshot` extension is
/// required**.
struct MarkNextDoseTakenIntent: AppIntent {
    static let title: LocalizedStringResource = "Mark next dose as taken"

    static let description = IntentDescription(
        "Marks your next scheduled medication dose as taken in HealthLog."
    )

    static let openAppWhenRun: Bool = false

    /// Test seam — when set, the intent reads the next dose from this store
    /// instead of the live App Group container. Production never sets this.
    /// `@MainActor`-isolated (the `perform()` that reads it already runs on
    /// the main actor) so the mutable static is concurrency-safe under Swift
    /// 6 strict concurrency — no `nonisolated(unsafe)` painkiller.
    @MainActor static var snapshotStoreOverride: WidgetSnapshotStore?

    /// Test seam for the outcome marker the widget reads.
    @MainActor static var outcomeStoreOverride: WidgetDoseOutcomeStore?

    /// Test seam for the clock the freshness check reads.
    @MainActor static var nowOverride: Date?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await SystemBudget.run { try await performInBudget() }
    }

    /// The intent's work. It runs in the system's time budget (``SystemBudget``),
    /// so a write the system cancels stays queued.
    @MainActor
    private func performInBudget() async throws -> some IntentResult & ProvidesDialog {
        let deps = IntentDependencies.resolve()
        guard IntentDependencies.isSignedIn(deps) else {
            return .result(dialog: IntentCopy.signInRequired)
        }
        // A switched-off module records and answers nothing (``ModuleStateMirror``).
        guard ModuleStateMirror().isEnabled(.medications) else {
            return .result(dialog: IntentCopy.moduleOff(.medications))
        }

        let store = Self.snapshotStoreOverride ?? WidgetSnapshotStore()
        let outcomes = Self.outcomeStoreOverride ?? WidgetDoseOutcomeStore()
        let now = Self.nowOverride ?? Date()
        let decision = Self.decide(
            snapshot: store.read(),
            outcome: outcomes.read(),
            now: now
        )
        guard case let .record(nextDose) = decision else { return .result(dialog: Self.reason(for: decision)) }
        // A second press while the first one is still on its way.
        guard !Self.isBooking else { return .result(dialog: IntentCopy.alreadyRecorded) }
        Self.isBooking = true
        defer { Self.isBooking = false }

        // Booked on the dose's slot, like the widget button, so the server
        // lands it on that slot instead of guessing one from the tap time.
        var failure: Error?
        do {
            try await deps.medicationsRepo.recordFromReminder(
                medicationId: nextDose.medicationId,
                scheduledFor: nextDose.scheduledAt,
                status: .taken
            )
        } catch {
            failure = error
        }
        outcomes.record(
            medicationId: nextDose.medicationId,
            scheduledFor: nextDose.scheduledAt,
            kind: WidgetDoseOutcomeStore.kind(signedIn: true, error: failure),
            now: now
        )
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetKind.nextDose)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetKind.overview)
        guard let failure else {
            return .result(dialog: IntentDialog(Self.confirmation(medicationName: nextDose.medicationName)))
        }
        if let already = failure as? MedicationAlreadyTaken {
            return .result(dialog: IntentDialog(stringLiteral: already.message)) // #189 (6)
        }
        if let error = failure as? HLError, error.shouldPersistToOutbox {
            // Durably enqueued (incl. a transient-refresh 401) — saved, not lost.
            return .result(dialog: IntentCopy.queued(after: error))
        }
        // A press in Control Center shows no dialog.
        await OwnDoseWrite.onUnsaved?(nextDose.medicationId, nextDose.scheduledAt)
        return .result(dialog: IntentCopy.writeFailed)
    }

    /// Why nothing is booked.
    private static func reason(for decision: Decision) -> IntentDialog {
        switch decision {
        case .noDose: IntentCopy.noDoseDue
        case .stillOpen: IntentCopy.earlierDoseOpen
        case .stale: IntentCopy.snapshotStale
        case .alreadyRecorded, .record: IntentCopy.alreadyRecorded
        case .secondTap: IntentCopy.takenJustNow
        }
    }

    /// A press is being written. The next one waits for nothing and books
    /// nothing: by the time the first has landed, "the next dose" is another.
    @MainActor private static var isBooking = false

    /// A press right after a saved one is the same press. The person sees no
    /// dose on the control, only that it was pressed.
    static let doublePressWindow: TimeInterval = 10

    /// What one tap on the control does.
    enum Decision: Equatable {
        case noDose
        /// None is next, but an earlier dose of today is open. It is not
        /// booked unnamed hours later; the app shows which one it is.
        case stillOpen
        /// The snapshot is older than the widget's own next-dose cutoff, or a
        /// dose has come due that it cannot vouch for.
        case stale
        /// A widget or control tap already saved this slot.
        case alreadyRecorded
        /// The medication was taken minutes ago and its next dose is more than
        /// an hour off (``DoseTakeRule/isSecondTap(for:lastTakenAt:now:)``).
        /// The control cannot ask, so it books nothing.
        case secondTap
        case record(WidgetSnapshot.NextDose)
    }

    /// Pure rule: the dose the widget names, by the widget's own rule
    /// (``WidgetSnapshot/doseMoment(at:now:ledger:tap:calendar:)``), and no
    /// second write for a dose that is already settled or for a double press.
    static func decide(
        snapshot: WidgetSnapshot?,
        outcome: WidgetDoseOutcomeStore.Outcome?,
        ledger: [ResolvedDose] = ResolvedDoseLedger().read(),
        now: Date
    ) -> Decision {
        guard let snapshot else { return .stale }
        if let outcome, outcome.kind.settlesDose, (0 ... doublePressWindow).contains(now.timeIntervalSince(outcome.at)) {
            return .alreadyRecorded
        }
        let moment = snapshot.doseMoment(at: now, now: now, ledger: ledger, tap: outcome)
        switch moment.glance {
        case .unknown: return .stale
        case .stillOpen: return .stillOpen
        case .nothing: return .noDose
        case let .dose(dose):
            if moment.outcome?.settlesDose == true { return .alreadyRecorded }
            let lastTakenAt = ledger.filter { $0.medicationId == dose.medicationId }.compactMap(\.tappedAt).max()
            return DoseTakeRule.isSecondTap(for: dose.scheduledAt, lastTakenAt: lastTakenAt, now: now) ? .secondTap : .record(dose)
        }
    }

    /// **1.4** — the spoken confirmation. This intent runs from the lock
    /// screen by design (Control Center, Action Button), so it keeps working
    /// there, but it follows the switch that hides medication names on the
    /// lock screen: with it on, the confirmation names no medication.
    static func confirmation(
        medicationName: String,
        hidesName: Bool = LockScreenPrivacy.hideMedicationName()
    ) -> LocalizedStringResource {
        if hidesName {
            return LocalizedStringResource(
                "Marked your next dose as taken.",
                comment: "AppIntents — next-dose marked taken confirmation without the medication name (lock-screen privacy on)"
            )
        }
        return LocalizedStringResource(
            "Marked \(medicationName) as taken.",
            comment: "AppIntents — next-dose marked taken confirmation"
        )
    }
}

#if canImport(ActivityKit) && os(iOS)
    /// **Device test 27.11.** Runs in the app's process, not in the widget
    /// extension: only the app can end a Live Activity, and the server sends
    /// the device that recorded the dose no end (``OwnDoseWrite``).
    extension MarkNextDoseTakenIntent: LiveActivityIntent {}
#endif
