#if canImport(ActivityKit)
    import ActivityKit
    import Foundation

    /// **Owns the medication Live Activity lifecycle.**
    ///
    /// A single `@MainActor` controller that wraps ActivityKit's
    /// `Activity.request` / `update` / `end` for the medication-reminder
    /// Live Activity. The app starts an Activity when the next dose is known
    /// (driven from `MedicationsStore` reconcile / reminder scheduling),
    /// updates the countdown + status as the dose state changes, and ends it
    /// when the dose is taken / skipped / expired.
    ///
    /// **Concurrency:** `@MainActor`-isolated because ActivityKit's
    /// `request/update/end` are main-actor-friendly and the controller is
    /// driven from `@MainActor` stores. No `@unchecked Sendable`, no
    /// `assumeIsolated` — the attributes + content state are `Sendable`
    /// value types and cross the await boundary cleanly.
    ///
    /// **Push-to-start prep:** on iOS 17.2+ the controller subscribes to
    /// `Activity.pushToStartTokenUpdates` and hands each token to the
    /// injected ``PushTokenSink`` so the existing device-registration path
    /// can forward it to the server. Per-activity update tokens
    /// (`activity.pushTokenUpdates`) are forwarded the same way once an
    /// Activity is running. The server contract is documented in
    /// `.planning/v084/WWIDGET-1-report.md`; no server work is required for
    /// the **local** lifecycle to function.
    /// **Spy-able seam for the reconcile routine.**
    ///
    /// The side-effecting surface the central reconcile
    /// (`AppContainer.reconcileMedicationLiveActivity`) drives. Abstracted
    /// behind a protocol so the reconcile decision — "a remote-taken dose must
    /// end its Live Activity, a still-due dose must (re)start it, nothing
    /// in-window must clear all" — is verifiable with a recording double,
    /// without a live ActivityKit surface (which only exists on a real device).
    /// The concrete ``MedicationLiveActivityController`` conforms; the
    /// reconcile is generic over this so production wires the real controller
    /// and the tests wire a spy.
    @MainActor
    protocol MedicationLiveActivityReconciling: AnyObject {
        /// `true` when Live Activities are user-enabled (gates every mutation).
        var areActivitiesEnabled: Bool { get }

        @discardableResult
        func start(
            medicationId: String,
            medicationName: String,
            doseText: String,
            scheduledFireDate: Date,
            isOverdue: Bool,
            now: Date
        ) async -> String?

        func end(
            medicationId: String,
            finalStatus: MedicationActivityAttributes.ContentState.Status,
            countdownTarget: Date,
            dismissalPolicy: ActivityUIDismissalPolicy
        ) async

        func endAll(dismissalPolicy: ActivityUIDismissalPolicy) async

        /// Ends every running Activity of any other medication. One dose owns
        /// the Live Activity; an Activity left from another medication would
        /// keep counting a dose already taken elsewhere.
        func endAll(except medicationId: String, dismissalPolicy: ActivityUIDismissalPolicy) async

        /// The number of a plan ahead whose doses are read from the store now
        /// (``MedicationAheadPlanner``).
        func beginAheadPass() -> UInt64

        /// Hands the next dose to iOS ahead of time and takes back what was
        /// planned and no longer holds (#321).
        func planAhead(_ ahead: MedicationLiveActivityPlan.Ahead) async
    }

    extension MedicationLiveActivityReconciling {
        func beginAheadPass() -> UInt64 {
            0
        }

        func planAhead(_: MedicationLiveActivityPlan.Ahead) async {}
    }

    @MainActor
    final class MedicationLiveActivityController: MedicationLiveActivityReconciling {
        /// Receives Live-Activity push tokens (push-to-start + per-activity
        /// update tokens) as lowercase hex so the device-registration path
        /// can forward them to the server. Abstracted behind a protocol so
        /// the controller stays testable without a live `NotificationService`.
        typealias PushTokenSink = LiveActivityPushTokenSink

        private let tokenSink: PushTokenSink?

        /// Tracks the in-flight token-forwarding tasks so they are
        /// cancelled on `deinit` / stop. Keyed by a stable label.
        private var tokenStreamTasks: [String: Task<Void, Never>] = [:]

        /// #190 (20:09) — the server's dose window of a medication's slot
        /// (`dueAt`, `overdueSince`, `missedAfter` on today's row). Set by the
        /// container from the medication store; `nil` keeps the fallback.
        var doseBand: (@MainActor (_ medicationId: String, _ slot: Date) -> ServerDoseState?)?
        /// 1.7: whether the slot is already taken or skipped, from the store and
        /// the App Group ledger the extension fills. A scheduled local change
        /// never renders a resolved slot as due; it ends the Activity instead.
        var isSlotResolved: (@MainActor (_ medicationId: String, _ slot: Date) -> Bool)?
        /// An Activity was requested. A relay Activity of the same dose that
        /// the server has not named ends then: one owner per dose (device
        /// test 23.11.).
        var onStarted: (@MainActor () -> Void)?
        /// **Build 330.** Whether an Activity of the relay holds this dose
        /// (slot = the planned time). That one gets the server's updates and
        /// wins: the app ends its own and starts none beside it.
        var relayHolds: (@MainActor (_ medicationId: String, _ slot: Date) -> Bool)?
        /// The relay's Activities are enumerated and reported before a wake
        /// decides about the app's own (device test 27.11.).
        var relayPass: (@MainActor () async -> Void)?
        /// #321: the relay starts the Activities of this device's doses,
        /// so the app plans none ahead beside them.
        var serverStartsActivities: (@MainActor () -> Bool)?
        /// Which pass of ``planAhead(_:)`` counts, and its order.
        let aheadPlanner = MedicationAheadPlanner()
        /// One scheduled local state change per running Activity.
        private var transitionTasks: [String: Task<Void, Never>] = [:]

        init(tokenSink: PushTokenSink? = nil) {
            self.tokenSink = tokenSink
        }

        // MARK: - Capability gate

        /// `true` when the user has Live Activities enabled for the app
        /// (Settings → HealthLog → Live Activities). Every public mutation
        /// gates on this so a disabled user is a silent no-op, not a crash.
        /// Never in the demonstration: its doses stay inside the app.
        var areActivitiesEnabled: Bool {
            !DemoMode.isActive && ActivityAuthorizationInfo().areActivitiesEnabled
        }

        // MARK: - Start

        /// Start (or refresh) the Live Activity for a due dose. If an
        /// Activity for the same `medicationId` **and the same slot** is
        /// already running we **update** it in place instead of stacking a
        /// duplicate — the reconcile path can call this idempotently after
        /// every store load. A running Activity of the same medication for a
        /// different slot is ended and replaced: its static attributes name
        /// the old slot, and its "Taken" button would book that one.
        ///
        /// Returns the running Activity's id on success, `nil` when
        /// Activities are disabled or the request failed (logged).
        @discardableResult
        func start(
            medicationId: String,
            medicationName: String,
            doseText: String,
            scheduledFireDate: Date,
            isOverdue: Bool = false,
            now _: Date = .now
        ) async -> String? {
            guard await mayStart(medicationId: medicationId, slot: scheduledFireDate) else { return nil }

            let decision = MedicationLiveActivityPlan.slotDecision(
                running: runningSlots(for: medicationId),
                requestedSlot: scheduledFireDate
            )
            switch decision {
            case let .reuse(id, endIDs):
                await endActivities(ids: endIDs)
                // Idempotent: an Activity already exists for this dose → update.
                guard let existing = activity(id: id) else { return nil }
                await update(
                    activityID: id,
                    status: .pending,
                    countdownTarget: scheduledFireDate,
                    isOverdue: isOverdue
                )
                // Only subscribe when nothing listens yet: re-subscribing on
                // every reconcile would cancel and restart the stream each load.
                if tokenStreamTasks[existing.id] == nil { observeUpdateToken(for: existing) }
                return existing.id
            case let .request(endIDs):
                await endActivities(ids: endIDs)
            }

            // W-B188 (AUDIT-SEC-b187 High) — when the user opted in to hide
            // medication names on the lock screen, bake a GENERIC label + an
            // empty dose into the (static) attributes the widget process
            // renders verbatim. The `medicationId` is unchanged, so the
            // in-place "Genommen" intent still records the correct dose — only
            // the visible PHI on the Lock Screen / Dynamic Island / Watch
            // glance is hidden. Resolved here in the app process (the widget
            // extension can't read the app's UserDefaults), so the redacted
            // name travels in the attributes. Default OFF → real name shown.
            let shown = Self.shown(
                medicationId: medicationId, name: medicationName, dose: doseText, slot: scheduledFireDate
            )

            do {
                let activity = try Activity.request(
                    attributes: Self.attributes(shown),
                    content: openContent(medicationId: medicationId, slot: scheduledFireDate, isOverdue: isOverdue),
                    pushType: pushType
                )
                HLLog.notifications.info("LiveActivity started med=\(medicationId, privacy: .private)")
                observeUpdateToken(for: activity)
                scheduleTransition(activityID: activity.id, medicationId: medicationId, slot: scheduledFireDate)
                onStarted?()
                return activity.id
            } catch {
                HLLog.notifications.error("LiveActivity request failed: \(error.localizedDescription)")
                return nil
            }
        }

        /// The dose as the Lock Screen may show it: the generic label without a
        /// dose while the person hides medication names (see above).
        static func shown(medicationId: String, name: String, dose: String, slot: Date) -> MedicationLiveActivityPlan.Shown {
            let hidesName = LockScreenPrivacy.hideMedicationName()
            return MedicationLiveActivityPlan.Shown(
                medicationId: medicationId,
                slot: slot,
                name: hidesName ? String(localized: "Medication reminder") : name,
                dose: hidesName ? "" : dose
            )
        }

        static func attributes(_ shown: MedicationLiveActivityPlan.Shown) -> MedicationActivityAttributes {
            MedicationActivityAttributes(
                medicationId: shown.medicationId,
                medicationName: shown.name,
                doseText: shown.dose,
                scheduledFireDate: shown.slot,
                intakeScheduledFor: shown.slot
            )
        }

        /// The first content of an Activity of an open dose, started now or
        /// planned ahead.
        func openContent(
            medicationId: String,
            slot: Date,
            isOverdue: Bool = false
        ) -> ActivityContent<MedicationActivityAttributes.ContentState> {
            let state = MedicationActivityAttributes.ContentState(
                status: .pending,
                countdownTarget: slot,
                isOverdue: isOverdue,
                // Carry the user's resolved 12h/24h/auto preference (the
                // SAME source the home-screen widget snapshot writer uses) so the
                // Lock-Screen dose time renders through `HLTimeFormat`, never the
                // raw device-locale clock. The widget process can't read the app's
                // UserDefaults mirror, so the value must travel in the state.
                timeFormatRaw: HLTimeFormat.current().rawValue,
                verifiedUntil: verifiedUntil(medicationId: medicationId, slot: slot)
            )
            // Stale at `verifiedUntil`: the one render a suspended app gets
            // turns the Activity to "Check status".
            return ActivityContent(state: state, staleDate: staleDate(medicationId: medicationId, slot: slot))
        }

        var pushType: PushType? {
            tokenSink == nil ? nil : .token
        }

        // MARK: - Update

        /// Update one running Activity's status + countdown target. No-op
        /// when that Activity is gone.
        private func update(
            activityID: String,
            status: MedicationActivityAttributes.ContentState.Status,
            countdownTarget: Date,
            isOverdue: Bool = false
        ) async {
            guard let activity = activity(id: activityID) else { return }
            let medicationId = activity.attributes.medicationId
            let slot = activity.attributes.scheduledFireDate
            let band = doseBand?(medicationId, slot)
            let state = MedicationActivityAttributes.ContentState(
                status: status,
                countdownTarget: countdownTarget,
                isOverdue: MedicationLiveActivityPlan.isOverdue(band: band, now: .now, fallback: isOverdue),
                // Re-resolve the current time-format preference on every
                // update so a mid-activity profile change (12h↔24h) propagates to
                // the Lock-Screen dose time.
                timeFormatRaw: HLTimeFormat.current().rawValue,
                verifiedUntil: MedicationLiveActivityPlan.verifiedUntil(countdownTarget: countdownTarget, now: .now, band: band)
            )
            // Await inline on the MainActor: the non-`Sendable` `activity`
            // never crosses a `Task` (sending) boundary, which keeps Swift 6
            // strict-concurrency happy without `@unchecked`/`assumeIsolated`.
            await activity.update(ActivityContent(
                state: state,
                staleDate: MedicationLiveActivityPlan.staleDate(countdownTarget: countdownTarget, now: .now, band: band)
            ))
            scheduleTransition(activityID: activityID, medicationId: medicationId, slot: slot)
        }

        private func staleDate(medicationId: String, slot: Date) -> Date {
            MedicationLiveActivityPlan.staleDate(countdownTarget: slot, now: .now, band: doseBand?(medicationId, slot))
        }

        private func verifiedUntil(medicationId: String, slot: Date) -> Date {
            MedicationLiveActivityPlan.verifiedUntil(countdownTarget: slot, now: .now, band: doseBand?(medicationId, slot))
        }

        /// Re-renders the Activity at the next instant of its window (the due
        /// time hands the countdown over, `overdueSince` turns it overdue),
        /// while the process lives; a later reconcile or a push takes over
        /// otherwise. One pending change per Activity.
        private func scheduleTransition(activityID: String, medicationId: String, slot: Date) {
            transitionTasks[activityID]?.cancel()
            guard let next = MedicationLiveActivityPlan.nextTransition(band: doseBand?(medicationId, slot), now: .now) else {
                transitionTasks[activityID] = nil
                return
            }
            transitionTasks[activityID] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow)))
                guard !Task.isCancelled, let self, let activity = activity(id: activityID) else { return }
                let current = activity.content.state
                guard current.status == .pending else { return }
                if isSlotResolved?(medicationId, slot) == true {
                    await endActivities(ids: [activityID])
                    return
                }
                await update(
                    activityID: activityID,
                    status: current.status,
                    countdownTarget: current.countdownTarget,
                    isOverdue: current.isOverdue
                )
            }
        }

        // MARK: - End

        /// End the running Activity for a medication. `finalStatus`
        /// determines the brief confirmation frame shown before dismissal
        /// (`.taken` → ✓). The dismissal policy defaults to a short delay
        /// so the user sees the confirmation, then the Activity clears.
        func end(
            medicationId: String,
            finalStatus: MedicationActivityAttributes.ContentState.Status,
            countdownTarget: Date = .now,
            dismissalPolicy: ActivityUIDismissalPolicy = .default
        ) async {
            let finalState = MedicationActivityAttributes.ContentState(
                status: finalStatus,
                countdownTarget: countdownTarget,
                // The dismissal frame can render "Genommen um HH:mm", so
                // carry the time-format preference here too.
                timeFormatRaw: HLTimeFormat.current().rawValue
            )
            for slot in runningSlots(for: medicationId) where slot.isLive {
                guard let activity = activity(id: slot.id) else { continue }
                await forgetUpdateToken(activityID: activity.id)
                await activity.end(
                    ActivityContent(state: finalState, staleDate: nil),
                    dismissalPolicy: dismissalPolicy
                )
            }
        }

        /// Ends the given Activities at once: they name a slot that is no
        /// longer the dose to show, so no confirmation frame belongs to them.
        private func endActivities(ids: [String]) async {
            for id in ids {
                guard let activity = activity(id: id) else { continue }
                await forgetUpdateToken(activityID: activity.id)
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }

        /// Activities are on, and no Activity of the relay holds the dose. With
        /// one, the medication's own Activities end and `start` requests none:
        /// no own Activity beside the relay's of the same dose (build 330).
        private func mayStart(medicationId: String, slot: Date) async -> Bool {
            guard areActivitiesEnabled else {
                HLLog.notifications.debug("LiveActivity start skipped — Activities disabled.")
                return false
            }
            guard relayHolds?(medicationId, slot) == true else { return true }
            await endActivities(ids: runningSlots(for: medicationId).filter(\.isLive).map(\.id))
            HLLog.notifications.info("LiveActivity start skipped, the relay's Activity holds the dose")
            return false
        }

        /// **This device recorded the dose (device test 27.11.).** Ends the
        /// app's own Activities of exactly this dose, whichever surface wrote
        /// it; a take leaves the confirmation as the last frame. The Activity
        /// ends first, its token leaves the registration afterwards, so the
        /// Lock Screen never waits for a request.
        func endDose(medicationId: String, slots: [Date], taken: Bool) async {
            // A dose taken before its time also takes back the Activity iOS
            // holds for it (#321).
            let ids = RelayDoseActivityAudit.ownActivities(
                showing: medicationId, slots: slots, among: runningDoseIDs(includingPlanned: true)
            )
            for id in ids {
                guard let activity = activity(id: id) else { continue }
                transitionTasks.removeValue(forKey: id)?.cancel()
                if activity.activityState == .pending {
                    await activity.end(nil, dismissalPolicy: .immediate)
                } else if taken, case let .commit(confirmed) = MarkDoseFromLiveActivityIntent.step(for: activity.content.state) {
                    await activity.end(ActivityContent(state: confirmed, staleDate: nil), dismissalPolicy: .after(.now + 2))
                } else {
                    await activity.end(nil, dismissalPolicy: taken ? .after(.now + 2) : .immediate)
                }
            }
            guard !ids.isEmpty else { return }
            _Concurrency.Task { [weak self] in
                for id in ids {
                    await self?.forgetUpdateToken(activityID: id)
                }
            }
        }

        /// Ends every own Activity whose dose an Activity of the relay holds
        /// (build 330). Called by the relay's observer after each pass.
        func yieldToRelay() async {
            guard let relayHolds else { return }
            let yielding = runningDoseIDs(includingPlanned: true).filter { relayHolds($0.dose.medicationId, $0.dose.slot) }.map(\.id)
            await endActivities(ids: yielding)
        }

        func endAll(except medicationId: String, dismissalPolicy: ActivityUIDismissalPolicy = .immediate) async {
            for activity in Activity<MedicationActivityAttributes>.activities
                where activity.attributes.medicationId != medicationId
                && (activity.activityState == .active || activity.activityState == .stale)
            {
                await forgetUpdateToken(activityID: activity.id)
                await activity.end(nil, dismissalPolicy: dismissalPolicy)
            }
        }

        /// End **all** running medication Activities (e.g. on sign-out /
        /// account switch so no stale dose leaks across users). What is only
        /// planned is ``planAhead(_:)``'s, which runs after every reconcile and
        /// takes it back when its dose is gone.
        func endAll(dismissalPolicy: ActivityUIDismissalPolicy = .immediate) async {
            for activity in Activity<MedicationActivityAttributes>.activities where activity.activityState != .pending {
                await forgetUpdateToken(activityID: activity.id)
                await activity.end(nil, dismissalPolicy: dismissalPolicy)
            }
        }

        // MARK: - Push-to-start token wiring

        /// Subscribe to push-to-start token updates and forward each to the
        /// sink. Call once on app launch (after notification authorisation)
        /// so the server can later drive `pushToStart` payloads.
        func observePushToStartToken() {
            guard let tokenSink else { return }
            let key = "push-to-start"
            tokenStreamTasks[key]?.cancel()
            tokenStreamTasks[key] = _Concurrency.Task {
                // The stream reports changes; the token iOS already holds is
                // read once, so a launch without a change still has it.
                if let current = Activity<MedicationActivityAttributes>.pushToStartToken {
                    await tokenSink.didReceivePushToStartToken(Self.hex(current))
                }
                for await tokenData in Activity<MedicationActivityAttributes>.pushToStartTokenUpdates {
                    let hex = tokenData.map { String(format: "%02x", $0) }.joined()
                    await tokenSink.didReceivePushToStartToken(hex)
                }
            }
        }

        /// Forward per-activity update tokens for a running Activity so the
        /// server can target updates at that specific Activity. Each token is
        /// reported with the Activity's id, medication and slot (#188 (2)), so
        /// the sink keeps one token per Activity instead of one per medication.
        private func observeUpdateToken(for activity: Activity<MedicationActivityAttributes>) {
            guard let tokenSink else { return }
            tokenStreamTasks[activity.id]?.cancel()
            let owner = LiveActivityTokenOwner(
                activityID: activity.id,
                medicationId: activity.attributes.medicationId,
                slot: activity.attributes.intakeScheduledFor
            )
            // Extract the (Sendable) values up front so the task does not
            // capture the non-`Sendable` `activity` value itself.
            let tokenUpdates = activity.pushTokenUpdates
            // Sends the token the Activity already has first: after a cold
            // start the stream need not repeat it, and the server would keep
            // the token of a gone Activity.
            let current = activity.pushToken
            tokenStreamTasks[activity.id] = _Concurrency.Task {
                if let current {
                    await tokenSink.didReceiveActivityUpdateToken(Self.hex(current), owner: owner)
                }
                for await tokenData in tokenUpdates {
                    await tokenSink.didReceiveActivityUpdateToken(Self.hex(tokenData), owner: owner)
                }
            }
        }

        private nonisolated static func hex(_ data: Data) -> String {
            data.map { String(format: "%02x", $0) }.joined()
        }

        /// Stops listening for an Activity's token and drops it from the sink,
        /// so an ended Activity's token is never the one the server gets.
        private func forgetUpdateToken(activityID: String) async {
            tokenStreamTasks.removeValue(forKey: activityID)?.cancel()
            await tokenSink?.didEndActivity(activityID: activityID)
        }

        /// **#188 (2) — re-subscribe at launch.** An Activity that outlived the
        /// process (started by this build or an older one) had no
        /// `pushTokenUpdates` listener after a cold start, so its token never
        /// reached the server again. Subscribes every live Activity and tells
        /// the sink which ones still exist, which drops the tokens of the rest.
        func resubscribeRunningActivities() async {
            guard let tokenSink else { return }
            var liveIDs: Set<String> = []
            for activity in Activity<MedicationActivityAttributes>.activities
                where activity.activityState == .active || activity.activityState == .stale
            {
                liveIDs.insert(activity.id)
                if tokenStreamTasks[activity.id] == nil { observeUpdateToken(for: activity) }
            }
            await tokenSink.retainActivities(ids: liveIDs)
        }

        // MARK: - Lookup

        /// `nonisolated` so the returned (non-`Sendable`) `Activity` value
        /// originates in a disconnected isolation region — that lets the
        /// async `update` / `end` calls in `update(...)` / `end(...)` await
        /// it without Swift 6 flagging "sending 'activity' risks data
        /// races" (the value never leaves a MainActor region because it was
        /// never in one). `Activity.activities` is itself `nonisolated`.
        nonisolated func activity(id: String) -> Activity<MedicationActivityAttributes>? {
            Activity<MedicationActivityAttributes>.activities.first { $0.id == id }
        }

        /// The doses the app's running Activities show.
        nonisolated func runningDoses() -> [RelayDoseActivityAudit.DoseKey] {
            runningDoseIDs().map(\.dose)
        }

        /// `includingPlanned`: also the ones iOS holds until their start date.
        private nonisolated func runningDoseIDs(
            includingPlanned: Bool = false
        ) -> [(id: String, dose: RelayDoseActivityAudit.DoseKey)] {
            Activity<MedicationActivityAttributes>.activities
                .filter {
                    $0.activityState == .active || $0.activityState == .stale
                        || (includingPlanned && $0.activityState == .pending)
                }
                .map { (
                    id: $0.id,
                    dose: RelayDoseActivityAudit.DoseKey(medicationId: $0.attributes.medicationId, slot: $0.attributes.intakeScheduledFor)
                ) }
        }

        /// The medication's Activities as plain values for the slot decision.
        /// Only `.active` and `.stale` count as live: an ended Activity can stay
        /// in `activities` while it fades and must not be reused for a new slot.
        private nonisolated func runningSlots(
            for medicationId: String
        ) -> [MedicationLiveActivityPlan.RunningSlot] {
            Activity<MedicationActivityAttributes>.activities
                .filter { $0.attributes.medicationId == medicationId }
                .map {
                    MedicationLiveActivityPlan.RunningSlot(
                        id: $0.id,
                        slot: $0.attributes.intakeScheduledFor,
                        isLive: $0.activityState == .active || $0.activityState == .stale
                    )
                }
        }
    }

    /// Sink for Live-Activity push tokens. Implemented by the
    /// `NotificationService` registration path (or a test double). Kept as a
    /// protocol so the controller never imports the notification stack.
    protocol LiveActivityPushTokenSink: Sendable {
        /// A fresh push-to-start token (hex). The server uses it to start a
        /// Live Activity remotely via APNs.
        func didReceivePushToStartToken(_ tokenHex: String) async
        /// A per-activity update token (hex) for a running Activity. The
        /// server uses it to push `update` / `end` to that Activity.
        func didReceiveActivityUpdateToken(_ tokenHex: String, owner: LiveActivityTokenOwner) async
        /// The Activity ended; its token must not be reported any more.
        func didEndActivity(activityID: String) async
        /// The Activities still running at launch; every other token goes.
        func retainActivities(ids: Set<String>) async
    }
#endif
