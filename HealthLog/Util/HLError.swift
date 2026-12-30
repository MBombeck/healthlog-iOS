import Foundation

public enum HLError: Error, Sendable, Equatable {
    case network(Underlying)
    case server(status: Int, code: String?, message: String)
    case decoding(String)
    case unauthorized
    case rateLimited(retryAfter: TimeInterval?)
    case offline
    case canceled
    /// The server refused an AI action because its
    /// capability is unavailable: `assistant.disabled.<switch>` (403),
    /// `ai.record.notPermitted` (403), `ai.provider.none` (422, or 503 on
    /// `medications/extract`) or `ai.unavailable` (503), read from
    /// `meta.errorCode` with `meta.capability` / `meta.reason` / `meta.module`.
    /// `APIClient` mirrors it into ``AICapabilityGate`` on the same tick, so the
    /// surface follows until the next `/api/auth/me` load. Replaces the
    /// pre-v1.39 `assistantDisabled(FeatureFlag)`, which read only the
    /// top-level code and only four invented surface names.
    case aiUnavailable(AIRefusal)
    /// #30 / v1.18.0 — server returned `403` with `meta.errorCode ==
    /// "module.disabled"` + `meta.module: "<key>"`. The caller is expected to
    /// treat the associated module as *off* (hide its surface), NOT as a
    /// failure. `APIClient` mirrors the disabled key into ``ModuleGate`` on the
    /// same tick so the surface disappears; the typed error lets a caller that
    /// is mid-flight short-circuit gracefully. The associated value is the
    /// server `meta.module` wire key.
    case moduleDisabled(String)
    /// The optimistic write could **not** be made
    /// durable: the network attempt failed retriably *and* the Outbox enqueue
    /// that should have preserved it for replay ALSO failed (most acutely when
    /// the Outbox has degraded to the in-memory inert floor, where every
    /// `enqueue` throws). Nothing is queued — so the store MUST roll the
    /// optimistic state back and surface an honest "couldn't save" instead of a
    /// false "saved/queued". Deliberately `false` under `shouldPersistToOutbox`
    /// (re-enqueuing the thing that just failed to enqueue is pointless) and
    /// `false` under `isRetriable`. The associated string is a sanitized
    /// description of the enqueue failure for triage, never user-facing.
    case notPersisted(String)
    /// A guarded write (`baseUpdatedAt`) kept losing the race:
    /// the server returned `409` and the bounded conflict-retry loop in
    /// ``withOptimisticConflictRetry(conflictCode:maxAttempts:token:isolation:write:reread:)``
    /// gave up, either because the attempt budget was spent or because the
    /// post-409 re-GET returned the *same* token (the 300 s server-side layout
    /// cache is invalidated only by its own route's writes, so a re-read can
    /// legitimately stay stale and an unbounded loop would never terminate).
    ///
    /// **Nothing was written** — the 409 arm of `guardedUserUpdate` /
    /// `guardedRowUpdate` returns before touching the row. The caller MUST roll
    /// the optimistic UI back and surface an honest "couldn't save". Falling
    /// back to a tokenless write here would silently clobber whatever the other
    /// session wrote, which is the exact hazard the token exists to prevent.
    /// Non-retriable and NOT outbox-persisted (a replay would re-send the same
    /// stale token). The associated value is the route's conflict `errorCode`,
    /// for triage only — never user-facing.
    case writeConflictUnresolved(String)
    /// **The server is still processing an EARLIER request that
    /// carried this exact `Idempotency-Key`.** The wire shape is a `409` with the
    /// response header `X-Idempotent-Replay: false`, prose in `error` and no
    /// `errorCode` (confirmed with the server maintainer: none of the create
    /// routes emits an "already exists" `409`, so this in-flight conflict is the
    /// only `409` the outbox can meet).
    ///
    /// It is explicitly **not a verdict on the write** — it means *retry later*,
    /// and the retry is safe precisely because the key is the same: once the
    /// first request finishes, the replay of the same key answers `2xx` with
    /// `X-Idempotent-Replay: true`, which is the first answer replayed, not a
    /// second write. Retriable and outbox-persisted for exactly that reason;
    /// treating it as permanent (the pre-fix behaviour) DELETED the write.
    case idempotencyReplayInFlight
    /// Es ist **kein Server eingerichtet** (`AppEnvironment.baseURL == nil`).
    ///
    /// Die App bringt keinen eingebauten Server mit; bis der Nutzer im
    /// Onboarding seine eigene Adresse einträgt, gibt es schlicht nichts,
    /// wogegen ein Request laufen könnte. Das ist ein Einrichtungszustand,
    /// kein Transportfehler — deshalb ein eigener Fall statt eines
    /// erfundenen Hosts, der als Netzwerkfehler an ganz anderer Stelle
    /// auftauchen würde. Nicht retriable, nicht outbox-persistiert (ein
    /// Replay hätte dasselbe Problem).
    case serverNotConfigured
    /// v1.35.0 — the server understood the request and **refused it
    /// with a stated reason**: `meta.errorCode` says which rule was missed,
    /// `meta.reason` says which arm of it. A separate case from
    /// `.server(422, …)` for two reasons. The refusal is an explanation the
    /// surface owes the person, not a failure it should apologise for; and the
    /// server's own prose is written for the web client, so the sentence has to
    /// be composed here from the reason rather than echoed from `message`.
    ///
    /// Produced **only** for the codes in ``APIRefusal/reasonedCodes`` — every
    /// other 422 that happens to carry a `meta.reason` (the document-inbox
    /// family) keeps arriving as `.server`, so no existing pattern match
    /// changes shape underneath it. Both values are raw wire strings; the
    /// domain maps the pair (see ``HealthScoreBreadthReason``).
    case refusedWithReason(code: String, reason: String)
    /// KONTO (#151, server 1.46.0) — `403 auth.account.deletion_pending`:
    /// the account was deleted, is locked inside the grace window, and the
    /// purge erases it at `meta.purgeAt` (`nil` when the server did not say,
    /// as on the native SSO redirect). Every sign-in door answers it (password,
    /// passkey, second factor, token exchanges), so it is typed here once and
    /// every sign-in surface shows the same sentence with the date. Not
    /// retriable, not outbox-persisted: nothing acts for the account any more.
    case accountDeletionPending(purgeAt: Date?)
    /// Server 1.50 (Befund 6, BUGHUNT-2-AUTH) — `403
    /// auth.mfa.enrollment_required`: a policy needs this account to have a
    /// second factor and its grace period is over, so every native sign-in
    /// door refuses it (password, second factor, web hand-off and SSO token
    /// exchange). Typed once here, like ``accountDeletionPending(purgeAt:)``,
    /// so every door shows the same catalog sentence instead of the server's
    /// English prose. Not retriable, never a sign-out.
    ///
    /// From 1.50 (HealthLog#1564) an existing session past its grace period
    /// gets the same answer from refresh and from every route except the
    /// account read, sign-out and enrolment. The session is still good, only
    /// held: a write is queued (``shouldPersistToOutbox``) and the replay
    /// keeps it uncounted (``isAuthenticationHold``) until a factor exists.
    case mfaEnrollmentRequired
    case unknown(String)

    public enum Underlying: Sendable, Equatable {
        case timeout
        case connectionLost
        case dnsFailure
        case sslPinning
        /// A write request was cut off on the wire (`URLError.cancelled`)
        /// while the task that sent it was NOT cancelled: an app suspend, the
        /// end of a background window, or a failed certificate pin. Nothing
        /// says the server refused it, so it is queued like any other transport
        /// failure (``HLError/shouldPersistToOutbox``) under the same
        /// idempotency key. Not retried inside the request: a pin failure
        /// repeats at once, and a suspended app has no time for it. Only
        /// `APIClient` produces it, and only for a non-GET, non-auth request.
        case writeCancelled
        case other(String)
    }
}

public extension HLError {
    /// Does this error represent a rejected invite
    /// on the register call? On a closed-registration instance the server returns
    /// a `403` ("Invalid or expired invite" / "Registration is disabled") when
    /// the attached invite token is invalid/expired/exhausted. The onboarding
    /// `RegistrationSheet` maps this to a clear localized inline message instead
    /// of the raw server string. Only meaningful when an invite token WAS sent.
    var isInvalidInviteError: Bool {
        if case let .server(status, _, _) = self { return status == 403 }
        return false
    }

    /// #37/#38 — the server returned `401` with `errorCode: "auth.stepup.required"`,
    /// i.e. a fresh-MFA step-up is required that a native Bearer session structurally
    /// cannot satisfy (the step-up is cookie-only). Surfaced verbatim only for the
    /// paths in `APIClient.preserves401Body` (the account-delete DELETE); the
    /// account-delete flow uses it to route MFA users to the web deletion page
    /// instead of showing a misleading "please re-login".
    var isMfaStepUpRequired: Bool {
        if case .server(401, "auth.stepup.required", _) = self { return true }
        return false
    }

    /// Server v1.40: `503` + `encryption.key_mismatch`.
    /// The server's encryption key does not match its data, so every route but
    /// `/api/health` and `/api/version` refuses. A server configuration problem
    /// for the operator, not an outage: it does not go away on a retry, so it
    /// is not retried in the request, and it never reads as "offline".
    static let encryptionKeyMismatchCode = "encryption.key_mismatch"

    /// Server v1.42: a dose against a medication kept
    /// as a record only (`trackIntake: false`). `422` on the intake routes; the
    /// bulk route reports it per entry as ``medicationIntakeNotTrackedReason``.
    /// Final: resending gives the same answer.
    static let medicationIntakeNotTrackedCode = "medication.intake.notTracked"
    static let medicationIntakeNotTrackedReason = "intake_not_tracked"

    var isMedicationIntakeNotTracked: Bool {
        if case .server(422, Self.medicationIntakeNotTrackedCode, _) = self { return true }
        return false
    }

    /// Server 1.51.0: the key of this write already names a dose of another
    /// medication (`422`; per entry ``intakeKeyReusedReason`` on the bulk
    /// route). Nothing was written, and the same key gets the same answer.
    static let intakeKeyReusedCode = "medications.intake.idempotencyKey.reused"
    static let intakeKeyReusedReason = "idempotency_key_reused"

    /// A reading of the same kind already stands at exactly this time (`409`
    /// on `POST /api/measurements` and on an edit).
    static let measurementTimeTakenCode = "measurement.duplicate_timestamp"

    var isMeasurementTimeTaken: Bool {
        if case .server(409, Self.measurementTimeTakenCode, _) = self { return true }
        return false
    }

    var isServerKeyMismatch: Bool {
        if case .server(503, Self.encryptionKeyMismatchCode, _) = self { return true }
        return false
    }

    var isRetriable: Bool {
        if isServerKeyMismatch { return false }
        return switch self {
        case .network(.writeCancelled):
            false
        case .network, .offline:
            true
        case let .server(status, _, _):
            status >= 500 || status == 408
        case .rateLimited:
            true
        // An in-flight idempotency conflict says "not yet", never
        // "no": the same key must go back on the wire, not into the bin.
        case .idempotencyReplayInFlight:
            true
        default:
            false
        }
    }

    /// Whether a failed optimistic write should be persisted to the Outbox for
    /// later replay, **as distinct from** `isRetriable` (which governs the
    /// in-request retry loop in `APIClient.execute`).
    ///
    /// Returns `true` for everything `isRetriable` covers
    /// (`.network`/`.offline`/`.rateLimited`/5xx/408) **plus `.unauthorized`**.
    ///
    /// **Why `.unauthorized` persists (the WC / D1 fix):** a mid-write token
    /// expiry yields a single-flight refresh; when that refresh fails
    /// *transiently* (`RefreshOutcome.transient`, e.g. the refresh call itself
    /// hit a network hiccup) `APIClient` throws `.unauthorized` **without**
    /// logging the user out. Gating the Outbox enqueue on `isRetriable` then
    /// silently DROPPED the optimistic write (lost measurement / mood /
    /// med-intake) — the exact watch-mood-vanishes bug. Persisting on
    /// `.unauthorized` instead lets the write survive: the replay carries the
    /// same persisted idempotency key, and even on a genuine `.tokenExpired`
    /// logout the row survives (that logout has `clearsOutbox == false`), so it
    /// replays once the SAME user re-authenticates — the row is stamped with
    /// the user who was signed in when the write was made (Build 273 / A2:
    /// `OutboxQueue.ownerProvider` falls back to `KeychainKey.lastSessionUserID`,
    /// because the terminal-401 wipe removes `userID` before this enqueue runs);
    /// under any other account it is retained, never transmitted. The 401 means
    /// the write never reached the server *authenticated*, and the idempotency
    /// key makes a later successful replay safe against double-write.
    ///
    /// **Why NOT `.decoding` / non-401 4xx / `.canceled` / `.aiUnavailable`
    /// / `.unknown`:** these are ambiguous or permanent. A 403/404/409/422 says
    /// the request was *understood and rejected* (forbidden / gone / conflict /
    /// invalid) — replaying it forever, or worse re-writing after the server
    /// already accepted-then-rejected, is strictly worse than surfacing the
    /// error. `.decoding` means we couldn't even read the response, so we don't
    /// know whether the write landed — enqueuing risks an unbounded replay of a
    /// request the server may have already applied. `.canceled` is user/system
    /// intent, not a failure to persist. A write cut off on the wire while
    /// its task was still running arrives as `.network(.writeCancelled)` instead
    /// and IS persisted: nothing cancelled it on purpose.
    /// `true` for a `403 + errorCode: "module.disabled"`.
    ///
    /// Server brief #56 (backend v1.30.19) made three aggregate surfaces honour
    /// the user's module switches. A caller that falls back to a LOCAL emitter on
    /// error must branch on this: a module refusal is a decision to respect, not
    /// a transport failure to route around.
    var isModuleDisabled: Bool {
        if case .moduleDisabled = self { return true }
        return false
    }

    var shouldPersistToOutbox: Bool {
        // A key mismatch is fixed by the operator, not refused for the write:
        // the change is kept and goes out once the server can read its data.
        isRetriable || self == .unauthorized || self == .network(.writeCancelled) || isServerKeyMismatch
            // Server 1.50: the session is held until a second factor exists.
            // The write is kept for then, never dropped.
            || self == .mfaEnrollmentRequired
    }

    /// The detailed sentence for this error. Kept for logs and for the few
    /// surfaces that still show it; a surface should prefer
    /// ``userFacingDescription`` (or ``signInFacingDescription`` on sign-in).
    ///
    /// Localized. These sentences were fixed German, and a dozen screens
    /// (sessions, passkeys, integrations, edit sheets, the Health Score tile)
    /// put them on screen, so the English UI showed "Netzwerk-Fehler: …".
    var localizedDescription: String {
        switch self {
        case let .network(u):
            let detail = "\(u)"
            return String(localized: "error.detail.network \(detail)")
        // Defense in depth: a 5xx carries an internal server
        // message (e.g. a leaked JS "x.map is not a function" TypeError) that
        // must never reach a user-facing surface. Mirror `userFacingDescription`
        // here so any remaining caller of `localizedDescription` for display
        // also gets a generic 5xx string; 4xx envelopes stay verbatim because
        // they carry server-localised, user-safe copy.
        case let .server(status, _, m):
            return (500 ... 599).contains(status) ? userFacingDescription : m
        case let .decoding(s): return String(localized: "error.detail.decoding \(s)")
        case .unauthorized: return String(localized: "error.detail.unauthorized")
        case .rateLimited: return String(localized: "error.detail.rateLimited")
        case .idempotencyReplayInFlight: return String(localized: "error.detail.replayInFlight")
        case .offline: return String(localized: "error.detail.offline")
        case .canceled: return String(localized: "error.detail.canceled")
        case let .aiUnavailable(refusal): return String(localized: "error.detail.aiUnavailable \(refusal.errorCode)")
        case let .moduleDisabled(module): return String(localized: "error.detail.moduleDisabled \(module)")
        case let .notPersisted(s): return String(localized: "error.detail.notPersisted \(s)")
        case let .writeConflictUnresolved(code): return String(localized: "error.detail.writeConflict \(code)")
        case let .refusedWithReason(code, reason): return String(localized: "error.detail.refused \(code) \(reason)")
        case .serverNotConfigured: return String(localized: "error.detail.serverNotConfigured")
        case let .accountDeletionPending(purgeAt): return AccountDeletionCopy.signInRefusal(purgeAt: purgeAt)
        case .mfaEnrollmentRequired: return String(localized: "auth.mfaEnrollmentRequired.signIn")
        case let .unknown(s): return s
        }
    }

    /// User-facing copy. Used by `ErrorBanner` and any UI surface that
    /// presents an error.
    ///
    /// **NEVER** leak raw `DecodingError` text — pre-v0.4.0 this returned
    /// `localizedDescription` which embedded
    /// `String(describing: DecodingError)` for `.decoding`, surfacing
    /// "Type mismatch ...", "Key not found ..." snippets to users
    /// (A4-Audit §7, acute report #5).
    var userFacingDescription: String {
        switch self {
        case .network(.timeout):
            String(localized: "Connection took too long. Please try again.")
        case .network:
            String(localized: "No connection. We'll retry automatically.")
        case .offline:
            String(localized: "Offline — showing cached values.")
        case .unauthorized:
            String(localized: "Sign-in expired. Please sign in again.")
        case .rateLimited:
            String(localized: "Too many requests. Please try again shortly.")
        case .idempotencyReplayInFlight:
            // The write is not lost and not refused; the server is
            // still finishing the first attempt of this very request.
            String(localized: "This is still being processed. We'll retry automatically.")
        case .canceled:
            ""
        case .server where isServerKeyMismatch:
            String(localized: "error.server.keyMismatch")
        case .server where isMedicationIntakeNotTracked:
            String(localized: "med.intake.error.notTracked")
        case .server(422, Self.intakeKeyReusedCode, _):
            String(localized: "med.intake.error.notSaved")
        case .server(422, "medication.sideEffect.noteRequired", _):
            String(localized: "glp1.sideEffect.error.noteRequired")
        // The visit a report or a link was made for is gone.
        case .server(422, "export.encounter.unknown", _), .server(422, "share-link.encounter.unknown", _):
            String(localized: "visits.notFound")
        case .server where isMeasurementTimeTaken:
            String(localized: "measure.error.timeTaken")
        case let .server(status, _, message) where (400 ... 499).contains(status):
            // 4xx envelopes carry a user-friendly message string from the server
            // (`apiError` already localises). Surface it verbatim.
            message
        case .server:
            String(localized: "Server error. We're looking into it.")
        case .decoding:
            // CRITICAL: never expose raw DecodingError text. The full text is
            // still logged via HLLog.api elsewhere with `LogSanitizer.redact`.
            String(localized: "Couldn't read the data. Please try again.")
        case .aiUnavailable:
            // Surface placeholder owns the user-facing copy
            // (`feature_disabled.title`, plus the server reason when sent).
            // Banner copy stays neutral so it can't render twice if a
            // caller both throws into the banner AND mounts the
            // placeholder card.
            String(localized: "feature_disabled.title")
        case .moduleDisabled:
            // The surface is hidden structurally once ModuleGate
            // mirrors the disabled key; the banner copy stays neutral so a
            // mid-flight caller doesn't surface a scary error for what is
            // simply a switched-off module.
            String(localized: "feature_disabled.title")
        case .notPersisted:
            // The write reached neither the server nor the durable outbox. Be
            // honest: the user's change was NOT saved and they should retry.
            String(localized: "Couldn't save your change. Please try again.")
        case .writeConflictUnresolved:
            // Nothing was written because the surface changed elsewhere
            // (another device / the web session) while the edit was open. Be
            // honest and specific: a plain "try again" would read as a network
            // blip, when the actual instruction is "reopen, the data moved".
            String(localized: "This was changed somewhere else while you were editing. Reopen the screen and make your change again.")
        case .refusedWithReason:
            // The refusal is specific, and the surface that made the request
            // owns the sentence that explains it (it knows the domain, this
            // enum does not). This banner copy is the honest floor for a caller
            // that did NOT handle its own refusal: it says the entry was
            // refused, and never invents a reason.
            String(localized: "The server didn't accept this. Please check your entry and try again.")
        case .serverNotConfigured:
            // Kein Transportfehler, sondern ein Einrichtungszustand: die App
            // kennt noch keine Serveradresse. Die Kopie sagt genau das und
            // nennt den Weg dorthin, statt einen Verbindungsfehler zu
            // behaupten, den es nicht gibt.
            String(localized: "error.serverNotConfigured")
        case let .accountDeletionPending(purgeAt):
            AccountDeletionCopy.signInRefusal(purgeAt: purgeAt)
        case .mfaEnrollmentRequired:
            String(localized: "auth.mfaEnrollmentRequired.signIn")
        case .unknown:
            String(localized: "Something went wrong. Please try again.")
        }
    }

    /// The banner's sentence when the banner carries its own retry button:
    /// the same copy without the closing "try again", which the button says.
    var retryBannerDescription: String {
        switch self {
        case .network(.timeout): String(localized: "error.banner.timeout")
        case .decoding: String(localized: "error.banner.decoding")
        case .unknown: String(localized: "error.banner.unknown")
        default: userFacingDescription
        }
    }

    /// The user-facing sentence for ANY thrown error, including one
    /// that is not an ``HLError``.
    ///
    /// Stores that catch untyped `Error` used to build their visible string from
    /// `LogSanitizer.redact(String(describing:))` or from `localizedDescription`.
    /// Both are wrong on a user-facing surface: the first prints the Swift case
    /// (`notPersisted("…")`), the second resolves — on an untyped `Error` — to
    /// Foundation's "The operation couldn't be completed. (HealthLog.HLError
    /// error 6.)", because ``HLError`` shadows `localizedDescription` rather than
    /// conforming to `LocalizedError`. Neither is localized copy.
    ///
    /// A non-`HLError` gets the same neutral fallback ``unknown`` has: an
    /// unrecognised error type carries no sentence we may show, and its
    /// description may carry PHI. The full text still reaches triage through the
    /// sanitized log line the caller writes — never through this string.
    static func userFacingText(for error: Error) -> String {
        (error as? HLError)?.userFacingDescription
            ?? String(localized: "Something went wrong. Please try again.")
    }
}

public extension HLError {
    /// The session a write belongs to is no longer the signed-in one (a
    /// sign-out, an account switch, a bearer that rotated under a pinned
    /// lease). Retryable protocol uncertainty, never a verdict on the write.
    /// The message names neither owner nor token.
    static let authenticatedSessionChanged = HLError.network(.other("authenticated session changed"))

    /// A failure that says nothing about the write, only about the session it
    /// was sent under: the session changed, or the server did not take the
    /// bearer. The replay keeps such a row uncounted (#6).
    var isAuthenticationHold: Bool {
        // Server 1.50: a session held until the account has a second factor.
        self == .unauthorized || self == .authenticatedSessionChanged || self == .mfaEnrollmentRequired
    }
}
