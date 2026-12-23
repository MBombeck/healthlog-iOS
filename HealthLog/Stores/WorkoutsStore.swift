import Foundation
import Observation

/// `@Observable` wrapper over `WorkoutsRepository`. Drives the Workouts
/// surface in the consuming screens (More → Workouts and the Insights
/// Workouts page).
///
/// **State semantics:**
///   - `workouts` — the canonical list, after server-side
///     `pickCanonicalWorkoutRows()` dedup, accumulated page by page.
///   - `meta` — the envelope of the most recent page (total / limit /
///     offset / dropped). `meta.total` is the server's count of canonical
///     rows for the active filter, not the page size.
///   - `isLoading` — true while the first page is in flight.
///   - `isLoadingMore` — true while a follow-up page is in flight.
///   - `error` — last first-page failure; survives across a successful
///     refresh-from-stale (the repo returns stale on error) so the UI
///     can surface "showing cached" + the failure both.
///   - `loadMoreError` — last follow-up-page failure. Blocks further
///     automatic page loads until `retryNextPage()`.
///
/// **Paging:** `load()` fetches page one and resets paging;
/// `loadNextPage()` appends `GET /api/workouts?offset=<next>` until the
/// server's `meta.total` is reached. The server dedups over the whole
/// filtered set and slices afterwards (`src/lib/workouts/list-read.ts`),
/// so `offset` counts canonical rows and pages never overlap by design;
/// every page is merged into the held rows by its window in the server
/// order (`WorkoutPageMerge`), so a row that moved between two page reads
/// is neither duplicated nor kept after it was deleted, and a background
/// revalidation never truncates a scrolled list.
@MainActor
@Observable
public final class WorkoutsStore {
    public private(set) var workouts: [WorkoutListEntryDTO] = []
    public private(set) var meta: WorkoutListResponseDTO.Meta?
    public private(set) var isLoading: Bool = false
    public private(set) var error: HLError?
    public private(set) var isLoadingMore: Bool = false
    public private(set) var loadMoreError: HLError?

    public private(set) var currentLimit: Int = 50
    /// Offset of the next page to request (canonical rows received so far).
    public private(set) var currentOffset: Int = 0
    public private(set) var currentSportType: String?

    // MARK: - Server 1.50 vocabulary and summary (#203)

    /// `sports` of the last first page that carried it: the account's sports
    /// over the whole history, most frequent first. nil until a server with
    /// `workouts.list-vocabulary` answered.
    public private(set) var sports: [WorkoutSportCount]?
    /// `sources` of the last first page that carried it.
    public private(set) var sources: [String]?
    /// The person's summary choice (`lists.workouts`), nil until read.
    public private(set) var summaryLayout: WorkoutsSummaryLayout?
    /// This month's figures for the summary, nil until read.
    public private(set) var monthSummary: ActivityCalendarSummary?

    /// Set when the server answered a follow-up page with no rows although
    /// `meta.total` promised more (the total shrank under us). Stops paging
    /// instead of asking for the same empty slice forever.
    @ObservationIgnored private var pagingExhausted = false
    /// Bumped by every page-one load. A follow-up page that lands after a
    /// refresh or filter change belongs to the old list and is discarded.
    @ObservationIgnored private var generation = 0
    /// A follow-up page reported a different `meta.total` than the page
    /// before it: rows moved while paging.
    @ObservationIgnored private var totalDrifted = false
    /// The end-of-list check of page one ran; not repeated until the next
    /// load or revalidation, so a churning total cannot loop.
    @ObservationIgnored private var settled = false
    @ObservationIgnored private var isRevalidating = false

    // MARK: - Detail surface

    /// Last-loaded rich detail (per workout id). Survives a refresh of
    /// the list so the detail screen can paint cache-first.
    public private(set) var detail: WorkoutListEntryDTO?
    /// The heart-rate curve of the last resolved detail, bound to the
    /// workout it belongs to. nil while the fetch is in flight or when no
    /// source returned anything (no auth, no samples, Withings/Manual source).
    ///
    /// The curve lives in this shared store, so it is keyed: a curve that was
    /// resolved for workout A must never paint on workout B's page, not for a
    /// frame and not after B's own load failed. Read it through
    /// ``hrCurve(for:)``.
    public private(set) var detailHRCurve: WorkoutHRCurve?
    /// The full-resolution samples of ``detailHRCurve``, whatever workout it
    /// belongs to. Kept for the callers that only ask "is there a curve".
    public var detailHRSeries: [WorkoutHRSample]? {
        detailHRCurve?.samples
    }

    /// Bumped by every `loadDetail`. A detail load that lands after a newer
    /// one started belongs to the page the user already left.
    @ObservationIgnored private var detailGeneration = 0
    public private(set) var detailLoading: Bool = false
    public private(set) var detailError: HLError?
    /// Why the last delete failed, worded for the page; nil after a success.
    public private(set) var deleteError: String?

    private let repo: WorkoutsRepository
    private let hkDetail: HealthKitWorkoutDetailServicing?

    /// Appear-revalidation freshness gate (60s TTL, matching the
    /// repo-level SWR window). Lets the list re-validate the partial-then-stale
    /// case on re-entry instead of only reloading when empty.
    @ObservationIgnored private var revalidationGate = RevalidationGate(ttl: 60)

    /// Wall clock for the appear-revalidation window (injectable for tests).
    @ObservationIgnored private let now: @Sendable () -> Date
    /// The remembered `/api/version` keys (``ServerFeatureKeys``), injectable
    /// for tests.
    @ObservationIgnored private let featureKeys: @Sendable () -> String?
    /// Bumped by every summary read and by logout: an answer that lands
    /// after a newer read (or after sign-out) is dropped.
    @ObservationIgnored private var summaryGeneration = 0

    public init(
        repo: WorkoutsRepository,
        hkDetail: HealthKitWorkoutDetailServicing? = nil,
        now: @escaping @Sendable () -> Date = Date.init,
        featureKeys: @escaping @Sendable () -> String? = {
            UserDefaults.standard.string(forKey: ServerFeatureKeys.defaultsKey)
        }
    ) {
        self.repo = repo
        self.hkDetail = hkDetail
        self.now = now
        self.featureKeys = featureKeys
    }

    /// Loads the first page and resets paging. Defaults match the server's
    /// defaults (limit=50). The `sportType` filter is sticky on the store.
    public func load(limit: Int? = nil) async {
        if let limit { currentLimit = limit }
        generation += 1
        let token = generation
        isLoading = true
        isLoadingMore = false
        isRevalidating = false
        error = nil
        defer { if token == generation { isLoading = false } }
        do {
            let response = try await fetchPage(offset: 0)
            guard token == generation else { return }
            workouts = Self.uniqued(response.workouts)
            meta = response.meta
            takeVocabulary(response)
            currentOffset = response.workouts.count
            pagingExhausted = false
            totalDrifted = false
            settled = false
            loadMoreError = nil
            revalidationGate.markLoaded(now: now())
        } catch {
            guard token == generation else { return }
            self.error = Self.mapped(error)
        }
    }

    /// Pull-to-refresh: starts again from page one with the current
    /// (sticky) sport filter.
    public func refresh() async {
        await load(limit: currentLimit)
    }

    /// Changes the sticky sport filter and reloads from page one. The rows
    /// of the old filter are dropped at once so the two lists never mix.
    public func setSportType(_ sportType: String?) async {
        guard sportType != currentSportType else { return }
        currentSportType = sportType
        workouts = []
        meta = nil
        currentOffset = 0
        await load()
    }

    /// True while a page is due: rows beyond the offset, or (once) a check
    /// of page one when the drain ended out of step with `meta.total`.
    public var hasMorePages: Bool {
        guard let meta, !pagingExhausted else { return false }
        if currentOffset < meta.total { return true }
        return needsSettle(meta.total)
    }

    /// Appends the next page when one is due. Safe to call from every
    /// appear event: a page already in flight, a pending first-page load,
    /// a reached total or an unacknowledged page error all make it a no-op.
    public func loadNextPage() async {
        guard hasMorePages, let meta, !isLoading, !isLoadingMore, !isRevalidating,
              loadMoreError == nil else { return }
        let token = generation
        isLoadingMore = true
        defer { if token == generation { isLoadingMore = false } }
        do {
            if currentOffset >= meta.total {
                settled = true
                try await mergeFirstPage(token: token, bypassFreshCache: true)
            } else {
                try await fetchFollowingPages(token: token)
            }
        } catch {
            guard token == generation, !Self.isCancellation(error) else { return }
            loadMoreError = Self.mapped(error)
        }
    }

    /// The retry affordance at the end of the list after a failed page.
    public func retryNextPage() async {
        loadMoreError = nil
        await loadNextPage()
    }

    /// The end was reached but the rows and the total disagree, or the total
    /// moved while paging: a row may have been skipped or deleted behind us.
    private func needsSettle(_ total: Int) -> Bool {
        !settled && (workouts.count != total || totalDrifted)
    }

    /// Fetches the next page. While held rows lie beyond the offset (a tail
    /// marked for re-fetch after a revalidation), keeps going in the same call
    /// until the offset has passed them, so one scroll to the end re-syncs.
    private func fetchFollowingPages(token: Int) async throws {
        var rounds = 0
        repeat {
            let offset = currentOffset
            let response = try await fetchPage(offset: offset)
            guard token == generation else { return }
            if let total = meta?.total, total != response.meta.total { totalDrifted = true }
            workouts = WorkoutPageMerge.merge(workouts, page: response.workouts, offset: offset, limit: currentLimit)
            meta = response.meta
            currentOffset = offset + response.workouts.count
            if response.workouts.isEmpty { pagingExhausted = true }
            revalidationGate.markLoaded(now: now())
            rounds += 1
        } while currentOffset < workouts.count && hasMorePages && rounds < Self.maxPagesPerCall
    }

    /// Re-reads page one and merges it into the held rows (replace, insert,
    /// remove inside the page-one window); later pages stay. See
    /// `WorkoutPageMerge.offsetAfterFirstPage` for where paging continues.
    private func mergeFirstPage(token: Int, bypassFreshCache: Bool) async throws {
        let heldBefore = workouts.count
        let offsetBefore = currentOffset
        let totalBefore = meta?.total ?? 0
        let response = try await fetchPage(offset: 0, bypassFreshCache: bypassFreshCache)
        guard token == generation else { return }
        workouts = WorkoutPageMerge.merge(workouts, page: response.workouts, offset: 0, limit: currentLimit)
        meta = response.meta
        takeVocabulary(response)
        currentOffset = WorkoutPageMerge.offsetAfterFirstPage(
            heldBefore: heldBefore,
            offsetBefore: offsetBefore,
            totalBefore: totalBefore,
            heldAfter: workouts.count,
            pageCount: response.workouts.count,
            newTotal: response.meta.total
        )
        pagingExhausted = false
        totalDrifted = false
        revalidationGate.markLoaded(now: now())
    }

    private func fetchPage(offset: Int, bypassFreshCache: Bool = false) async throws -> WorkoutListResponseDTO {
        try await repo.list(
            limit: currentLimit,
            offset: offset,
            since: nil,
            until: nil,
            sportType: currentSportType,
            bypassFreshCache: bypassFreshCache
        )
    }

    /// Test seam: the 1.50 vocabulary and summary as a server left them, so
    /// the logout suite can prove they go with the account.
    func seedServer150ForTesting(
        sports: [WorkoutSportCount],
        sources: [String],
        layout: WorkoutsSummaryLayout,
        month: ActivityCalendarSummary
    ) {
        self.sports = sports
        self.sources = sources
        summaryLayout = layout
        monthSummary = month
    }

    /// The vocabulary comes with a first page only; a page without it (an
    /// older server) leaves the held one alone.
    private func takeVocabulary(_ response: WorkoutListResponseDTO) {
        if let sports = response.sports { self.sports = sports }
        if let sources = response.sources { self.sources = sources }
    }

    private var featureKeysValue: String? {
        featureKeys()
    }

    private static func uniqued(_ rows: [WorkoutListEntryDTO]) -> [WorkoutListEntryDTO] {
        var seen = Set<String>()
        return rows.filter { seen.insert($0.id).inserted }
    }

    private static func mapped(_ error: Error) -> HLError {
        (error as? HLError) ?? .unknown(String(describing: error))
    }

    /// A page task torn down with its row (the footer scrolled away) is not
    /// a failure the user has to acknowledge; the next appear asks again.
    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError || Task.isCancelled { return true }
        if case .canceled = error as? HLError { return true }
        return (error as? URLError)?.code == .cancelled
    }

    /// Upper bound for one re-sync pass (200 rows per page max → 10 000 rows).
    private static let maxPagesPerCall = 50

    /// Appear-revalidation entry point. A cold (empty) list loads page
    /// one. Once the freshness window elapsed, page one is re-read and MERGED
    /// into the held rows: the list the user scrolled through is never
    /// cut back to the first page, new or deleted workouts inside page one are
    /// applied, and a change further down marks the tail for re-fetch on the
    /// next scroll. A rapid re-appear inside the window is a no-op.
    public func revalidateIfStale() async {
        if workouts.isEmpty {
            await load()
            return
        }
        guard revalidationGate.isStale(now: now()), !isLoading, !isLoadingMore, !isRevalidating else { return }
        let token = generation
        isRevalidating = true
        defer { if token == generation { isRevalidating = false } }
        settled = false
        do {
            try await mergeFirstPage(token: token, bypassFreshCache: false)
        } catch {
            guard token == generation, !Self.isCancellation(error) else { return }
            self.error = Self.mapped(error)
        }
    }

    /// Loads the rich detail envelope from
    /// `GET /api/workouts/{id}` and, in parallel, fetches the HR-time-
    /// series from HealthKit when the workout's start/end window is
    /// known. Both arms are best-effort: the server detail surfaces
    /// `detailError` on failure; the HR fetch silently keeps the chart
    /// hidden when HK is unauthorised or empty.
    public func loadDetail(id: String) async {
        detailGeneration += 1
        let token = detailGeneration
        // Another workout's curve goes the moment this one is asked for, so a
        // failing or slow load can never leave it standing on this page.
        if detailHRCurve?.workoutID != id { detailHRCurve = nil }
        detailLoading = true
        detailError = nil
        defer { if token == detailGeneration { detailLoading = false } }
        do {
            let dto = try await repo.workout(id: id)
            guard token == detailGeneration, !Task.isCancelled else { return }
            detail = dto
            // Resolve the HR curve by source priority (raw server samples → local
            // HK fetch → server-resolved `hrSeries`); see `resolveDetailHRSeries`.
            let series = await resolveDetailHRSeries(dto)
            guard token == detailGeneration, !Task.isCancelled else { return }
            detailHRCurve = series.map { WorkoutHRCurve(workoutID: id, samples: $0) }
        } catch {
            guard token == detailGeneration, !Self.isCancellation(error) else { return }
            detailError = Self.mapped(error)
        }
    }

    /// The heart-rate curve for `workoutID`, or nil when the held curve
    /// belongs to another workout (or there is none).
    public func hrCurve(for workoutID: String) -> WorkoutHRCurve? {
        guard let curve = detailHRCurve, curve.workoutID == workoutID else { return nil }
        return curve
    }

    /// Resolve the detail HR curve by source priority (7.8):
    ///   1. Server `WorkoutSamples` — the raw per-sample stream (highest
    ///      fidelity, source-agnostic).
    ///   2. Local HealthKit fetch — Apple-Watch-recorded workouts, when the
    ///      start/end window is known and HK returns a non-empty series.
    ///   3. Server-resolved `hrSeries` — the bucketed curve (stored samples or
    ///      pulse-window reconstruction). The only path that paints a curve for
    ///      provider workouts (WHOOP / Strava / Fitbit) that never landed in
    ///      HealthKit on this device.
    ///   4. nil — the view hides the chart (avg/max already live in the grid).
    private func resolveDetailHRSeries(_ dto: WorkoutListEntryDTO) async -> [WorkoutHRSample]? {
        if let serverSeries = Self.hrSeries(from: dto.samples), !serverSeries.isEmpty {
            return serverSeries
        }
        // Kick the HK fetch only when both ends of the window are known. List-only
        // rows carry only `startedAt`, so a missing `endedAt` skips HK entirely.
        if let start = dto.startedAt, let end = dto.endedAt, let hk = hkDetail {
            let series = await hk.heartRateSeries(from: start, to: end)
            if !series.isEmpty { return series }
        }
        return Self.hrSeries(from: dto.hrSeries, startedAt: dto.startedAt)
    }

    /// Map the server `WorkoutSamples` blob into the chart's
    /// `WorkoutHRSample` shape, keeping only entries that carry a heart-rate
    /// reading. Returns nil when no HR-bearing samples exist so the caller can
    /// fall back to the local HK fetch.
    static func hrSeries(from samples: WorkoutSamplesDTO?) -> [WorkoutHRSample]? {
        guard let samples else { return nil }
        let mapped = samples.samples.compactMap { sample -> WorkoutHRSample? in
            guard let hr = sample.hr, hr > 0 else { return nil }
            return WorkoutHRSample(timestamp: sample.t, bpm: hr)
        }
        return mapped.isEmpty ? nil : mapped
    }

    /// **7.8** — map the server-resolved, bucketed `hrSeries` into the chart's
    /// `WorkoutHRSample` shape. Each bucket's `tSec` is elapsed seconds from the
    /// workout start, so the wall-clock timestamp is `startedAt + tSec` and the
    /// plotted bpm is the bucket `mean`. Returns nil when the workout has no
    /// start (can't anchor the elapsed axis) or the series is empty.
    static func hrSeries(from series: WorkoutHrSeriesDTO?, startedAt: Date?) -> [WorkoutHRSample]? {
        guard let series, let start = startedAt else { return nil }
        let mapped = series.points.compactMap { point -> WorkoutHRSample? in
            guard point.mean > 0 else { return nil }
            return WorkoutHRSample(
                timestamp: start.addingTimeInterval(TimeInterval(point.tSec)),
                bpm: point.mean
            )
        }
        return mapped.isEmpty ? nil : mapped
    }

    // MARK: - Delete (server 1.51, #217)

    /// Deletes one workout after the question on its page. The row leaves
    /// the list and the page's detail goes; on a failure the message lands
    /// in ``deleteError`` and nothing is removed.
    @discardableResult
    public func delete(id: String) async -> Bool {
        deleteError = nil
        do {
            try await repo.deleteWorkout(id: id)
        } catch {
            guard !Self.isCancellation(error) else { return false }
            deleteError = WorkoutsRepository.isSyncedSourceRefusal(error)
                ? String(localized: "workouts.delete.unsupported")
                : HLError.userFacingText(for: error)
            return false
        }
        workouts.removeAll { $0.id == id }
        if detail?.id == id { detail = nil }
        if detailHRCurve?.workoutID == id { detailHRCurve = nil }
        return true
    }

    public func clearOnLogout() {
        deleteError = nil
        workouts = []
        meta = nil
        error = nil
        loadMoreError = nil
        isLoadingMore = false
        pagingExhausted = false
        totalDrifted = false
        settled = false
        isRevalidating = false
        generation += 1
        currentOffset = 0
        currentSportType = nil
        sports = nil
        sources = nil
        summaryLayout = nil
        monthSummary = nil
        summaryGeneration += 1
        detail = nil
        detailHRCurve = nil
        detailError = nil
        detailGeneration += 1
    }
}

// MARK: - Server 1.50: sport filter and summary

public extension WorkoutsStore {
    /// Whether `key` is among the server's remembered feature keys.
    func isOpen(_ key: ServerFeatureKey) -> Bool {
        ServerFeatureKeys.isOpen(key, in: featureKeysValue)
    }

    /// The sports the filter offers, most frequent first, from the server's
    /// vocabulary, never from the loaded rows. Empty without
    /// `workouts.list-vocabulary` or with a single sport (nothing to choose),
    /// unless a filter is in force and must stay removable.
    var sportFilterOptions: [WorkoutSportCount] {
        guard isOpen(.workoutsListVocabulary), let sports else { return [] }
        return sports.count > 1 || currentSportType != nil ? sports : []
    }

    /// The sources the workouts come from, as the server lists them. Empty
    /// without `workouts.list-vocabulary`.
    var listSources: [String] {
        guard isOpen(.workoutsListVocabulary) else { return [] }
        return sources ?? []
    }

    /// Both summary keys listed: the page may read and write the summary.
    var summaryContractOpen: Bool {
        isOpen(.workoutsSummaryLayout) && isOpen(.activityCalendarChange)
    }

    /// The summary on top of the page: contract open, the person did not
    /// turn it off, and the month has a measure to show.
    var shownSummary: (measure: WorkoutsSummaryLayout.Measure, figure: ActivityCalendarSummary.Comparison?)? {
        guard summaryContractOpen, let monthSummary else { return nil }
        let layout = summaryLayout ?? .default
        guard layout.summary, let measure = layout.shownMeasure(available: monthSummary.available) else { return nil }
        return (measure, monthSummary.summary.comparison(measure))
    }

    /// Reads the person's choice and this month's figures. Without both keys
    /// nothing is asked and nothing is held, as before 1.50.
    func loadSummary() async {
        summaryGeneration += 1
        let token = summaryGeneration
        guard summaryContractOpen else {
            summaryLayout = nil
            monthSummary = nil
            return
        }
        async let layout = try? repo.workoutsSummaryLayout()
        async let month = try? repo.activityMonthSummary()
        let (readLayout, readMonth) = await (layout, month)
        guard token == summaryGeneration else { return }
        if let readLayout { summaryLayout = readLayout }
        if let readMonth { monthSummary = readMonth }
    }

    /// Turns the summary on or off and saves it for the web too.
    func setSummaryShown(_ shown: Bool) async {
        let current = summaryLayout ?? .default
        guard current.summary != shown else { return }
        await save(
            WorkoutsSummaryLayout(summary: shown, measure: current.measure),
            body: WorkoutsListLayoutPut(summary: shown)
        )
    }

    /// Chooses what the summary counts and saves it for the web too.
    func setSummaryMeasure(_ measure: WorkoutsSummaryLayout.Measure) async {
        let current = summaryLayout ?? .default
        guard measure != .unknown, current.measure != measure else { return }
        await save(
            WorkoutsSummaryLayout(summary: current.summary, measure: measure),
            body: WorkoutsListLayoutPut(summaryMeasure: measure)
        )
    }

    /// Optimistic: the page follows at once, the server's answer settles it,
    /// a failed write puts the old choice back. Never sent without
    /// `settings.workouts-summary-layout`: an older server refuses the list.
    private func save(_ next: WorkoutsSummaryLayout, body: WorkoutsListLayoutPut) async {
        guard isOpen(.workoutsSummaryLayout) else { return }
        let previous = summaryLayout
        summaryLayout = next
        let token = summaryGeneration
        do {
            let saved = try await repo.saveWorkoutsSummaryLayout(body)
            guard token == summaryGeneration else { return }
            if let saved { summaryLayout = saved }
        } catch {
            guard token == summaryGeneration else { return }
            summaryLayout = previous
        }
    }
}

/// One workout's heart-rate curve, bound to the workout it was resolved for.
///
/// `samples` is the full series: the VoiceOver summary, the minimum and the
/// maximum read it. `plotted` is the LTTB-thinned copy the chart draws. A long
/// Watch session (a hike, a marathon) brings up to 5000 raw samples, and one
/// `LineMark` per sample made every scrub frame re-evaluate thousands of marks
/// for no visible difference past the device's pixel width.
public struct WorkoutHRCurve: Sendable, Equatable {
    public let workoutID: String
    public let samples: [WorkoutHRSample]
    public let plotted: [WorkoutHRSample]
    public let minimumBPM: Double
    public let maximumBPM: Double

    public init(workoutID: String, samples: [WorkoutHRSample], plotThreshold: Int = LTTB.seriesPlotThreshold) {
        self.workoutID = workoutID
        self.samples = samples
        plotted = LTTB.downsample(
            samples,
            threshold: plotThreshold,
            x: { $0.timestamp.timeIntervalSinceReferenceDate },
            y: \.bpm
        )
        minimumBPM = samples.map(\.bpm).min() ?? 0
        maximumBPM = samples.map(\.bpm).max() ?? 0
    }
}
