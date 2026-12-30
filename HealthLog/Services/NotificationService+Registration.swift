import CryptoKit
import Foundation
#if canImport(UserNotifications)
    import UserNotifications
#endif
#if canImport(UIKit)
    import UIKit
#endif

#if canImport(UserNotifications) && canImport(UIKit)

    /// APNs registration bridge (`AppDelegateBridge`: didRegister / forceRefresh
    /// / didFail / didReceiveSilentNotification) + local fallback reminder +
    /// `LastRegistrationSnapshot` persistence. Split out of
    /// `NotificationService.swift` (file_length discipline — pure move, no
    /// behaviour change).
    @MainActor
    extension NotificationService {
        // MARK: - AppDelegateBridge

        func didRegister(deviceToken: Data) async {
            let hex = deviceToken.hexEncodedString()
            let env: APNsEnvironment = {
                #if DEBUG
                    return .sandbox
                #else
                    return .production
                #endif
            }()
            await register(tokenHex: hex, env: env, forceFresh: false)
        }

        /// Re-issues `POST /api/devices` with the cached APNs token,
        /// bypassing the `(tokenHex, env)` dedup. Operator-facing debug
        /// affordance exposed in `NotificationDiagnosticsScreen` — surfaces
        /// stale-token failures on demand when a push silently dropped
        /// server-side. Returns `nil` when no token has ever been cached
        /// (the OS never delivered one — the caller should re-trigger the
        /// authorization flow first).
        @discardableResult
        func forceRefreshRegistration() async -> LastRegistrationSnapshot? {
            guard let snapshot = lastRegistrationSnapshot, snapshot.hasToken else {
                HLLog.notifications.warning("Force-fresh registration requested but no cached token.")
                return nil
            }
            guard let tokenHex = snapshot.fullTokenHex,
                  let env = APNsEnvironment(rawValue: snapshot.environment ?? "") else
            {
                HLLog.notifications.warning("Force-fresh registration cache incomplete — bailing.")
                return nil
            }
            await register(tokenHex: tokenHex, env: env, forceFresh: true)
            return lastRegistrationSnapshot
        }

        /// Core registration loop. Captures the result into
        /// `lastRegistrationSnapshot` regardless of outcome so the
        /// diagnostics surface always reflects the most recent attempt.
        /// Internal (not `private`) so the Live-Activity token sink in
        /// `NotificationService+LiveActivity.swift` can re-issue registration on
        /// a token change without re-implementing the dedup loop.
        ///
        /// One post at a time (``RegistrationFlight``): a call made while one
        /// is in flight joins the next attempt, which is built only once the
        /// flight has landed.
        func register(tokenHex: String, env: APNsEnvironment, forceFresh: Bool) async {
            await registrationFlight.submit(
                RegistrationRequest(tokenHex: tokenHex, env: env, forceFresh: forceFresh),
                merge: RegistrationRequest.merge
            ) { [weak self] request in
                await self?.registerNow(tokenHex: request.tokenHex, env: request.env, forceFresh: request.forceFresh)
            }
        }

        /// One attempt: build the body, drop it when the server has it, post it.
        private func registerNow(tokenHex: String, env: APNsEnvironment, forceFresh: Bool) async {
            // Capture the current LA push token into the dedup
            // key so a *new* token re-fires the POST while an unchanged one
            // short-circuits. Read once here so the value POSTed matches the
            // value compared (no TOCTOU between the dedup check and the body).
            let (next, pushFields) = acceptableAttempt(tokenHex: tokenHex, env: env, forceFresh: forceFresh)
            let attemptAt = registrationClock()
            // A Live Activity token goes out once per launch even when
            // nothing changed: the server's row may be a new one (a sign-in
            // again, a takeover) that never heard it, and the day's dedup
            // would keep it from that row until the token changes. With
            // `push.live-activity-token-state` the server says whether it
            // holds it, and only a "no" sends it again.
            let owesLaunchPost = owesLiveActivityPost(next, pushFields: pushFields)
            if !forceFresh, !owesLaunchPost, isAlreadySent(next, now: attemptAt) {
                HLLog.notifications.debug("APNs-Token unverändert — kein POST.")
                // Refresh the attempt timestamp so the operator can see
                // the registration loop ran even when the dedup short-
                // circuited the network call.
                updateSnapshot { snapshot in
                    snapshot.lastRegistrationAttemptAt = attemptAt
                }
                return
            }
            do {
                let (sent, sentFields) = try await postDeviceKeepingRegistration(next, pushFields: pushFields)
                remember(sent, steady: sentFields.afterAcceptance.fingerprint, at: attemptAt)
                HLLog.notifications.info("APNs-Token registriert env=\(env.rawValue) tokenLen=\(tokenHex.count)")
                persistSnapshot(
                    tokenHex: tokenHex,
                    env: env,
                    attemptAt: attemptAt,
                    serverStatus: 200,
                    errorMessage: nil
                )
            } catch let HLError.server(status, code, msg) where status == 409 {
                // Contract 1.3: another account still has a live sign-in on
                // this device. The person is told; the next launch tries again.
                if code == Self.signedInElsewhereCode { await relayRegistrationRejected?(Self.signedInElsewhereCode) }
                relayRegistrationFailed?()
                HLLog.notifications
                    .warning(
                        "APNs-Token 409 — anderem User zugeordnet, recovery via Server-Feedback. msg=\(LogSanitizer.redact(msg), privacy: .public)"
                    )
                // D3 #2: not remembered as sent. This account has no push
                // registration yet, so the next launch or token callback tries
                // again instead of waiting a day.
                persistSnapshot(
                    tokenHex: tokenHex,
                    env: env,
                    attemptAt: attemptAt,
                    serverStatus: 409,
                    errorMessage: LogSanitizer.redact(msg)
                )
            } catch let HLError.server(status, code, msg) {
                if status == 422, let code, code.hasPrefix("devices.push.") { await relayRegistrationRejected?(code) }
                relayRegistrationFailed?()
                HLLog.notifications
                    .error("APNs-Registrierung server-error status=\(status) msg=\(LogSanitizer.redact(msg), privacy: .public)")
                persistSnapshot(
                    tokenHex: tokenHex,
                    env: env,
                    attemptAt: attemptAt,
                    serverStatus: status,
                    errorMessage: LogSanitizer.redact(msg)
                )
            } catch {
                await noteDailyBindingLimit(error, fields: pushFields)
                relayRegistrationFailed?()
                HLLog.notifications.error("APNs-Registrierung fehlgeschlagen: \(error.localizedDescription)")
                persistSnapshot(
                    tokenHex: tokenHex,
                    env: env,
                    attemptAt: attemptAt,
                    serverStatus: nil,
                    errorMessage: LogSanitizer.redact(String(describing: error))
                )
            }
        }

        /// Posts the attempt. A `422` on a body with a Live Activity token goes
        /// once more without any (beta 328): the registration of push and
        /// relay never falls over a token. Returns what the server took.
        ///
        /// The refused set of tokens is remembered
        /// (``refusedLiveActivityTokensDefaultsKey``). Without that the next
        /// attempt built the full body again, which matched nothing that was
        /// sent, was posted, refused and retried: two posts on every
        /// foreground against a server up to 1.49.0, for good.
        private func postDeviceKeepingRegistration(
            _ state: RegistrationState,
            pushFields: DeviceRegistrationPushFields
        ) async throws -> (RegistrationState, DeviceRegistrationPushFields) {
            let tokens = Self.liveActivityTokenFingerprint(state, pushFields: pushFields, owner: registrationOwner)
            do {
                try await postDevice(state, pushFields: pushFields)
                // The server took a body with tokens: nothing is refused.
                if tokens != nil { defaults.removeObject(forKey: Self.refusedLiveActivityTokensDefaultsKey) }
                return (state, pushFields)
            } catch let error where Self.mayBeLiveActivityRefusal(error) {
                guard let (retry, retryFields) = Self.withoutLiveActivityTokens(state, pushFields: pushFields) else { throw error }
                HLLog.notifications.notice("device-registration 422 with a Live Activity token: sent once more without it")
                try await postDevice(retry, pushFields: retryFields)
                defaults.set(tokens, forKey: Self.refusedLiveActivityTokensDefaultsKey)
                return (retry, retryFields)
            }
        }

        /// A hash of the Live Activity tokens the server refused and this
        /// account, never a token. Cleared when a body with tokens is taken.
        static let refusedLiveActivityTokensDefaultsKey = "dev.healthlog.app.notif.refusedLiveActivityTokens.v1"

        /// Every Live Activity token of a body as one value, `nil` when it
        /// carries none: what "until a token changes" compares. Exactly the
        /// parts ``withoutLiveActivityTokens(_:pushFields:)`` leaves out.
        static func liveActivityTokenFingerprint(
            _ state: RegistrationState,
            pushFields: DeviceRegistrationPushFields,
            owner: String
        ) -> String? {
            var tokens: [String] = []
            if let direct = state.liveActivityPushToken { tokens.append("p:" + direct) }
            tokens += (state.liveActivityTokens ?? []).map { "u:" + $0.token }
            if case let .some(.some(start)) = pushFields.liveActivityStart { tokens.append("s:" + start.token) }
            tokens += pushFields.relayStartedActivities.map { "r:" + $0.token }
            guard !tokens.isEmpty else { return nil }
            let digest = SHA256.hash(data: Data(([owner] + tokens.sorted()).joined(separator: "|").utf8))
            return digest.map { String(format: "%02x", $0) }.joined()
        }

        /// ``registrationAttempt(tokenHex:env:)``, without its Live Activity
        /// tokens when a server up to 1.49.0 refused exactly this set before:
        /// it goes without them until one of them changes. A forced
        /// registration always offers the full body.
        private func acceptableAttempt(
            tokenHex: String,
            env: APNsEnvironment,
            forceFresh: Bool
        ) -> (RegistrationState, DeviceRegistrationPushFields) {
            let (state, pushFields) = registrationAttempt(tokenHex: tokenHex, env: env)
            guard !forceFresh, let refused = defaults.string(forKey: Self.refusedLiveActivityTokensDefaultsKey),
                  refused == Self.liveActivityTokenFingerprint(state, pushFields: pushFields, owner: registrationOwner),
                  let stripped = Self.withoutLiveActivityTokens(state, pushFields: pushFields) else { return (state, pushFields) }
            return stripped
        }

        /// Whether an unchanged registration still goes because of its Live
        /// Activity tokens. The relay's start statement is in the body only
        /// when the store found it due (it reads the server's word itself),
        /// so it goes with the launch's first registration as before. The
        /// direct token goes with the first one unless the server said it
        /// holds it, and whenever a `/me` reading said it does not.
        static func owesLiveActivityPost(
            _ state: RegistrationState,
            pushFields: DeviceRegistrationPushFields,
            firstThisLaunch: Bool,
            serverHoldsPushToken: Bool?,
            owed: Bool
        ) -> Bool {
            if case .some(.some) = pushFields.liveActivityStart, firstThisLaunch { return true }
            guard state.liveActivityPushToken != nil else { return false }
            if owed { return true }
            return firstThisLaunch && serverHoldsPushToken != true
        }

        /// ``owesLiveActivityPost(_:pushFields:firstThisLaunch:serverHoldsPushToken:owed:)``
        /// for this launch and the server's last word.
        private func owesLiveActivityPost(_ state: RegistrationState, pushFields: DeviceRegistrationPushFields) -> Bool {
            Self.owesLiveActivityPost(
                state,
                pushFields: pushFields,
                firstThisLaunch: lastRegistration == nil,
                serverHoldsPushToken: relayLiveActivityPushTokenHeld?(),
                owed: liveActivityPushTokenOwed
            )
        }

        /// A `/me` reading said the server lacks the direct path's Live
        /// Activity token: it goes again now, when there is one.
        ///
        /// At most once per token and day (``LiveActivityResendBrake``): a
        /// server that says "no" on every reading posted the registration on
        /// every foreground.
        func resendLiveActivityPushToken() async {
            guard let token = currentLiveActivityPushToken else { return }
            let brake = LiveActivityResendBrake(defaults: defaults, key: Self.liveActivityPushResendDefaultsKey)
            guard brake.take(token: token, now: registrationClock()) else { return }
            liveActivityPushTokenOwed = true
            await reRegisterWithCachedToken()
        }

        static let liveActivityPushResendDefaultsKey = "dev.healthlog.app.notif.laPushResend.v1"

        static let signedInElsewhereCode = "devices.register.signed_in_elsewhere"
        static let relayDailyLimitCode = "devices.push.relay_daily_limit"

        /// A 429 on a body with a `relayBinding` that names no wait, or one
        /// of an hour and more, is the daily limit of new bindings.
        static func isRelayDailyLimit(retryAfter: TimeInterval?) -> Bool {
            (retryAfter ?? .infinity) >= 60 * 60
        }

        /// Contract 1.3: 429 `devices.push.relay_daily_limit`. The client maps
        /// every 429 to `rateLimited` without its code; the route's ordinary
        /// limiter always names a short wait, so the daily limit of new
        /// bindings is the 429 on a body that carried one and names none, or
        /// a long one.
        private func noteDailyBindingLimit(_ error: any Error, fields: DeviceRegistrationPushFields) async {
            guard case let HLError.rateLimited(retryAfter) = error, fields.relayBinding != nil,
                  Self.isRelayDailyLimit(retryAfter: retryAfter) else { return }
            await relayRegistrationRejected?(Self.relayDailyLimitCode)
        }

        /// Whether this account's registration reached the server within the day.
        private func isAlreadySent(_ state: RegistrationState, now: Date) -> Bool {
            Self.registrationIsCurrent(state, owner: registrationOwner, sent: Self.loadSentRegistration(from: defaults), now: now)
        }

        /// The registration the server now has, and when it got it. Kept on
        /// disk, so a relaunch within the day does not post it again.
        /// `steady` is the push fingerprint of the same body without its
        /// one-time parts, the body the next attempt builds once the server
        /// took them.
        private func remember(_ state: RegistrationState, steady: String, at sentAt: Date) {
            lastRegistration = state
            if state.liveActivityPushToken != nil { liveActivityPushTokenOwed = false }
            var steadyState = state
            steadyState.pushFingerprint = steady
            let sent = SentRegistration(
                fingerprint: Self.fingerprint(state, owner: registrationOwner),
                sentAt: sentAt,
                steadyFingerprint: steady == state.pushFingerprint ? nil : Self.fingerprint(steadyState, owner: registrationOwner)
            )
            if let data = try? JSONEncoder().encode(sent) {
                defaults.set(data, forKey: Self.sentRegistrationDefaultsKey)
            }
        }

        /// How long an unchanged registration counts as sent. A foreground
        /// after that re-posts it once, which keeps `Device.lastSeen` fresh.
        static let registrationRefreshInterval: TimeInterval = 24 * 60 * 60

        /// What last reached the server: a fingerprint of account and
        /// registration (never the token itself) and when it was sent.
        struct SentRegistration: Codable, Equatable {
            let fingerprint: String
            let sentAt: Date
            /// The same registration once its one-time parts (a binding, a
            /// consent or its withdrawal, a Live Activity statement) were
            /// taken: the body that follows such a post carries nothing new.
            /// `nil` when there were none, and in what 1.7.0 (323) and
            /// earlier kept.
            var steadyFingerprint: String?

            init(fingerprint: String, sentAt: Date, steadyFingerprint: String? = nil) {
                self.fingerprint = fingerprint
                self.sentAt = sentAt
                self.steadyFingerprint = steadyFingerprint
            }
        }

        /// Its own key, apart from the diagnostics snapshot, which also
        /// records failed attempts.
        static let sentRegistrationDefaultsKey = "dev.healthlog.app.notif.sentRegistration.v1"

        static func loadSentRegistration(from defaults: UserDefaults) -> SentRegistration? {
            guard let data = defaults.data(forKey: sentRegistrationDefaultsKey) else { return nil }
            return try? JSONDecoder().decode(SentRegistration.self, from: data)
        }

        /// SHA-256 over account, token, environment and Live-Activity token.
        static func fingerprint(_ state: RegistrationState, owner: String) -> String {
            // The per-Activity list only when sent (an empty list too, which
            // clears the server's): without it a registration keeps the
            // fingerprint it had before 1.7, so an update does not re-post.
            var parts = [owner, state.tokenHex, state.env.rawValue, state.liveActivityPushToken ?? ""]
            if let list = state.liveActivityTokens {
                parts.append("la:" + list.map { "\($0.medicationId)@\(Int($0.slotInstant.timeIntervalSince1970))=\($0.token)" }
                    .joined(separator: ","))
            }
            // The device's own fields (#179, #190) likewise only when there
            // are any.
            if !state.pushFingerprint.isEmpty { parts.append(state.pushFingerprint) }
            let digest = SHA256.hash(data: Data(parts.joined(separator: "|").utf8))
            return digest.map { String(format: "%02x", $0) }.joined()
        }

        /// Whether `next` for `owner` was already sent and is younger than a day.
        static func registrationIsCurrent(
            _ next: RegistrationState,
            owner: String,
            sent: SentRegistration?,
            now: Date
        ) -> Bool {
            let key = fingerprint(next, owner: owner)
            guard let sent, sent.fingerprint == key || sent.steadyFingerprint == key else { return false }
            let age = now.timeIntervalSince(sent.sentAt)
            return age >= 0 && age < registrationRefreshInterval
        }

        /// The dedup key and the body additions of one attempt. The Live
        /// Activity token is read once, so the value posted matches the value
        /// compared; the relay provider is asked once, so a binding counter
        /// moves once per attempt.
        func registrationAttempt(tokenHex: String, env: APNsEnvironment) -> (RegistrationState, DeviceRegistrationPushFields) {
            // Beta 328: a token outside the server's range refused the whole
            // body (422), and push, relay and Live Activity with it. Such a
            // token is left out here and the rest goes (``DeviceTokenBounds``).
            var dropped: [DeviceTokenBounds.Dropped] = []
            let liveActivityPushToken = DeviceTokenBounds.bounded(
                liveActivityPushToken: currentLiveActivityPushToken, dropped: &dropped
            )
            // #190 5.4: with the relay on, each entry carries its signed
            // activity statement; the relay sees it only inside the `end`.
            let liveActivityTokens = DeviceTokenBounds.bounded(
                liveActivityTokens: currentLiveActivityTokens, dropped: &dropped
            )?.map { entry in
                var signed = entry
                signed.relayProof = relayActivityProof?(entry.token)
                return signed
            }
            let pushFields = DeviceTokenBounds.bounded(currentPushFields(tokenHex: tokenHex), dropped: &dropped)
            Self.logDroppedTokens(dropped)
            let state = RegistrationState(
                tokenHex: tokenHex,
                env: env,
                liveActivityPushToken: liveActivityPushToken,
                liveActivityTokens: liveActivityTokens,
                pushFingerprint: pushFields.fingerprint
            )
            return (state, pushFields)
        }

        /// What the body left out, by field and length; never a token value.
        static func logDroppedTokens(_ dropped: [DeviceTokenBounds.Dropped]) {
            for entry in dropped {
                // Field name and lengths only, no token: safe as `.public`.
                let range = "\(entry.allowed.lowerBound)...\(entry.allowed.upperBound)"
                // swiftlint:disable:next hllog_public_privacy_interpolation
                HLLog.notifications
                    .notice(
                        "device-registration left out field=\(entry.field, privacy: .public) len=\(entry.length, privacy: .public) allowed=\(range, privacy: .public)"
                    )
            }
        }

        /// The attempt once more without any Live Activity token: the one
        /// retry after a `422` that is not a push-field refusal, on a body that
        /// carried such a token. `nil` when there is nothing to leave out, so
        /// the error stands.
        static func withoutLiveActivityTokens(
            _ state: RegistrationState,
            pushFields: DeviceRegistrationPushFields
        ) -> (RegistrationState, DeviceRegistrationPushFields)? {
            let stripped = DeviceTokenBounds.withoutLiveActivityTokens(pushFields)
            let carried = state.liveActivityPushToken != nil || !(state.liveActivityTokens ?? []).isEmpty
                || stripped != pushFields
            guard carried else { return nil }
            let next = RegistrationState(
                tokenHex: state.tokenHex,
                env: state.env,
                liveActivityPushToken: nil,
                // Omitted, not `[]`: the server keeps the list it has.
                liveActivityTokens: nil,
                pushFingerprint: stripped.fingerprint
            )
            return (next, stripped)
        }

        /// A `422` the body's Live Activity part may have caused: not one of
        /// the push-field refusals (`devices.push.*`), which name their field.
        static func mayBeLiveActivityRefusal(_ error: any Error) -> Bool {
            guard case let HLError.server(status, code, _) = error, status == 422 else { return false }
            return !(code?.hasPrefix("devices.push.") ?? false)
        }

        func postDevice(_ state: RegistrationState, pushFields: DeviceRegistrationPushFields) async throws {
            try await postDevice(
                tokenHex: state.tokenHex,
                env: state.env,
                liveActivityPushToken: state.liveActivityPushToken,
                liveActivityTokens: state.liveActivityTokens,
                pushFields: pushFields
            )
        }

        /// The fields this device adds on its own behalf (#179, #190).
        func currentPushFields(tokenHex: String) -> DeviceRegistrationPushFields {
            var fields = relayRegistrationProvider?(tokenHex) ?? DeviceRegistrationPushFields()
            fields.medicationDelivery = medicationDeliveryReport
            let now = registrationClock()
            fields.localRunwayUntil = DeviceLocalRunway.value(
                report: medicationDeliveryReport,
                coverageEnd: medicationDeliveryReport == .delivery(.client) ? localRunwayCoverageEnd?(now) : nil,
                now: now
            )
            return fields
        }

        /// #179 — the device's delivery changed: post it once with the cached
        /// token (the dedup drops an unchanged value).
        func noteMedicationDelivery(_ report: DeviceMedicationDeliveryReport) async {
            guard medicationDeliveryReport != report else { return }
            medicationDeliveryReport = report
            await reRegisterWithCachedToken()
        }

        /// Re-posts with the token the OS delivered this launch; a no-op
        /// before it did.
        func reRegisterWithCachedToken() async {
            guard let snapshot = lastRegistrationSnapshot,
                  let tokenHex = snapshot.fullTokenHex,
                  let env = APNsEnvironment(rawValue: snapshot.environment ?? "") else { return }
            await register(tokenHex: tokenHex, env: env, forceFresh: false)
        }

        func didFailToRegister(error: any Error) async {
            HLLog.notifications.error("registerForRemoteNotifications failed: \(error.localizedDescription)")
            // Capture the OS-side failure too so the operator can see
            // "Apple never delivered a token" in the diagnostics surface.
            let attemptAt = Date.now
            let sanitized = LogSanitizer.redact(String(describing: error))
            updateSnapshot { snapshot in
                snapshot.lastRegistrationAttemptAt = attemptAt
                snapshot.lastRegistrationServerStatus = nil
                snapshot.lastRegistrationError = sanitized
            }
        }

        func didReceiveSilentNotification(userInfo: RemoteNotificationUserInfo) async -> UIBackgroundFetchResult {
            let payload = APNsPayload.parse(userInfo: userInfo.raw)
            var eventType = payload?.eventType
            // #190 5.3: with the relay on, only an opened envelope counts; its
            // template replaces anything the plaintext payload claims.
            switch await relaySilentGate?(userInfo.raw) ?? .notInEnvelopeMode {
            case .notInEnvelopeMode:
                break
            case .handled:
                return .noData
            case .refused:
                HLLog.notifications.notice("Silent push without a valid envelope: no sync")
                return .noData
            case let .opened(template):
                eventType = template
            }
            // 1.7: a plaintext confirmation delivered silently resolves its
            // dose in the ledger the widget and the next start read (the relay
            // records its opened envelope itself).
            if MedicationIntakeRecordedGate.isOpen(), let dose = MedicationIntakeRecordedPush.parse(userInfo: userInfo.raw) {
                ResolvedDoseLedger().record(dose)
            }
            HLLog.notifications.info("Silent push empfangen — eventType=\(eventType ?? "nil")")
            // Device test 27.11.: beside the wake's own work, so the report
            // of a relay Activity never waits for a foreground.
            Task { [weak self] in await self?.relayActivityPass?() }
            // #66 P0.1 (Baustein 4) — honest evidence: a silent-push wake fired.
            HKSyncDiagnostics.shared.recordWake(.push)
            // iOS ends the wake after about 30 s; answering late costs future
            // pushes. The pass learns when its time is up and holds its cursors.
            let resolvedEventType = eventType
            return await SilentPushWakeBudget.run(limit: silentPushBudget, fallback: .failed) { [self] isExpired in
                await runSilentPushWork(eventType: resolvedEventType, isExpired: isExpired)
            }
        }

        private func runSilentPushWork(
            eventType: String?,
            isExpired: @escaping @Sendable () -> Bool
        ) async -> UIBackgroundFetchResult {
            // #66 P0.1 (Baustein 3) — the silent push is a THIRD HK wake channel
            // (alongside BGProcessing + BGAppRefresh). Every server wake runs one
            // incremental pass, so HK data + queued user writes reach the server
            // without waiting for a foreground.
            //
            // One named trigger, one pass. This used
            // to be three calls: a `.push` collection trigger (which already ran
            // the orchestrated `silentPush` pass), then the workout pass, then
            // the outbox drain — the last two of which that pass also contains.
            // `HealthSyncTrigger.silentPush` plans the incremental set under the
            // short-wake budget (one page per type, incremental only, no first
            // history walk), and the capabilities outside it come back `deferred`
            // rather than silently missing.
            //
            // CU-21 (1) — alles, was dieser Push anstößt, trägt auf dem Draht
            // `syncTrigger: "push"`. Das ist der dritte Auslöser, mit dem der
            // Server „liefert selbstständig" belegen kann. Explizites
            // `begin`/`defer end` statt ``SyncTriggerContext/withTrigger(_:_:)``,
            // weil dieser Pfad `@MainActor`-isoliert ist und die Closure sonst
            // über die Isolationsgrenze gereicht werden müsste.
            SyncTriggerContext.shared.begin(.push)
            defer { SyncTriggerContext.shared.end(.push) }
            // R5 — every silent push extends the local medication reminders
            // from the cached list (no request), not only the intake-sync push
            // below. A push is a wake the app gets without being opened.
            //
            // #188 (3): a server intake push (eventType MEDICATION_INTAKE_SYNC,
            // sent to the user's other devices when a dose is marked taken on
            // the web/another device) reconciles the medications store FIRST and
            // awaits the Live Activity end and the reminder completion it
            // drives. It used to run after the reminder top-up and the whole
            // HealthKit pass, inside the same ~30 s wake, and its Live Activity
            // end was a task nobody awaited. HealthKit follows only while the
            // wake has time left. The push is a shortcut; the foreground reload
            // stays the path that does not depend on it.
            // #191: new readings on the server. The stores, widgets and the
            // Watch reload (coalesced); no HealthKit pass, nothing went up.
            if eventType == RelayDataChange.template || eventType == RelayDataChange.doseTemplate {
                // 1.7: a change that names doses reconciles the medications and
                // the Live Activity first, outside the reload's two-minute gate.
                let didReconcile = eventType == RelayDataChange.doseTemplate
                    ? await backgroundSync?.runMedicationIntakeSync() ?? false
                    : false
                let reloaded = await relayDataChanged?() ?? false
                // R1 (11): like every other silent push, this wake extends
                // the local medication reminders (cached list, no request).
                await backgroundSync?.runReminderTopUp()
                return (reloaded || didReconcile) ? .newData : .noData
            }
            // 1.7: a confirmation delivered silently reconciles like the
            // intake sync (its dose went to the ledger on receipt).
            let isIntakeSync = eventType == RelayTemplate.intakeSync || eventType == RelayTemplate.intakeRecorded
            var didReconcile = false
            if isIntakeSync {
                didReconcile = await backgroundSync?.runMedicationIntakeSync() ?? false
            }
            await backgroundSync?.runReminderTopUp()
            guard !(isIntakeSync && isExpired()) else {
                return didReconcile ? .newData : .noData
            }
            let answered = await backgroundSync?
                .runHealthSyncPass(HealthSyncTrigger.silentPush, isExpired: isExpired) ?? []
            let didSync = !answered.isEmpty
            return (didReconcile || didSync) ? .newData : .noData
        }

        // MARK: - Local fallback reminder

        /// Schedules a local notification at a wall-clock date.
        ///
        /// **W-MED fix:** previously omitted `category` + `userInfo`
        /// parameters so a medication-reminder banner scheduled via the
        /// smart-reminder wrapper rendered without the 3-button chrome.
        /// Both fields are now first-class with backwards-compatible
        /// defaults; medication callers pass `category:
        /// Self.categoryMedication` + `Self.medicationUserInfo(...)`.
        func scheduleLocalReminder(
            id: String,
            title: String,
            body: String,
            at date: Date,
            category: String? = nil,
            userInfo: [String: Any] = [:]
        ) async throws {
            let req = Self.buildLocalReminderRequest(
                id: id,
                title: title,
                body: body,
                at: date,
                category: category,
                userInfo: userInfo
            )
            // Route through the gate so a HealthLog Focus filter
            // can hold this back when it is a routine reminder. Urgent levels
            // (.timeSensitive/.critical) always pass; the schedule is untouched.
            try await addLocalNotification(req)
        }

        /// Pure request builder for `scheduleLocalReminder`. Exposed at
        /// internal scope so tests can pin the trigger contract without
        /// depending on `UNUserNotificationCenter` authorization — the
        /// `add(...)` call in the test runner silently drops the request
        /// when no permission is granted, which masks the trigger shape.
        ///
        /// Previously this built a
        /// `UNCalendarNotificationTrigger` keyed on minute precision
        /// (`[.year, .month, .day, .hour, .minute]`) with
        /// `repeats: false`. iOS treats such a trigger as "fire at the
        /// FIRST instant the components match" — if the target minute
        /// has already begun (e.g. scheduling at xx:42:30 for xx:42:45)
        /// the trigger never fires for the rest of that minute, and
        /// with `repeats: false` it never fires at all. Symptom:
        /// operator reports "even the local reminders I trigger don't
        /// arrive". The fix: when the target lies within the next
        /// ~5 minutes, use a precise time-interval trigger; otherwise
        /// build the calendar trigger with second-granularity so the
        /// matching window is unambiguous.
        ///
        /// v0.7.1 QoL-3-H-2 (TZ contract): the calendar branch now stamps
        /// an explicit `timeZone` on the matched `DateComponents`. Without
        /// it, `UNCalendarNotificationTrigger` interprets the components in
        /// whatever timezone the device happens to be in *at fire time* —
        /// so a reminder built at 09:00 in Berlin would fire at 09:00 in
        /// New York (= a four-to-nine-hour drift) after the traveller's
        /// device crosses zones. We pin the timezone captured **at
        /// scheduling time** (`calendar.timeZone`, default
        /// `Calendar.current`), which fixes the trigger to the exact
        /// instant the operator intended when they set the schedule — the
        /// wall-clock-in-the-scheduling-zone. This makes the projection
        /// deterministic (no implicit runtime-default dependency) and
        /// unit-testable, and matches the medication-reminder intent: the
        /// dose time the user configured, not a moving wall-clock target.
        static func buildLocalReminderRequest(
            id: String,
            title: String,
            body: String,
            at date: Date,
            category: String? = nil,
            userInfo: [String: Any] = [:],
            now: Date = .now,
            calendar: Calendar = .current
        ) -> UNNotificationRequest {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            if let category {
                content.categoryIdentifier = category
            }
            if !userInfo.isEmpty {
                content.userInfo = userInfo
            }
            NotificationGrouping.apply(to: content)
            // Hide content in notifications: only the neutral text is stored.
            NotificationContentPrivacy.apply(
                to: content,
                kind: NotificationContentPrivacy.kind(category: category, eventType: userInfo["eventType"] as? String)
            )

            let interval = date.timeIntervalSince(now)
            let trigger: UNNotificationTrigger
            if interval > 0, interval <= 300 {
                trigger = UNTimeIntervalNotificationTrigger(
                    timeInterval: max(1, interval),
                    repeats: false
                )
            } else {
                var comps = calendar.dateComponents(
                    [.year, .month, .day, .hour, .minute, .second],
                    from: date
                )
                // Pin the scheduling-time timezone so the fire instant is
                // unambiguous across timezone travel (QoL-3-H-2). Including
                // `.timeZone` in the matched components removes the implicit
                // "current device timezone at fire time" semantics.
                comps.timeZone = calendar.timeZone
                trigger = UNCalendarNotificationTrigger(
                    dateMatching: comps,
                    repeats: false
                )
            }
            return UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        }

        // MARK: - lastRegistrationSnapshot persistence

        /// Updates the in-memory snapshot in place and mirrors the result
        /// to UserDefaults. The mutation closure receives a writable
        /// `LastRegistrationSnapshot` so the caller can edit individual
        /// fields without re-supplying every value.
        private func updateSnapshot(_ mutate: (inout LastRegistrationSnapshot) -> Void) {
            var next = lastRegistrationSnapshot ?? LastRegistrationSnapshot()
            mutate(&next)
            lastRegistrationSnapshot = next
            Self.persist(next, to: defaults)
        }

        private func persistSnapshot(
            tokenHex: String,
            env: APNsEnvironment,
            attemptAt: Date,
            serverStatus: Int?,
            errorMessage: String?
        ) {
            updateSnapshot { snapshot in
                snapshot.setToken(hex: tokenHex)
                snapshot.environment = env.rawValue
                snapshot.lastRegistrationAttemptAt = attemptAt
                snapshot.lastRegistrationServerStatus = serverStatus
                snapshot.lastRegistrationError = errorMessage
            }
        }

        static func loadLastRegistration(from defaults: UserDefaults) -> LastRegistrationSnapshot? {
            guard let data = defaults.data(forKey: lastRegistrationDefaultsKey) else { return nil }
            return try? JSONDecoder().decode(LastRegistrationSnapshot.self, from: data)
        }

        static func persist(_ snapshot: LastRegistrationSnapshot, to defaults: UserDefaults) {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            defaults.set(data, forKey: lastRegistrationDefaultsKey)
        }
    }

#endif
