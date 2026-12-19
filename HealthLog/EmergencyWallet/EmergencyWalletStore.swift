import Foundation
import Observation

/// The emergency card in Apple Wallet (#193, server 1.50.0).
///
/// The server makes and signs the pass; the app only adds it on a tap,
/// keeps an installed one current and offers to remove a withdrawn one. It
/// renders `emergencyCard.wallet.apple` as sent, for the record on screen.
/// Without the `profile.emergency-card-apple-wallet` features key it asks for
/// nothing and shows nothing, so an installation against an older server is
/// exactly as before.
@MainActor
@Observable
public final class EmergencyWalletStore {
    /// A line the card shows after a tap that did not end in the add sheet.
    public enum Notice: Equatable, Sendable {
        /// Offline, a server error or bytes PassKit refused.
        case downloadFailed
        /// 503 `signer_unavailable`: try again later.
        case signerUnavailable
    }

    /// The one question about a withdrawn pass (HIG: always ask before
    /// removing a pass).
    public struct RemovalPrompt: Equatable, Sendable, Identifiable {
        public let passTypeIdentifier: String
        public let serialNumber: String
        public var id: String {
            serialNumber
        }
    }

    public private(set) var presentation: EmergencyWalletPolicy.Presentation = .hidden
    /// The pass as Wallet holds it; `nil` when it is not in Wallet.
    public private(set) var installed: InstalledWalletPass?
    public private(set) var isWorking = false
    public var notice: Notice?
    /// Drives PassKit's add sheet.
    public var preparedAdd: PreparedWalletPass?
    public var removalPrompt: RemovalPrompt?
    /// The relay dialog a tap on a `relay_off` action opens (by `relayAction`).
    public var relayDialog: RelayDialog?

    /// "Wallet needs the push relay": the admin's version opens the web card
    /// to switch it on, everyone else's only asks them to ask the admin.
    public struct RelayDialog: Equatable, Sendable, Identifiable {
        public let action: EmergencyWalletApple.RelayAction
        /// Where "Turn on" leads: `createPath` on the instance.
        public let webURL: URL?
        public var id: String {
            action.rawValue
        }

        /// The admin's dialog with "Turn on"; an unknown action gets the
        /// one-button version, never a button that does nothing.
        public var offersTurnOn: Bool {
            action == .enable && webURL != nil
        }
    }

    @ObservationIgnored private let transport: EmergencyWalletTransport
    @ObservationIgnored private let library: EmergencyWalletLibrary
    @ObservationIgnored private let ledger: EmergencyWalletLedger
    @ObservationIgnored private let featureOpen: @MainActor () -> Bool
    @ObservationIgnored private let stateOpen: @MainActor () -> Bool
    @ObservationIgnored private var lastApple: EmergencyWalletApple?
    @ObservationIgnored private var rereadTask: Task<Void, Never>?
    @ObservationIgnored private let record: @MainActor () -> EmergencyWalletRecord
    @ObservationIgnored private let recordID: @MainActor () -> String?
    /// Bumped whenever the record on screen changes or the account leaves.
    @ObservationIgnored private var scopeGeneration = 0
    /// The record the card on screen was read for; `nil` while it shows nothing.
    @ObservationIgnored private var presentedScope: Scope?
    @ObservationIgnored private let origin: @MainActor () -> URL?
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let sleep: @Sendable (TimeInterval) async -> Void
    @ObservationIgnored private var inFlight: Task<Void, Never>?
    /// The record the run in flight started for.
    @ObservationIgnored private var inFlightScope: Scope?
    @ObservationIgnored private var retryTask: Task<Void, Never>?

    public init(
        transport: EmergencyWalletTransport,
        library: EmergencyWalletLibrary,
        ledger: EmergencyWalletLedger = EmergencyWalletLedger(),
        featureOpen: @escaping @MainActor () -> Bool = { ServerFeatureKeys.isOpen(.emergencyCardAppleWallet) },
        stateOpen: @escaping @MainActor () -> Bool = { ServerFeatureKeys.isOpen(.emergencyCardAppleWalletState) },
        record: @escaping @MainActor () -> EmergencyWalletRecord,
        recordID: @escaping @MainActor () -> String? = { nil },
        origin: @escaping @MainActor () -> URL?,
        now: @escaping @MainActor () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.transport = transport
        self.library = library
        self.ledger = ledger
        self.featureOpen = featureOpen
        self.stateOpen = stateOpen
        self.record = record
        self.recordID = recordID
        self.origin = origin
        self.now = now
        self.sleep = sleep
    }

    public var canAddPasses: Bool {
        library.canAddPasses
    }

    // MARK: - The record a run belongs to

    /// The card hangs on one record: the caller's own or a managed profile.
    /// Every run notes the record it started for and drops its answer when
    /// another one is on screen by the time the server replied: the pass of
    /// one person must never land on the card of another.
    private struct Scope: Equatable {
        let generation: Int
        let record: EmergencyWalletRecord
        let recordID: String?
    }

    private var scope: Scope {
        Scope(generation: scopeGeneration, record: record(), recordID: recordID())
    }

    // MARK: - Status and keeping the pass current

    /// Reads the status and keeps an installed pass current. Called when the
    /// card appears, on app foreground and after a sync. One at a time: a
    /// second call for the same record joins the first; one for another
    /// record replaces it.
    public func refresh() async {
        let current = scope
        if let inFlight, inFlightScope == current {
            await inFlight.value
            return
        }
        inFlight?.cancel()
        let task = Task { await self.performRefresh() }
        inFlight = task
        inFlightScope = current
        await task.value
        // A record change in between already put a newer run here.
        if inFlight == task { inFlight = nil }
    }

    private func performRefresh() async {
        guard featureOpen() else {
            presentation = .hidden
            installed = nil
            presentedScope = nil
            return
        }
        let started = scope
        // A card still showing another record does not stand while its own
        // answer is on the way.
        if presentedScope != nil, presentedScope != started { resetCard() }
        let apple: EmergencyWalletApple?
        do {
            apple = try await transport.status(for: started.record)
        } catch {
            // A failed read keeps what the card showed: the server said nothing new.
            return
        }
        guard started == scope else { return }
        apply(apple)
        await keepCurrent(for: started)
    }

    private func apply(_ apple: EmergencyWalletApple?) {
        lastApple = apple
        presentedScope = scope
        presentation = EmergencyWalletPolicy.presentation(
            apple: apple,
            featureOpen: featureOpen(),
            stateOpen: stateOpen(),
            origin: origin()
        )
        if gate == .relayNotReady {
            scheduleReread()
        } else {
            rereadTask?.cancel()
            rereadTask = nil
        }
        if case let .pass(pass, typeIdentifier, _, _) = presentation {
            installed = library.installedPass(typeIdentifier: typeIdentifier, serialNumber: pass.serialNumber)
        } else {
            installed = nil
        }
    }

    private func keepCurrent(for started: Scope) async {
        guard case let .pass(pass, typeIdentifier, _, _) = presentation else { return }
        if let notBefore = ledger.retryNotBefore, now() < notBefore { return }
        let decision = EmergencyWalletPolicy.sync(
            pass: pass,
            installed: installed != nil,
            storedChangedAt: ledger.contentChangedAt(serial: pass.serialNumber),
            askedRemoval: ledger.askedRemoval(serial: pass.serialNumber)
        )
        // A version Wallet refused is not downloaded again on every
        // foreground: once more after ``refusedReplaceRetryInterval``, and at
        // once when the server names a newer version.
        let refusedRecently = ledger.replaceRefused(
            serial: pass.serialNumber,
            contentChangedAt: pass.contentChangedAt,
            now: now(),
            within: Self.refusedReplaceRetryInterval
        )
        if decision.replace, !refusedRecently {
            guard await replace(pass, for: started) else { return }
        }
        guard started == scope else { return }
        if decision.askRemoval, installed != nil {
            removalPrompt = RemovalPrompt(passTypeIdentifier: typeIdentifier, serialNumber: pass.serialNumber)
        }
    }

    /// How long a version Wallet refused to take is left alone.
    public nonisolated static let refusedReplaceRetryInterval: TimeInterval = 24 * 60 * 60

    /// Downloads the current version and replaces the installed pass.
    /// `false` when the pass turned out to be gone on the server, or when
    /// another record came on screen meanwhile (the bytes are dropped).
    private func replace(_ pass: EmergencyWalletPass, for started: Scope) async -> Bool {
        let answer: EmergencyWalletPassDownload
        do {
            answer = try await transport.downloadPass(path: pass.downloadPath)
        } catch {
            // Offline or a server error: the next foreground tries again.
            return true
        }
        guard started == scope else { return false }
        switch answer {
        case let .pass(data, _):
            ledger.setRetryNotBefore(nil)
            if (try? library.replace(with: data)) == true {
                ledger.recordInstalled(serial: pass.serialNumber, contentChangedAt: pass.contentChangedAt)
            } else {
                // PassKit said no (or could not read the bytes). Remembered
                // for this version, or every refresh would download it again.
                ledger.recordReplaceRefused(
                    serial: pass.serialNumber,
                    contentChangedAt: pass.contentChangedAt,
                    at: now()
                )
            }
            return true
        case let .signerUnavailable(retryAfter):
            scheduleRetry(after: retryAfter)
            return true
        case .gone:
            await passGone(pass, for: started)
            return false
        }
    }

    /// 404: the record has no pass on the server any more. Its bookkeeping
    /// goes, and the card shows the server's answer again. The pass in Wallet
    /// stays: removing it is the person's call.
    private func passGone(_ pass: EmergencyWalletPass, for started: Scope) async {
        ledger.forget(serial: pass.serialNumber)
        do {
            let apple = try await transport.status(for: started.record)
            guard started == scope else { return }
            apply(apple)
        } catch {
            // Keep the card as it was; the next refresh reads again.
        }
    }

    /// Keep the installed pass and ask again after `Retry-After`: on the next
    /// foreground past it, or while the app stays open.
    private func scheduleRetry(after seconds: TimeInterval) {
        ledger.setRetryNotBefore(now().addingTimeInterval(seconds))
        retryTask?.cancel()
        let sleep = sleep
        retryTask = Task { [weak self] in
            await sleep(seconds)
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    // MARK: - Add, on a tap only

    /// The tap on "Add to Apple Wallet": download with the account's token
    /// and hand the bytes to PassKit's add sheet. The bytes are not kept.
    ///
    /// Always for the record on screen: a card still read for another record
    /// is read again first, and bytes that arrive after the record changed
    /// are dropped.
    public func addTapped() async {
        // Needs a real server or provider: in the demo, a short notice.
        guard !DemoNotice.intercept() else { return }
        let started = scope
        if presentedScope != started {
            await refresh()
            guard started == scope, presentedScope == started else { return }
        }
        guard case let .pass(pass, _, _, gate) = presentation, !isWorking else { return }
        guard gate == .open else {
            gatedActionTapped()
            return
        }
        isWorking = true
        defer { if started == scope { isWorking = false } }
        notice = nil
        do {
            let answer = try await transport.downloadPass(path: pass.downloadPath)
            guard started == scope else { return }
            switch answer {
            case let .pass(data, _):
                preparedAdd = try library.prepare(data, summary: pass)
            case let .signerUnavailable(retryAfter):
                notice = .signerUnavailable
                ledger.setRetryNotBefore(now().addingTimeInterval(retryAfter))
            case .gone:
                await passGone(pass, for: started)
            }
        } catch {
            guard started == scope else { return }
            notice = .downloadFailed
        }
    }

    /// PassKit's sheet closed. Remembers the version only when the pass is
    /// now in Wallet (the person may have cancelled).
    public func addSheetFinished() {
        guard let prepared = preparedAdd else { return }
        preparedAdd = nil
        guard case let .pass(pass, typeIdentifier, _, _) = presentation,
              pass.serialNumber == prepared.summary.serialNumber else { return }
        installed = library.installedPass(typeIdentifier: typeIdentifier, serialNumber: pass.serialNumber)
        if installed != nil {
            ledger.recordInstalled(serial: pass.serialNumber, contentChangedAt: prepared.summary.contentChangedAt)
        }
    }

    // MARK: - Relay gate

    /// The gate of the card's action as the server resolved it.
    public var gate: EmergencyWalletPolicy.ActionGate {
        switch presentation {
        case .hidden: .open
        case let .createOnWeb(_, gate, _): gate
        case let .pass(_, _, _, gate): gate
        }
    }

    /// A tap on the action while the relay that would sign is off: the dialog
    /// by `relayAction`. `relay_not_ready` shows the action disabled, so a tap
    /// does nothing there.
    public func gatedActionTapped() {
        guard case let .relayOff(action, _) = gate else { return }
        let url = lastApple.flatMap { EmergencyWalletPolicy.createURL(origin: origin(), path: $0.createPath) }
        relayDialog = RelayDialog(action: action, webURL: url)
    }

    /// "Not now" or "Close": the caller said no. Recorded on the server
    /// (per person, idempotent) unless it already knows; from then on the
    /// card prompts nothing unasked, the action stays.
    public func relayDialogDeclined() async {
        relayDialog = nil
        guard case let .relayOff(_, dismissed) = gate, !dismissed else { return }
        let started = scope
        do {
            try await transport.dismissRelayHint()
        } catch {
            // Not recorded: the hint line stays and the next "no" tries again.
            return
        }
        guard started == scope else { return }
        if let apple = lastApple {
            apply(apple.withRelayHintDismissed())
        }
    }

    /// "Turn on": the switch is cookie-only, so the web card takes over.
    /// Not a "no": nothing is recorded.
    public func relayDialogTurnOn() -> URL? {
        defer { relayDialog = nil }
        return relayDialog?.webURL
    }

    /// `relay_not_ready` turns into `available` within about a minute of the
    /// relay being switched on: read again once while the app stays open,
    /// then on the next foreground. Re-armed only after the state moved on.
    private func scheduleReread() {
        guard rereadTask == nil else { return }
        let sleep = sleep
        rereadTask = Task { [weak self] in
            await sleep(EmergencyWalletRepository.defaultRetryAfter)
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    // MARK: - Sign-out

    /// Sign-out: the card, its pending questions and timers, and the ledger
    /// (serial, `contentChangedAt`, removal answer, `retryNotBefore`) belong
    /// to the leaving account. The pass in Wallet stays: that is Apple's
    /// library and removing it is the person's call.
    public func clearOnLogout() {
        clearOnRecordChange()
        ledger.clearOnLogout()
    }

    /// Another record came on screen (a managed profile chosen or left): the
    /// card, its pending questions and its timers belong to the record that
    /// left, and a run still under way must not answer for the new one. The
    /// ledger stays: it is kept per pass, and the caller's own pass is still
    /// theirs when they come back.
    public func clearOnRecordChange() {
        scopeGeneration &+= 1
        inFlight?.cancel()
        inFlight = nil
        retryTask?.cancel()
        retryTask = nil
        resetCard()
    }

    /// Empties the card and what hangs on it; runs and the ledger are left.
    private func resetCard() {
        rereadTask?.cancel()
        rereadTask = nil
        lastApple = nil
        presentedScope = nil
        presentation = .hidden
        installed = nil
        isWorking = false
        notice = nil
        preparedAdd = nil
        removalPrompt = nil
        relayDialog = nil
    }

    // MARK: - Withdrawn pass

    /// The answer to "Remove the withdrawn card from Wallet?". Either answer
    /// counts: the question is asked once.
    public func answerRemoval(remove: Bool) {
        guard let prompt = removalPrompt else { return }
        removalPrompt = nil
        ledger.recordAskedRemoval(serial: prompt.serialNumber)
        guard remove else { return }
        library.remove(typeIdentifier: prompt.passTypeIdentifier, serialNumber: prompt.serialNumber)
        installed = library.installedPass(typeIdentifier: prompt.passTypeIdentifier, serialNumber: prompt.serialNumber)
    }
}

public extension EmergencyWalletStore {
    // MARK: - The "ready for Wallet" push (#193, HealthLog#1587)

    /// Where a tap on `EMERGENCY_CARD_WALLET_READY` lands.
    enum ReadyPushOutcome: Equatable, Sendable {
        /// The pass is live and downloaded: the card presents PassKit's sheet.
        case addSheet
        /// The pass is already in Wallet: open it there (`passURL`).
        case viewInWallet(URL?)
        /// Anything else: the emergency card as it stands, no error.
        case openCard
    }

    /// The tap: read `/api/auth/me` again; a live pass of an `available`
    /// card goes straight to the add sheet, an installed one opens in
    /// Wallet. Withdrawn, unavailable, 404 or 503 open the card in its
    /// current state, with no notice: a tap is never a no to the server.
    /// The push is the person's own, so only their own record is read.
    func readyPushTapped() async -> ReadyPushOutcome {
        guard featureOpen(), record() == .owner, !isWorking else { return .openCard }
        let started = scope
        isWorking = true
        defer { if started == scope { isWorking = false } }
        let apple: EmergencyWalletApple?
        do {
            apple = try await transport.status(for: .owner)
        } catch {
            return .openCard
        }
        guard started == scope else { return .openCard }
        apply(apple)
        guard apple?.state == .available, case let .pass(pass, _, _, _) = presentation, pass.state == .live else {
            return .openCard
        }
        if let installed { return .viewInWallet(installed.passURL) }
        do {
            let answer = try await transport.downloadPass(path: pass.downloadPath)
            guard started == scope else { return .openCard }
            switch answer {
            case let .pass(data, _):
                preparedAdd = try library.prepare(data, summary: pass)
                return .addSheet
            case .signerUnavailable:
                return .openCard
            case .gone:
                await passGone(pass, for: started)
                return .openCard
            }
        } catch {
            return .openCard
        }
    }

    /// The swipe-away, reported once per person on the server. A failure is
    /// left alone: the server may send the push once more, nothing else.
    func readyPushDismissed() async {
        guard featureOpen() else { return }
        try? await transport.dismissReadyPush()
    }
}
