import Foundation

// MARK: - Local logout teardown

/// Reason a logout cascade was kicked off. Lets the shared helper take the
/// extra steps that only apply to certain paths (outbox + GLP-1 wipe on
/// account-deletion) without forking three near-identical closures.
///
/// Added in v0.7.0 W-LOGOUT (security finding NEW-H-1): the previous shape
/// had `handleLocalLogout()` as the canonical helper used only by the
/// "switch server" path, while `AuthStore.logout()`, the APIClient 401
/// bridge, and the account-deletion hook each ran their own slightly
/// different inline cleanup. The drift meant a normal sign-out → sign-in
/// on the same device leaked previous-user data through the on-device AI
/// caches (briefing + trend), avatar PNG, Coach SwiftData transcript,
/// HK diagnostics counters, and the outbox AES-GCM key.
public enum LogoutReason: Sendable, Equatable {
    /// User tapped "Abmelden" in Profile / Einstellungen. Server-side
    /// `/api/auth/logout` already ran; the local cascade is purely device
    /// hygiene before the phase flips to `.unauthenticated`.
    case userInitiated
    /// APIClient observed a terminal 401 (post single-flight refresh).
    /// Phase transition is driven by `AuthStore.handleUnauthorized()`; the
    /// cascade fires alongside it.
    case tokenExpired
    /// User confirmed "Konto löschen". Server-side DELETE already ran;
    /// adds outbox + GLP-1 local-only repo wipe on top of the standard
    /// cleanup because those rows are about to become unreachable garbage
    /// against a deleted account.
    case accountDeleted
    /// User changed the server URL from Settings → Server. Runs the full
    /// device-hygiene cascade like `.userInitiated`, but ALSO clears the
    /// outbox queue + cipher key (`clearsOutbox`): the queued writes were
    /// minted against the previous server's IDs and must not replay
    /// against the new host. The local-only GLP-1 store is server-agnostic
    /// and survives the switch.
    case switchServer

    /// Whether the cascade ends with the one local notice that the session
    /// ended (Befund 7). Only a session the server ended unasked.
    var announcesSessionEnd: Bool {
        self == .tokenExpired
    }

    /// Whether the cascade should clear the encrypted outbox queue **and**
    /// the outbox AES-GCM cipher key. The two are bound together (v0.7.1
    /// C-1 invariant): clearing the rows without wiping the key would leak
    /// the key into the next session, and wiping the key without clearing
    /// the rows would strand them mathematically undecryptable so
    /// `OutboxStore.snapshot()` drops them — silently destroying queued
    /// writes. So both move as one.
    ///
    /// Two paths clear the outbox, for different reasons:
    ///
    /// - `.accountDeleted` — the rows are about to point at a deleted
    ///   account; keeping them would replay garbage and leak the
    ///   predecessor's payload to the next user on the device.
    /// - `.switchServer` — the queued optimistic writes were minted
    ///   against the **previous** server's IDs + idempotency keys. After
    ///   re-pointing the app at a *different* host, replaying them would
    ///   POST the old account's data into the new server (wrong account,
    ///   wrong context). They must not survive the switch. (v0.7.1 C-1
    ///   reconcile-followup: the C-1 fix initially grouped `.switchServer`
    ///   with the benign same-account paths, but switch-server re-targets
    ///   a genuinely different server — see `SettingsServerScreen.commit()`
    ///   "outbox + caches were populated against the previous server's
    ///   IDs". It belongs with account-deletion for the outbox, not with
    ///   the row-preserving paths.)
    ///
    /// `.userInitiated` / `.tokenExpired` KEEP both — same account, same
    /// server, so a follow-up sign-in replays the pending writes. The key
    /// MUST survive with the rows or they become undecryptable.
    ///
    /// **v0.13 WS correction (do not restore the old claim):** these two
    /// kept-row paths do NOT by themselves prevent cross-user leakage. The
    /// per-install cipher key survives the logout, so a *different* user
    /// signing in on the same device reuses the same key and CAN decrypt the
    /// predecessor's leftover ciphertext rows — and since WC widened the kept
    /// set so token-expiry creates now persist, those rows could replay under
    /// the new user's bearer token (User A's data POSTed into User B's
    /// account). Cross-user safety is now enforced one layer up, in
    /// `OutboxReplayService.runOnce`: every row is stamped with its owning
    /// `KeychainKey.userID` at enqueue and a row whose owner ≠ the current
    /// signed-in user is dead-lettered, never replayed. The earlier
    /// "a different user is a fresh login that mints its own key … no leftover
    /// rows under the old key" reasoning was wrong (the key is per-install,
    /// not per-user) and has been removed.
    ///
    /// `internal` (not `fileprivate`) so the C-1 regression suite can pin
    /// the gate value via `@testable import` — a flip would silently
    /// re-orphan kept rows.
    var clearsOutbox: Bool {
        self == .accountDeleted || self == .switchServer
    }

    /// Whether the cascade should additionally wipe the local-only GLP-1
    /// repository (titration ladder, side-effects logbook, pen inventory).
    /// Account-deletion only: that data is local-only and not tied to any
    /// server, so it should survive a server switch (the same user simply
    /// re-points the app) but must be erased when the account itself is
    /// deleted.
    var clearsLocalRepos: Bool {
        self == .accountDeleted
    }

    /// Whether the cascade removes the records an offline-mode build may have
    /// left on disk (`StandaloneRetirement.removeLocalStore`). They die with
    /// the server context: on `.accountDeleted` and `.switchServer`, never on
    /// the row-preserving same-account paths.
    var clearsLegacyStandaloneStore: Bool {
        self == .accountDeleted || self == .switchServer
    }
}

public extension AppContainer {
    /// **The EXPLICIT logout-clearing registry.**
    ///
    /// Every stored `AppContainer` property that conforms to `LogoutClearable`,
    /// listed LITERALLY in stored-property declaration order. Plan 06-05
    /// removed the former runtime-reflection (`Mirror`) discovery: production
    /// PHI-wipe membership must be compiler-reviewable, never inferred at
    /// runtime. `LogoutCompletenessTests` keeps a TEST-side reflection canary
    /// (`productionRegistryIsExplicitAndExactlyComplete`) that fails with the
    /// missing/duplicate/unknown property label when this list drifts from the
    /// conforming stored-property set — so a new `LogoutClearable` store must
    /// be appended here (and classified in the test registry) before it ships.
    ///
    /// Built fresh on each call (logout is rare) to avoid `init`-ordering
    /// hazards; iteration order matches declaration order, preserving the
    /// pre-06-05 clear order of the reflection sweep.
    var logoutClearables: [any LogoutClearable] {
        [
            dashboardStore,
            dashboardLayoutStore,
            insightsLayoutStore,
            measurementsStore,
            medicationsStore,
            deliveryPreferencesStore,
            moodStore,
            cycleStore,
            moodTagCatalogStore,
            moodTagManagementStore,
            insightsStore,
            dailyBriefingStore,
            healthScoreStore,
            achievementsStore,
            settingsStore,
            labsStore,
            customMetricsStore,
            nutrientStore,
            environmentStore,
            illnessStore,
            seizuresStore,
            imagingStore,
            visitsStore,
            recordSearchStore,
            practitionersStore,
            vaccinationsStore,
            documentsStore,
            allergiesStore,
            familyHistoryStore,
            mentalHealthStore,
            aiProviderStore,
            chartsStore,
            doctorReportStore,
            localDoctorReportStore,
            disclaimerAckStore,
            onboardingTourStore,
            diabetesStore,
            injectionSitePrefsStore,
            coachNudgeStore,
            coachCadenceSuggestionsStore,
            passkeyManagementStore,
            accountSecurityStore,
            sessionsStore,
            mfaEnrollmentGateStore,
            connectionStores,
            whoopIntegrationStore,
            avatarStore,
            hkReadinessStore,
            wellnessCardVisibilityStore,
            medicationVisibilityStore,
            liveHealthKitTodayStore,
            retiredCuffQuestionStore
        ]
    }

    /// Single source of truth for every "user is no longer signed in to
    /// this device" cascade. Invoked by:
    ///
    /// 1. `AuthStore.onPostLogoutHook` after `AuthService.logout()` returns
    ///    (`.userInitiated`).
    /// 2. The APIClient 401 bridge after `AuthStore.handleUnauthorized()`
    ///    fires (`.tokenExpired`).
    /// 3. The account-deletion `localCleanupHook` after the server DELETE
    ///    returns 2xx (`.accountDeleted`).
    /// 4. `SettingsServerScreen.commit()` when the user re-targets the app
    ///    at a different server (`.switchServer`).
    ///
    /// Cascade order (security-sensitive — do NOT reshuffle without
    /// reading `.planning/v070-marathon/v070-A-SEC-3-deep.md`):
    ///
    /// 1. Drop the SWR + server-stats repo caches first so the next
    ///    sign-in's first paint can never surface previous-user payloads
    ///    through a hot launch.
    /// 2. Clear the encrypted outbox queue on account-deletion AND
    ///    switch-server (rows point at a deleted account / the previous
    ///    server); clear the local-only GLP-1 store on account-deletion
    ///    only; remove the legacy offline-mode records on account-deletion
    ///    AND switch-server.
    /// 3. Wipe the outbox AES-GCM key from Keychain in lockstep with the
    ///    row clear above so the next sign-in generates a fresh cipher key
    ///    on first enqueue (v0.6.2.3 F3-SEC; v0.7.1 C-1 invariant).
    /// 4. Reset the in-process @MainActor stores (settings, measurements,
    ///    medications, …) so any retained SwiftUI snapshots paint empty
    ///    before the new session loads.
    /// 5. Drop the on-device AI caches (briefing + trend + HK sync
    ///    diagnostics + avatar PNG cache) — those caches keyed on the
    ///    previous user but were not wired into any other invalidation
    ///    path before v0.7.0.
    /// 6. Wipe the Coach SwiftData transcript (in-memory + persisted) +
    ///    drop the cached conversation store so the next AskCoach open
    ///    re-hydrates against the new partition.
    /// 7. Drain the notifications inbox so APN-delivered messages tied
    ///    to the previous user can never surface.
    ///
    /// Async because the notifications inbox is resolved lazily off the
    /// launch tick (PA5 Bottleneck #1) and the SwiftData open may not
    /// have completed by the time logout fires.
    ///
    /// **Sole awaited terminal teardown orchestrator.** Before any
    /// cache/store clearing this cascade (a) invalidates the shared
    /// authenticated-session lease so no suspended producer can publish into
    /// the closing session, and (b) cancels AND awaits every registered
    /// owned-task drain (measurements hydration / latest-page HealthKit
    /// mirror / historical backfill from 06-03). Both steps are idempotent, so
    /// entry points that already staled the lease at their own commitment
    /// point (401 bridge, native/web deletion) simply re-assert it here.
    func performFullLocalLogout(reason: LogoutReason) async {
        // 0a. Invalidate the shared lease FIRST (06-05 step 1).
        authenticatedSessionRegistry.invalidate()
        // 0b. Cancel and await every owned authenticated task (06-05 step 2)
        // so old-account async work is quiescent before anything is cleared
        // and before any replacement session can be admitted by the caller.
        await drainAuthenticatedSessionWork()

        // 1. Cache invalidation first — the @MainActor store wipes below
        // only clear in-memory snapshots; the SWR coordinator + server-
        // stats repo actors hold their own caches that re-paint stale
        // data on next foreground if we don't drop them here. A2-Audit
        // §9 R8 + V0.5.2 R2 / H1.
        // No load of the leaving account writes into a store cleared below.
        await endReadsAndPurgeCaches()

        // 1b. URLCache PHI residue sweep (Data-Privacy audit H1). The three
        // authenticated `APIClient` sessions run on `URLSessionConfiguration
        // .default`, whose on-disk `URLCache` can retain cacheable GET response
        // bodies (measurements / medications / labs / cycle JSON) in
        // `Library/Caches/<bundle>/Cache.db` — an OS-level surface the
        // registry-driven store sweep below cannot reach, so it otherwise survives
        // logout AND account deletion. Purge it in lockstep with the in-process
        // cache invalidation above so no PHI JSON outlives the signed-in user.
        await api.purgeCachedResponses()
        // 1c. Befund 1 (BUGHUNT-2-AUTH): no cookie of the leaving account may
        // stay in the jar. The client sends none since this fix; an older
        // build's cookie is removed here as well as at launch.
        APIClient.purgeStoredCookies()

        // 2. Outbox + local-repo clear. Two independent gates:
        //  - `clearsOutbox` (account-deletion OR switch-server): the
        //    encrypted queue is dropped because its rows either point at a
        //    deleted account or were minted against the previous server.
        //  - `clearsLocalRepos` (account-deletion only): the local-only
        //    GLP-1 store is server-agnostic, so it survives a server
        //    switch but is erased when the account is deleted.
        if reason.clearsOutbox {
            await outbox.clearAll()
        }
        settleRetiredCuffReadings(after: reason)
        if reason.clearsLocalRepos {
            // W-PHI-HARDENING precedent — a PHI wipe failure is a hard
            // shared-device invariant, so it is NO LONGER a silent `try?`. If the
            // local-only GLP-1 store genuinely can't be cleared, the logout path
            // must KNOW (logged, sanitised, no PHI) rather than pass it by. The
            // cascade continues regardless (best-effort teardown).
            do {
                try await glp1LocalRepo.deleteAll()
            } catch {
                HLLog.storage.error(
                    "logout GLP-1 local-repo wipe failed — previous-user PHI may linger: \(LogSanitizer.redact(String(describing: error)), privacy: .public)"
                )
            }
        }
        // Records an offline-mode build may have left on disk go with the
        // server context. A failed removal is logged, the cascade continues.
        if reason.clearsLegacyStandaloneStore {
            do {
                try StandaloneRetirement.removeLocalStore(
                    defaults: legacyStandaloneDefaults,
                    applicationSupport: legacyStandaloneStoreBase
                )
            } catch {
                HLLog.storage.error(
                    "logout standalone-store removal failed — previous-user PHI may linger: \(LogSanitizer.redact(String(describing: error)), privacy: .public)"
                )
            }
        }

        // 3. Outbox cipher-key wipe. Pre-v0.6.2.3 the
        // per-install AES-GCM key for the encrypted outbox payload column
        // survived both logout AND account-deletion. A second user
        // signing in on the same device then inherited the previous
        // user's cipher — any leftover ciphertext row (eg. a stalled
        // BG-replay row that wrote pre-401) decrypted under the new
        // session's `currentUserId`, leaking the predecessor's queued
        // payload. Wipe here so the next sign-in generates a fresh key
        // on first enqueue.
        //
        // **v0.7.1 fix:** gate the key wipe on the SAME condition
        // as the row clear above (step 2) — `reason.clearsOutbox`. The key
        // and the rows it decrypts always move together:
        //  - When the rows are KEPT (`.userInitiated` / `.tokenExpired`) so
        //    a same-account re-login replays pending optimistic writes,
        //    wiping the key would strand those rows mathematically
        //    undecryptable — `OutboxStore.snapshot()` then deletes every
        //    row it cannot decrypt, silently destroying the very writes
        //    step 2 set out to protect.
        //  - When the rows are CLEARED (`.accountDeleted` / `.switchServer`)
        //    the key is wiped with them, so cross-user / cross-server
        //    leakage is covered: the next sign-in mints a fresh key on
        //    first enqueue, with no leftover rows under the old key.
        if reason.clearsOutbox {
            // The signed-out-user memo exists only to attribute
            // outbox rows; it goes wherever the rows go.
            try? keychain.remove(forKey: KeychainKey.lastSessionUserID)
            // W-PHI-HARDENING precedent — the outbox AES-GCM key wipe is a hard
            // cross-user/cross-server invariant (a surviving key lets the next
            // sign-in decrypt leftover ciphertext rows). Surface a failure
            // (sanitised, no secret material) instead of the former silent `try?`;
            // the cascade continues so the rest of the teardown still runs.
            do {
                try keychain.remove(forKey: KeychainKey.outboxPayloadKey)
            } catch {
                HLLog.security.error(
                    "logout outbox cipher-key wipe failed — key may survive for the next session: \(LogSanitizer.redact(String(describing: error)), privacy: .public)"
                )
            }
        }

        // 3b. Reset every user-scoped AI choice on ALL session-end reasons:
        // provider grants/declines, provider-less server-managed consent, BYO
        // consent, the local-only AI-mode flag, and pending picker intents.
        // Keeping this as one API prevents a newly added consent namespace from
        // drifting out of the logout boundary. Idempotent on repeated teardown.
        aiConsentStore.resetForSessionEnd()
        // Wipe the BYO API **key bytes** in lockstep with the consent
        // grant above. The key is the secret half (the grant is just consent);
        // both must be gone before the next user touches the device so a shared
        // device can never inherit a working device→provider key. Idempotent.
        BYOKeyStore(keychain: keychain).wipeAll()

        // 4. @MainActor store resets. The auth phase is not among them: it
        // belongs to the 401 bridge and lives in the HealthLogCore module,
        // which can't import AppContainer.
        //
        // **Registry-driven store clear.** Every
        // `LogoutClearable` stored `AppContainer` property (the ~50 plain
        // synchronous `clearOnLogout()` stores — settings, measurements,
        // medications, labs/illness, dashboard/charts/insights, all
        // integration-status stores, mood-tag catalogs, AI-provider draft,
        // etc.) is iterated here through the EXPLICIT `logoutClearables` list
        // above. `LogoutCompletenessTests` keeps a test-only reflection canary
        // asserting the explicit registry == the conforming stored-property
        // set exactly, so a forgotten/duplicate/stale entry fails at test time
        // (the B187 leak class) while production stays reflection-free.
        //
        // The ASYNC / lifecycle outliers below stay explicit — they aren't a
        // plain `clearOnLogout()`: `MeasurementRemindersStore.clearOnLogout()`
        // is `async`; `MoodHealthSyncStore` / `CycleStore` carry an `async`
        // `deactivateOnLogout()` (importer stop) ON TOP of the sync clear the
        // registry already runs; `ServerStatsStores` is a value-type bundle.
        // The hidden-medication selection outlives a sign-out of its account,
        // not the account itself; it resolves the partition before the sweep forgets it.
        if reason == .accountDeleted { medicationVisibilityStore.wipeSelection() }
        // The Apple Health switches are remembered per account so the same
        // account gets them back (#1741); a deleted account takes them along.
        if reason == .accountDeleted {
            moodHealthSyncStore.forgetRememberedChoice()
            medicationHealthSyncStore.forgetRememberedChoice()
            forgetSensitiveHealthSwitches()
        }
        for clearable in logoutClearables {
            clearable.clearOnLogout()
        }

        // Vorsorge reminders. `clearOnLogout()` is `async`
        // here (not in the registry); the next user must never inherit the
        // previous user's preventive-care reminders.
        await measurementRemindersStore.clearOnLogout()
        // Drop the per-breach debounce map so the next user
        // never inherits the previous user's out-of-range nudge history. The map
        // holds breach keys (biomarker id / analyte name), not values; clearing
        // it on logout keeps the device clean for the next account. Static wipe.
        ThresholdNudgeDebounceStore.clearAll()
        // Reset the App Group widget snapshot so the previous
        // user's next dose / compliance / mood / score / latest measurement never
        // lingers on the Home / Lock Screen for the next user on a shared device.
        //
        // W-PHI-HARDENING (reliability audit H4) — this clear is a hard
        // shared-device PHI invariant, so the failure is NO LONGER a silent
        // `try?`. The snapshot is the only at-rest widget PHI; if the App-Group
        // write genuinely can't complete, the logout path must KNOW (logged,
        // no PHI) rather than pass it by. `reset()` still reloads every widget
        // timeline regardless of the write outcome (its own `defer`), so the
        // widgets get a best-effort repaint to their empty/placeholder state
        // even on a write failure; the cascade continues either way. It
        // is AWAITED too: admission closes, the epoch retires and the queued widget writes drain before the placeholder lands.
        // The reset below repaints every widget. Whatever they lay over the
        // snapshot has to be gone by then, or a widget keeps the last tap of
        // the person who left until its next timeline.
        Self.removeAccountFiles()
        do {
            try await widgetSnapshotWriter.reset()
        } catch {
            HLLog.storage.error(
                "logout widget-snapshot reset failed — previous-user widget PHI may linger: \(LogSanitizer.redact(String(describing: error)), privacy: .public)"
            )
        }
        // Privacy H4 — mirror the widget reset onto the watch. The
        // watch snapshot (med names + doses + mood + latest measurement) lives in
        // the paired watch's own App Group container, which the store-object
        // reflection cascade cannot reach; push a PHI-free placeholder so the
        // watch app + complications clear on the next tick. Best-effort on every
        // logout reason. Plus the App-Group account prefs (zone, unit).
        resetDeviceMirrorsOnLogout()
        // Tear down the CoreSpotlight index so the previous
        // user's medication names never surface in system search after sign-
        // out (PHI residue). Fire-and-forget off the main actor.
        spotlightCoordinator.clearAll()
        // Force the Apple-Health mood-sync toggle off + reset
        // the per-user State-of-Mind import anchor. Without this, the next user
        // on the same device re-imports the previous user's full HKStateOfMind
        // history into their account. The importer still holds the just-logged-
        // out user's anchor key here, so the reset targets the correct partition.
        // (The in-memory store reset already ran via the registry; this is the
        // `async` importer-stop half.)
        await moodHealthSyncStore.deactivateOnLogout()
        // Force the Apple-Health medications toggle off + clear the
        // per-user mirror registry so the next user on the device never inherits
        // the prior user's concept → med-id map.
        await medicationHealthSyncStore.deactivateOnLogout()
        // Force the Apple-Health ECG upload switch off + clear the
        // per-user HealthKit cursor. Consent to upload a cardiac waveform is the
        // most personal switch on this device and must never be inherited; and a
        // cursor left behind would let the next user's first sweep silently skip
        // everything that arrived while the switch was off.
        await ecgHealthSyncStore.deactivateOnLogout()
        // The Health Records answer belongs to the leaving account too: the
        // next one is asked before the device's lab records reach it.
        clinicalLabRecordsStore.clearOnLogout()
        // #193 — the Wallet card's ledger (serial, `contentChangedAt`,
        // removal answer, `retryNotBefore`) and its timers belong to the
        // leaving account; a retry left running would ask the server under
        // the next one. The pass in Wallet stays (Apple's library).
        emergencyWalletStore.clearOnLogout()
        // The closed hints are the leaving account's (#203).
        dismissedHintsStore.clearOnLogout()
        // The setup card's rows are the leaving account's (#203).
        setupStore.clearOnLogout()
        // Stop the cycle HK import
        // observer + reset its per-user anchors. Without this the importer kept
        // running under the next user's token (device cycle samples uploaded
        // into the wrong account). The in-memory cycle state (calendar /
        // predictions / profile) was already dropped via the registry's
        // `CycleStore.clearOnLogout()`; this is the `async` importer-stop half.
        await cycleStore.deactivateOnLogout()
        // Wipe any doctor-report PDF/FHIR residue
        // left behind in `temporaryDirectory`. The store-level
        // `clearOnLogout` only knows the URLs it currently tracks; a
        // crash-during-render or a previous-session render whose URL
        // was never assigned to the @Observable property would leak
        // PHI bytes through to the next user. Pass `ttl: 0` to wipe
        // every owned file unconditionally.
        _ = DoctorReportTmpSweeper.sweep(ttl: 0)
        // `ModuleGate` is not a `…Store` (not in the registry); the next
        // user re-loads their own module map.
        moduleGate.clearOnLogout()
        // Server-stats stores. The 401 bridge cleared these
        // inline pre-v0.7.0; the standard `handleLocalLogout()` did
        // NOT, which meant a user-tap sign-out left behind workouts +
        // PR + insights-target snapshots that the next user inherited.
        // The canonical bundle helper
        // clears ALL 13 members (it's a value-type bundle, not in the
        // `LogoutClearable` registry of class instances). The previously
        // duplicated per-member calls (personalRecords / insightsTargets /
        // sourcePriority / rhythmEvents / derivedMetrics / narrative) were
        // redundant subsets of this bundle and have been removed.
        serverStatsStores.clearOnLogout()
        // v1.15 W-WORKOUT — reset the per-user HKWorkout import anchor + stop
        // the observer. Mirrors the Mood / Cycle reset rationale: without this,
        // the next user on the same device would re-import the previous user's
        // full HKWorkout history into their account (the importer still holds
        // the just-logged-out user's anchor key here, so the reset targets the
        // correct partition). No-op when no importer is live or on non-HK builds.
        await healthKit?.resetWorkoutImportObserver()
        // Same logout rationale for the categorical-EVENT importer:
        // reset every per-type event anchor + stop the observers so the next
        // user on the same device starts clean (never re-imports the prior
        // user's flagged cardiac / mobility events).
        await healthKit?.resetEventImportObserver()
        // The clinician-reviewer-name wipe went with the feature. No
        // surface reads the legacy UserDefaults blob or Keychain name slot, so
        // no previous user's typed name can paint, and the account-delete
        // sweep still covers the shared service it lived under. Deliberately no
        // targeted purge: naming those keys again is the residue removed here.

        // 5. On-device AI caches, HK diagnostics counters and the avatar
        // PNG. The briefing and trend-observation strings would otherwise
        // carry the previous user's data across a logout, on every logout
        // path, not only the switch-server one.
        OnDeviceBriefingCache.shared.clearOnLogout()
        TrendObservationCache.shared.clearOnLogout()
        HKSyncDiagnostics.shared.reset()
        await Self.clearSkipRegister(for: reason)
        await AvatarCache.shared.clearAll()

        // 6. Coach chat transcript hygiene (v0.5.7 G.5). See helper
        // below — handles both the in-memory chat store + the
        // SwiftData persistence layer.
        wipeCoachChatOnLogout()

        // 6b. W-B187 (AUDIT-SEC-b187 B1 + High) — wipe the Mini-Coach box, the
        // ONE per-user store cache the cascade previously skipped. It backs the
        // *computed* `coachAboutMeStore` / `miniCoachStore` properties, so the
        // reflection-based LogoutCompletenessTests registry could not see it and
        // the leak went uncaught. Without this wipe an A→B account switch
        // rendered User A's self-context PHI (conditions / allergies / coach-
        // focus) to User B through the un-reloaded About-Me editor, and the
        // in-session coach conversation stranded too. Drops the cached service
        // (carrying the actor-side MiniCoachHistory turns), the conversation
        // store, and the About-Me store — after first wiping their in-memory PHI
        // so no SwiftUI re-paint flashes the predecessor's data.
        await MiniCoachBox.shared.clearStores(for: self)

        // Drop the box-cached Coach/AI privacy store so the
        // next user on a shared device never inherits the previous user's
        // `documentsAutoAiRead` / `insightsPrivacyMode` flags before their own
        // load. Preference flags (not PHI), so this rides its own dedicated box
        // rather than the PHI-audited `MiniCoachBox`.
        AICoachSettingsBox.shared.clearStore(for: self)

        // 8. LOGOUT-NOTIF — purge delivered + pending local notifications and
        // reset the app-icon badge. PHI-adjacent: a delivered med reminder on
        // the lock screen reveals medication use, the badge count reveals
        // pending doses, and a pending scheduled reminder would fire under the
        // next user on a shared device. Purely local + network-independent, so
        // it always runs here at the tail of the cascade regardless of why the
        // session ended. The seam defaults to
        // `NotificationService.clearAllNotificationsOnLogout()` (idempotent /
        // safe when nothing is scheduled); the per-medication SpeziScheduler
        // task bookkeeping is reconciled separately in
        // `MedicationsStore.clearOnLogout()` above so the two stay consistent.
        await notificationClearOnLogoutHook?()
        // 9. Befund 7 — a session the server ended (most often noticed in the
        // background) says so once, after step 8 removed every reminder. Only
        // this reason: a person who signed out, deleted the account or changed
        // the server knows it already.
        if reason.announcesSessionEnd {
            await sessionEndedNoticeHook?()
        }
    }

    /// **Registered owned-task drains.** Awaits every cancel-and-drain
    /// seam a store family exposes for its retained authenticated tasks. New
    /// producers that retain authenticated work MUST register their drain here
    /// (the Dashboard/Settings/Medications/Labs/Documents families fence and
    /// discard instead of retaining, so measurements is currently the only
    /// registered owner). Idempotent — draining an idle store is a no-op.
    func drainAuthenticatedSessionWork() async {
        // Cancelled here, awaited once the caches are gone: a load waiting on
        // a shared request ends only when the cache cancels that request.
        OutlivingLoads.shared.cancelAll()
        await measurementsStore.cancelAndDrainAuthenticatedWork()
        // The account that leaves takes the reminder-device decision with it.
        reminderPlanning.reset()
    }

    /// Back-compat shim — kept for callers/tests that drive the switch-server
    /// CASCADE directly. The full production switch-server path is
    /// ``switchServer(to:)`` below; this shim forwards to
    /// `performFullLocalLogout(reason: .switchServer)` only.
    func handleLocalLogout() async {
        await performFullLocalLogout(reason: .switchServer)
    }

    /// **The sole switch-server terminal path.** Stages `url`, holds
    /// the 06-10 account boundary for the whole operation, completes the old
    /// session's invalidate → drain → cleanup cascade FIRST, then wipes the
    /// old session's credentials, only then commits the persisted/runtime
    /// server mutation, and finally re-opens pairing. A replacement admission
    /// (or same-owner re-login) cannot race any part of the teardown because
    /// authentication transitions queue on the same boundary until this
    /// operation releases it.
    ///
    /// Failure semantics: `AppEnvironment.setCustomBaseURL` throwing after the
    /// teardown leaves the device signed out against the OLD server (tokens
    /// wiped, caches cleared) — fail-closed; the caller surfaces the error and
    /// the user can retry the switch or sign in again.
    func switchServer(to url: URL) async throws {
        guard await authStore.beginAuthenticationTransition() else { return }
        defer { authStore.finishAuthenticationTransition() }

        // Old-session teardown: invalidate shared lease, drain owned tasks,
        // then the reason-specific cleanup cascade (outbox + cipher key +
        // the legacy offline records die with the server context — see
        // LogoutReason).
        await performFullLocalLogout(reason: .switchServer)

        // Credentials of the old session (still-applicable per switch-server
        // rules). Deliberately NO `/api/auth/logout` round-trip — the revoke
        // would hit the NEW host with the OLD refresh token and either fail or
        // contaminate the new server's audit log.
        //
        // N3 (1.7) — through the refresh boundary, like `AuthService.logout()`:
        // the generation moves and the keys go in one actor turn, so a refresh
        // still running for the old server cannot write its token pair back
        // afterwards. The display-name hint goes with `userID`.
        _ = try? await auth.invalidateAndWipeSessionCredentials()
        for key in [
            KeychainKey.deviceID,
            // The wipe notes the signed-out owner for the outbox; the outbox of
            // the old server is gone, and so is the note.
            KeychainKey.lastSessionUserID
        ] {
            try? keychain.remove(forKey: key)
        }

        // Commit the server replacement only after the old session is
        // quiescent and stripped, then publish readmission.
        try AppEnvironment.setCustomBaseURL(url, keychain: keychain)
        await reloadEnvironment()
        authStore.returnToSignIn()
    }

    /// The sign-in screen's address step (`ServerURLStep`).
    ///
    /// It used to write the address and reload the environment, nothing else:
    /// the previous server's tokens, user id, outbox and account-bound data all
    /// stayed. The client refused the live host swap because a token was
    /// present, and the next cold launch resolved the new address and sent the
    /// old server's bearer to it. A different origin is a server switch, so it
    /// runs exactly ``switchServer(to:)``. The same origin, or a first setup
    /// with nothing stored, keeps the plain write: re-confirming the address
    /// must not cost the outbox writes waiting for the next sign-in.
    ///
    /// **Without a known address the session itself says whose it is.** "No
    /// address" used to count as another one, so an installation that had
    /// lost only its address (a restore, or a start before the first unlock)
    /// was signed out and its outbox emptied by typing the very address back
    /// in.
    func adoptServerAddressFromSignIn(_ url: URL) async throws {
        let changesOrigin = !isServerOfStoredState(url)
        let holdsAccountState = environment.baseURL != nil
            || keychain.getString(forKey: KeychainKey.authToken) != nil
            || keychain.getString(forKey: KeychainKey.refreshToken) != nil
            || keychain.getString(forKey: KeychainKey.userID) != nil
        guard changesOrigin, holdsAccountState else {
            try AppEnvironment.setCustomBaseURL(url, keychain: keychain)
            await reloadEnvironment()
            return
        }
        try await switchServer(to: url)
        // `switchServer` returns without switching when another account
        // transition holds the boundary. Continuing would sign in against
        // the old address under the new one's name.
        guard CredentialHostBinding.origin(of: environment.baseURL) == CredentialHostBinding.origin(of: url) else {
            throw HLError.unknown("server switch deferred")
        }
    }

    /// Whether what this device holds belongs to the server at `url`: by the
    /// address in use, else by the stored one, else by the origin that issued
    /// the credentials. With none of the three it is not known to.
    private func isServerOfStoredState(_ url: URL) -> Bool {
        if let known = environment.baseURL ?? AppEnvironment.currentBaseURL(keychain: keychain) {
            return CredentialHostBinding.origin(of: known) == CredentialHostBinding.origin(of: url)
        }
        guard let issuer = keychain.getString(forKey: KeychainKey.credentialHostFingerprint) else { return false }
        return issuer == CredentialHostBinding.fingerprint(of: url)
    }

    /// **v0.5.7 G.5** — Coach chat transcript hygiene on logout /
    /// 401 / account-deletion.
    ///
    /// By the time this runs the keychain `userID` has already been
    /// removed (`AuthStore.handleUnauthorized` / `auth.logout` /
    /// `auth.deleteAccount` precede every cleanup hook), so we can't
    /// resolve the previous partition via the store's
    /// `userIDProvider`. Wipe **every** partition in the chat
    /// persistence store — there is only one signed-in user with a
    /// transcript on the device at any time, and the signed-out
    /// sentinel is the only other partition. Then drop the cached
    /// conversation store so the next AskCoach open re-hydrates
    /// against the new partition.
    ///
    /// Skips entirely when neither the conversation store nor the
    /// chat persistence layer was ever resolved this session
    /// (cold-launch with no AskCoach open).
    func wipeCoachChatOnLogout() {
        if let coachChatPersistence = LocalLLMBox.shared.chatStore(for: self) {
            coachChatPersistence.clearAll()
        }
        if let coachStore = LocalLLMBox.shared.store(for: self) {
            // Clear the in-memory chat too — even though we're about
            // to drop the cached store, a SwiftUI re-paint between
            // the logout and the cache-drop would otherwise flash
            // the previous user's transcript.
            coachStore.clearOnLogout(partition: nil)
        }
        LocalLLMBox.shared.clearStores(for: self)
    }
}

extension AppContainer {
    /// M9 (1.7) — the skip register goes with the outbox, not with every
    /// sign-out. Its rows carry their owner and the cursors of the account
    /// stay, so after a sign-in of the same account they are offered again;
    /// wiped at every sign-out, the cursor was already past them and nothing
    /// ever offered them again. Another account never sees them (owner filter).
    static func clearSkipRegister(for reason: LogoutReason) async {
        guard reason.clearsOutbox else { return }
        await HealthKitSkippedRowRegister.shared.clearOnLogout()
        // The totals this device sent were sent to the server being left.
        DayTotalLedger.shared.forgetAll()
    }
}
