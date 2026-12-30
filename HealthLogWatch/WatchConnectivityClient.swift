import Foundation
import Observation
import WatchConnectivity
import WidgetKit

/// **Watch-side WatchConnectivity client.**
///
/// Receives the phone's `WatchSnapshot` (latest-wins application context) and
/// sends `WatchAction`s back via the durable `transferUserInfo` queue (survives
/// an unreachable phone + reboots, wakes the phone in the background). Holds a
/// tiny optimistic + acknowledgement layer (WW/F2,F3,F6) so a just-tapped dose
/// / mood reads as **pending**, then resolves to an HONEST state — saved /
/// "saved, will sync" / "couldn't reach iPhone" — driven by the phone's
/// per-action ack, never a blind green check the instant the user taps.
@MainActor
@Observable
final class WatchConnectivityClient: NSObject {
    /// The latest glance the phone pushed. `placeholder` until the first
    /// context arrives.
    private(set) var snapshot: WatchSnapshot = .placeholder

    /// `false` until the first snapshot lands — drives the "syncing…" state
    /// vs. a real empty list.
    private(set) var hasReceived = false

    /// #364 — what the wearer chose per dose (taken, later, skipped),
    /// until the phone's snapshot says the same or the write fails.
    private(set) var doseTracker = WatchDoseTracker()

    /// Readings and moods sent from here and what became of them.
    private var entries = WatchEntryState()

    /// A mood the user *just* tapped (1…5). This is a **transient** highlight —
    /// the wrist flashes a checkmark on the tapped level, then returns to the
    /// picker so the next check-in is one tap away. Multi-log: the picker is
    /// always primary; this never locks the day. Cleared by a short timer or by
    /// the next tap.
    private(set) var moodJustLogged: Int?

    /// Today's mood count to show on the wrist ("N today"): the phone's
    /// authoritative `snapshot.moodCountToday` plus the wrist taps it doesn't
    /// yet reflect, so a fresh tap on a day that already had entries shows
    /// immediately (snapshot 2 + 1 tap → 3) and an offline burst reconciles —
    /// without undercounting and without a stale count after midnight.
    var moodCountToday: Int {
        WatchMoodCount.displayedCount(
            snapshotCount: snapshot.moodCountToday,
            pendingTaps: Array(entries.pendingMoodTaps.values),
            snapshotGeneratedAt: snapshot.generatedAt
        )
    }

    /// Drives the transient per-tap flash timer; a new tap supersedes the old.
    private var moodFlashTask: Task<Void, Never>?

    // MARK: - WW/F2,F6 — honest per-action acknowledgement state

    typealias ActionState = WatchActionState

    /// The measurement quick-captures and what the phone said to each
    /// (#365): sending, saved, saved later or not saved.
    var measurementLog: WatchMeasurementLog {
        entries.measurements
    }

    /// The dose a button on the watch face opened the app for (#320). The
    /// views take it up and clear it.
    var requestedChoice: WatchFaceDose?

    private let session: WCSession?
    private let snapshotStore = WatchSnapshotStore()
    private let doseStore = WatchLocalStore.doses
    private let entryStore = WatchLocalStore.entries

    /// The watch app is in front and still wants the phone to load.
    private var wantsFreshData = false
    private var askedForDataAt: Date?
    /// How long an answer to "load now" is current.
    private static let askInterval: TimeInterval = 60

    override init() {
        session = WCSession.isSupported() ? .default : nil
        super.init()
        // #366: start with what was known, not empty. It also tells an
        // account change from a first snapshot after a restart.
        guard let stored = snapshotStore.read() else { return }
        snapshot = stored
        hasReceived = true
        doseTracker = doseStore.read() ?? WatchDoseTracker()
        entries = entryStore.read() ?? WatchEntryState()
        entries.prune(at: Date())
    }

    /// Activates the session once. Called from the app's `init`, so a
    /// background launch without UI is connected as well (1.4).
    func activate() {
        guard let session, session.delegate == nil else { return }
        session.delegate = self
        session.activate()
    }

    /// **1.4 — the `.watchConnectivity` background task.** watchOS wakes the
    /// app to hand over what the phone sent while it was not running. The
    /// session delivers it to the delegate after activation; the task has to
    /// stay open until then, or the launch ends before the snapshot is written
    /// and the complications are reloaded. Bounded, because the background
    /// budget is a few seconds.
    func receivePendingContent() async {
        activate()
        guard let session else { return }
        for _ in 0 ..< 40 {
            if session.activationState == .activated, !session.hasContentPending { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        // The delegate hands each payload to the main actor in a task of its
        // own. One more turn lets the last of those run before the task ends.
        try? await Task.sleep(for: .milliseconds(100))
    }

    /// `true` once the phone can accept writes (signed in — see
    /// `WatchSnapshot.signedIn`/`canLog`). The watch can't sign in itself.
    var signedIn: Bool {
        snapshot.signedIn
    }

    /// The score the user just tapped (transient flash), or `nil` once the
    /// flash has cleared. Used by the picker to flash a checkmark on that row.
    var justLoggedScore: Int? {
        moodJustLogged
    }

    /// The honest state of the MOST-RECENT mood action, or `nil` if none. Drives
    /// the quiet non-blocking footer ("Last: will sync" / "Last: not saved").
    var lastMoodActionState: ActionState? {
        entries.lastMoodActionID.flatMap { entries.moodActions[$0]?.state }
    }

    func markIntake(_ tapped: WatchSnapshot.Dose, status: WatchIntakeStatus) {
        let tappedAt = Date()
        // A dose already taken or skipped on the wrist is never sent twice,
        // and one the phone resolved while the choice was open not at all.
        guard let dose = doseTracker.doseToSend(for: tapped, in: snapshot, now: tappedAt) else { return }
        let action = WatchAction(
            kind: .markIntake(intakeId: dose.id, status: status, at: tappedAt), ownerHash: snapshot.ownerHash,
            dose: dose.medicationID.map { WatchDoseRef(medicationID: $0, slot: dose.scheduledAt) }
        )
        updateDoses {
            $0.record(
                doseID: dose.id, actionID: action.id, status: status, at: tappedAt, snoozeMinutes: snapshot.snoozeMinutes,
                medicationID: dose.medicationID, slot: dose.scheduledAt, dose: dose
            )
        }
        send(action)
    }

    /// "Mark all as taken" for the doses of one time: one take after the other,
    /// each the way a single one goes.
    func markAllTaken(_ doses: [WatchSnapshot.Dose]) {
        doses.forEach { markIntake($0, status: .taken) }
    }

    /// The confirming tap on the watch face (watchOS 27, #320), handled in
    /// the background. It goes the way of a tap in the app, so the face says
    /// "Sending…" until the phone answers and the dose is booked once.
    func takeFromFace(_ face: WatchFaceDose) async {
        if WatchTakeConfirmation.secondTap(on: face, isSignedIn: signedIn) == .take {
            markIntake(face.dose, status: .taken)
            await handOver()
        }
        // Also when the dose was settled meanwhile and nothing was sent.
        reload(WatchWidgetKind.withDoses)
    }

    /// Waits until the system has the action. A launch for one tap ends when
    /// this returns; what is not handed over by then goes with the next one.
    private func handOver() async {
        for _ in 0 ..< 50 where !entries.unsent.isEmpty {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Puts the row of an earlier day's dose away that was not saved, or that
    /// the iPhone never answered.
    func putAway(_ dose: WatchSnapshot.Dose) {
        updateDoses { $0.forget(doseID: dose.id, now: Date()) }
    }

    /// Log a mood from the wrist. Multi-log: every tap mints a NEW durable
    /// action with its own id, increments the optimistic "N today" count, and
    /// flashes a transient checkmark on the tapped level — then returns to the
    /// picker. No day-level lock.
    func logMood(score: Int) {
        let tappedAt = Date()
        sendMood(
            WatchAction(kind: .logMood(score: score, at: tappedAt), ownerHash: snapshot.ownerHash), countedAt: tappedAt
        )
    }

    private func sendMood(_ action: WatchAction, countedAt: Date) {
        guard case let .logMood(score, _) = action.kind else { return }
        // The settled moods before it have nothing left to say.
        entries.moodActions = entries.moodActions.filter { $0.value.state == .pending }
        entries.moodActions[action.id] = WatchEntryState.TrackedAction(action: action, state: .pending)
        entries.lastMoodActionID = action.id
        // Record the tap as a pending DELTA on top of the snapshot count; the
        // displayed "N today" adds the taps the latest snapshot doesn't reflect.
        entries.pendingMoodTaps[action.id] = countedAt
        entryStore.write(entries)
        flashJustLogged(score)
        send(action)
    }

    /// Transient per-tap highlight: show the tapped score for ~1.5 s then clear,
    /// returning the picker to its resting state. A new tap supersedes the timer.
    private func flashJustLogged(_ score: Int) {
        moodJustLogged = score
        moodFlashTask?.cancel()
        moodFlashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.moodJustLogged = nil
        }
    }

    /// Retry the last failed mood log (WW/F6 retry affordance) — the same
    /// mood at the time it was tapped, under a new id (F14).
    func retryMood() {
        guard let id = entries.lastMoodActionID, let last = entries.moodActions[id], last.state == .failed else { return }
        // The failed attempt didn't land, so don't double-count: drop its tap
        // + action first.
        entries.pendingMoodTaps.removeValue(forKey: id)
        entries.moodActions[id] = nil
        let action = last.action.resent()
        // "N today" counts it now; a mood of an earlier day keeps its own time.
        sendMood(action, countedAt: Calendar.current.isDateInToday(action.tappedAt) ? Date() : action.tappedAt)
    }

    /// Quick-capture a manual measurement from the wrist (canonical units,
    /// ``WatchEntryUnits`` / ``WatchBloodPressureEntry``).
    func logMeasurement(_ kind: WatchActionKind) {
        let action = WatchAction(kind: kind, ownerHash: snapshot.ownerHash)
        entries.measurements.record(action)
        entryStore.write(entries)
        send(action)
    }

    /// Send a failed measurement again, at its original time (F14).
    func retryMeasurement(_ id: String) {
        guard let action = entries.measurements.retry(id) else { return }
        entryStore.write(entries)
        send(action)
    }

    // MARK: - Send

    private func send(_ action: WatchAction) {
        guard let session else { return }
        // WW/F5 — buffer until the session is activated, then flush in order.
        guard session.activationState == .activated else {
            entries.unsent.append(action)
            entryStore.write(entries)
            return
        }
        transmit(action)
    }

    private func transmit(_ action: WatchAction) {
        guard let session else { return }
        // **Exactly-once durable delivery.** `transferUserInfo` queues the
        // action and delivers it once, in FIFO order, surviving an unreachable
        // phone + reboots, waking the phone app in the background to process it.
        //
        // We deliberately do NOT use a live `sendMessage` "fast path" with a
        // `transferUserInfo` fallback: `sendMessage`'s error handler can fire
        // even when the message WAS delivered (lost ack), so the fallback would
        // double-deliver — and the phone mints a fresh idempotency key per
        // delivery, which for a medication mark is a double-dose hazard. A
        // single durable transfer removes that window at the source. A med
        // intake / mood log doesn't need sub-second latency; reliability wins.
        session.transferUserInfo(WatchTransport.encode(action: action))
    }

    /// Flush any actions buffered before activation (WW/F5).
    private func flushPendingSends() {
        guard !entries.unsent.isEmpty else { return }
        for action in entries.unsent {
            transmit(action)
        }
        entries.unsent = []
        entryStore.write(entries)
    }

    // MARK: - Fresh data (#366)

    /// The watch app came to the front: the phone is woken and asked to read
    /// from the server. Only a request; no entry ever travels this way.
    func requestFreshData() {
        wantsFreshData = true
        askForDataIfPossible()
    }

    /// The watch app left the front.
    func stopRequestingData() {
        wantsFreshData = false
    }

    private func askForDataIfPossible(now: Date = Date()) {
        guard wantsFreshData, let session, session.activationState == .activated, session.isReachable else { return }
        wantsFreshData = false
        if let askedForDataAt, now.timeIntervalSince(askedForDataAt) < Self.askInterval { return }
        askedForDataAt = now
        // No handlers: the answer is the next snapshot, and a request that
        // gets lost is asked again when the app is opened again.
        session.sendMessage(WatchTransport.refreshRequest(), replyHandler: nil, errorHandler: nil)
    }

    // MARK: - The dose widget follows a tap at once (#366, F8)

    private static let drawnStampKey = "hl.watch.doseWidgetStamp"

    private func updateDoses(_ change: (inout WatchDoseTracker) -> Void) {
        let before = doseTracker
        change(&doseTracker)
        guard doseTracker != before else { return }
        doseStore.write(doseTracker)
        reload(doseKinds(from: (snapshot, before)))
    }

    /// The widgets with a dose in them, when what they say about it changed.
    private func doseKinds(from old: (snapshot: WatchSnapshot, tracker: WatchDoseTracker)?) -> Set<String> {
        let drawn = UserDefaults.standard.object(forKey: Self.drawnStampKey) as? Date
        guard WatchWidgetReload.dosesChanged(from: old, to: (snapshot, doseTracker), drawnStamp: drawn, now: Date()) else { return [] }
        UserDefaults.standard.set(snapshot.generatedAt, forKey: Self.drawnStampKey)
        return WatchWidgetKind.withDoses
    }

    private func reload(_ kinds: Set<String>) {
        for kind in kinds {
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
        }
        // #368: a dose taken or put off moves its card in the Smart Stack.
        if kinds.contains(WatchWidgetKind.doseNow) {
            WidgetCenter.shared.invalidateRelevance(ofKind: WatchWidgetKind.doseNow)
        }
    }

    // MARK: - Apply

    private func apply(_ snapshot: WatchSnapshot, via channel: WatchSnapshotChannel) {
        guard snapshot.replaces(self.snapshot, via: channel) else { return }
        let before = hasReceived ? (snapshot: self.snapshot, tracker: doseTracker) : nil
        // Privacy: what was tapped for one account is not shown in the next.
        let endsAccount = snapshot.endsAccount(of: self.snapshot)
        if endsAccount {
            doseTracker = WatchDoseTracker()
            entries = WatchEntryState()
            doseStore.clear()
            entryStore.clear()
        }
        self.snapshot = snapshot
        hasReceived = true
        // WW/F3 + multi-log reconcile — the phone's `moodCountToday` is the
        // authoritative count, and "N today" is rendered as snapshot + the
        // wrist taps the snapshot doesn't yet reflect. Prune the pending taps
        // this fresh snapshot now reflects (those generated at-or-before the
        // snapshot's `generatedAt`): a snapshot that already includes a tap
        // drops it from the delta (no double-count of an offline burst), and a
        // post-midnight snapshot (newer `generatedAt`, count 0) drops the
        // previous evening's taps so "N today" honestly follows the reset.
        entries.pendingMoodTaps = entries.pendingMoodTaps.filter { $0.value > snapshot.generatedAt }
        // Drop the choices the phone's truth caught up with; one it does not
        // reflect yet survives.
        doseTracker.reconcile(with: snapshot)
        // Persist for the complication + refresh its timeline so the watch
        // face reflects the new next-dose / compliance immediately.
        //
        // Privacy H4 — a cleared (logout) snapshot carries no PHI;
        // treat it as "wipe the local file" so the previous user's medication
        // names / doses / mood / measurement do not persist at rest on the wrist.
        // Either way the complication timelines reload to reflect the empty state.
        if snapshot.isCleared {
            snapshotStore.clear()
        } else {
            snapshotStore.write(snapshot)
            doseStore.write(doseTracker)
            entryStore.write(entries)
        }
        // #366: only the widgets this snapshot changes, each once.
        let changed = WatchWidgetReload.kinds(from: before?.snapshot, to: snapshot).subtracting([WatchWidgetKind.nextDose])
        reload(changed.union(doseKinds(from: endsAccount ? nil : before)))
        // #370: watchOS 11 offers "My rings" by the rings there are; from
        // watchOS 26 on the wearer picks them in the widget's own editor.
        if #unavailable(watchOS 26.0), before?.snapshot.extras?.rings?.map(\.id) != snapshot.extras?.rings?.map(\.id) {
            WidgetCenter.shared.invalidateConfigurationRecommendations()
        }
    }

    /// WW/F2 — apply a phone ack to the matching action's state.
    private func apply(_ ack: WatchAck) {
        let state = ActionState(ack.outcome)

        if entries.moodActions[ack.id] != nil {
            entries.moodActions[ack.id]?.state = state
            if state == .failed {
                // The write didn't land — drop this tap from the pending delta
                // so the "N today" subhead doesn't over-report; the failed
                // footer offers retry. The transient flash clears on its timer.
                entries.pendingMoodTaps.removeValue(forKey: ack.id)
            }
        }

        // A failed intake opens its dose again. The snapshot can have arrived
        // before this answer, so what it already shows is dropped here too.
        updateDoses {
            $0.resolve(ack)
            $0.reconcile(with: snapshot)
        }

        entries.measurements.resolve(ack)
        entryStore.write(entries)
    }
}

extension WatchConnectivityClient: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        // Pick up the last context the phone pushed while the watch app was
        // not running, so the first paint isn't the placeholder. Decode in the
        // nonisolated callback (the dict isn't Sendable) and hop the Sendable
        // `WatchSnapshot` value across.
        let decoded = WatchTransport.decodeSnapshot(session.receivedApplicationContext)
        let activated = activationState == .activated
        Task { @MainActor in
            if let decoded { self.apply(decoded, via: .storedContext) }
            // WW/F5 — drain any taps the user made before activation completed.
            if activated {
                self.flushPendingSends()
                self.askForDataIfPossible()
            }
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveApplicationContext applicationContext: [String: Any]
    ) {
        guard let snapshot = WatchTransport.decodeSnapshot(applicationContext) else { return }
        Task { @MainActor in self.apply(snapshot, via: .context) }
    }

    nonisolated func sessionReachabilityDidChange(_: WCSession) {
        Task { @MainActor in self.askForDataIfPossible() }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        // #366 — a changed dose on the fast lane.
        if let snapshot = WatchTransport.decodeSnapshot(userInfo) {
            Task { @MainActor in self.apply(snapshot, via: .faceUpdate) }
            return
        }
        // WW/F2 — the phone's per-action acknowledgement arrives here (durable).
        guard let ack = WatchTransport.decodeAck(userInfo) else { return }
        Task { @MainActor in self.apply(ack) }
    }
}
