import Foundation

/// Actor repository for the v1.15 LOCKED cycle-tracking contract. Clones the
/// `MoodRepository` posture exactly: optimistic write → server → on retriable
/// failure enqueue the matching Outbox kind; SWR cache-first reads; a clean
/// `cycle.disabled` (403) surface so a non-enabled account renders the disabled
/// state instead of a hard error.
///
/// The store and gate above it call into the repo only for a user
/// ``CycleGate/isCycleTrackingAvailable`` admits.
public actor CycleRepository {
    /// Module-internal so the split-out `CycleRepository+StartChanges` can send.
    let api: APIClientProtocol
    private let outbox: OutboxQueue
    private let encoder: JSONEncoder
    private let swr: SWRCoordinator?
    /// Told when a queued period boundary reached the server, so the
    /// cycle screen refetches (the boundary can move, absorb or restore a start).
    private var onBoundaryReplayed: (@Sendable () async -> Void)?
    /// A boundary replayed before the sink was attached (a background drain
    /// that beat the composition root) — flushed on attach, never lost.
    private var boundaryReplayedBeforeSink = false
    /// The calendar windows this session read, so a purge drops them all.
    private var fetchedCalendarWindows: Set<CycleCalendarWindow> = []

    public init(
        api: APIClientProtocol,
        outbox: OutboxQueue,
        encoder: JSONEncoder = .hlDefault,
        swr: SWRCoordinator? = nil
    ) {
        self.api = api
        self.outbox = outbox
        self.encoder = encoder
        self.swr = swr
    }

    /// Bulk drain cap (server `bulk` route caps at 500).
    public static let bulkCap = 500

    /// True when an `HLError` is the server's `403 cycle.disabled` envelope,
    /// or the same refusal `APIClient` gives without asking while the module
    /// is off (#240). Callers map this to the disabled surface (no retry,
    /// no outbox).
    public nonisolated static func isCycleDisabled(_ error: Error) -> Bool {
        if case let HLError.moduleDisabled(module) = error { return module == ModuleKey.cycle.wireKey }
        if case let HLError.server(status, code, _) = error {
            return status == 403 && code == "cycle.disabled"
        }
        return false
    }

    // MARK: - Reads (SWR cache-first)

    /// `GET /api/cycle/calendar?from&to`. `dayAnchor` is the user-tz `YYYY-MM-DD`
    /// so a new day is a structural cache-miss (a prior-day "today" highlight can
    /// never carry across midnight).
    public func calendar(from: String, to: String, dayAnchor: String) async throws -> CycleCalendarResponse {
        fetchedCalendarWindows.insert(CycleCalendarWindow(from: from, to: to, dayAnchor: dayAnchor))
        let api = api
        @Sendable func networkFetch() async throws -> CycleCalendarResponse {
            let req: APIRequest<CycleCalendarResponse> = .get(
                "/api/cycle/calendar",
                query: [("from", from), ("to", to)]
            )
            return try await api.send(req)
        }
        if let swr {
            return try await swr.fetchCachingFirst(
                .cycleCalendar(from: from, to: to, day: dayAnchor),
                decoding: CycleCalendarResponse.self,
                fetch: networkFetch
            )
        }
        return try await networkFetch()
    }

    /// `GET /api/cycle/cycles?limit`.
    public func cycles(limit: Int = 24) async throws -> CycleListResponse {
        let api = api
        @Sendable func networkFetch() async throws -> CycleListResponse {
            let req: APIRequest<CycleListResponse> = .get(
                "/api/cycle/cycles",
                query: [("limit", String(limit))]
            )
            return try await api.send(req)
        }
        if let swr {
            return try await swr.fetchCachingFirst(
                .cycleCycles(limit: limit),
                decoding: CycleListResponse.self,
                fetch: networkFetch
            )
        }
        return try await networkFetch()
    }

    /// `GET /api/cycle/profile`.
    public func profile() async throws -> CycleProfileDTO {
        let api = api
        @Sendable func networkFetch() async throws -> CycleProfileDTO {
            let req: APIRequest<CycleProfileDTO> = .get("/api/cycle/profile")
            return try await api.send(req)
        }
        if let swr {
            return try await swr.fetchCachingFirst(
                .cycleProfile,
                decoding: CycleProfileDTO.self,
                fetch: networkFetch
            )
        }
        return try await networkFetch()
    }

    /// `GET /api/cycle/day-logs?date=YYYY-MM-DD` returns the canonical row or
    /// JSON `null` when the day has not been logged.
    public func dayLog(date: String) async throws -> CycleDayLogDTO? {
        let request: APIRequest<CycleDayLogDTO> = .get(
            "/api/cycle/day-logs",
            query: [("date", date)]
        )
        return try await api.sendEnvelope(request).data
    }

    public func customSymptoms() async throws -> [CycleCustomSymptomDTO] {
        let api = api
        @Sendable func networkFetch() async throws -> CycleCustomSymptomsResponse {
            let request: APIRequest<CycleCustomSymptomsResponse> = .get("/api/cycle/symptoms/custom")
            return try await api.send(request)
        }
        if let swr {
            return try await swr.fetchCachingFirst(
                .cycleCustomSymptoms,
                decoding: CycleCustomSymptomsResponse.self,
                fetch: networkFetch
            ).symptoms
        }
        return try await networkFetch().symptoms
    }

    /// The compute-heavy endpoint is protected by both SWR and a store-level
    /// one-shot guard so a view remount cannot consume the 30/min allowance.
    public func insights() async throws -> CycleInsightsDTO {
        let api = api
        @Sendable func networkFetch() async throws -> CycleInsightsDTO {
            let request: APIRequest<CycleInsightsDTO> = .get("/api/cycle/insights")
            return try await api.send(request)
        }
        if let swr {
            return try await swr.fetchCachingFirst(
                .cycleInsights,
                decoding: CycleInsightsDTO.self,
                fetch: networkFetch
            )
        }
        return try await networkFetch()
    }

    // MARK: - Writes (optimistic + outbox)

    /// Single day-log capture. Optimistic `POST /api/cycle/day-logs`; on a
    /// retriable failure enqueue `logCycleDayLog` (drains via bulk) carrying the
    /// same `externalId` + idempotency key so replay is idempotent.
    @discardableResult
    public func logDayLog(_ write: CycleDayLogWrite) async throws -> CycleDayLogDTO {
        let idempotencyKey = IdempotencyKey()
        return try await writeAhead(.logCycleDayLog, OutboxQueue.Payloads.LogCycleDayLog(write: write), idempotencyKey) { [self] in
            let req: APIRequest<CycleDayLogDTO> = try .post(
                "/api/cycle/day-logs",
                body: write,
                idempotencyKey: idempotencyKey
            )
            let result = try await api.send(req)
            await invalidateTimeline()
            return result
        }
    }

    /// Tri-state edit path. PATCH accepts explicit nulls while POST does not.
    /// Retriable failures preserve that exact PATCH shape in the Outbox.
    /// Returns the row with what the server reports beyond it (#137, v1.43):
    /// the cycle starts the edit gave back (`restored`).
    public func updateDayLogReportingStarts(id: String, patch: CycleDayLogPatch) async throws -> CycleDayLogPatchResult {
        let idempotencyKey = IdempotencyKey()
        return try await writeAhead(
            .updateCycleDayLog,
            OutboxQueue.Payloads.UpdateCycleDayLog(id: id, patch: patch),
            idempotencyKey
        ) { [self] in
            try await patchDayLog(id: id, patch: patch, idempotencyKey: idempotencyKey)
        }
    }

    /// One-tap `POST /api/cycle/period`. On retriable failure enqueue.
    /// Returns the answer's `absorbed` start (v1.43; `nil` before).
    @discardableResult
    public func period(_ request: CyclePeriodRequest) async throws -> CyclePeriodOutcome {
        let idempotencyKey = IdempotencyKey()
        return try await writeAhead(.cyclePeriod, OutboxQueue.Payloads.CyclePeriod(request: request), idempotencyKey) { [self] in
            let req: APIRequest<CyclePeriodOutcome> = try .post(
                "/api/cycle/period",
                body: request,
                idempotencyKey: idempotencyKey
            )
            let outcome = try await api.send(req)
            await invalidateTimeline()
            return outcome
        }
    }

    /// `PATCH /api/auth/me/cycle-prefs` — deep-merge; returns the merged profile.
    @discardableResult
    public func updatePrefs(_ patch: CyclePrefsPatch) async throws -> CycleProfileDTO {
        let req: APIRequest<CycleProfileDTO> = try .patch("/api/auth/me/cycle-prefs", body: patch)
        let result = try await api.send(req)
        await invalidateProfileAndCalendar()
        return result
    }

    @discardableResult
    public func createCustomSymptom(_ create: CycleCustomSymptomCreate) async throws -> CycleCustomSymptomDTO {
        let request: APIRequest<CycleCustomSymptomDTO> = try .post(
            "/api/cycle/symptoms/custom",
            body: create
        )
        let result = try await api.send(request)
        await swr?.invalidate([.cycleCustomSymptoms, .cycleInsights])
        return result
    }

    @discardableResult
    public func updateCustomSymptom(
        key: String,
        patch: CycleCustomSymptomPatch
    ) async throws -> CycleCustomSymptomDTO {
        let request: APIRequest<CycleCustomSymptomDTO> = try .patch(
            "/api/cycle/symptoms/custom/\(key)",
            body: patch
        )
        let result = try await api.send(request)
        await swr?.invalidate([.cycleCustomSymptoms, .cycleInsights])
        return result
    }

    /// History-preserving delete. Never adds `purge=true`.
    @discardableResult
    public func softDeleteCustomSymptom(key: String) async throws -> CycleCustomSymptomDeleteResponse {
        let request: APIRequest<CycleCustomSymptomDeleteResponse> = .delete(
            "/api/cycle/symptoms/custom/\(key)"
        )
        let result = try await api.send(request)
        await swr?.invalidate([.cycleCustomSymptoms, .cycleInsights])
        return result
    }

    public func invalidateInsights() async {
        await swr?.invalidate([.cycleInsights])
    }

    // MARK: - The stored verdict

    /// Persist the last server-resolved verdict so an offline start can show the
    /// last known assessment WITH its date instead of computing a fresh one on a
    /// device that may not hold the profile timezone.
    ///
    /// Deliberately its own key rather than a re-read of the cached calendar:
    /// `.cycleCalendar` is day-anchored (a new day is a structural miss by
    /// design), and the day the calendar cache disappears is exactly the day an
    /// offline device needs the previous verdict.
    public func persistVerdict(_ snapshot: CycleVerdictSnapshot) async {
        await swr?.writeThrough(.cycleVerdict, value: snapshot)
    }

    /// The last persisted verdict, or `nil` when none was ever stored. Cache-only
    /// — never kicks a network call.
    public func storedVerdict() async -> CycleVerdictSnapshot? {
        await swr?.peek(.cycleVerdict, as: CycleVerdictSnapshot.self)?.value
    }

    /// `DELETE /api/cycle/all` — hard purge. It is deliberately not
    /// Outbox-backed; offline the call fails honestly. Successful purges
    /// invalidate every persisted cycle snapshot.
    @discardableResult
    public func purgeAll() async throws -> CyclePurgeResponse {
        let req: APIRequest<CyclePurgeResponse> = .delete("/api/cycle/all")
        let response = try await api.send(req)
        // Every window read in this session (M14 pages to older months), not
        // only today's default one.
        let windows = fetchedCalendarWindows.union([CycleCalendarWindow.default])
        fetchedCalendarWindows = []
        let calendarKeys: [CacheKey] = windows.map { .cycleCalendar(from: $0.from, to: $0.to, day: $0.dayAnchor) }
        await swr?.invalidate(calendarKeys + [
            .cycleCycles(limit: 24),
            .cycleProfile,
            .cycleCustomSymptoms,
            .cycleInsights,
            // The purge promise is "no dated reproductive trace survives" — a
            // stored verdict carries a cycle start date and a day count.
            .cycleVerdict
        ])
        return response
    }

    // MARK: - Bulk drain (Outbox + HealthKit target)

    /// `POST /api/cycle/day-logs/bulk` — the Outbox + HealthKit drain. Capped at
    /// `bulkCap` (500); returns per-entry results. `withIdempotency` via the
    /// per-flush key. Caller chunks anything over the cap.
    @discardableResult
    public func bulk(_ entries: [CycleDayLogWrite], idempotencyKey: IdempotencyKey = IdempotencyKey()) async throws -> CycleBulkResponse {
        precondition(entries.count <= Self.bulkCap, "cycle bulk drain capped at \(Self.bulkCap)")
        let req: APIRequest<CycleBulkResponse> = try .post(
            "/api/cycle/day-logs/bulk",
            body: CycleBulkRequest(entries: entries),
            idempotencyKey: idempotencyKey
        )
        return try await api.send(req)
    }

    // MARK: - Outbox replay paths

    public func replayLogDayLog(write: CycleDayLogWrite, idempotencyKey: String) async throws {
        // Drain through the bulk endpoint (single entry) — the externalId UPSERT
        // makes a doubly-delivered replay idempotent server-side.
        let response = try await bulk([write], idempotencyKey: IdempotencyKey(raw: idempotencyKey))
        // HTTP 200 is not storage. The route answers a failed
        // write with `skipped` + `upsert_failed` | `constraint` (day-logs/bulk
        // at v1.39.0); draining the row then lost a day whose HealthKit anchor
        // had already moved. Only a stored row, or a verdict a retry can
        // never change (`finalSkipReasons`), lets the row go. Up to build 321
        // `deleted_in_healthlog` was not one of them, and such a row stayed in
        // the outbox for good; it leaves with its next replay.
        guard let result = response.entries.first(where: { $0.index == 0 }) else {
            throw HLError.network(.other("cycle day-log replay: no per-entry result"))
        }
        if result.status == .skipped, !Self.isFinalSkip(reason: result.reason) {
            throw HLError.network(.other("cycle day-log replay not stored: \(result.reason ?? "no reason")"))
        }
    }

    /// A cycle bulk skip a retry cannot change: the `externalId` is not
    /// stable enough to dedupe on (`UNSTABLE_EXTERNAL_ID_REASON`).
    static let unstableExternalIdReason = "unstable_external_id"

    /// Server 1.49.0: the person deleted this Apple Health day
    /// (`cycle-hk:<day>`) in HealthLog. The re-post is refused for as long as
    /// the tombstone lives.
    static let deletedInHealthLogReason = "deleted_in_healthlog"

    /// Every skip of `day-logs/bulk` the server calls final. Such a row is
    /// done: the sweep passes it and the replay lets its outbox row go. The
    /// write failures (`upsert_failed`, `constraint`), a reason this build
    /// does not know and a skip without a reason are not among them and are
    /// sent again.
    static let finalSkipReasons: Set<String> = [unstableExternalIdReason, deletedInHealthLogReason]

    static func isFinalSkip(reason: String?) -> Bool {
        reason.map(finalSkipReasons.contains) ?? false
    }

    @discardableResult
    public func replayUpdateDayLog(id: String, patch: CycleDayLogPatch, idempotencyKey: String) async throws -> CycleDayLogDTO {
        try await patchDayLog(id: id, patch: patch, idempotencyKey: IdempotencyKey(raw: idempotencyKey)).dayLog
    }

    public func replayDeleteDayLog(id: String, idempotencyKey: String) async throws {
        _ = try await deleteDayLogRequest(id: id, idempotencyKey: IdempotencyKey(raw: idempotencyKey))
    }

    public func replayPeriod(request: CyclePeriodRequest, idempotencyKey: String) async throws {
        let req: APIRequest<EmptyResponse> = try .post(
            "/api/cycle/period",
            body: request,
            idempotencyKey: IdempotencyKey(raw: idempotencyKey)
        )
        _ = try await api.send(req)
        // The live path refreshes the calendar after a boundary; the
        // replay did not, so an offline start or end stayed invisible (or the
        // optimistic guess stayed on screen) until the next manual refresh.
        await invalidateTimeline()
        if let onBoundaryReplayed {
            await onBoundaryReplayed()
        } else {
            boundaryReplayedBeforeSink = true
        }
    }

    /// Composition-root wiring for ``replayPeriod(request:idempotencyKey:)``:
    /// the cycle store reloads through this sink. Idempotent; flushes a replay
    /// that happened before the sink existed.
    public func attachBoundaryReplaySink(_ sink: @escaping @Sendable () async -> Void) async {
        onBoundaryReplayed = sink
        guard boundaryReplayedBeforeSink else { return }
        boundaryReplayedBeforeSink = false
        await sink()
    }

    private func invalidateTimeline() async {
        let window = CycleCalendarWindow.default
        await swr?.invalidate([
            .cycleCalendar(from: window.from, to: window.to, day: window.dayAnchor),
            .cycleCycles(limit: 24),
            .cycleInsights
        ])
    }

    private func invalidateProfileAndCalendar() async {
        let window = CycleCalendarWindow.default
        await swr?.invalidate([
            .cycleProfile,
            .cycleCalendar(from: window.from, to: window.to, day: window.dayAnchor),
            .cycleInsights
        ])
    }

    // MARK: - Private request helpers

    private func patchDayLog(id: String, patch: CycleDayLogPatch, idempotencyKey: IdempotencyKey) async throws -> CycleDayLogPatchResult {
        let req: APIRequest<CycleDayLogPatchResult> = try .patch(
            "/api/cycle/day-logs/\(id)",
            body: patch,
            idempotencyKey: idempotencyKey
        )
        let result = try await api.send(req)
        await invalidateTimeline()
        return result
    }

    private func deleteDayLogRequest(id: String, idempotencyKey: IdempotencyKey) async throws -> CycleDeleteOutcome {
        // 204, no body (day-logs/[id] at v1.39.0); 200 with the outcome under
        // `Prefer: return=representation` (v1.43, #137).
        let outcome = try await deleteReportingStarts("/api/cycle/day-logs/\(id)", idempotencyKey: idempotencyKey)
        await invalidateTimeline()
        return outcome
    }

    /// **The durable landing place for an imported
    /// day-log the server did not terminally accept.**
    ///
    /// Two things separate it from the private `writeAhead` helper below, and both are the
    /// point. It is **owner-bound**: the row is stamped with, and validated
    /// against, the account the importer was admitted for, so a write captured
    /// under A can never be replayed under B. And it **throws when the durable
    /// write is lost** rather than logging and returning — "we queued it" and
    /// "we lost it" are opposite facts to a caller that owns a cursor, and a
    /// repository that reports both the same way cannot be used by an importer.
    func enqueueDurableDayLog(
        _ write: CycleDayLogWrite,
        idempotencyKey: String,
        requiringCurrentOwner ownerUserID: String
    ) async throws {
        let data = try encoder.encode(OutboxQueue.Payloads.LogCycleDayLog(write: write))
        try await outbox.enqueue(
            .init(
                kind: .logCycleDayLog,
                payload: data,
                idempotencyKey: idempotencyKey,
                ownerUserID: ownerUserID
            ),
            requiringCurrentOwner: ownerUserID
        )
    }

    /// Stores the write before it is sent and removes it once it has landed
    /// (``OutboxQueue/writeAhead(_:now:send:)``). A send that fails with no
    /// stored copy behind it surfaces as `HLError.notPersisted`, so the caller
    /// rolls back instead of reporting the write as queued.
    private func writeAhead<Result: Sendable>(
        _ kind: OutboxQueue.Operation.Kind,
        _ payload: some Encodable & Sendable,
        _ key: IdempotencyKey,
        send: @Sendable () async throws -> Result
    ) async throws -> Result {
        let data = try encoder.encode(payload)
        let op = OutboxQueue.Operation(kind: kind, payload: data, idempotencyKey: key.raw)
        return try await outbox.writeAhead(op, send: send)
    }
}
