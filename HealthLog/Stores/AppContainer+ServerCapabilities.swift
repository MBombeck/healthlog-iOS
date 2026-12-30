import Foundation

/// **When the server's features are read** (`GET /api/version` `features`,
/// beta 328).
///
/// They used to be read on the first foreground of a process only, and that
/// pass skips a signed-out app. A fresh install that signed in therefore ran
/// on no features until the next cold start: Home showed the old hero instead
/// of the morning read (image 08), and the medication capabilities, the slot
/// gate and the relay keys were those of nobody.
///
/// Now they are read
/// - right after a sign-in, which also covers a server or an account change
///   (both go through a new sign-in), and then the surfaces that depend on
///   them load again: the morning read with the digest, the medications and
///   the relay registration;
/// - on a return to the foreground only when the last read of this process
///   is older than ``staleAfter`` (the first foreground of a process always
///   reads), and the surfaces load again only when the features changed.
///
/// **Changed against what the surfaces were loaded with**, which is the last
/// read this installation applied, kept across launches. Comparing against
/// the process alone called every first read "unchanged": a read that failed
/// right after a sign-in was caught up on the next foreground and then
/// loaded nothing again, and a server updated between two cold starts went
/// unnoticed the same way.
@MainActor
final class ServerCapabilityFreshness {
    static let shared = ServerCapabilityFreshness()

    /// How old a read may be before a return to the foreground reads again.
    nonisolated static let staleAfter: TimeInterval = 60 * 60
    /// The features of the last read this installation applied, sorted.
    nonisolated static let appliedFeaturesKey = "hl.server.appliedFeatures"

    /// When this process last read the features, `nil` before the first read.
    private(set) var readAt: Date?
    private let defaults: UserDefaults
    /// Moves with every server change: a reload that ends after it belongs
    /// to the server before.
    private var epoch: UInt64 = 0
    /// The foreground read under way. A read outlives the foreground pass
    /// that asked for it, so the next one waits for it instead of asking
    /// beside it.
    private var running: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The features the surfaces were last loaded with; `nil` when this
    /// installation has applied none for its server yet.
    var appliedFeatures: Set<String>? {
        defaults.stringArray(forKey: Self.appliedFeaturesKey).map(Set.init)
    }

    func isStale(at now: Date) -> Bool {
        guard let readAt else { return true }
        return now.timeIntervalSince(readAt) >= Self.staleAfter || readAt > now
    }

    /// Whether `features` differ from the last applied ones, in this process
    /// or an earlier one. With none applied yet (a sign-in whose own read
    /// failed, a new server, the first launch of this build) every read is a
    /// change.
    func isChange(_ features: [String]) -> Bool {
        appliedFeatures != Set(features)
    }

    /// A sign-in: the next foreground reads again whatever the clock says,
    /// should the sign-in's own read fail. What was applied stays, so that
    /// read is compared against what the surfaces were loaded with.
    func expire() {
        readAt = nil
    }

    /// A server change: nothing applied belongs to the new server.
    func forget() {
        epoch &+= 1
        readAt = nil
        defaults.removeObject(forKey: Self.appliedFeaturesKey)
    }

    /// Right after a sign-in: read, then load the dependents again. A read
    /// that fails leaves the freshness expired, so the next foreground
    /// catches it up through ``refreshIfStale(now:read:reload:)``.
    func refreshAfterSignIn(
        now: Date,
        read: @MainActor () async -> [String]?,
        reload: @MainActor () async -> Void
    ) async {
        expire()
        guard let features = await read() else { return }
        await apply(features, at: now, reload: reload)
    }

    /// A return to the foreground: read only when stale, reload only on a
    /// change.
    ///
    /// The read is a task only so that a later foreground can wait for it.
    /// Whoever started it still ends it: the foreground step is cancelled when
    /// the account ends, never by the pass's deadline, and passes that on.
    func refreshIfStale(
        now: Date,
        read: @escaping @MainActor () async -> [String]?,
        reload: @escaping @MainActor () async -> Void
    ) async {
        // One under way may still fail (the app was suspended meanwhile):
        // then this return to the foreground asks itself.
        while let running {
            await running.value
        }
        guard isStale(at: now) else { return }
        let run = Task {
            // Here, not after the wait below: whoever waits resumes later.
            defer { running = nil }
            guard let features = await read() else { return }
            guard isChange(features) else {
                readAt = now
                return
            }
            await apply(features, at: now, reload: reload)
        }
        running = run
        await withTaskCancellationHandler {
            await run.value
        } onCancel: {
            run.cancel()
        }
    }

    /// The features count as applied once the surfaces have loaded with them,
    /// not before: a reload that was cut short, by a cancellation or the end
    /// of the process, is still owed and the next foreground makes it up.
    private func apply(
        _ features: [String],
        at now: Date,
        reload: @MainActor () async -> Void
    ) async {
        let started = epoch
        readAt = now
        await reload()
        guard started == epoch else { return }
        guard !Task.isCancelled else {
            readAt = nil
            return
        }
        defaults.set(Set(features).sorted(), forKey: Self.appliedFeaturesKey)
    }
}

extension AppContainer {
    /// Right after a sign-in (``AuthStore/onSignedInHook``): read the features
    /// and load the surfaces that depend on them again.
    @MainActor
    func refreshServerCapabilitiesAfterSignIn(now: Date = .now) async {
        await ServerCapabilityFreshness.shared.refreshAfterSignIn(
            now: now,
            read: { await self.refreshMedicationSlotGate() },
            reload: { await self.reloadCapabilityDependents() }
        )
    }

    /// A return to the foreground: read only when stale, reload only on a
    /// change. Also the catch-up for a sign-in whose own read failed.
    @MainActor
    func refreshServerCapabilitiesIfStale(now: Date = .now) async {
        await ServerCapabilityFreshness.shared.refreshIfStale(
            now: now,
            read: { await self.refreshMedicationSlotGate() },
            reload: { await self.reloadCapabilityDependents() }
        )
    }

    /// Whether an answer still belongs to the server and the account it was
    /// asked for. A read outlives the foreground pass, so a server change or
    /// a sign-out can come first; its answer is then nobody's.
    @MainActor
    func serverReadFence() -> @MainActor () -> Bool {
        let server = environment.baseURL
        let lease = AuthStore.sessionOwner(in: authStore.phase)
            .flatMap { authStore.captureAuthenticatedSession(ownerID: $0) }
        return { [weak self] in
            guard let self, environment.baseURL == server else { return false }
            return lease?.ownsRegistryGeneration ?? true
        }
    }

    /// The surfaces that read the features when they load.
    @MainActor
    func reloadCapabilityDependents() async {
        // Morning read and digest (`daily.morning`).
        async let digest: Void = serverStatsStores.dailyDigest.reloadAfterCapabilityChange()
        // Medication capabilities and the slot gate decide what today shows.
        async let medications: Void = medicationsStore.load(force: true)
        #if canImport(UserNotifications) && canImport(UIKit)
            // Relay offer and keys (`push.*`), then the registration that
            // carries them (deduplicated when nothing changed).
            async let relay: Void = pushRelay.refresh()
            async let push: Void = notifications.registerForRemoteNotificationsIfAuthorized()
            _ = await (digest, medications, relay, push)
        #else
            _ = await (digest, medications)
        #endif
    }
}
