import Foundation
import Observation

/// `@Observable` wrapper over ``DailyDigestRepository`` backing the dashboard
/// `TodayHeroCard`. Renders the server-authoritative ``DailyDigest`` verbatim —
/// it recomputes nothing and warms no AI on load.
///
/// **Presentation contract (mirrors the web `TodayHero` state machine).**
/// ``presentation`` collapses the raw (digest / loading / error) triple into the
/// four states the hero paints:
///   - `.loading` — first cold load, no digest yet → the no-layout-shift
///     skeleton;
///   - `.data(digest)` — a present, non-degrade digest → the hero;
///   - `.hidden` — the calm degrade (score + rail + briefing all empty) OR an
///     absent digest (404 / gated off) → render NOTHING (the tile strip below
///     carries the first-run empty state);
///   - `.error(err)` — first load failed with no cached digest → a retry card.
///   - `.morning(morning, digest)` — server 1.50 (#203): a server that lists
///     `daily.morning` answered both reads; the morning read stands in the
///     hero's place; the digest gives the score ring beside the sentence and
///     the rows of "To do today". Without the key, or when the
///     morning read is refused, the four states above are exactly as before.
/// A background-refresh failure never blanks a good hero: the last-good digest
/// stays until a fresh success replaces it.
@MainActor
@Observable
public final class DailyDigestStore {
    public private(set) var digest: DailyDigest?
    /// Server 1.50 (#203): the morning read, when the server offers it.
    /// Shown only together with a digest (its score ring stands beside the
    /// sentence, its facts and rail fill the third card, "To do today");
    /// without one Home stays on the digest's own read.
    public private(set) var morning: DailyMorning? {
        didSet { onMorningDidChange?(morning) }
    }

    /// Runs with every morning read (#379: the ring widgets).
    @ObservationIgnored var onMorningDidChange: (@MainActor (DailyMorning?) -> Void)?
    public private(set) var isLoading: Bool = false
    public private(set) var hasLoadedOnce: Bool = false
    public private(set) var error: HLError?
    /// True while a coach check-in keep / let-go mutation is in flight, so the
    /// card's action buttons can disable to block a double-tap.
    public private(set) var coachActionInFlight: Bool = false

    private let repo: DailyDigestRepository

    /// M2 (bughunt 6): the profile zone whose midnight retires a digest. The
    /// shared box mirrors the server profile's zone.
    public var profileTimeZoneProvider: @Sendable () -> TimeZone = { ProfileTimeZoneBox.shared.current }
    /// The clock for ``refreshIfStale(minimumInterval:)``.
    public var now: @Sendable () -> Date = { Date() }
    /// The profile day the visible digest was read on.
    public private(set) var loadedDayKey: String?
    /// Runs after every read, answered or not (#366: the watch's rings).
    @ObservationIgnored public var onDidLoad: (@MainActor () -> Void)?
    /// When the last successful read landed.
    private var lastLoadedAt: Date?
    /// A capability change arrived while a read was in flight.
    private var reloadAfterFlight = false
    /// Moves with every clear. A read that began before it asked for the
    /// account, or the record, that left: its answer writes nothing.
    @ObservationIgnored private var generation: UInt64 = 0

    /// Server 1.50 (#203): the asks taken off the card before the server
    /// confirmed it, by `itemKey`. A row leaves the moment its action is
    /// tapped and comes back when the write fails.
    public private(set) var heldAskKeys: Set<String> = []
    /// The held asks whose write went through: the next read that starts
    /// after it hands them back to the server's list.
    @ObservationIgnored private var settledAskKeys: Set<String> = []
    /// An ask led somewhere else; Home reads again when it is back.
    @ObservationIgnored private var askWasOpened = false

    /// Whether the server lists ``ServerFeatureKey/dailyMorning`` (the
    /// remembered `/api/version` keys). Against 1.49 the morning is never
    /// asked for and Home is exactly as before.
    public var morningOffered: @Sendable () -> Bool = { ServerFeatureKeys.isOpen(.dailyMorning) }

    /// Whether the server lists ``ServerFeatureKey/bloodPressureWeek``. An
    /// offer without the key would open a sheet whose save must fail.
    public var bloodPressureWeekOffered: @Sendable () -> Bool = { ServerFeatureKeys.isOpen(.bloodPressureWeek) }

    /// Rows of "To do today" put off on this device ("Später"), by row
    /// identity, with the moment each comes back. Held over a restart in the
    /// user defaults (``toDoHoldsKey``) and cleared at sign-out.
    public private(set) var toDoHolds: [String: Date] = [:]
    @ObservationIgnored private let defaults: UserDefaults

    /// Where ``toDoHolds`` are kept.
    public nonisolated static let toDoHoldsKey = "hl.today.toDoHolds"

    public init(repo: DailyDigestRepository, defaults: UserDefaults = .standard) {
        self.repo = repo
        self.defaults = defaults
        toDoHolds = Self.readHolds(defaults)
    }

    private func dayKey() -> String {
        MedicationDayKey.string(for: now(), timeZone: profileTimeZoneProvider())
    }

    /// Whether what Home shows was read on the current profile day.
    var isReadToday: Bool {
        loadedDayKey == dayKey()
    }

    /// M2: the hero used to load exactly once per process, so an app that
    /// stayed in memory overnight showed yesterday's sentence, score and hints.
    /// On a day change in the profile zone yesterday's digest is dropped (the
    /// skeleton shows, never yesterday's text); otherwise a read older than
    /// `minimumInterval` is renewed in place. Called on a return to the
    /// foreground and from the hero's `.task`.
    public func refreshIfStale(minimumInterval: TimeInterval = 5 * 60) async {
        if let loadedDayKey, loadedDayKey != dayKey() {
            digest = nil
            morning = nil
            hasLoadedOnce = false
            heldAskKeys = []
            settledAskKeys = []
            await load()
            return
        }
        let aged = lastLoadedAt.map { now().timeIntervalSince($0) >= minimumInterval } ?? true
        guard digest == nil || aged else { return }
        await load()
    }

    /// The four hero states (see type doc). Not `Equatable` — the view switches
    /// on it directly and `HLError` carries no cheap equality.
    public enum Presentation {
        case loading
        case data(DailyDigest)
        /// Server 1.50: the morning read with the digest whose ring and rows
        /// it shows.
        case morning(DailyMorning, DailyDigest)
        case hidden
        case error(HLError)
    }

    public var presentation: Presentation {
        if let digest {
            // The morning always has a sentence, so it stands even where the
            // digest alone would be the calm degrade.
            if let morning { return .morning(morning, digest) }
            return digest.isEmptyDegrade ? .hidden : .data(digest)
        }
        if !hasLoadedOnce, isLoading { return .loading }
        // No digest to show: any load error surfaces the retry card. (A background-
        // refresh failure that had a cached digest never reaches here — `load()`
        // preserves the last-good `digest`, so the `if let digest` branch wins.)
        if let error { return .error(error) }
        return .hidden
    }

    /// Fetch the digest. Single-flighted (a concurrent call while one is in
    /// flight is a no-op) so the cold-launch `.task` + a scenePhase refresh
    /// never double-fetch. On a `nil` result (gated off / absent) the store
    /// clears to the hidden state; on error the last-good digest is preserved.
    public func load() async {
        if isLoading { return }
        let started = generation
        await loadOnce()
        // Server features read while the read above was in flight (sign-in):
        // it asked with the old ones, so it goes once more.
        while started == generation, reloadAfterFlight {
            reloadAfterFlight = false
            await loadOnce()
        }
    }

    /// The server's features changed (read after a sign-in, a server or
    /// account change, or a stale foreground): the morning may be offered now
    /// (or no longer). Reads again, and when a read is in flight, once more
    /// right after it, since that one asked with the old features.
    public func reloadAfterCapabilityChange() async {
        guard isLoading else {
            await load()
            return
        }
        reloadAfterFlight = true
    }

    private func loadOnce() async {
        let started = generation
        isLoading = true
        defer {
            // After a clear these belong to the next account's own read.
            if started == generation {
                isLoading = false
                hasLoadedOnce = true
                onDidLoad?()
            }
        }
        // The two reads run side by side, as on the web's server render.
        async let morningRead = readMorning()
        // Only a read that starts after a write can show what it changed.
        let settled = settledAskKeys
        do {
            let result = try await repo.fetch()
            guard started == generation else { return }
            digest = result
            heldAskKeys.subtract(settled)
            settledAskKeys.subtract(settled)
            error = nil
            loadedDayKey = dayKey()
            lastLoadedAt = now()
        } catch {
            guard started == generation else { return }
            self.error = error as? HLError ?? .unknown(String(describing: error))
        }
        let read = await morningRead
        guard started == generation else { return }
        switch read {
        case let .read(read): morning = read
        case .closed: morning = nil
        // A failed read keeps the last good morning, like the digest.
        case .failed: break
        }
    }

    /// What one morning read gave.
    private enum MorningRead {
        /// The server answered: the morning, or `nil` when it refused the route.
        case read(DailyMorning?)
        /// The server does not offer the morning.
        case closed
        case failed
    }

    private func readMorning() async -> MorningRead {
        guard morningOffered() else { return .closed }
        do {
            return try await .read(repo.fetchMorning())
        } catch {
            return .failed
        }
    }

    public func refresh() async {
        await load()
    }

    /// Dismiss an observational rail item. Optimistically removes the card, then
    /// calls the endpoint; a failure reloads so the true server state wins.
    public func dismiss(itemKey: String) async {
        guard let current = digest else { return }
        let pruned = current.worthALook.filter { $0.itemKey != itemKey }
        digest = current.withWorthALook(pruned)
        do {
            try await repo.dismiss(itemKey: itemKey)
        } catch {
            await load()
        }
    }

    /// Coach check-in **keep** — re-arm the plan, then reload so the card
    /// leaves the rail (the server drops it once re-armed).
    public func coachCheckinKeep(planId: String) async {
        await runCoachAction { try await self.repo.coachCheckinKeep(planId: planId) }
    }

    /// Coach check-in **let-go** — retire the plan, then reload.
    public func coachCheckinLetGo(planId: String) async {
        await runCoachAction { try await self.repo.coachCheckinLetGo(planId: planId) }
    }

    /// Replaces the holds and writes them through.
    func setToDoHolds(_ holds: [String: Date]) {
        toDoHolds = holds
        if holds.isEmpty {
            defaults.removeObject(forKey: Self.toDoHoldsKey)
        } else {
            defaults.set(holds.mapValues(\.timeIntervalSince1970), forKey: Self.toDoHoldsKey)
        }
    }

    public func clearOnLogout() {
        generation &+= 1
        reloadAfterFlight = false
        toDoHolds = [:]
        defaults.removeObject(forKey: Self.toDoHoldsKey)
        digest = nil
        morning = nil
        error = nil
        isLoading = false
        hasLoadedOnce = false
        coachActionInFlight = false
        loadedDayKey = nil
        lastLoadedAt = nil
        heldAskKeys = []
        settledAskKeys = []
        askWasOpened = false
    }

    // MARK: - Asks (server 1.50, #203)

    /// The asks as the server delivered them, in its order, without the rows
    /// an action just took off the card and without the offer of a week the
    /// server cannot start. Never sorted, folded or added to.
    public var shownAsks: [DailyAsk] {
        guard let asks = digest?.asks, !asks.isEmpty else { return [] }
        return asks.filter { ask in
            !heldAskKeys.contains(ask.itemKey)
                && (ask.kindToken != .bloodPressureWeekOffer || bloodPressureWeekOffered())
        }
    }

    /// Runs the write of an ask's action. The row leaves at once; when
    /// `write` reports a failure it comes back and nothing is read. After a
    /// success the digest is read again and the server's list stands.
    @discardableResult
    public func settleAsk(itemKey: String, write: () async -> Bool) async -> Bool {
        heldAskKeys.insert(itemKey)
        guard await write() else {
            heldAskKeys.remove(itemKey)
            return false
        }
        settledAskKeys.insert(itemKey)
        await reloadAfterCapabilityChange()
        return true
    }

    /// `ask.later:<dismissKey>`: the ask set aside for the rest of the local
    /// day through the dismiss ledger (`POST /api/daily/digest/dismiss`).
    @discardableResult
    public func askLater(itemKey: String, dismissKey: String) async -> Bool {
        await settleAsk(itemKey: itemKey) {
            do {
                try await self.repo.dismiss(itemKey: dismissKey)
                return true
            } catch {
                return false
            }
        }
    }

    /// An ask's action led to another page or sheet: the digest is read
    /// again once Home is back (``reloadIfAskWasOpened()``).
    public func noteAskOpened() {
        askWasOpened = true
    }

    /// Reads the digest again after an ask was opened; nothing otherwise, so
    /// a plain return to Home sends no request.
    public func reloadIfAskWasOpened() async {
        guard askWasOpened else { return }
        askWasOpened = false
        await reloadAfterCapabilityChange()
    }

    // MARK: - Private

    private func runCoachAction(_ mutation: () async throws -> Void) async {
        if coachActionInFlight { return }
        coachActionInFlight = true
        defer { coachActionInFlight = false }
        do {
            try await mutation()
        } catch {
            // Swallow the mutation error — the reload below re-reads the true
            // plan state, so a transient failure just leaves the card in place.
        }
        await load()
    }
}

private extension DailyDigest {
    /// A copy with a pruned rail — used for the optimistic dismiss so the card
    /// disappears immediately while the endpoint call is in flight.
    func withWorthALook(_ items: [DailyPriorityItem]) -> DailyDigest {
        DailyDigest(
            generatedAt: generatedAt,
            phase: phase,
            sleepPending: sleepPending,
            score: score,
            topSignal: topSignal,
            briefingLead: briefingLead,
            line: line,
            worthALook: items,
            ai: ai,
            lead: deliversLead ? .delivered(resolvedLead) : .absent,
            signalLine: deliversSignalLine ? .delivered(signalLine) : .absent,
            today: today,
            restMode: restMode,
            languages: languages,
            asks: asks
        )
    }
}
