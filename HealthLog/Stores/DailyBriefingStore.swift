import Foundation
import Observation

/// SWR-backed store for the Daily Briefing surface.
///
/// **Background:** Until v0.4.0 the Insights screen bound `DailyBriefingHero`
/// to `InsightsStore.briefing → comprehensive.dailyBriefing`. The production
/// `/api/insights/comprehensive` route does **not** emit `dailyBriefing` —
/// it ships on `/api/insights/generate` only. The hero strip therefore never
/// painted real data; the top user-quoted gap.
///
/// **This store** owns the briefing surface end-to-end:
/// - Reads through `GET /api/insights/generate` (`load()`), which never
///   generates inline (M1, bughunt 6). While the server warms a briefing out
///   of band (`revalidating`) the store asks again a few times, then stops.
/// - SWR cache TTL 24h, keyed by the profile day.
/// - Generating is an explicit request only (`refresh()`, `POST` with
///   `force=true`), offered by the empty state.
/// - `refreshIfStale()` re-reads after a day change in the profile zone and on
///   a return to the foreground (M2).
///
/// Mirrors `DashboardStore`'s SWR-aware shape (`isShowingStaleCache`,
/// `lastUpdatedAt`) so UI cards can badge stale data.
@MainActor
@Observable
public final class DailyBriefingStore {
    public private(set) var response: AIInsightResponse?
    /// The last `GET` read with its honesty signals (M1). `nil` before the
    /// first read or after an explicit generation replaced it.
    public private(set) var read: DailyBriefingRead?
    /// `true` while an explicit generation runs.
    public private(set) var isGenerating: Bool = false
    public private(set) var isLoading: Bool = false
    public private(set) var error: HLError?
    public private(set) var isShowingStaleCache: Bool = false
    /// Wall-clock when the visible payload was last refreshed.
    public private(set) var lastUpdatedAt: Date?

    private let repo: InsightsRepository
    private let swr: SWRCoordinator?

    /// Closure the store calls before any briefing fetch — must return true
    /// to proceed. Mirrors `InsightsStore.consentGate` so the AppContainer
    /// can wire `AIConsentStore` + active provider without DailyBriefingStore
    /// knowing about either. Default `nil` (no gate) keeps unit tests
    /// building. **Per Apple Guideline 5.1.2(i) (Nov 2025) and PA9 RC5:
    /// any off-device LLM call MUST consult this gate before transmitting
    /// health data.** Previously the briefing endpoint bypassed consent
    /// entirely — that hole is closed in v0.5.0+.
    public var consentGate: (@MainActor () -> Bool)?

    /// **The `briefing` capability** (`/api/auth/me` `ai`).
    /// While it is unavailable the server refuses `insights/generate`, so the
    /// store asks for nothing and drops any briefing it still holds (a cached
    /// one included). `nil` (unit tests) reads as available.
    public var briefingAvailable: (@MainActor () -> Bool)?

    /// **v1.16.x** — best-effort fetch of the briefing slot on
    /// `GET /api/dashboard/snapshot`. Injected as a closure (AppContainer
    /// wires `DashboardRepository.snapshotBriefing`) so the store stays
    /// decoupled from the dashboard repo and unit tests can stub it. NOT
    /// consent-gated: the route is a read-only lift of the pre-generated
    /// cache — no LLM is reachable, no health data leaves the account.
    public var snapshotFetch: (@Sendable () async throws -> DashboardSnapshotBriefing?)?

    /// **BH-final-diff M4** — the profile (server) IANA timezone the briefing
    /// day-anchor buckets on. The dashboard + compliance day keys already
    /// migrated off a hardcoded `Europe/Berlin` onto the profile TZ
    /// (`MedicationDayKey.string(timeZone:)`); the briefing was left on Berlin,
    /// so a US-Pacific user's briefing rolled over at Berlin midnight (their
    /// mid-afternoon). Wired by `AppContainer` (resolves `settingsStore`'s
    /// profile TZ). Default `.current` keeps existing unit-test call-sites
    /// byte-unchanged.
    public var profileTimeZoneProvider: @Sendable () -> TimeZone = { .current }

    /// The briefing day-anchor in the profile TZ — the SWR cache-key
    /// discriminator that rolls the cached briefing over at the profile day
    /// boundary (consistent with dashboard/compliance).
    private func briefingDayKey() -> String {
        MedicationDayKey.string(for: now(), timeZone: profileTimeZoneProvider())
    }

    /// Last successfully fetched snapshot briefing slot. Drives the
    /// `briefingStale` ("Stand HH:MM") + `no-provider` (deterministic
    /// fallback, never a spinner) render branches via ``snapshotRenderPolicy``.
    public private(set) var snapshotBriefing: DashboardSnapshotBriefing?

    /// Waits between the bounded re-reads while the server warms a briefing.
    /// Two minutes in all, enough for the 108 s of #1499, then the store stops.
    public var revalidationDelays: [Duration] = [.seconds(10), .seconds(20), .seconds(30), .seconds(60)]
    /// Injected so tests do not wait for real.
    public var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// The clock for ``refreshIfStale(minimumInterval:)``.
    public var now: @Sendable () -> Date = { Date() }

    /// The profile day the visible read belongs to.
    private var loadedDayKey: String?
    /// When the last read landed.
    private var lastReadAt: Date?
    private var pollTask: Task<Void, Never>?
    /// HealthLog#1499: the re-reads ran their whole schedule and the server
    /// still warmed nothing the card can show. The empty state then offers
    /// generating instead of "preparing", and no appearance starts the
    /// schedule again until the next load.
    private(set) var pollBudgetSpent = false
    /// The briefing surfaces on screen right now.
    private var visibleSurfaces = 0
    /// When ``refreshIfStale(minimumInterval:)`` last asked, answered or not.
    private var lastStaleCheckAt: Date?
    /// Moves with every clear. A read or a generation that began before it
    /// asked for the account that left: its answer writes nothing. A
    /// generation runs for minutes, long enough for the next sign-in.
    @ObservationIgnored private var generation: UInt64 = 0

    public init(repo: InsightsRepository, swr: SWRCoordinator? = nil) {
        self.repo = repo
        self.swr = swr
    }

    /// True if the consent-gate has been wired AND consents the call.
    /// When the gate is nil we permit the call (back-compat for tests).
    private func isConsentGateOpen() -> Bool {
        guard let consentGate else { return true }
        return consentGate()
    }

    /// `false` → the briefing capability is off: clear what is
    /// shown and skip the generate call.
    private func admitsBriefing() -> Bool {
        guard briefingAvailable?() ?? true else {
            response = nil
            isShowingStaleCache = false
            return false
        }
        return true
    }

    /// Refreshes ``snapshotBriefing`` from the injected `snapshotFetch`.
    /// Best-effort + additive: a failed read keeps the last known slot and
    /// never surfaces an error — the generate-path response stays the
    /// authoritative briefing source; the snapshot only adds the
    /// stale/no-provider honesty signals.
    public func loadSnapshotBriefing() async {
        guard let snapshotFetch else { return }
        let started = generation
        do {
            if let slot = try await snapshotFetch(), started == generation {
                snapshotBriefing = slot
            }
        } catch {
            HLLog.ui.info("DailyBriefingStore snapshot briefing fetch failed — keeping last slot")
        }
    }

    /// First-paint / tab-open load. Uses SWR when wired: cache-first emit then
    /// revalidate. Falls back to direct fetch when `swr` is nil (unit tests).
    ///
    /// - Parameter force: revalidate past the SWR TTL (pull-to-refresh, a
    ///   return to the foreground). The read is cheap and generates nothing.
    public func load(force: Bool = false) async {
        // The snapshot read is independent of the AI-consent gate (read-only,
        // no LLM server-side) — fetch it even when the generate-call is gated
        // so the stale/no-provider render branches stay honest.
        // See `MedicationsStore.load`. Declared before the first
        // suspension point: `.empty` raises `isLoading` and only a terminal
        // emission lowered it, so a cancelled stream stranded it for the life of
        // the process. The consent-gated and direct-fetch returns below settle
        // the flag harmlessly — it is not raised on either path.
        let started = generation
        defer {
            // After a clear the flag belongs to the next account's own read.
            if started == generation {
                if isLoading {
                    StoreEffectDiagnostics.recordRefusal(.loadInterrupted, store: .dailyBriefing)
                }
                isLoading = false
            }
        }
        await loadSnapshotBriefing()
        guard started == generation else { return }
        guard admitsBriefing() else {
            HLLog.ui.info("DailyBriefingStore.load: briefing capability unavailable — skipped")
            return
        }
        guard isConsentGateOpen() else {
            HLLog.ui.info("DailyBriefingStore.load gated by AI consent — skipped")
            return
        }
        let day = briefingDayKey()
        dropReadOfAnotherDay(than: day)
        guard let swr else {
            await loadDirect()
            guard started == generation else { return }
            followUpIfRevalidating()
            return
        }
        let repo = repo
        var servedUnsettledCache = false
        // AUD-6 Critical #1 / BH-final-diff M4 — PROFILE-TZ-day-anchored key so a
        // new calendar day (in the user's server-profile zone) is a structural
        // cache miss (yesterday's briefing no longer served all of today).
        // Mirrors the dashboard/compliance day keys (profile TZ, not Berlin).
        for await state in await swr.observe(
            .dailyBriefing(day: day),
            decoding: DailyBriefingRead.self,
            forceRevalidate: force,
            fetch: { try await repo.readBriefing() }
        ) {
            guard started == generation else { return }
            show(state, day: day)
            servedUnsettledCache = Self.isUnsettledCache(state) ?? servedUnsettledCache
        }
        guard started == generation else { return }
        if servedUnsettledCache, !force {
            await readOnce()
        }
        guard started == generation else { return }
        followUpIfRevalidating()
    }

    /// Puts one emission of the cache-first read on screen.
    private func show(_ state: SWRState<DailyBriefingRead>, day: String) {
        switch state {
        case .empty:
            isLoading = true
            error = nil
        case let .cached(value, _):
            adopt(value, day: day)
            isShowingStaleCache = true
            isLoading = false
        case let .fresh(value):
            adopt(value, day: day)
            isShowingStaleCache = false
            isLoading = false
            error = nil
        case let .failed(err, lastKnown):
            if let lastKnown {
                adopt(lastKnown, day: day)
                isShowingStaleCache = true
            }
            isLoading = false
            error = err
        }
    }

    /// Whether the cache answered with a read the card cannot show, or one
    /// still warming: no answer for the day. A withheld one is
    /// (HealthLog#1499). `nil` when the emission says nothing about it.
    private static func isUnsettledCache(_ state: SWRState<DailyBriefingRead>) -> Bool? {
        switch state {
        case let .cached(value, _): !value.isWithheld && (value.revalidating || !value.isRenderable)
        case .fresh: false
        case .empty, .failed: nil
        }
    }

    /// M2: re-read when the profile day changed or the last read is older than
    /// `minimumInterval`. Called on a return to the foreground and by the
    /// surfaces' `.task`, so a process that stayed in memory overnight never
    /// shows yesterday's briefing.
    public func refreshIfStale(minimumInterval: TimeInterval = 15 * 60) async {
        let dayChanged = loadedDayKey != nil && loadedDayKey != briefingDayKey()
        // #204: measured from the last attempt too. An account whose
        // briefing is gated (no consent, capability off) never lands a read,
        // so every appearance used to count as aged and read the snapshot.
        let last = [lastReadAt, lastStaleCheckAt].compactMap(\.self).max()
        let aged = last.map { now().timeIntervalSince($0) >= minimumInterval } ?? true
        guard dayChanged || aged else { return }
        lastStaleCheckAt = now()
        // A renewal may follow a warm-up again.
        pollBudgetSpent = false
        await load(force: true)
    }

    /// Explicit user-initiated generation, the only path that runs the
    /// generating `POST` (with `force=true`). The empty state offers it. When
    /// the request outlives the app's timeout the server keeps generating, so
    /// the store falls back to the bounded re-reads instead of giving up.
    public func refresh() async {
        guard admitsBriefing() else {
            HLLog.ui.info("DailyBriefingStore.refresh: briefing capability unavailable — skipped")
            return
        }
        guard isConsentGateOpen() else {
            HLLog.ui.info("DailyBriefingStore.refresh gated by AI consent — skipped")
            return
        }
        guard !isGenerating else { return }
        pollBudgetSpent = false
        isGenerating = true
        isLoading = true
        error = nil
        let started = generation
        defer {
            if started == generation {
                isLoading = false
                isGenerating = false
            }
        }
        do {
            let fresh = try await repo.generateBriefing(force: true)
            guard started == generation else { return }
            let generated = DailyBriefingRead(insights: fresh)
            adopt(generated, day: briefingDayKey())
            isShowingStaleCache = false
            await swr?.writeThrough(.dailyBriefing(day: briefingDayKey()), value: generated)
        } catch let err as HLError {
            guard started == generation else { return }
            error = err
            if Self.serverMayStillBeGenerating(err) { startRevalidationPolling() }
        } catch {
            guard started == generation else { return }
            self.error = .unknown(String(describing: error))
        }
    }

    private func loadDirect() async {
        isLoading = true
        error = nil
        let started = generation
        defer { if started == generation { isLoading = false } }
        await readOnce()
    }

    /// One `GET`, adopted and written through. Errors keep the visible read.
    private func readOnce() async {
        let started = generation
        do {
            let fresh = try await repo.readBriefing()
            guard started == generation else { return }
            adopt(fresh, day: briefingDayKey())
            isShowingStaleCache = false
            error = nil
            await swr?.writeThrough(.dailyBriefing(day: briefingDayKey()), value: fresh)
        } catch {
            guard started == generation else { return }
            self.error = error as? HLError ?? .unknown(String(describing: error))
        }
    }

    private func adopt(_ value: DailyBriefingRead, day: String) {
        read = value
        response = value.insights
        lastUpdatedAt = now()
        lastReadAt = now()
        loadedDayKey = day
    }

    /// M2: a new profile day. Yesterday's read is not today's briefing.
    private func dropReadOfAnotherDay(than day: String) {
        guard let loadedDayKey, loadedDayKey != day else { return }
        pollTask?.cancel()
        pollTask = nil
        pollBudgetSpent = false
        read = nil
        response = nil
        isShowingStaleCache = false
    }

    /// The server is warming a briefing and none is here yet: ask again a few
    /// times. Never more than ``revalidationDelays`` reads per start.
    private func followUpIfRevalidating() {
        guard let read, read.awaitsBriefing, !pollBudgetSpent else { return }
        startRevalidationPolling()
    }

    private func startRevalidationPolling() {
        guard pollTask == nil else { return }
        let delays = revalidationDelays
        let sleep = sleep
        let started = generation
        pollTask = Task { [weak self] in
            for delay in delays {
                do { try await sleep(delay) } catch { break }
                // #204: only while a briefing surface is on screen. The
                // next appearance picks the warm-up up again.
                guard let self, !Task.isCancelled, visibleSurfaces > 0 else { break }
                await readOnce()
                // Only while the server still warms one: a read the card
                // cannot show and nothing on the way ends in the empty state,
                // a withheld briefing is the answer (HealthLog#1499).
                guard let read, read.awaitsBriefing, !read.generationFailed else { break }
            }
            // After a clear `pollTask` is the next account's.
            guard let self, started == generation else { return }
            pollTask = nil
            if !Task.isCancelled, visibleSurfaces > 0, read?.awaitsBriefing == true, read?.generationFailed == false {
                pollBudgetSpent = true
            }
        }
    }

    /// A briefing surface came on screen: a warm-up the server announced is
    /// followed again.
    public func surfaceAppeared() {
        visibleSurfaces += 1
        followUpIfRevalidating()
    }

    /// A briefing surface left the screen. With none left the re-reads stop
    /// before their next request.
    public func surfaceDisappeared() {
        visibleSurfaces = max(0, visibleSurfaces - 1)
    }

    /// Waits for a running poll (tests).
    func awaitRevalidation() async {
        await pollTask?.value
    }

    /// A timeout or a dropped connection says nothing about the server: it
    /// carries on and writes its cache. A refusal (429, 4xx) does say.
    private static func serverMayStillBeGenerating(_ error: HLError) -> Bool {
        switch error {
        case .network(.timeout), .network(.connectionLost), .offline: true
        default: false
        }
    }

    public func clearOnLogout() {
        generation &+= 1
        isLoading = false
        isGenerating = false
        pollTask?.cancel()
        pollTask = nil
        pollBudgetSpent = false
        read = nil
        loadedDayKey = nil
        lastReadAt = nil
        lastStaleCheckAt = nil
        visibleSurfaces = 0
        response = nil
        error = nil
        lastUpdatedAt = nil
        isShowingStaleCache = false
        snapshotBriefing = nil
    }
}

// MARK: - Convenience accessors

public extension DailyBriefingStore {
    /// Daily briefing block — `nil` when the server has no briefing yet.
    ///
    /// **v1.16.x:** falls back to the snapshot-delivered
    /// briefing (fresh `ready` OR `briefingStale: true` last-good text) when
    /// the generate-path response carries none, so the hero paints the last
    /// generated prose instead of a preparing/empty state.
    var briefing: DailyBriefing? {
        response?.dailyBriefing ?? snapshotBriefing?.deliverableBriefing
    }

    /// Canonical render policy for the snapshot briefing slot — `nil` until a
    /// snapshot was fetched (surfaces then keep their pre-v1.16 behaviour).
    var snapshotRenderPolicy: DashboardBriefingRenderPolicy? {
        snapshotBriefing?.renderPolicy
    }

    /// The `briefingStale: true` honesty pair — the LAST generated briefing
    /// plus its generation instant. Non-nil ONLY when the surface is actually
    /// rendering stale snapshot prose (no fresh generate-path briefing in
    /// front of it), so the "Stand HH:MM" caption never mislabels fresh text.
    var staleBriefingAsOf: Date? {
        guard response?.dailyBriefing == nil,
              case let .prose(_, asOf, true) = snapshotBriefing?.renderPolicy else { return nil }
        return asOf
    }

    /// `true` when the server says no AI provider is configured anywhere
    /// (`briefingState: "no-provider"`) and no stale text was delivered —
    /// the surface renders the deterministic fallback prose (b155 A3
    /// period-narrative / Statistik-Mode path), NEVER a preparing state.
    var isServerBriefingUnavailable: Bool {
        snapshotRenderPolicy == .deterministicFallback
    }

    /// #1499 / M1: what the surface says when there is no briefing text.
    /// `nil` while text is there, before the first read, and for an account
    /// without any AI provider (the labelled period review stands in there).
    var emptyState: DailyBriefingEmptyState? {
        guard paragraphContent == nil, let read else { return nil }
        if isGenerating { return .preparing }
        if read.hasProvider == false { return nil }
        if read.briefingOmittedReason == "ungrounded" { return .withheld }
        if read.generationFailed { return .failed(failureClass: read.generationFailureClass) }
        if read.revalidating, !pollBudgetSpent { return .preparing }
        return DailyBriefingEmptyState.none
    }

    /// `true` when no AI provider exists anywhere, by the read or the snapshot.
    var hasNoProvider: Bool {
        read?.hasProvider == false || isServerBriefingUnavailable
    }

    /// AI summary — the 2-3 sentence overview.
    var summary: String? {
        let s = response?.summary?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (s?.isEmpty == false) ? s : nil
    }

    /// Paragraph content for the briefing surface — uses the strict
    /// `dailyBriefing.paragraph` when emitted, falls back to the AI
    /// `summary` because production `/api/insights/generate` routes
    /// through `insightResultSchema` today (no dailyBriefing slot).
    var paragraphContent: String? {
        DailyBriefingRead.renderableText(briefing: briefing, summary: response?.summary)
    }

    /// True iff we render the summary-fallback rather than the strict
    /// daily-briefing payload. UI surfaces an honest source-badge.
    var isUsingSummaryFallback: Bool {
        briefing == nil && summary != nil
    }

    var providerLabel: String? {
        response?.providerLabel
    }

    /// Severity-sorted recommendations from the generate-endpoint payload.
    var sortedRecommendations: [Recommendation] {
        guard let response else { return [] }
        return response.recommendations.sorted { lhs, rhs in
            lhs.severity.sortRank > rhs.severity.sortRank
        }
    }
}
