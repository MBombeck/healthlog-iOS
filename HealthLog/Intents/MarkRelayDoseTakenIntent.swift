#if canImport(ActivityKit)
    import ActivityKit
    import AppIntents
    import Foundation

    /// **The "Taken" button of an Activity the relay started (device test
    /// 23.11.).**
    ///
    /// The relay's Activity carries nothing about its dose, so until now it
    /// had no button: a dose that stood on the Lock Screen could only be
    /// answered by opening the app. The dose comes from the app's own server
    /// (`push.device.liveActivityStarted`), which the app binds to the
    /// Activity that shows it (``RelayActivityLabels``). From server 1.50 on
    /// (#196) that binding goes by the Activity's start id, and the dose is
    /// the `medicationId` and `slotInstant` of its `liveActivityStarts` entry.
    /// The widget offers the button only for such an Activity and hands this
    /// intent the dose.
    ///
    /// The write is the one of ``MarkDoseFromLiveActivityIntent``
    /// (``MarkDoseFromLiveActivityIntent/recordTake(medicationId:scheduledFor:deps:)``):
    /// server-first against the slot, idempotency-keyed, Outbox fallback, the
    /// undo offer on the next open of the app. The recording device gets no
    /// end from the server (contract 1.6), so the Activity ends here.
    struct MarkRelayDoseTakenIntent: LiveActivityIntent {
        static let title: LocalizedStringResource = "med.dose.action.take"
        static let openAppWhenRun: Bool = false

        @Parameter(title: "Medication ID")
        var medicationId: String

        @Parameter(title: "Scheduled For")
        var scheduledFor: Date

        init() {}

        init(medicationId: String, scheduledFor: Date) {
            self.medicationId = medicationId
            self.scheduledFor = scheduledFor
        }

        @MainActor
        func perform() async throws -> some IntentResult {
            try await SystemBudget.run { try await performInBudget() }
        }

        /// The intent's work. It runs in the system's time budget (``SystemBudget``),
        /// so a write the system cancels stays queued.
        @MainActor
        private func performInBudget() async throws -> some IntentResult {
            // The Activity bound to exactly this dose; a tap that arrives
            // after it ended or was bound anew books nothing.
            guard let activityID = RelayActivityLabels.activityID(
                medicationId: medicationId, slot: scheduledFor, in: RelayActivityLabels.read() ?? [:]
            ), let open = Self.state(of: activityID), let confirming = Self.confirming(open) else {
                return .result()
            }
            // Signed out nothing can be recorded, so no check is shown either.
            let deps = IntentDependencies.resolve()
            guard IntentDependencies.isSignedIn(deps) else {
                await OwnDoseWrite.onUnsaved?(medicationId, scheduledFor)
                return .result()
            }

            await Self.update(activityID, to: confirming)
            let outcome = await MarkDoseFromLiveActivityIntent.recordTake(
                medicationId: medicationId, scheduledFor: scheduledFor, deps: deps
            )
            guard outcome == .recorded else {
                await Self.update(activityID, to: open)
                return .result()
            }
            // The same confirmation frame as the app's own Activity.
            try? await _Concurrency.Task.sleep(for: .seconds(1.6))
            await Self.end(activityID, with: confirming)
            return .result()
        }

        /// Pure: the state a tap turns an open dose into, `nil` for a dose
        /// that is answered already (a stray second tap does nothing).
        static func confirming(_ state: HealthLogDoseContentState) -> HealthLogDoseContentState? {
            guard state.isOpen else { return nil }
            var confirming = state
            confirming.status = .taken
            confirming.confirmed = true
            confirming.pendingConfirm = false
            confirming.isOverdue = false
            return confirming
        }

        // The lookups and the awaits share one `nonisolated` body each, so
        // the non-`Sendable` `Activity` never leaves the region it came from.

        private nonisolated static func running(_ id: String) -> Activity<HealthLogDoseAttributes>? {
            Activity<HealthLogDoseAttributes>.activities.first {
                $0.id == id && ($0.activityState == .active || $0.activityState == .stale)
            }
        }

        private nonisolated static func state(of id: String) -> HealthLogDoseContentState? {
            running(id)?.content.state
        }

        @concurrent
        private nonisolated static func update(_ id: String, to state: HealthLogDoseContentState) async {
            guard let activity = running(id) else { return }
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }

        @concurrent
        private nonisolated static func end(_ id: String, with state: HealthLogDoseContentState) async {
            guard let activity = running(id) else { return }
            await activity.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .after(.now + 2))
        }
    }
#endif
