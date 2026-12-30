import CryptoKit
import Foundation
import WatchConnectivity

// MARK: - Phone-side WatchConnectivity coordinator

///
/// **watchOS companion.** Owns the iPhone end of the WC session.
/// Pushes the latest `WatchSnapshot` to the watch (latest-wins application
/// context) and receives `WatchAction`s the watch sends (durable
/// `transferUserInfo`, or a live `sendMessage` when foregrounded), funnelling
/// each onto the live `AppContainer` stores via injected closures. The stores
/// own the server-first / Outbox / idempotency path — this coordinator adds
/// no parallel write path and holds no token.
///
/// WC delegate callbacks arrive on a background queue, so the protocol
/// methods are `nonisolated` and hop to the `@MainActor` body via `Task`.
@MainActor
@Observable
final class WatchSessionCoordinator: NSObject {
    /// Perform a medication intake transition. Wired by `AppContainer` to
    /// `MedicationsStore.markIntakeQuick` (handles real + synth ids). Returns
    /// the honest outcome so the coordinator can ack the watch (WW/F2).
    /// #9 — `at` is when the wrist was tapped; a durable transfer can arrive
    /// hours later. `dose` names medication and slot, `nil` from an older
    /// watch build.
    var onMarkIntake: ((_ intakeId: String, _ status: WatchIntakeStatus, _ at: Date, _ dose: WatchDoseRef?) async -> WatchAckOutcome)?

    /// Quick-log a mood. Wired by `AppContainer` to `MoodStore.logReturningOutcome`.
    /// Returns the honest outcome so the coordinator can ack the watch (WW/F2).
    var onLogMood: ((_ score: Int, _ at: Date) async -> WatchAckOutcome)?

    /// Quick-capture a manual measurement. Wired by `AppContainer` to
    /// `MeasurementsStore.captureReturningOutcome` (the SAME path the app's
    /// `MeasureSheet` uses). Returns the honest outcome so the coordinator can
    /// ack the watch.
    var onLogMeasurement: ((
        _ kind: WatchMeasurementKind,
        _ value: Double,
        _ secondary: Double?,
        _ at: Date
    ) async -> WatchAckOutcome)?

    /// #9 — the ``WatchOwnerHash`` of the signed-in account, `nil` while
    /// signed out. Stamped into every snapshot and checked on every action.
    var ownerHashProvider: (() -> String?)?

    /// Build the current snapshot on demand (activation / reachability /
    /// watch-state changes re-derive + push without waiting for a store
    /// mutation). `nil` from the closure means "nothing trustworthy to send
    /// yet" (see ``WatchSnapshotPushGate``): the watch keeps what it has.
    var snapshotProvider: (() -> WatchSnapshot?)?

    /// Supply the latest server health score
    /// + the newest measurement (formatted via the live unit prefs) to enrich
    /// the snapshot the watch-face score-ring + latest-measurement complications
    /// read. Wired by `AppContainer` AFTER the score / measurement / settings
    /// stores exist (the watch wiring runs earlier in init), and read lazily on
    /// every push so a later store load is honoured. `nil` ⇒ the corresponding
    /// glance is absent (complication shows its em-dash placeholder).
    var scoreProvider: (() -> WatchSnapshot.HealthScoreGlance?)?
    var latestMeasurementProvider: (() -> WatchSnapshot.LatestMeasurement?)?
    /// The units the wrist enters weight, blood pressure and glucose in.
    /// `nil` ⇒ kg, mmHg, mg/dL (wired after the settings store exists).
    var unitPreferencesProvider: (() -> UnitPreferences)?

    /// #366 — which stores have answered in this process.
    var loadedPartsProvider: (() -> WatchLoadedParts)?
    /// The readings the widgets can show, on top of the ones the wrist had.
    var readingsProvider: ((_ known: [WatchReading]) -> [WatchReading])?
    /// #369 — the person's own metrics and the mood, on top of the ones the
    /// wrist had.
    var personalProvider: ((_ known: [WatchReading]) -> [WatchReading])?
    /// The rings of the Home score row, `nil` while none is loaded.
    var ringsProvider: (() -> [WatchRing]?)?
    /// The module keys the account switched off (F16).
    var disabledModulesProvider: (() -> [String])?

    /// **H2** — reloads the dose state when it is older than the window
    /// (`MedicationsStore.refreshDoseStateIfStale`). Wired by `AppContainer`;
    /// the fresh answer pushes the snapshot through `onIntakesDidChange`.
    var doseStateRefresh: (() -> Void)?

    /// #366 — reads the account's data from the server: the watch app was
    /// opened and asks for it. Each store pushes through its own hook.
    var dataRefresh: (() async -> Void)?
    /// #366 — reads today's doses after one was recorded in a process
    /// that had none loaded (a widget tap that launched the app).
    var doseReload: (() async -> Void)?
    /// **P11** — the doses this phone knows as resolved since `instant`, also
    /// without today's list.
    var resolvedSince: ((_ instant: Date?) -> [(dose: WatchDoseRef, taken: Bool)])?

    private let session: WCSession?
    /// How snapshots leave the phone; replaced in tests.
    @ObservationIgnored var link: (any WatchSnapshotLink)?
    /// Route through the central `HLLog` (LogSanitizer-backed)
    /// instead of a raw `os.Logger`. The WC channel carries med-snapshot PHI,
    /// so a future debug log here would otherwise leak verbatim; `HLLog.watch`
    /// funnels every line through `LogSanitizer.redact()` like the rest of the app.
    private let log = HLLog.watch
    /// #386 — time to run while a dose action is handled. Reading today's
    /// list and asking whether a dose is open can take 8 seconds each, and the
    /// system may suspend the app in between; replaced in tests.
    @ObservationIgnored var executionLease: any BackgroundExecutionLeasing = UIKitBackgroundExecutionLease()

    /// WW/F7 — coalesce a burst of snapshot re-pushes (e.g. "mark all taken"
    /// fans N store-change fires) into a single `updateApplicationContext` on
    /// the next runloop tick. `updateApplicationContext` is latest-wins, so
    /// collapsing the burst keeps the wire + battery cost to one push while
    /// still delivering the freshest state. Set while a coalesced push is
    /// pending; cleared when it fires.
    private var pushCoalesced = false
    /// Remembers the outcome per watch action id.
    private let replayGuard = WatchActionReplayGuard()
    /// Dose actions received and not answered yet, kept over a restart.
    private let inbox: WatchActionInbox
    /// **#364 (P1)** — dose actions one after the other, in the order the
    /// system delivered them. "Later" and "taken" of one dose ran side by
    /// side, and the second was answered as saved without a write.
    private let doseActions: AsyncStream<WatchAction>.Continuation
    /// Answers to send once the session is active.
    @ObservationIgnored private var unsentAcks: [WatchAck] = []

    /// The last snapshot the coordinator *attempted* to push, recorded before
    /// the session-activation guard so it reflects the intent even when the WC
    /// session is not yet activated (the case in unit tests + on a device with
    /// no paired watch). Used by `WatchLogoutResetTests` to pin that the logout
    /// cascade pushes the PHI-free placeholder. Not a functional dependency of
    /// the push itself.
    private(set) var lastPushedSnapshot: WatchSnapshot?
    /// The last snapshot the system took, in this process.
    @ObservationIgnored private var lastSentSnapshot: WatchSnapshot?
    /// What the phone had sent before this process began (F6). Read once,
    /// before the first push replaces it.
    @ObservationIgnored private var knownBefore: WatchSnapshot?
    @ObservationIgnored private var hasReadKnown = false
    /// The readings as built last, the base for the next build.
    @ObservationIgnored private var lastReadings: [WatchReading]?
    @ObservationIgnored private var lastPersonal: [WatchReading]?
    @ObservationIgnored private var dataRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var dataRefreshedAt: Date?

    /// Whether the medication store has delivered a today list since sign-in.
    /// The list arrives after the medications, and a snapshot built in that
    /// gap shows zero doses (``WatchSnapshotPushGate``).
    var hasSeenTodayIntakes = false

    /// A test hands in an inbox of its own; the app has one.
    init(inbox: WatchActionInbox = WatchActionInbox()) {
        self.inbox = inbox
        session = WCSession.isSupported() ? .default : nil
        link = session.map { WCSessionSnapshotLink(session: $0) }
        let (arriving, arrivals) = AsyncStream.makeStream(of: WatchAction.self)
        doseActions = arrivals
        super.init()
        Task { @MainActor [weak self] in
            for await action in arriving {
                await self?.handleInLease(action)
            }
        }
    }

    deinit {
        doseActions.finish()
    }

    /// Set the delegate + activate. Call once, after the closures are wired,
    /// so a queued inbound action can't race ahead of a nil handler.
    func activate() {
        guard let session else { return }
        session.delegate = self
        session.activate()
    }

    /// What an earlier process received and could not finish: the system
    /// delivers an action once. One that is too old by now is answered as not
    /// saved, so the wrist says so instead of waiting for good (#386).
    func takeUpUnanswered(now: Date = .now) {
        for action in inbox.removeExpired(now: now) {
            replayGuard.remember(action.id, outcome: .failed)
            sendAck(WatchAck(id: action.id, outcome: .failed))
        }
        inbox.pending(now: now).forEach { doseActions.yield($0) }
    }

    /// An action the watch sent. A dose action is noted before anything else
    /// happens, so a process that ends meanwhile does not lose it.
    nonisolated func receive(_ action: WatchAction) {
        guard case .markIntake = action.kind else {
            Task { @MainActor in await self.handle(action) }
            return
        }
        inbox.add(action)
        doseActions.yield(action)
    }

    /// Push the latest snapshot to the watch. No-op until the session is
    /// activated. A failed push is logged + swallowed — it must never break
    /// the app (the next change re-pushes).
    func push(_ snapshot: WatchSnapshot) {
        let before = lastSentSnapshot ?? knownSnapshot()
        lastPushedSnapshot = snapshot
        guard let link, link.isReady else { return }
        do {
            try link.send(snapshot)
        } catch {
            log.error("watch context push failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        lastSentSnapshot = snapshot
        // #366: a changed dose also takes the fast lane to the face. The
        // context stays the truth; the watch takes whichever is newer.
        if snapshot.signedIn, let before, !snapshot.hasSameDoseStates(as: before) {
            link.sendToFace(snapshot)
        }
    }

    /// The last snapshot an earlier process sent, `nil` until the session can
    /// be asked and after a sign-out.
    func knownSnapshot() -> WatchSnapshot? {
        if !hasReadKnown, let link, link.isReady {
            hasReadKnown = true
            knownBefore = link.lastSent()
        }
        return knownBefore
    }

    /// The readings the widgets can show, for the account behind `ownerHash`.
    func currentReadings(ownerHash: String?) -> [WatchReading]? {
        guard let readingsProvider else { return nil }
        let known = knownSnapshot().flatMap { $0.ownerHash == ownerHash ? $0.extras?.readings : nil }
        let readings = readingsProvider(lastReadings ?? known ?? [])
        if hasReadKnown { lastReadings = readings }
        return readings
    }

    /// ``currentReadings(ownerHash:)`` for the own metrics and the mood.
    func currentPersonal(ownerHash: String?) -> [WatchReading]? {
        guard let personalProvider else { return nil }
        let known = knownSnapshot().flatMap { $0.ownerHash == ownerHash ? $0.extras?.personal : nil }
        let personal = personalProvider(lastPersonal ?? known ?? [])
        if hasReadKnown { lastPersonal = personal }
        return personal
    }

    /// **Privacy H4 — clear the watch on phone logout / account
    /// deletion.** Push the PHI-free ``WatchSnapshot/placeholder`` so the
    /// previous user's medication names, doses, mood and latest measurement stop
    /// rendering in the watch app and its complications after a phone-side sign-
    /// out. Called from `performFullLocalLogout` on EVERY logout reason.
    ///
    /// `updateApplicationContext` is latest-wins and is delivered to the
    /// counterpart even while the watch app is not running (applied at its next
    /// launch/wake), so the cleared snapshot reliably reaches the watch. The
    /// watch mirrors it into its App Group file and treats a cleared snapshot as
    /// "wipe the local file" (`WatchConnectivityClient.apply`), then reloads its
    /// complication timelines to the empty glance. Best-effort — the underlying
    /// `push` swallows WC failures so the logout cascade always proceeds.
    func pushLogoutReset() {
        hasSeenTodayIntakes = false
        hasReadKnown = true
        knownBefore = nil
        lastReadings = nil
        lastPersonal = nil
        dataRefreshTask?.cancel()
        dataRefreshTask = nil
        dataRefreshedAt = nil
        inbox.clear()
        // An undelivered fast lane snapshot must not arrive after the wipe.
        if let link, link.isReady { link.withdrawFaceUpdates() }
        push(.placeholder)
    }

    /// Re-derive the current snapshot and push it **immediately** (used by
    /// activation / reachability / watch-state callbacks where there's no burst
    /// to coalesce and we want the freshest paint at once).
    func pushCurrent() {
        guard let snapshotProvider else { return }
        guard let snapshot = snapshotProvider() else { return pushKnownWithResolvedDoses() }
        push(snapshot)
    }

    /// **H2** — the watch can listen now (activation completed, or the watch
    /// app came to the front). The phone pushed what it had and never asked
    /// the server, so the watch showed a dose taken on the web as open, with
    /// a fresh `generatedAt`. A stale dose state is reloaded first; the push
    /// right after carries `dosesAsOf`, so the wrist knows its age until the
    /// answer pushes again.
    func sessionBecameAvailable() {
        if link?.isReady == true { takeUpUnanswered() }
        doseStateRefresh?()
        pushCurrent()
    }

    /// WW/F7 — coalesced re-push for the high-frequency store-change path
    /// (`onIntakesDidChange` / `onEntriesDidChange`). A burst within one
    /// runloop tick collapses to a single push.
    func pushCurrentCoalesced() {
        guard !pushCoalesced else { return }
        pushCoalesced = true
        Task { @MainActor [weak self] in
            self?.pushCoalesced = false
            self?.pushIfChanged()
        }
    }

    /// How long an unchanged snapshot is not sent again.
    static let repeatInterval: TimeInterval = 120

    /// One intake moves several stores and hooks in turn; only what the watch
    /// does not have yet leaves the phone (#366). After a while the same
    /// state goes out once more, so its age stays honest.
    private func pushIfChanged() {
        guard let snapshot = snapshotProvider?() else { return pushKnownWithResolvedDoses() }
        if let sent = lastSentSnapshot,
           snapshot.generatedAt.timeIntervalSince(sent.generatedAt) < Self.repeatInterval,
           snapshot.saysTheSame(as: sent)
        {
            return
        }
        push(snapshot)
    }

    /// **#366 (F7) — a dose was recorded on this phone**, whichever
    /// surface wrote it. A widget, control or Live Activity writes past the
    /// store, and the wrist kept the dose open until the next app start.
    func doseWasRecorded() {
        if snapshotProvider?() == nil {
            Task { [weak self] in
                await self?.doseReload?()
                self?.pushIfChanged()
            }
        } else {
            pushCurrentCoalesced()
        }
    }

    /// The outbox gave a dose up that this phone had recorded: it was never
    /// saved, and the wrist must not go on saying "taken".
    func doseWasGivenUp() {
        Task { [weak self] in
            await self?.doseReload?()
            self?.pushIfChanged()
        }
    }

    /// Offline in the morning the phone has no list of today to send. The
    /// wrist then gets the state it has, with the doses the phone resolved
    /// itself as they stand now: one just recorded is done, one taken back
    /// is open again. An own metric recorded by Siri in such a process goes
    /// with it (#369): it needs no list.
    private func pushKnownWithResolvedDoses() {
        guard let owner = ownerHashProvider?(),
              let known = lastSentSnapshot ?? knownSnapshot(), known.ownerHash == owner else { return }
        var snapshot = known.resolving(resolvedSince?(known.dosesAsOf) ?? [])
        if known.extras != nil, let personal = currentPersonal(ownerHash: owner) { snapshot.extras?.personal = personal }
        snapshot = snapshot.fitted()
        if snapshot != known { push(snapshot) }
    }

    /// How soon after a finished reload the next request is answered with
    /// what the phone has.
    static let refreshInterval: TimeInterval = 20

    /// **#366 — the watch app was opened and asks for current data.**
    /// Reads from the server, once at a time, then pushes in any case.
    func refreshForWatch(now: Date = .now) async {
        if let dataRefreshTask { return await dataRefreshTask.value }
        if let dataRefreshedAt, now.timeIntervalSince(dataRefreshedAt) < Self.refreshInterval { return pushCurrent() }
        guard let dataRefresh else { return pushCurrent() }
        let task = Task { await SystemBudget.run { await dataRefresh() } }
        dataRefreshTask = task
        await task.value
        guard dataRefreshTask == task else { return }
        dataRefreshTask = nil
        dataRefreshedAt = Date()
        pushCurrent()
    }

    private func handleInLease(_ action: WatchAction) async {
        let ran: Void? = try? await executionLease.withLease(named: "hl.watch.dose") { [weak self] in
            await self?.handle(action)
        }
        // No time granted: the wake itself still has some.
        if ran == nil { await handle(action) }
    }

    private func handle(_ action: WatchAction) async {
        // At-least-once transport: a redelivered action is
        // answered with the outcome it already got, never handled twice.
        if let prior = replayGuard.priorOutcome(for: action.id) {
            log.info("watch action redelivered — answered from memory")
            inbox.remove(action.id)
            sendAck(WatchAck(id: action.id, outcome: prior))
            return
        }
        // A Watch action wakes the phone for a few seconds: its write runs in
        // the system's time budget and stays queued when that runs out.
        let outcome = await SystemBudget.run { await self.outcome(of: action) }
        // The time ran out before anything was written: the action stays in
        // the inbox and is taken up again (#386).
        if Task.isCancelled, outcome == .failed, case .markIntake = action.kind { return }
        // WW/F2 — ack the watch so it shows honest state (saved / will-sync /
        // couldn't-save) instead of a blind optimistic check. Durable so it
        // survives an unreachable watch.
        replayGuard.remember(action.id, outcome: outcome)
        inbox.remove(action.id)
        sendAck(WatchAck(id: action.id, outcome: outcome))
    }

    /// What the phone did with `action`. #9 — an action tapped on another
    /// account's snapshot is not written into this one; the wrist shows
    /// "couldn't save". The tap time is what the entry records.
    func outcome(of action: WatchAction) async -> WatchAckOutcome {
        if let tappedFor = action.ownerHash, tappedFor != ownerHashProvider?() {
            log.warning("watch action for another account — dropped")
            return .failed
        }
        let at = min(action.tappedAt, Date())
        return switch action.kind {
        case let .markIntake(intakeId, status, _):
            await onMarkIntake?(intakeId, status, at, action.dose) ?? .failed
        case let .logMood(score, _):
            await onLogMood?(score, at) ?? .failed
        case .logMeasurement:
            await measurementOutcome(action.kind.measurementCaptures, at: at)
        }
    }

    /// #51 — write the reading, then its optional pulse with the SAME time
    /// through the same capture path, so the pulse lands as the reading's
    /// pulse exactly like a phone or web entry. No pulse without its reading.
    private func measurementOutcome(_ captures: [WatchMeasurementCapture], at: Date) async -> WatchAckOutcome {
        guard let onLogMeasurement, let reading = captures.first else { return .failed }
        let readingOutcome = await onLogMeasurement(reading.kind, reading.value, reading.secondary, at)
        guard readingOutcome != .failed, let pulse = captures.dropFirst().first else { return readingOutcome }
        let pulseOutcome = await onLogMeasurement(pulse.kind, pulse.value, pulse.secondary, at)
        if pulseOutcome == .failed {
            log.warning("watch blood-pressure pulse not saved; the reading stands")
        }
        return WatchAckOutcome.combined(reading: readingOutcome, pulse: pulseOutcome)
    }

    /// Send a phone→watch acknowledgement. Durable `transferUserInfo`; before
    /// the session is active it waits for it (``sendWaitingAcks()``).
    private func sendAck(_ ack: WatchAck) {
        guard let session, session.activationState == .activated else {
            unsentAcks.append(ack)
            return
        }
        session.transferUserInfo(WatchTransport.encode(ack: ack))
    }

    private func sendWaitingAcks() {
        let waiting = unsentAcks
        unsentAcks = []
        waiting.forEach(sendAck)
    }
}

extension WatchSessionCoordinator: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        let activated = activationState == .activated
        Task { @MainActor in
            if activated {
                self.sendWaitingAcks()
                self.sessionBecameAvailable()
            } else {
                self.pushCurrent()
            }
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        // Re-activate so the session keeps serving the (possibly re-paired)
        // watch — Apple's documented requirement on iOS.
        session.activate()
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let action = WatchTransport.decodeAction(userInfo) else { return }
        receive(action)
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        if WatchTransport.isRefreshRequest(message) {
            Task { @MainActor in await self.refreshForWatch() }
            return
        }
        guard let action = WatchTransport.decodeAction(message) else { return }
        receive(action)
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.pushCurrent() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            if reachable { self.sessionBecameAvailable() } else { self.pushCurrent() }
        }
    }
}

// MARK: - Push gate

/// Whether the phone may push a snapshot built from the medication store now.
///
/// A process woken in the background (HealthKit delivery, silent push, a watch
/// action) has not loaded the store yet. A snapshot built from it carries zero
/// doses, a fresh `generatedAt` and `signedIn: true`, which the watch reads as
/// "all done today". Signed out there is nothing to protect: the placeholder is
/// the truth.
///
/// #366: the same holds for a process that slept over midnight. Its list
/// is yesterday's, today's part of it is empty, and a dose taken from a widget
/// in the morning would have sent just that. The watch has the morning's
/// doses from the evening before and keeps them until the list is read. Which
/// day a list is of is what it was read for
/// (`MedicationsStore.hasListOfToday`), not when the server last confirmed it.
enum WatchSnapshotPushGate {
    static func allowsPush(
        signedIn: Bool, hasLoadedMedications: Bool, hasLoadedTodayList: Bool, listIsFromToday: Bool
    ) -> Bool {
        !signedIn || (hasLoadedMedications && hasLoadedTodayList && listIsFromToday)
    }
}

// MARK: - Owner hash

/// **#9 — which account a watch action was tapped for.** An opaque hash of
/// the user id, so the watch never holds the id itself. Stable per account,
/// different across accounts, and meaningless off the phone.
enum WatchOwnerHash {
    static func of(userID: String?) -> String? {
        guard let id = userID?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
        let digest = SHA256.hash(data: Data(("hl.watch.owner|" + id).utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}
