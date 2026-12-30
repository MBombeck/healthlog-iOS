import AppIntents
import Foundation

/// "Mark medication as taken" Siri / Shortcuts
/// intent.
///
/// Records an intake against the **same** server path the
/// `MEDICATION_REMINDER` notification action handler uses:
/// `MedicationsRepository.recordFromReminder(...)` →
/// `POST /api/medications/intake/bulk` with an idempotency key, Outbox
/// fallback on a retriable network error. No parallel write path, no
/// new endpoint — exactly the method `NotificationService.dispatchAction`
/// calls on a "Genommen" tap.
///
/// The medication is resolved via ``MedicationEntityQuery``, which lists
/// the user's medications from the server so Siri / Spotlight can offer
/// them by name. `scheduledFor` defaults to now (the reminder-driven
/// bulk endpoint idempotently inserts-or-returns the row for the
/// `(medicationId, scheduledFor)` pair).
struct MarkMedicationTakenIntent: AppIntent {
    static let title: LocalizedStringResource = "Mark medication as taken"

    static let description = IntentDescription(
        "Mark one of your medications as taken in HealthLog."
    )

    static let openAppWhenRun: Bool = false

    @Parameter(
        title: "Medication",
        description: "The medication to mark as taken."
    )
    var medication: MedicationEntity

    /// Optional override for the recorded slot
    /// instant, as a Unix epoch (seconds). The next-dose widget passes the
    /// due dose's canonical `scheduledAt` so the intake row keys on
    /// `(medicationId, scheduledFor)` and de-dupes onto the in-app card's
    /// row instead of spawning a duplicate "now" row beside the slot.
    ///
    /// Siri / Shortcuts leave this `nil` → the intake records against `now`,
    /// preserving the explicit "I took it now" semantics. Not surfaced in the
    /// `parameterSummary`, so the Siri / Shortcuts UI never prompts for it.
    @Parameter(title: "Scheduled For (epoch)")
    var scheduledForEpoch: Double?

    static var parameterSummary: some ParameterSummary {
        Summary("Mark \(\.$medication) as taken")
    }

    /// Resolve the instant the intake records against: the supplied slot epoch
    /// (next-dose widget) when present, else `now` (Siri / Shortcuts —
    /// explicit "I took it now"). Pure + testable; `scheduledFor` is what the
    /// bulk endpoint keys the idempotent insert on, so a slot instant collapses
    /// onto the in-app card's `(medicationId, scheduledFor)` row.
    static func resolveScheduledFor(epoch: Double?, now: Date = .now) -> Date {
        epoch.map { Date(timeIntervalSince1970: $0) } ?? now
    }

    /// The slot a take without a time belongs to, as the card's button has it
    /// (`MedicationsStore.tapDose(for:now:)`). Set by the app at its start; in
    /// an extension nobody knows, and the server decides by the time.
    @MainActor static var meantDose: ((_ medicationId: String) async -> MeantDose?)?

    enum MeantDose: Equatable {
        case slot(Date)
        /// The last one was taken just now: ask before the next one is booked.
        case secondTap(Date, named: String)
    }

    /// `named` is the dose's time, with its day when that is another one.
    static func question(about named: String) -> LocalizedStringResource {
        LocalizedStringResource(
            "intents.markTaken.secondTap",
            defaultValue: "You took this medication a few minutes ago. Record the next dose (\(named)) as taken too?",
            comment: "AppIntents: asked before the next dose is recorded right after a take; the placeholder is its time"
        )
    }

    /// The spoken confirmation. This intent stays usable on a locked iPhone
    /// (a write, like `MarkNextDoseTakenIntent`), so it names no medication
    /// while the switch that hides names is on or the device is locked.
    @MainActor
    static func confirmation(
        medicationName: String,
        hidesName: Bool = IntentMedicationNamePrivacy.hidesNames()
    ) -> LocalizedStringResource {
        if hidesName {
            return LocalizedStringResource(
                "Marked the medication as taken.",
                comment: "AppIntents — medication marked taken confirmation without the name (names hidden or device locked)"
            )
        }
        return LocalizedStringResource(
            "Marked \(medicationName) as taken.",
            comment: "AppIntents — medication marked taken confirmation"
        )
    }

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

        var scheduledFor = Self.resolveScheduledFor(epoch: scheduledForEpoch)
        if scheduledForEpoch == nil {
            switch await Self.meantDose?(medication.id) {
            case let .slot(slot): scheduledFor = slot
            case let .secondTap(slot, named):
                // Declined, it throws, and nothing is recorded.
                try await requestConfirmation(dialog: IntentDialog(Self.question(about: named)))
                scheduledFor = slot
            case nil: break
            }
        }

        do {
            try await deps.medicationsRepo.recordFromReminder(
                medicationId: medication.id,
                scheduledFor: scheduledFor,
                status: .taken
            )
            // N10: an entity resolved offline has no name; say it without one.
            let hidesName = medication.name.isEmpty || IntentMedicationNamePrivacy.hidesNames()
            return .result(dialog: IntentDialog(Self.confirmation(
                medicationName: medication.name,
                hidesName: hidesName
            )))
        } catch let already as MedicationAlreadyTaken {
            // #189 (6): no second dose; say when the first one was taken.
            return .result(dialog: IntentDialog(stringLiteral: already.message))
        } catch let error as HLError where error.shouldPersistToOutbox {
            // Durably enqueued (incl. a transient-refresh 401) — saved, not lost.
            return .result(dialog: IntentCopy.queued(after: error))
        } catch {
            return .result(dialog: IntentCopy.writeFailed)
        }
    }
}

/// App-Intents entity mirroring a `Medication` row so Siri / Spotlight
/// can resolve a medication by name. Only the load-bearing fields (id +
/// name) cross the App-Intents boundary — the entity is a lookup token,
/// not a full domain model.
struct MedicationEntity: AppEntity {
    let id: String
    let name: String

    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: "Medication"
    )

    static let defaultQuery = MedicationEntityQuery()

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

/// Resolves `MedicationEntity` values for the intent. Lists the user's
/// medications from the server through the shared
/// `MedicationsRepository.list()` so the picker stays in sync with the
/// app. Returns an empty set when signed out (the intent's own gate
/// surfaces the sign-in dialog).
///
/// On a locked iPhone it suggests nothing: Siri would read the whole list
/// aloud to ask which one. It asks without a list instead, and the spoken
/// name resolves through ``entities(matching:)``.
struct MedicationEntityQuery: EntityStringQuery {
    /// **Bughunt 5, N10 — a saved shortcut resolves offline and signed out.**
    /// The list only knows the network, so in a dead spot this threw and,
    /// signed out, it answered nothing; both ended before `perform()`, whose
    /// outbox fallback and "sign in first" line were never reached. An id the
    /// the list cannot be read for now resolves with an empty name (as
    /// ``CustomMetricEntityQuery`` does): the intent then queues the intake or
    /// asks to sign in. With the list in hand nothing changes: an id it does
    /// not offer (no intake tracking, course not running) stays unresolved.
    @MainActor
    func entities(for identifiers: [String]) async throws -> [MedicationEntity] {
        let deps = IntentDependencies.resolve()
        if IntentDependencies.isSignedIn(deps), let all = try? await fetchAll() {
            let wanted = Set(identifiers)
            return all.filter { wanted.contains($0.id) }
        }
        return identifiers.map { MedicationEntity(id: $0, name: "") }
    }

    @MainActor
    func entities(matching string: String) async throws -> [MedicationEntity] {
        let wanted = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return [] }
        return try await fetchAll().filter { $0.name.localizedStandardContains(wanted) }
    }

    @MainActor
    func suggestedEntities() async throws -> [MedicationEntity] {
        guard !IntentMedicationNamePrivacy.isDeviceLocked() else { return [] }
        return try await fetchAll()
    }

    @MainActor
    private func fetchAll() async throws -> [MedicationEntity] {
        let deps = IntentDependencies.resolve()
        guard IntentDependencies.isSignedIn(deps) else { return [] }
        // v1.39.1 — Siri offers no intake for a medication kept as a
        // record (intake tracking off); v1.39.4 — nor for one the server
        // calls not actionable today (an ended or not yet started course);
        // #1954 — and never for one that is not active by the one rule.
        let medications = try await deps.medicationsRepo.list().filter { $0.countsAsActive && $0.offersIntakeActions }
        return medications.map { MedicationEntity(id: $0.id, name: $0.name) }
    }
}

/// **Whether Siri may say a medication name.** Not while "hide medication
/// names" is on, and not while the iPhone is locked: a write intent runs
/// there by design, and whoever holds the locked phone hears the answer.
@MainActor
enum IntentMedicationNamePrivacy {
    /// The lock state. The app sets it at launch from
    /// `UIApplication.isProtectedDataAvailable`; an extension cannot ask, and
    /// there only the switch counts.
    static var isDeviceLocked: @MainActor () -> Bool = { false }

    static func hidesNames(
        switchOn: Bool = LockScreenPrivacy.hideMedicationName(),
        locked: Bool? = nil
    ) -> Bool {
        switchOn || (locked ?? isDeviceLocked())
    }
}
