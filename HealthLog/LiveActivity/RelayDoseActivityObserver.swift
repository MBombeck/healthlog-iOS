#if canImport(ActivityKit)
    import ActivityKit
    import Foundation

    /// **#190 — the app's side of the Activities the relay starts.**
    ///
    /// Forwards the push-to-start token of ``HealthLogDoseAttributes`` and
    /// the update token of every Activity the relay started to
    /// ``PushRelayStore`` (they reach the own server with `relayStart: true`),
    /// and fills the name of the started dose locally once the server says
    /// which one it is.
    ///
    /// **Server 1.49.0.** It also ends what must not stay
    /// (``RelayDoseActivityAudit``): the Activity of a dose this device
    /// recorded itself (the server sends the recording device no end), and
    /// one that was started for a medication without the opt-in, for an
    /// answered dose or far outside the dose's window. An ended Activity
    /// leaves the token list, so the next registration drops it on the
    /// server.
    ///
    /// **One owner per dose (device test 23.11., build 330).** An Activity
    /// the server named wins over the app's own of the same dose, which ends
    /// (``onRelayHolds``): only the relay's gets the server's updates. One the
    /// server has not named yields to the app's, and a start the server
    /// repeated does not stay beside the first. Every Activity has its
    /// own name and dose (``RelayActivityLabels``), which is also what its
    /// "Taken" button records.
    ///
    /// **Server 1.50 (#196).** An Activity whose attributes carry a start id
    /// (`s`) reports it and is bound by `push.device.liveActivityStarts`
    /// (``RelayDoseStartBinding``); one the list does not name stays
    /// neutral. Without `s` or the features key the countdown rule stays.
    ///
    /// **Device test 27.11.** Every pass enumerates what runs first
    /// (``adoptRunning()``): an Activity the relay started while no process
    /// lived is adopted at launch, on a background refresh and on a push, its
    /// token is read from the Activity itself when the stream stayed quiet,
    /// and what the server has not taken is reported again
    /// (``PushRelayStore/reportRelayActivitiesIfOwed()``). The app's own start
    /// asks ``holdsNow()``, which enumerates before it answers.
    @MainActor
    final class RelayDoseActivityObserver {
        private weak var store: PushRelayStore?
        private var tokens: [String: String] = [:]
        private var observed: Set<String> = []
        private var started = false
        /// What the app knows about today's doses; `nil` until it does.
        var knowledge: (@MainActor () -> RelayDoseActivityAudit.Knowledge?)?
        /// The medication list the names come from.
        var medications: (@MainActor () -> [Medication])?
        /// The server reports `push.live-activity-start-id`.
        var startIdFeature: @MainActor () -> Bool = { false }
        /// The `s` of every running Activity, by Activity id, as read.
        private var attributeStartIds: [String: String] = [:]
        /// `push.device.liveActivityStarts` of the last `/me` or registration
        /// answer (the store sets its capability before it names the started
        /// dose); `nil` when that block carried no list.
        private var starts: [RelayCapability.Device.LiveActivityStart]? {
            store?.capability.device?.liveActivityStarts
        }

        /// The dose the server named last (`push.device.liveActivityStarted`).
        private var startedDose: RelayCapability.Device.StartedDose?
        /// By Activity id: the dose the server named for it, and the doses
        /// it may show. Both outlive the server's `null` after the answer.
        private var assigned: [String: RelayCapability.Device.StartedDose] = [:]
        private var shown: [String: [RelayDoseActivityAudit.DoseKey]] = [:]
        /// The doses the relay's bound Activities hold, as of the last pass
        /// (``RelayDoseActivityAudit/relayHeld(among:)``).
        private var held: [String: [RelayDoseActivityAudit.DoseKey]] = [:]
        var heldDoses: [RelayDoseActivityAudit.DoseKey] {
            held.values.flatMap(\.self)
        }

        /// Ends the app's own Activities of ``heldDoses``.
        var onRelayHolds: (@MainActor () async -> Void)?
        private let sightings: RelayDoseActivitySightings
        private var proofRefresh: Task<Void, Never>?
        /// What runs now. ActivityKit's list; a test hands in its own.
        var runningActivities: @MainActor () -> [Running] = { RelayDoseActivityObserver.running() }
        /// Ends one Activity by id, with a last frame or at once.
        var endRunning: @MainActor (_ id: String, _ last: HealthLogDoseContentState?) async -> Void = { id, last in
            await RelayDoseActivityObserver.endActivity(id: id, last: last)
        }

        init(store: PushRelayStore, sightings: RelayDoseActivitySightings = RelayDoseActivitySightings()) {
            self.store = store
            self.sightings = sightings
        }

        func start() {
            guard !started else { return }
            started = true
            store?.currentPushToStartToken = { Activity<HealthLogDoseAttributes>.pushToStartToken?.relayHex }
            Task { [weak self] in
                // The stream reports changes; the token iOS already holds is
                // read once, so a launch without a change still has it.
                if let current = Activity<HealthLogDoseAttributes>.pushToStartToken {
                    await self?.store?.notePushToStartToken(current.relayHex)
                }
                for await data in Activity<HealthLogDoseAttributes>.pushToStartTokenUpdates {
                    await self?.store?.notePushToStartToken(data.relayHex)
                }
            }
            Task { [weak self] in
                // A start that arrives while the process lives. The stream
                // only says that something changed; the pass reads the list.
                for await _ in Activity<HealthLogDoseAttributes>.activityUpdates {
                    await self?.endWhereDone()
                }
            }
            // The entries outlive the process: after a relaunch every running
            // Activity still knows its dose.
            let running = Set(runningActivities().map(\.id))
            for (id, label) in RelayActivityLabels.read() ?? [:] where running.contains(id) {
                assigned[id] = .init(medicationId: label.medicationId, slotInstant: label.slotInstant)
            }
            // Whatever the relay started before this process: adopted now,
            // before anything decides about an Activity of the app's own.
            adoptRunning()
            Task { [weak self] in await self?.endWhereDone() }
        }

        /// The Activities of the relay that still run, reduced to what the
        /// audit reads (the `Activity` itself never leaves this function).
        struct Running: Equatable {
            let id: String
            let state: HealthLogDoseContentState
            /// The attributes' `s`, as read.
            let startId: String?
            /// The update token the Activity holds now (hex), `nil` before
            /// iOS issued one.
            var token: String?
        }

        nonisolated static func running() -> [Running] {
            Activity<HealthLogDoseAttributes>.activities
                .filter { $0.activityState == .active || $0.activityState == .stale }
                .map { Running(id: $0.id, state: $0.content.state, startId: $0.attributes.s, token: $0.pushToken?.relayHex) }
        }

        /// The start id this Activity is bound by, `nil` for the old rule.
        private func startId(of id: String) -> String? {
            RelayDoseStartBinding.startId(attribute: attributeStartIds[id], featureOpen: startIdFeature())
        }

        /// Reads what runs and adopts every Activity this process has not
        /// seen: its start id, the consent check, the server's start rule,
        /// its token, the streams. Also reads the token of an adopted
        /// Activity again, because the stream need not repeat one that was
        /// issued while no process listened. Returns what runs.
        @discardableResult
        private func adoptRunning() -> [Running] {
            let running = runningActivities()
            var changed = false
            for entry in running {
                attributeStartIds[entry.id] = entry.startId
                if !observed.contains(entry.id) { adopt(entry, among: running) }
                if observed.contains(entry.id), let token = entry.token, tokens[entry.id] != token {
                    tokens[entry.id] = token
                    changed = true
                }
            }
            if changed { Task { [weak self] in await self?.publish() } }
            return running
        }

        private func adopt(_ entry: Running, among running: [Running]) {
            let id = entry.id
            guard observed.insert(id).inserted else { return }
            let counters = store?.deliveryCounters ?? PushDeliveryCounters()
            counters.note(.received, pushClass: .liveActivity)
            // D1 (9): without consent the relay's start does not stay.
            guard store?.allowsRelayActivities == true else {
                counters.note(.discarded, pushClass: .liveActivity)
                observed.remove(id)
                Task { [weak self] in await self?.endRunning(id, nil) }
                return
            }
            // A start the server's rule excludes does not stay either.
            let firstSight = sightings.isFirstSight(of: id, running: running.map(\.id))
            if case .end = verdict(id: id, state: entry.state, firstSight: firstSight, isOnly: running.count <= 1) {
                counters.note(.discarded, pushClass: .liveActivity)
                Task { [weak self] in await self?.end(id: id) }
                return
            }
            counters.note(.opened, pushClass: .liveActivity)
            attachStreams(to: id)
        }

        /// The streams of one adopted Activity: its updates, its token and
        /// its end. Nothing to attach to when ActivityKit does not list it.
        private func attachStreams(to id: String) {
            guard let activity = Activity<HealthLogDoseAttributes>.activities.first(where: { $0.id == id }) else { return }
            let counters = store?.deliveryCounters ?? PushDeliveryCounters()
            Task { [weak self] in
                // Every update the relay pushes counts as one delivery; one
                // after the consent went ends the Activity (D1 (9)).
                for await _ in activity.contentUpdates {
                    counters.note(.received, pushClass: .liveActivity)
                    guard self?.store?.allowsRelayActivities == true else {
                        counters.note(.discarded, pushClass: .liveActivity)
                        await Self.endActivity(id: id)
                        return
                    }
                    counters.note(.opened, pushClass: .liveActivity)
                    await self?.endWhereDone()
                }
            }
            Task { [weak self] in
                for await token in activity.pushTokenUpdates {
                    self?.tokens[id] = token.relayHex
                    await self?.publish()
                }
            }
            Task { [weak self] in
                for await state in activity.activityStateUpdates where state == .ended || state == .dismissed {
                    self?.forget(id)
                    await self?.publish()
                }
            }
        }

        private func forget(_ id: String) {
            tokens.removeValue(forKey: id)
            assigned.removeValue(forKey: id)
            shown.removeValue(forKey: id)
            held.removeValue(forKey: id)
            attributeStartIds.removeValue(forKey: id)
            observed.remove(id)
        }

        /// Remembers which dose the Activity shows and says whether it stays.
        private func verdict(
            id: String,
            state: HealthLogDoseContentState,
            firstSight: Bool,
            isOnly: Bool
        ) -> RelayDoseActivityAudit.Verdict {
            let knowledge = knowledge?()
            switch RelayDoseStartBinding.binding(startId: startId(of: id), starts: starts) {
            case .legacy:
                // A dose the server named for the start id of another
                // running Activity is that Activity's, never this one's.
                let claimed = RelayDoseStartBinding.claimed(
                    by: attributeStartIds.keys.compactMap(startId(of:)), in: starts
                )
                if assigned[id] == nil, let startedDose,
                   RelayDoseActivityAudit.mayAssign(
                       startedDose, state: state, isOnlyActivity: isOnly,
                       doses: knowledge?.doses ?? [], held: Array(assigned.values) + claimed
                   )
                {
                    assigned[id] = startedDose
                }
            case let .bound(dose):
                assigned[id] = dose
            case .neutral:
                assigned[id] = nil
            case .unchanged:
                break
            }
            let doses = RelayDoseActivityAudit.doses(for: state, assigned: assigned[id], knowledge: knowledge)
            if !doses.isEmpty { shown[id] = doses }
            return RelayDoseActivityAudit.verdict(
                state: state,
                firstSight: firstSight,
                doses: shown[id] ?? [],
                knowledge: knowledge,
                now: .now,
                isBound: isBound(id)
            )
        }

        /// The server will still name this Activity's dose by its start id.
        private func awaitsNaming(_ id: String) -> Bool {
            RelayDoseStartBinding.awaitsNaming(startId: startId(of: id), starts: starts)
        }

        /// ``RelayDoseActivityAudit/Running/isBound``, before the entry is
        /// built: such an Activity does not yield to the app's, and it holds
        /// its doses in the same pass.
        private func isBound(_ id: String) -> Bool {
            assigned[id] != nil || awaitsNaming(id)
        }

        /// **Contract 1.6.** Ends every Activity of the relay whose dose is
        /// answered (also by this device, which gets no end from the server),
        /// whose medication has no opt-in or whose slot lies outside its
        /// window. Runs on every intake change, on every update of an
        /// Activity and at start. The tokens of what ended leave the
        /// registration, and a statement that aged is signed again.
        func endWhereDone() async {
            let running = adoptRunning()
            guard store?.allowsRelayActivities == true else { return }
            let audit = audit(running)
            for id in audit.ends {
                await end(id: id)
            }
            // A start the server repeated: one Activity per dose stays.
            let duplicates = RelayDoseActivityAudit.duplicates(among: audit.kept)
            for id in duplicates {
                await end(id: id)
            }
            held = RelayDoseActivityAudit.relayHeld(among: audit.kept.filter { !duplicates.contains($0.id) })
            if !held.isEmpty { await onRelayHolds?() }
            await publish()
            await store?.refreshRelayActivityProofsIfDue()
        }

        /// The verdict on everything that runs: what ends, and what stays as
        /// the duplicate rule reads it. Ends nothing itself.
        private func audit(_ running: [Running]) -> (ends: [String], kept: [RelayDoseActivityAudit.Running]) {
            var ends: [String] = []
            var kept: [RelayDoseActivityAudit.Running] = []
            for entry in running where observed.contains(entry.id) {
                if case .end = verdict(id: entry.id, state: entry.state, firstSight: false, isOnly: running.count <= 1) {
                    ends.append(entry.id)
                } else {
                    kept.append(.init(
                        id: entry.id, doses: shown[entry.id] ?? [],
                        isAssigned: assigned[entry.id] != nil, awaitsNaming: awaitsNaming(entry.id),
                        isOpen: entry.state.isOpen
                    ))
                }
            }
            return (ends, kept)
        }

        /// **First enumerate, then decide (device test 27.11.).** The doses
        /// the relay's bound Activities hold right now, read from what runs
        /// at this instant and not from the last pass: at launch the app's
        /// own start is decided before the first pass with today's doses has
        /// run, and an Activity the relay started while no process lived
        /// would get a second one beside it.
        func holdsNow() -> [RelayDoseActivityAudit.DoseKey] {
            let running = adoptRunning()
            guard store?.allowsRelayActivities == true else { return [] }
            let audit = audit(running)
            let duplicates = RelayDoseActivityAudit.duplicates(among: audit.kept)
            let staying = audit.kept.filter { !duplicates.contains($0.id) }
            return RelayDoseActivityAudit.relayHeld(among: staying).values.flatMap(\.self)
        }

        /// **This device recorded the dose** (card, Live Activity button,
        /// notification, widget, Watch, shortcut, alarm). The server sends
        /// the recording device no end (contract 1.6), so every Activity of
        /// the relay that shows exactly this dose ends here, with the
        /// confirmation as its last frame for a take. The pass that follows
        /// ends what only the ledger can match and reports the tokens.
        func endDose(medicationId: String, slots: [Date], taken: Bool) async {
            let running = adoptRunning()
            let ids = RelayDoseActivityAudit.activities(showing: medicationId, slots: slots, among: shown)
            for entry in running where ids.contains(entry.id) {
                let last = taken ? (MarkRelayDoseTakenIntent.confirming(entry.state) ?? entry.state) : nil
                await endRunning(entry.id, last)
                forget(entry.id)
            }
            Task { [weak self] in await self?.endWhereDone() }
        }

        private func end(id: String) async {
            await endRunning(id, nil)
            forget(id)
            await publish()
        }

        /// Ends one Activity of the relay by id. `nonisolated`, so the
        /// non-`Sendable` `Activity` is looked up and ended in one region and
        /// never crosses from the main actor (as in
        /// `MarkDoseFromLiveActivityIntent`).
        nonisolated static func endActivity(id: String, last: HealthLogDoseContentState? = nil) async {
            guard let activity = Activity<HealthLogDoseAttributes>.activities.first(where: { $0.id == id }) else { return }
            guard let last else {
                await activity.end(nil, dismissalPolicy: .immediate)
                return
            }
            // The confirmation stays for a moment, like the button's own end.
            await activity.end(ActivityContent(state: last, staleDate: nil), dismissalPolicy: .after(.now + 2))
        }

        /// **R1 (3), device test 23.11.** Writes the name and dose of every
        /// running Activity the server named, each under its own id, and
        /// renders them again when something changed. An Activity that ended
        /// loses its entry, so the next start shows nothing of the last dose.
        /// While names stay off the lock screen an entry keeps only the dose
        /// (R1 (12)); the button needs it.
        private func syncLabels() async {
            let live = Set(runningActivities().map(\.id))
            let list = medications?() ?? []
            let hideNames = LockScreenPrivacy.hideMedicationName()
            let current = RelayActivityLabels.read()
            var labels: [String: RelayLiveActivityLabel] = [:]
            for (id, dose) in assigned where live.contains(id) {
                guard let medication = list.first(where: { $0.id == dose.medicationId }) else {
                    // The list is not loaded yet: the entry stays as it is.
                    if let held = current?[id], held.medicationId == dose.medicationId { labels[id] = held }
                    continue
                }
                let label = RelayLiveActivityLabel(
                    medicationId: dose.medicationId,
                    slotInstant: dose.slotInstant,
                    title: medication.name,
                    detail: medication.shownDose,
                    startId: startId(of: id)
                )
                labels[id] = hideNames ? label.withoutName : label
            }
            // Update from 1.7.0 (322): its single label stays until an entry
            // replaces it or nothing runs any more.
            if current == nil, labels.isEmpty, !live.isEmpty { return }
            guard labels != current else { return }
            RelayActivityLabels.write(labels)
            await Self.renderAll()
        }

        private nonisolated static func renderAll() async {
            for activity in Activity<HealthLogDoseAttributes>.activities
                where activity.activityState == .active || activity.activityState == .stale
            {
                await activity.update(activity.content)
            }
        }

        /// The consent went (switch off, relay off): every running Activity
        /// of the relay ends at once.
        func endAllWithoutConsent() async {
            guard store?.allowsRelayActivities != true else { return }
            for activity in Activity<HealthLogDoseAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }

        /// R1 (3): sign-out ends every Activity the relay started and removes
        /// the name of its dose.
        func endAllOnSignOut() async {
            RelayActivityLabels.write([:])
            for activity in Activity<HealthLogDoseAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            tokens = [:]
            held = [:]
            assigned = [:]
            shown = [:]
            attributeStartIds = [:]
            startedDose = nil
            await publish()
        }

        /// R1 (12): "Hide names" changed. The name goes at once and the
        /// running Activities render again; the widget checks the setting on
        /// every render as well.
        static func applyLockScreenPrivacy(hideNames: Bool) async {
            guard hideNames else { return }
            RelayActivityLabels.write((RelayActivityLabels.read() ?? [:]).mapValues(\.withoutName))
            await renderAll()
        }

        /// What runs now, to the widget (names and doses) and to the server
        /// (tokens).
        private func publish() async {
            await syncLabels()
            var doses: [String: RelayCapability.Device.StartedDose] = [:]
            var startIds: [String: String] = [:]
            for (id, token) in tokens {
                doses[token] = assigned[id]
                startIds[token] = startId(of: id)
            }
            await store?.noteRelayStartedActivityTokens(Array(tokens.values), doses: doses, startIds: startIds)
            // What the server has not taken yet goes again (device test 27.11.).
            await store?.reportRelayActivitiesIfOwed()
            scheduleProofRefresh()
        }

        /// While an Activity of the relay runs, its `hl-activity-v1`
        /// statement is signed again before it is twelve hours old. One
        /// waiting task at a time; the pass on the next intake change catches
        /// up when the process slept through it.
        private func scheduleProofRefresh() {
            guard !tokens.isEmpty else {
                proofRefresh?.cancel()
                proofRefresh = nil
                return
            }
            guard proofRefresh == nil else { return }
            proofRefresh = Task { [weak self] in
                try? await Task.sleep(for: .seconds(RelayStartedActivityToken.proofRefresh + 60))
                guard !Task.isCancelled else { return }
                self?.proofRefresh = nil
                if await self?.store?.refreshRelayActivityProofsIfDue() != true { self?.scheduleProofRefresh() }
            }
        }

        /// The started dose from `push.device.liveActivityStarted`: it is
        /// bound to the Activity that shows it, whose name then comes from
        /// the local medication list (``syncLabels()``). The same pass binds
        /// by `liveActivityStarts` of the same reading (#196).
        func applyStartedDose(_ dose: RelayCapability.Device.StartedDose?) async {
            // The server clears the field once the dose is answered; an
            // Activity keeps the dose it was matched to before that.
            startedDose = dose
            await endWhereDone()
        }
    }
#endif
