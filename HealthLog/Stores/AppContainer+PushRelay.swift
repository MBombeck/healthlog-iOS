import Foundation
import UserNotifications
#if canImport(WidgetKit)
    import WidgetKit
#endif

#if canImport(UserNotifications) && canImport(UIKit)

    // MARK: - Push relay (#190) and per-device delivery (#179)

    extension AppContainer {
        /// The relay store, hooked into the notification service: the
        /// registration body, the silent-push and tap gates, and the re-post.
        static func makePushRelay(
            api: APIClientProtocol,
            keychain: KeychainStoring,
            notifications: NotificationService
        ) -> PushRelayStore {
            let store = PushRelayStore(api: api, accountKey: {
                // R1 (5): `nil` without a signed-in account; the store then
                // keeps the key of the account it saw last (the sign-out
                // cascade runs after the user id left the keychain).
                guard let user = keychain.getString(forKey: KeychainKey.userID), !user.isEmpty else { return nil }
                let server = keychain.getString(forKey: KeychainKey.serverURL).flatMap { URL(string: $0)?.host } ?? ""
                return PushRelayStore.accountKey(userID: user, serverHost: server)
            })
            store.reRegister = { [weak notifications] in await notifications?.reRegisterWithCachedToken() }
            store.reRegisterFetchingToken = { [weak notifications] in await notifications?.reRegisterAskingForToken() }
            store.openHome = { [weak notifications] in
                if let url = URL(string: "healthlog://dashboard") { notifications?.deepLinks.handle(url) }
            }
            notifications.relayRegistrationProvider = { [weak store] tokenHex in
                store?.registrationFields(apnsTokenHex: tokenHex) ?? DeviceRegistrationPushFields()
            }
            notifications.relayActivityProof = { [weak store] laToken in
                store?.activityProof(liveActivityTokenHex: laToken)
            }
            notifications.relayRegistrationAnswer = { [weak store] device in
                store?.noteRegistrationAnswer(device)
            }
            notifications.relayRegistrationRejected = { [weak store] code in
                await store?.registrationRejected(code: code)
            }
            notifications.relayRegistrationAccepted = { [weak store] fields in
                store?.registrationAccepted(fields)
            }
            notifications.relayRegistrationFailed = { [weak store] in
                store?.registrationFailed()
            }
            store.onEnvelopeModeChanged = { [weak notifications] in notifications?.registerCategories() }
            store.liveActivityFeature = { RelayFeatures.contains(RelayFeatures.liveActivityRelay) }
            // #196: the Live Activity tokens go again only when the
            // server says it lacks them, behind its key.
            store.liveActivityTokenStateFeature = { RelayFeatures.contains(RelayFeatures.liveActivityTokenState) }
            notifications.relayLiveActivityPushTokenHeld = { [weak store] in store?.serverHoldsLiveActivityPushToken }
            store.onLiveActivityPushTokenMissing = { [weak notifications] in await notifications?.resendLiveActivityPushToken() }
            #if DEBUG
                // Screenshots of the sign-in sheet without walking the onboarding.
                if ProcessInfo.processInfo.arguments.contains("-uitest-relay-in-flow") { store.asksInSignInFlow = true }
                // The note after a tap that was not carried out, without a push.
                if ProcessInfo.processInfo.arguments.contains("-uitest-relay-refused") { store.refusedAction = .dose }
            #endif
            notifications.relaySilentGate = { [weak store] userInfo in
                guard let store else { return .notInEnvelopeMode }
                let decision = await store.silentDecision(userInfo: userInfo)
                // #223: a silent push wakes the app; a relay the person
                // wants and the server lost is bound again (the server sends
                // one to a device that needs a new binding).
                Task { await store.healCheck() }
                return decision
            }
            notifications.relayTapGate = { [weak store] request, action, isDismissal in
                store?.allowsTap(
                    requestIdentifier: request.identifier,
                    isRemote: request.trigger is UNPushNotificationTrigger,
                    action: action,
                    isDismissal: isDismissal,
                    userInfo: request.content.userInfo
                ) ?? true
            }
            return store
        }

        /// "Turn on" in the relay question: one decision for everything. The
        /// system notification permission is asked first where it was never
        /// asked (a relay without it delivers nothing), then the relay and
        /// Live Activity updates over it are consented.
        func turnOnPushRelayFromQuestion() async {
            // No relay in the demo: a short notice instead.
            guard !DemoNotice.intercept() else { return }
            if await notifications.currentSettings().authorizationStatus == .notDetermined {
                _ = await notifications.requestAuthorization()
            }
            await pushRelay.turnOn(liveActivityUpdates: true)
        }

        /// #179: the reminder planning's answer reaches `POST /api/devices`.
        /// #190 5.5: every logout path revokes the relay binding directly,
        /// without the server, and deletes the relay keys. It rides the
        /// notification purge at the tail of the logout cascade, which runs
        /// for every reason the session ended.
        func wireDeviceMedicationDelivery() {
            let service = notifications
            medicationReminderDelivery.onDeviceDelivery = { report in
                Task { await service.noteMedicationDelivery(report) }
            }
            wireRelayDataChanged()
            wireRelayReceipts()
            wireRelayFollowUps()
            wireRelayDoseActivities()
            wireWatchOwnDoses()
            let relay = pushRelay
            let purge = notificationClearOnLogoutHook
            notificationClearOnLogoutHook = { [weak relay] in
                await relay?.handleSignOut()
                await purge?()
            }
        }

        /// #231: a verified tap reports its receipt soon, quietly, through
        /// the handshake's own repository.
        func wireRelayReceipts() {
            let syncState = serverStatsRepos.syncState
            pushRelay.reportReceipts = {
                Task { await syncState.startReportingReceipts() }
            }
        }

        /// #191 `DATA_CHANGED`: the dashboard and the measurements reload, the
        /// widgets and the Watch follow from the stores' own hooks and are
        /// nudged once more. At most once every two minutes.
        func wireRelayDataChanged() {
            let dashboard = dashboardStore
            let measurements = measurementsStore
            let watch = watchSession
            let gate = RelayDataChangeGate()
            notifications.relayDataChanged = { [weak dashboard, weak measurements, weak watch] in
                guard gate.claim(now: .now) else { return false }
                await dashboard?.refresh(force: true)
                await measurements?.load(force: true)
                watch?.pushCurrentCoalesced()
                #if canImport(WidgetKit)
                    WidgetCenter.shared.reloadAllTimelines()
                #endif
                return true
            }
        }
    }

    extension AppContainer {
        /// #190 5.6: on every intake change, the local follow-up stages (a
        /// `client` device) or the fallback (a `server` device) are planned
        /// anew for today's open slots, while the relay is on. Taking a dose
        /// withdraws them through the slot in `userInfo`.
        func wireRelayFollowUps() {
            let relay = pushRelay
            let service = notifications
            let planner = RelayFollowUpPlanner()
            let previous = medicationsStore.onIntakesDidChange
            medicationsStore.onIntakesDidChange = { [weak medicationsStore, weak relay, weak service] in
                previous?()
                guard let medicationsStore, let relay, let service else { return }
                let mode = RelayFollowUps.mode(relayOn: relay.isOn, delivery: service.medicationDeliveryReport)
                let planned = Set(medicationsStore.medications
                    .filter(MedicationReminderDeliveryPolicy.plansLocalReminder(for:)).map(\.id))
                let open = Self.relayOpenDoses(in: medicationsStore.derivedTodayIntakes, planned: planned.contains)
                let requests = RelayFollowUps.plan(
                    open: open,
                    mode: mode,
                    now: .now,
                    delivered: mode == .fallback ? RelayDeliveredReminders().identifiers() : []
                )
                let medications = medicationsStore.medications
                planner.schedule { isCurrent in
                    await Self.applyRelayFollowUps(requests, medications: medications, isCurrent: isCurrent)
                }
            }
        }

        /// #190: Activities the relay starts (``HealthLogDoseAttributes``):
        /// their tokens go to the store, the started dose's name is filled
        /// locally from `push.device.liveActivityStarted`.
        func wireRelayDoseActivities() {
            #if canImport(ActivityKit)
                // #190 (20:09): the app's own Activity times its stale date and
                // its local changes on the server's window of the slot.
                medicationLiveActivityController.doseBand = { [weak medicationsStore] medicationId, slot in
                    medicationsStore?.derivedTodayIntakes.first {
                        $0.medicationId == medicationId && abs($0.scheduledAt.timeIntervalSince(slot)) < 60
                    }?.doseState
                }
                let observer = RelayDoseActivityObserver(store: pushRelay)
                pushRelay.retainedHelpers.append(observer)
                observer.start()
                // R1 (3): on sign-out the relay's Activities end too, and the
                // name of their dose goes with them.
                pushRelay.onSignOut = { [weak observer] in await observer?.endAllOnSignOut() }
                // D1 (9): without the consent no relay Activity stays.
                pushRelay.onLiveActivityConsentWithdrawn = { [weak observer] in await observer?.endAllWithoutConsent() }
                let medications = medicationsStore
                observer.medications = { [weak medications] in medications?.medications ?? [] }
                // #196: relay starts named by start id, behind the server's key.
                observer.startIdFeature = { RelayFeatures.contains(RelayFeatures.liveActivityStartId) }
                pushRelay.onLiveActivityStarted = { [weak observer] dose in
                    Task { await observer?.applyStartedDose(dose) }
                }
                // Device test 23.11., build 330: one owner per dose. The
                // relay's Activity the server named wins, because only it gets
                // the server's updates: the app ends its own of that dose and
                // starts none beside it. One the server has not named yields
                // to the app's.
                let controller = medicationLiveActivityController
                controller.serverStartsActivities = { [weak pushRelay] in pushRelay?.allowsRelayActivities == true }
                controller.onStarted = { [weak observer] in
                    Task { await observer?.endWhereDone() }
                }
                controller.relayHolds = { [weak observer, weak medicationsStore] medicationId, slot in
                    // First enumerate, then decide (device test 27.11.): what
                    // the relay's Activities hold is read now, not from the
                    // last pass, which at launch ran before today's doses
                    // were known.
                    guard let held = observer?.holdsNow(), !held.isEmpty else { return false }
                    let rows = (medicationsStore?.derivedTodayIntakes ?? []).map {
                        (
                            planned: RelayDoseActivityAudit.DoseKey(medicationId: $0.medicationId, slot: $0.scheduledAt),
                            slot: $0.doseState?.slotInstant ?? $0.scheduledAt
                        )
                    }
                    return RelayDoseActivityAudit.yieldsToRelay(
                        .init(medicationId: medicationId, slot: slot), held: held, rows: rows
                    )
                }
                observer.onRelayHolds = { [weak controller] in await controller?.yieldToRelay() }
                // Device test 27.11.: a background refresh and every silent
                // push enumerate the relay's Activities and report what the
                // server lacks, before the wake touches the app's own.
                let relay = pushRelay
                controller.relayPass = { [weak observer, weak relay] in
                    // #223: the background wake heals the relay first.
                    await relay?.healCheck()
                    await observer?.endWhereDone()
                }
                notifications.relayActivityPass = { [weak observer] in await observer?.endWhereDone() }
                // The one ending for a dose recorded on this device, whichever
                // surface wrote it: both kinds of Activity of that dose end.
                OwnDoseWrite.onRecorded = { [weak observer, weak controller] dose in
                    await controller?.endDose(medicationId: dose.medicationId, slots: dose.slots, taken: dose.taken)
                    await observer?.endDose(medicationId: dose.medicationId, slots: dose.slots, taken: dose.taken)
                }
                // Contract 1.49.0 (1.6): the device that records a dose gets
                // no end from the server and ends its Activity itself; the
                // same pass ends what was started against the server's rule.
                observer.knowledge = { [weak medications, weak controller] in
                    guard let medications, medications.hasLoadedMedications else { return nil }
                    return Self.relayActivityKnowledge(
                        intakes: medications.derivedTodayIntakes,
                        medications: medications.medications,
                        resolved: medications.resolvedDoseLedger.entries(recordedAfter: medications.doseConfirmation.asOf),
                        appActivities: controller?.runningDoses() ?? []
                    )
                }
                let previous = medicationsStore.onIntakesDidChange
                medicationsStore.onIntakesDidChange = { [weak observer] in
                    previous?()
                    Task { await observer?.endWhereDone() }
                }
            #endif
        }

        /// Today's rows as the audit of the relay's Activities reads them.
        /// A medication the list does not carry, or one without the field,
        /// counts as opted in: only a known `false` ends an Activity.
        nonisolated static func relayActivityKnowledge(
            intakes: [MedicationIntake],
            medications: [Medication],
            resolved: [ResolvedDose],
            appActivities: [RelayDoseActivityAudit.DoseKey] = []
        ) -> RelayDoseActivityAudit.Knowledge {
            let optIn = Dictionary(medications.map { ($0.id, $0.liveActivityEnabled ?? true) }, uniquingKeysWith: { first, _ in first })
            let doses = intakes.map { intake in
                RelayDoseActivityAudit.Dose(
                    medicationId: intake.medicationId,
                    slot: intake.doseState?.slotInstant ?? intake.scheduledAt,
                    resolved: [.taken, .skipped, .missed].contains(intake.status)
                        || ["taken", "skipped", "missed"].contains(intake.doseState?.state ?? ""),
                    liveActivityEnabled: optIn[intake.medicationId] ?? true,
                    dueAt: intake.doseState?.dueAt,
                    overdueSince: intake.doseState?.overdueSince,
                    missedAfter: intake.doseState?.missedAfter,
                    snoozedUntil: intake.snoozedUntil
                )
            }
            let owned = RelayDoseActivityAudit.appOwned(appActivities, rows: intakes.map {
                (
                    planned: RelayDoseActivityAudit.DoseKey(medicationId: $0.medicationId, slot: $0.scheduledAt),
                    slot: $0.doseState?.slotInstant ?? $0.scheduledAt
                )
            })
            return RelayDoseActivityAudit.Knowledge(doses: doses, resolved: resolved, appOwned: owned)
        }

        /// Today's open slots with the server's window (`doseState`), the
        /// same source the medication cards grade by.
        ///
        /// **D3 (5), (11).** A missed dose is not open any more; a medication
        /// whose reminders are off (`planned` says no) gets no follow-up; and
        /// each dose carries its `missedAfter` and the medication's next slot,
        /// past which no stage fires.
        nonisolated static func relayOpenDoses(
            in intakes: [MedicationIntake],
            planned: (String) -> Bool = { _ in true }
        ) -> [RelayFollowUps.OpenDose] {
            intakes
                .filter { ($0.status == .pending || $0.status == .snoozed) && $0.doseState?.state != "missed" && planned($0.medicationId) }
                .map { intake in
                    let slot = MedicationReminderReopen.Slot(medicationId: intake.medicationId, scheduledAt: intake.scheduledAt)
                    let next = intakes
                        .filter { $0.medicationId == intake.medicationId && $0.scheduledAt > intake.scheduledAt }
                        .map(\.scheduledAt)
                        .min()
                    return RelayFollowUps.OpenDose(
                        medicationId: slot.medicationId,
                        slot: slot.scheduledAt,
                        overdueSince: intake.doseState?.overdueSince,
                        missedAfter: intake.doseState?.missedAfter,
                        nextSlot: next
                    )
                }
        }

        static func applyRelayFollowUps(
            _ requests: [RelayFollowUps.Request],
            medications: [Medication],
            isCurrent: @MainActor () -> Bool = { true }
        ) async {
            let center = UNUserNotificationCenter.current()
            let planned = Set(requests.map(\.identifier))
            // Only what is no longer planned goes; a planned id is replaced in
            // place by the add below.
            let stale = await center.pendingNotificationRequests().map(\.identifier)
                .filter { $0.hasPrefix(RelayFollowUps.prefix) && !planned.contains($0) }
            // R1 (7): a newer plan took over while this one waited; it owns
            // the pending requests now.
            guard isCurrent() else { return }
            center.removePendingNotificationRequests(withIdentifiers: stale)
            for request in requests {
                guard isCurrent() else { return }
                guard let medication = medications.first(where: { $0.id == request.medicationId }) else { continue }
                let content = MedicationReminderReopen.content(
                    for: medication,
                    slot: .init(medicationId: request.medicationId, scheduledAt: request.slot)
                )
                try? await center.add(UNNotificationRequest(
                    identifier: request.identifier,
                    content: content,
                    trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, request.fireAt.timeIntervalSinceNow), repeats: false)
                ))
            }
        }
    }

    /// **R1 (7) — the relay follow-ups are planned one plan at a time.**
    ///
    /// Every intake change plans anew. Run side by side, an older plan could
    /// add its requests after a newer one had removed them. Here a plan waits
    /// for the one before it, and a newer plan makes every older one stop at
    /// its next step.
    @MainActor
    final class RelayFollowUpPlanner {
        private var generation = 0
        private var tail: Task<Void, Never>?

        /// The newest plan; `isCurrent` turns false once a newer one arrives.
        @discardableResult
        func schedule(_ apply: @escaping @MainActor (_ isCurrent: @MainActor () -> Bool) async -> Void) -> Task<Void, Never> {
            generation += 1
            let mine = generation
            let previous = tail
            let task = Task { @MainActor [weak self] in
                await previous?.value
                guard let self, mine == generation else { return }
                await apply { [weak self] in self?.generation == mine }
            }
            tail = task
            return task
        }
    }

    /// Remembers the last data-change reload.
    @MainActor
    final class RelayDataChangeGate {
        private var last: Date?

        func claim(now: Date) -> Bool {
            guard RelayDataChange.shouldReload(lastReload: last, now: now) else { return false }
            last = now
            return true
        }
    }

#endif

#if canImport(UserNotifications) && canImport(UIKit)
    extension AppContainer {
        /// #199 (server 1.49.1): after a password change the server has
        /// removed this device's push binding. The same registration a sign-in
        /// triggers, forced past the "token unchanged" shortcut, then the
        /// relay's state.
        func registerPushAfterPasswordChange() async {
            await notifications.forceRefreshRegistration()
            await pushRelay.refresh()
        }
    }
#endif
