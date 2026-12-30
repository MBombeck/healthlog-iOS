import Foundation
#if canImport(UserNotifications)
    import UserNotifications
#endif
#if canImport(UIKit)
    import UIKit
#endif

#if canImport(UserNotifications) && canImport(UIKit)

    // MARK: - UNUserNotificationCenterDelegate

    /// The conformance is `@preconcurrency` so the two
    /// MAIN-ACTOR isolated witnesses may take the delegate's non-Sendable
    /// `UNNotification` / `UNNotificationResponse` arguments. Without it Swift 6
    /// rejects the isolated witnesses ("cannot be sent from caller of protocol
    /// requirement"), and the only other way to compile is `nonisolated` — which
    /// is exactly the crash this build fixes.
    ///
    /// The exemption is scoped to the two witnesses that exist here today —
    /// `willPresent` and `didReceive`, both `async` and both main-actor isolated.
    /// `@preconcurrency` silences the Sendable check for the WHOLE conformance,
    /// so a third delegate method added to this extension would inherit the
    /// exemption without anyone re-deciding it. Any new delegate method here must
    /// be `async` and main-actor too: a synchronous or `nonisolated` witness puts
    /// UIKit's completion handler back on a worker thread, which is the iOS-26
    /// assertion that crashed build 273.
    /// `NotificationDelegateMainThreadCompletionTests` pins the count and the
    /// isolation of both this line and the witnesses.
    @MainActor
    extension NotificationService: @preconcurrency UNUserNotificationCenterDelegate {
        /// **Defensive allowlist for `medicationId`
        /// arriving via APNs userInfo.**
        ///
        /// `DeepLinkRoute.idAllowlist` covers IDs that travel through a
        /// `healthlog://medications/<id>` URL, but a `medicationId`
        /// pulled straight from an APN payload bypasses that gate:
        /// `recordFromReminder` accepts whatever string the server (or a
        /// tampered/mock APN) sends. Mirror the same shape (cuid2 / med_
        /// / UUID — short alnum + `_` + `-`, max 64 chars) so a bogus ID
        /// can never reach the repository POST body. Failure logs at
        /// `error` level + falls back to the deep-link path.
        static let medicationIdAllowlist: NSRegularExpression? = try? NSRegularExpression(
            pattern: "^[A-Za-z0-9_-]{1,64}$",
            options: []
        )

        /// Returns the input only when it matches the medication-ID
        /// allowlist regex. `nil` means the caller must drop the action
        /// (callers fall back to a deep-link, never silently to a
        /// no-medicationId POST).
        static func validatedMedicationId(_ candidate: String?) -> String? {
            guard let candidate, let regex = medicationIdAllowlist else { return nil }
            let range = NSRange(candidate.startIndex..., in: candidate)
            return regex.firstMatch(in: candidate, options: [], range: range) == nil ? nil : candidate
        }

        /// Both delegate witnesses are MAIN-ACTOR
        /// isolated (the extension is `@MainActor`; do not add `nonisolated`).
        /// The compiler-synthesised ObjC thunk runs an async witness in a Task and
        /// calls UIKit's completion handler from the executor that Task ends on.
        /// `nonisolated` ended it on a worker thread, and iOS 26 asserts the main
        /// thread inside that completion: every reminder tap crashed (four
        /// TestFlight reports on 273). `NotificationDelegateMainThreadCompletionTests`
        /// pins both the runtime path and the source.
        func userNotificationCenter(
            _: UNUserNotificationCenter,
            willPresent notification: UNNotification
        ) async -> UNNotificationPresentationOptions {
            // Foreground: Banner + Sound. Medikamenten-Reminder sind
            // zeit-kritisch — ein silent-swallow wäre User-feindlich.
            //
            // `.badge` is intentionally dropped from
            // the foreground-presentation set. The App-Badge is now
            // driven centrally from `MedicationsStore.dueOrMissedCount`;
            // letting the OS auto-bump on every foreground arrival
            // would double-count against the centrally pushed value.
            let content = notification.request.content
            let userInfo = content.userInfo
            let wrapped = RemoteNotificationUserInfo(userInfo)
            let payload = APNsPayload.parse(userInfo: wrapped.raw)
            // A med reminder that arrives in the
            // foreground means a new dose just rolled into the due
            // window. Recompute the badge so the icon reflects the new
            // "due" state immediately, before the user even acts on the
            // banner. Idempotent for non-medication categories — the
            // store snapshot stays unchanged.
            // #191: a dose recorded elsewhere arrived while the app is open.
            if userInfo["eventType"] as? String == MedicationIntakeRecordedPush.eventType {
                await medicationFreshnessCheck?()
            }
            if payload?.eventType == Self.categoryMedication {
                await refreshBadgeFromAttachedStoreIfAvailable()
                // #189 (4): a reminder of a slot resolved elsewhere stays silent.
                if medicationReminderIsResolved(notification) { return [] }
            }
            // v1.39.2 — a check-up reminder just went out; re-read what the
            // server now says is due (it may stay due, or roll on if weekly).
            await refreshRemindersAfterMeasurementReminder(payload: payload)
            // v0.14.1 notifications-bug H2 — the evening mood reminder is now a
            // repeating daily trigger (no background re-arm), so the "already
            // logged today → don't nag" gate lives here instead of at scheduling
            // time: if the mood nudge arrives while the app is foreground and a
            // mood entry already exists for today, suppress the banner. (In the
            // background iOS delivers it directly — the accepted H2 tradeoff:
            // reliability over the rare, harmless already-logged double-nudge.)
            if payload?.eventType == Self.categoryMood, moodAlreadyLoggedToday() {
                return []
            }
            // v1.18.4 (#23/#30) — elevate an urgent illness red-flag "seek care"
            // escalation (a `SYSTEM_ALERT` arriving with a `.timeSensitive` /
            // `.critical` interruption level) so it cuts through even in the
            // foreground. The pure policy keeps the system-/operator-entitlement
            // degradation testable + crash-free (see `foregroundPresentationOptions`).
            return Self.foregroundPresentationOptions(
                interruptionLevel: content.interruptionLevel,
                eventType: payload?.eventType
            )
        }

        /// **Pure foreground-presentation policy (v1.18.4 / #23/#30, v0150 C-M1).**
        ///
        /// Maps a notification's interruption level + event type to the option
        /// set the `willPresent` delegate returns.
        ///
        /// **Base (routine) path.** A foreground push surfaces a banner + list.
        /// A `.passive` push (the system's "don't interrupt" level) is presented
        /// quietly — banner + list, **no sound** — so a low-priority foreground
        /// arrival does not chirp; every other routine level keeps the banner +
        /// list + sound. `.badge` stays centrally driven (`MedicationsStore`).
        ///
        /// **Urgent escalation.** An illness red-flag "seek care" escalation — a
        /// `SYSTEM_ALERT` whose payload carries `aps.interruption-level:
        /// time-sensitive` (or `critical` only when the operator's
        /// `APNS_CRITICAL_ENTITLEMENT` is on) — is ALWAYS presented with the full
        /// `[.banner, .list, .sound]` set and is never downgraded. This is a real
        /// escalation, not a relabel: it force-adds `.sound` even on a path the
        /// base case would mute, so the urgent set is a strict superset of base
        /// whenever the base case is quieter.
        ///
        /// **Graceful degradation.** No new payload key is read — we branch on
        /// the OS-resolved `interruptionLevel`. When the Critical Alerts
        /// entitlement is NOT on the build, the system has already demoted a
        /// `.critical` push to `.timeSensitive` before it reaches us, so this
        /// policy simply sees `.timeSensitive` and still elevates — it never
        /// assumes the entitlement and never crashes / drops the alert. The
        /// system layers the critical-alert audio on top automatically when the
        /// entitlement IS present; the loud `[.banner, .list, .sound]` floor here
        /// is the strongest lever we have without it.
        nonisolated static func foregroundPresentationOptions(
            interruptionLevel: UNNotificationInterruptionLevel,
            eventType: String?
        ) -> UNNotificationPresentationOptions {
            let isUrgentLevel = interruptionLevel == .timeSensitive || interruptionLevel == .critical
            // An urgent SYSTEM_ALERT is the illness "seek care" escalation. We
            // gate on BOTH the level AND the event type so a routine push that
            // happens to ride `.timeSensitive` (e.g. a med reminder) keeps the
            // routine path — only the clinical escalation gets the always-alert
            // floor. The urgent set is never downgraded.
            if isUrgentLevel, eventType == categorySystemAlert {
                return [.banner, .list, .sound]
            }
            // Routine path. `.passive` (the OS "stay quiet" level) presents
            // without sound; every other level banners + sounds + lists. This is
            // what lets the urgent escalation be STRICTLY more prominent than a
            // quiet routine push (which it would not be if base always sounded).
            if interruptionLevel == .passive {
                return [.banner, .list]
            }
            return [.banner, .list, .sound]
        }

        func userNotificationCenter(
            _: UNUserNotificationCenter,
            didReceive response: UNNotificationResponse
        ) async {
            let request = response.notification.request
            // #190 5.3: an unopened remote notification acts on nothing.
            if let relayTapGate,
               !relayTapGate(
                   request,
                   Self.refusedAction(for: response.actionIdentifier),
                   response.actionIdentifier == UNNotificationDismissActionIdentifier
               )
            {
                return
            }
            let userInfo = request.content.userInfo
            let wrapped = RemoteNotificationUserInfo(userInfo)
            let actionID = response.actionIdentifier
            // D3 #6: a Spezi banner away from the account zone books onto the
            // account slot with its wall-clock time, pinned.
            let booking = MedicationReminderSlot.booking(deliveredAt: response.notification.date)
            let payload = Self.resolvedPayload(
                userInfo: wrapped.raw,
                deliveredAt: booking.scheduledFor
            )
            let slotPin = wrapped.raw["speziScheduled"] as? Bool == true ? booking.pin : nil
            // eventType/actionID are fixed routing constants (enum-grade), no user data.
            // swiftlint:disable:next hllog_public_privacy_interpolation
            HLLog.notifications.info(
                "Push-Tap eventType=\(payload?.eventType ?? "nil", privacy: .public) action=\(actionID, privacy: .public) hasMedicationId=\(payload?.medicationId != nil)"
            )
            // Dispatch by category action. Server-roundtrip actions
            // (`med.taken` / `med.skipped`) run on the main actor
            // sequentially so the action handler does not return to the
            // system before the network call has at least started — that
            // is what keeps the runtime alive on lock-screen taps.
            // Snooze + deep-links are pure-UI and fire-and-forget.
            await dispatchAction(
                actionID: actionID,
                payload: payload,
                slotPin: slotPin,
                category: request.content.categoryIdentifier
            )
            // #191: every interaction re-checks the medication stamp.
            await medicationFreshnessCheck?()
        }

        /// What the notice says when this action is refused; `nil` where the
        /// person asked for nothing (opened or swiped away).
        static func refusedAction(for actionIdentifier: String) -> RefusedNotificationAction? {
            switch actionIdentifier {
            case UNNotificationDefaultActionIdentifier, UNNotificationDismissActionIdentifier: nil
            case actionMedicationTaken, actionMedicationSkipped: .dose
            case actionMedicationSnooze, actionMoodSnooze: .snooze
            default: .other
            }
        }

        /// Main-actor dispatch of a notification action. Public-internal
        /// scope so tests can drive the routing without the delegate
        /// dance — the test seam matches the production seam below.
        @MainActor
        func dispatchAction(actionID: String, payload: APNsPayload?, slotPin: Date? = nil, category: String? = nil) async {
            // A notification action runs in the system's time budget: a write
            // it cancels stays queued, whichever route it takes.
            await SystemBudget.run {
                await routeAction(actionID: actionID, payload: payload, slotPin: slotPin, category: category)
            }
        }

        @MainActor
        private func routeAction(actionID: String, payload: APNsPayload?, slotPin: Date?, category: String?) async {
            // #193: the Wallet push's tap and swipe-away, behind its key.
            // Any other one swiped away asked for no page: the next opening
            // stands where the person left the app.
            if await handleEmergencyWalletReady(actionID: actionID, payload: payload, category: category)
                || actionID == UNNotificationDismissActionIdentifier { return }
            switch actionID {
            case Self.actionMedicationTaken:
                await handleMedicationTaken(payload: payload, slotPin: slotPin)
            case Self.actionMedicationSnooze:
                await handleMedicationSnooze(payload: payload)
            case Self.actionMedicationSkipped:
                await handleMedicationSkipped(payload: payload)
            case Self.actionBriefingOpen:
                if let url = URL(string: "healthlog://dashboard") {
                    deepLinks.handle(url)
                }
            case Self.actionMoodLogNow:
                await handleMoodLogNow()
            case Self.actionMoodSnooze:
                await handleMoodSnooze(payload: payload)
            case Self.actionMoodDismiss:
                await handleMoodDismiss(payload: payload)
            case Self.actionMeasurementDone:
                // "Erledigt"/complete on a preventive-care
                // reminder. Routes to the measurement capture deep-link (see
                // `NotificationService+MeasurementReminder.swift`); there is no
                // confirmed server completion route in the v1.17.1 contract.
                await handleMeasurementDone(payload: payload)
            default:
                // Body-tap or unknown action — fall back to the deep-link
                // contract. If the payload carries `medicationId` we
                // route straight to its due dose, otherwise honour
                // the `deepLink` string. A MOOD_REMINDER
                // body-tap (default-action) routes to the mood quick-
                // entry sheet via the router. Unknown actions never crash.
                if payload?.eventType == Self.categoryMood {
                    deepLinks.routeToMoodQuickEntry()
                } else if payload?.eventType == Self.categoryMeasurementReminder {
                    // A preventive-care reminder body-tap deep-
                    // links to the measurement capture surface via the server-
                    // supplied `deepLink`; falls back to the dashboard when the
                    // push carries none. Shared with the "Erledigt" action so
                    // the routing stays single-source.
                    handleMeasurementBodyTap(payload: payload)
                    await refreshRemindersAfterMeasurementReminder(payload: payload)
                } else if let medicationId = Self.validatedMedicationId(payload?.medicationId) {
                    // #186 — a dose reminder lands on its dose, on the Meds
                    // list where the card offers Take and Skip, with every
                    // dose due in the same slot marked alongside it. The
                    // medication's info page has neither action. The id is
                    // validated up-front so a tampered one never routes.
                    deepLinks.handle(.medicationDue(id: medicationId, slot: payload?.scheduledFor))
                } else if let payload {
                    routeBodyTap(payload)
                }
            }
            await topUpAfterReminderAction(actionID)
        }

        @MainActor
        private func handleMedicationTaken(payload: APNsPayload?, slotPin: Date? = nil) async {
            guard let payload, let rawId = payload.medicationId else {
                // Missing metadata — surface as a deep-link instead of
                // a half-formed POST. Operator-side fix: server has to
                // attach `medicationId` to the push.
                // `healthlog://medications` now resolves to the
                // Meds list root (`.medications`), not `.unknown` → Dashboard.
                HLLog.notifications.error("med.taken without medicationId — falling back to Meds list")
                if let url = URL(string: "healthlog://medications") {
                    deepLinks.handle(url)
                }
                return
            }
            // APN-payload IDs go through the same
            // allowlist regex as deep-link IDs. A tampered / over-long /
            // non-allowlisted ID never reaches the repository POST.
            guard let medicationId = Self.validatedMedicationId(rawId) else {
                // Meds list root, not Dashboard (see above).
                HLLog.notifications.error(
                    "med.taken: medicationId rejected by allowlist — falling back to Meds list"
                )
                if let url = URL(string: "healthlog://medications") {
                    deepLinks.handle(url)
                }
                return
            }
            guard let repo = medicationsRepo else {
                HLLog.notifications.error("med.taken: MedicationsRepository not wired — skipping roundtrip")
                return
            }
            let scheduledFor = payload.scheduledFor ?? .now
            do {
                // A reminder fires at the slot time but the user can tap
                // "Genommen" hours later (lock screen next morning). bughunt
                // #14: the tap's moment goes out where the server keeps a late
                // take on the named slot (1.49.0); an older server gets the
                // clamp to the slot, which it cannot mis-band
                // (`MedicationTakeInstant`).
                let idempotencyKey = IdempotencyKey()
                // D3 #6: a pinned take keeps its own moment; the pin names the slot.
                let receipt = try await repo.recordFromReminderReturningReceipt(
                    medicationId: medicationId,
                    scheduledFor: scheduledFor,
                    status: .taken,
                    takenAt: slotPin == nil ? MedicationTakeInstant.takenAt(slot: scheduledFor, now: .now) : .now,
                    forceSlotInstant: slotPin,
                    idempotencyKey: idempotencyKey
                )
                HLLog.notifications.info("med.taken: server roundtrip OK medicationId=\(medicationId, privacy: .private)")
                // #188 (7), R1 (1): offered for undo, bound to the row this tap wrote.
                ExternalTakeLog().record(
                    medicationId: medicationId,
                    scheduledFor: scheduledFor,
                    source: .notification,
                    binding: ExternalTakeLog.Binding.forCommit(error: nil, receipt: receipt, idempotencyKey: idempotencyKey.raw)
                )
                // Spezi Phase E — mirror the completion so the next reconcile
                // does NOT re-queue a banner for the same dose (non-authoritative).
                // Contract 1.49.0 §3.2: an answer that names no slot recorded
                // an extra dose; the reminded dose is still open.
                if receipt?.slot.isExtraDose != true {
                    Self.completeSpeziEventIfAvailable(medicationId: medicationId, scheduledFor: scheduledFor)
                }
            } catch let already as MedicationAlreadyTaken {
                await confirmAlreadyTaken(already, medicationId: medicationId) // #189 (6): no second dose, say so.
                Self.completeSpeziEventIfAvailable(medicationId: medicationId, scheduledFor: scheduledFor)
            } catch let err as HLError {
                // Med-intake triage logs must be accurate: a transient-refresh
                // 401 is durably enqueued (`shouldPersistToOutbox`), NOT a
                // non-retriable drop — log it as queued, not as a hard failure.
                if err.shouldPersistToOutbox {
                    HLLog.notifications.info(
                        "med.taken: queued on outbox medicationId=\(medicationId, privacy: .private)"
                    )
                } else {
                    HLLog.notifications.error(
                        "med.taken: non-retriable err=\(LogSanitizer.redact(String(describing: err)), privacy: .public)"
                    )
                }
            } catch {
                HLLog.notifications.error(
                    "med.taken: unexpected err=\(LogSanitizer.redact(String(describing: error)), privacy: .public)"
                )
            }
        }

        @MainActor
        private func handleMedicationSkipped(payload: APNsPayload?) async {
            guard let payload, let rawId = payload.medicationId else {
                // Meds list root, not Dashboard.
                HLLog.notifications.error("med.skipped without medicationId — falling back to Meds list")
                if let url = URL(string: "healthlog://medications") {
                    deepLinks.handle(url)
                }
                return
            }
            // See `handleMedicationTaken` for rationale.
            guard let medicationId = Self.validatedMedicationId(rawId) else {
                // Meds list root, not Dashboard.
                HLLog.notifications.error(
                    "med.skipped: medicationId rejected by allowlist — falling back to Meds list"
                )
                if let url = URL(string: "healthlog://medications") {
                    deepLinks.handle(url)
                }
                return
            }
            guard let repo = medicationsRepo else {
                HLLog.notifications.error("med.skipped: MedicationsRepository not wired — skipping roundtrip")
                return
            }
            let scheduledFor = payload.scheduledFor ?? .now
            do {
                try await repo.recordFromReminder(
                    medicationId: medicationId,
                    scheduledFor: scheduledFor,
                    status: .skipped
                )
                HLLog.notifications.info("med.skipped: server roundtrip OK medicationId=\(medicationId, privacy: .private)")
                // v0.6.0.7 Spezi Phase E — mark the matching Spezi
                // event(s) complete so the local mirror tracks the
                // skip the same way `.taken` does. SpeziScheduler does
                // not differentiate "completed = taken" from "completed
                // = skipped" at the Outcome layer; the user-facing
                // status lives on the server. The local mirror only
                // suppresses re-banner.
                Self.completeSpeziEventIfAvailable(
                    medicationId: medicationId,
                    scheduledFor: scheduledFor
                )
            } catch let already as MedicationAlreadyTaken {
                // #366: the dose was taken since the reminder came. The
                // take stands, and the person hears of it.
                await confirmAlreadyTaken(already)
                Self.completeSpeziEventIfAvailable(medicationId: medicationId, scheduledFor: scheduledFor)
            } catch let err as HLError {
                // Accurate triage: a transient-refresh 401 is durably enqueued
                // (`shouldPersistToOutbox`), not a non-retriable drop.
                if err.shouldPersistToOutbox {
                    HLLog.notifications.info(
                        "med.skipped: queued on outbox medicationId=\(medicationId, privacy: .private)"
                    )
                } else {
                    HLLog.notifications.error(
                        "med.skipped: non-retriable err=\(LogSanitizer.redact(String(describing: err)), privacy: .public)"
                    )
                }
            } catch {
                HLLog.notifications.error(
                    "med.skipped: unexpected err=\(LogSanitizer.redact(String(describing: error)), privacy: .public)"
                )
            }
        }

        /// v0.6.0.7 Spezi Phase E — bridge to the SpeziScheduler
        /// `Event.complete()` call without leaking the SpeziScheduler
        /// import into `NotificationService.swift`. The bridge lives
        /// in `AppContainer+MedicationsScheduler.swift` behind a
        /// `canImport(SpeziScheduler)` gate; this static call is a
        /// no-op when the umbrella is not linked into the build (tests
        /// + macOS).
        static func completeSpeziEventIfAvailable(
            medicationId: String,
            scheduledFor: Date
        ) {
            #if canImport(SpeziScheduler)
                AppContainer.completeSpeziEventForMedication(
                    medicationId: medicationId,
                    scheduledFor: scheduledFor
                )
            #endif
        }

        @MainActor
        private func handleMedicationSnooze(payload: APNsPayload?) async {
            // Local re-schedule only (snooze is a client-side concept). The
            // re-fired banner keeps the metadata and the category, so its
            // Taken / Skipped actions still name this dose.
            //
            // Sanitise `medicationId` *before* it
            // becomes part of the snoozed request's `userInfo` (where
            // the next tap re-enters `handleMedicationTaken/Skipped` and
            // would re-run the allowlist anyway) and *before* it
            // becomes part of the request identifier (where an
            // unbounded payload could pollute the pending-requests
            // namespace). `buildMedicationSnoozeRequest` consumes the
            // sanitised payload directly.
            let sanitisedPayload = Self.sanitisedForSnooze(payload: payload)
            // The snoozed re-schedule re-shows the banner 15 min
            // later; honour the same lock-screen-privacy opt-out so the drug
            // name doesn't re-leak on the snoozed banner.
            let req = Self.buildMedicationSnoozeRequest(
                payload: sanitisedPayload,
                hideMedicationName: LockScreenPrivacy.hideMedicationName()
            )
            do {
                // Through the shared gate (Focus filter), like every other
                // locally scheduled reminder, but never refused for the
                // budget (D3 #9): the person asked for it a moment ago, and
                // past 64 iOS drops the latest-firing request, not this one.
                let added = try await addLocalNotification(req, budgetExempt: true)
                guard added else {
                    HLLog.notifications
                        .warning("med.snooze.15m: held back medicationId=\(payload?.medicationId ?? "nil", privacy: .private)")
                    return
                }
                HLLog.notifications.info("med.snooze.15m: re-scheduled medicationId=\(payload?.medicationId ?? "nil", privacy: .private)")
            } catch {
                HLLog.notifications.error(
                    "med.snooze.15m: scheduling failed err=\(LogSanitizer.redact(String(describing: error)), privacy: .public)"
                )
            }
        }

        /// Returns a copy of `payload` with
        /// `medicationId` cleared if it fails the allowlist regex.
        /// Other fields pass through untouched. Snooze-builder consumes
        /// the sanitised value so a bogus ID can never enter the
        /// rescheduled notification's `userInfo` (where the next tap
        /// would re-enter the handlers) nor the request identifier
        /// (which is a string that gets pinned into UN-internal state).
        static func sanitisedForSnooze(payload: APNsPayload?) -> APNsPayload? {
            guard let payload else { return nil }
            let cleanId = validatedMedicationId(payload.medicationId)
            return APNsPayload(
                title: payload.title,
                body: payload.body,
                eventType: payload.eventType,
                metricType: payload.metricType,
                deepLink: payload.deepLink,
                isContentAvailable: payload.isContentAvailable,
                medicationId: cleanId,
                scheduleId: payload.scheduleId,
                scheduledFor: payload.scheduledFor
            )
        }

        /// Pure builder for the medication-snooze request. Exposed at
        /// internal scope so tests can assert on the produced content +
        /// trigger shape without depending on
        /// `UNUserNotificationCenter.pendingNotificationRequests` (which
        /// is flaky in the host-app-less test runner — the simulator
        /// may not have authorization granted, so `add(_:)` can race
        /// with the lookup). Mirrors the mood-snooze builder in
        /// `NotificationService+MoodActions.swift`.
        static func buildMedicationSnoozeRequest(
            payload: APNsPayload?,
            hideMedicationName: Bool = false
        ) -> UNNotificationRequest {
            let id = snoozeIdentifier(medicationId: payload?.medicationId, scheduledFor: payload?.scheduledFor)
            let content = UNMutableNotificationContent()
            // When the lock-screen-privacy opt-out is on, the server
            // payload title (the drug name) + body (the dose) are replaced by
            // a generic localized label so the snoozed banner doesn't re-leak
            // the medication name. `userInfo` below still carries the
            // medicationId so the 3 intake actions keep working.
            if hideMedicationName {
                content.title = String(localized: "Medication reminder")
                content.body = ""
            } else {
                content.title = payload?.title ?? String(localized: "Medication")
                content.body = payload?.body ?? String(localized: "Reminder")
            }
            content.sound = .default
            content.categoryIdentifier = RelayCategoryIdentity.medication()
            // Snoozed banner must inherit the same time-sensitive priority
            // as the original medication push — otherwise iOS demotes the
            // rescheduled banner to `.active` and the user learns "snoozing
            // = priority lost". Mirrors the rewrite in `HealthLogStandard.
            // notificationContent(for:content:)` for the initial banner.
            content.interruptionLevel = .timeSensitive
            // Preserve the metadata so the snoozed banner's actions still
            // have a medicationId + scheduledFor to act on. Without this
            // the snoozed push would render the 3 buttons but the handler
            // would fall through to the deep-link path.
            var userInfo: [String: Any] = [:]
            if let payload {
                if let id = payload.medicationId { userInfo["medicationId"] = id }
                if let sid = payload.scheduleId { userInfo["scheduleId"] = sid }
                if let date = payload.scheduledFor {
                    userInfo["scheduledFor"] = Self.iso8601String(from: date)
                }
                if let eventType = payload.eventType { userInfo["eventType"] = eventType }
            }
            content.userInfo = userInfo
            NotificationGrouping.apply(to: content)
            // Hide content in notifications: only the neutral text is stored.
            NotificationContentPrivacy.apply(to: content, kind: .reminder)

            let trigger = UNTimeIntervalNotificationTrigger(
                timeInterval: Self.snoozeIntervalSeconds,
                repeats: false
            )
            return UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        }

        /// Helper — emits the ISO-8601 representation the server
        /// originally sent, so the snoozed banner's `userInfo` keeps the
        /// same shape (the action handler re-parses via `APNsPayload`).
        ///
        /// Internal (was `private`) so the local-fallback orchestrator
        /// builds the same userInfo shape without re-implementing
        /// the formatter — single-source guarantee.
        static func iso8601String(from date: Date) -> String {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f.string(from: date)
        }
    }

#endif
