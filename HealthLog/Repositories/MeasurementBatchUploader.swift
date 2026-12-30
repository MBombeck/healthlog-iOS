import Foundation
import Synchronization

/// Current account credentials used to create an ephemeral measurement-upload
/// lease. Values are read from Keychain at the composition boundary and are
/// never persisted or logged by the uploader.
public struct MeasurementUploadAuthenticationSnapshot: Sendable, Equatable {
    public let ownerUserID: String?
    public let bearerToken: String?

    public init(ownerUserID: String?, bearerToken: String?) {
        self.ownerUserID = ownerUserID
        self.bearerToken = bearerToken
    }
}

/// Owner + bearer generation captured for one HealthKit measurement delivery.
/// The explicit bearer prevents account-A HealthKit rows from inheriting
/// account B's ambient APIClient credential after an async boundary.
struct MeasurementUploadAuthenticationLease: Sendable {
    enum ValidationError: Error, Sendable {
        case unavailableAuthentication
        case staleAuthentication
    }

    let ownerUserID: String
    private let bearerToken: String
    private let isCurrentProvider: @Sendable () -> Bool

    init(
        ownerUserID: String,
        bearerToken: String,
        isCurrent: @escaping @Sendable () -> Bool
    ) {
        self.ownerUserID = ownerUserID
        self.bearerToken = bearerToken
        isCurrentProvider = isCurrent
    }

    var authorizationHeader: String {
        "Bearer \(bearerToken)"
    }

    func validate() throws {
        guard !Task.isCancelled, isCurrentProvider() else {
            throw ValidationError.staleAuthentication
        }
    }
}

/// Actor, der HK-Samples über `POST /api/measurements/batch` an den Server pumpt.
///
/// **Contract** (siehe `08-locked-contracts.md §2.1` + `03-api-contracts.md`):
/// - Body: `{ entries: [HealthKitBatchEntryDTO] }`, max 500 Entries.
/// - Header: `Idempotency-Key: <UUIDv4>` pro Batch (24h replay-window).
/// - Antwort: `{ processed, inserted, duplicates, skipped[], entries[] }`.
/// - Cursor-Advance: entscheidet ausschliesslich ``MeasurementBatchAcceptance``
///   gegen ``MeasurementBatchAcceptance/Policy/deployedMeasurementRoute`` — exakt
///   pro Index und reason-aware. HTTP 200 allein bewegt keinen Cursor.
/// - Server-Limit: 60 Batches/min/User → wir pacen via `BatchSyncThrottle`.
///
/// `upload(_:)` chunked große Einträge automatisch in 500er-Batches. Returns
/// die Liste der `BatchUploadOutcome` pro chunk — der Caller kann daraus die
/// "successfully consumed external IDs" zusammensetzen (z. B. `outcome.successfulExternalIds`),
/// um seinen lokalen HK-Anchor entsprechend voranzuschieben.
public actor MeasurementBatchUploader {
    public static let maxEntriesPerBatch = 500

    /// Internal for the ingest-v2 extension (symptoms, deletions).
    let api: APIClientProtocol
    let throttle: BatchSyncThrottle
    private let encoder: JSONEncoder
    private let clock: @Sendable () -> Date
    private let authenticationSnapshot: (@Sendable () -> MeasurementUploadAuthenticationSnapshot)?
    /// CU-21 (1) — Quelle des `syncTrigger`-Feldes. Injizierbar, damit Tests
    /// einen isolierten Kontext fahren können statt den prozessweiten zu
    /// verbiegen.
    private let syncTrigger: SyncTriggerContext

    /// Hook, der nach jedem akzeptierten Batch-POST aufgerufen wird, mit dem
    /// Zeitpunkt und dem Konto, dessen Lease den POST getragen hat (`nil` nur
    /// für einen Uploader ohne Lease-Quelle, also direkte Unit-Tests).
    public typealias SuccessNotifier = @Sendable (_ syncedAt: Date, _ ownerUserID: String?) async -> Void

    /// Vom Composition-Root gesetzt (`AppContainer.configureRuntimeWiring`),
    /// damit `HKReadinessStore` die "Zuletzt synchronisiert"-Zeit in
    /// Settings → Apple Health bewegt (F7-Plan §5).
    ///
    /// **Bis 1.1.0 (284) setzte das niemand außer den Tests.** Die Anzeige
    /// stand deshalb dauerhaft auf "Not synced yet", und `isConnected` konnte den
    /// Abgelehnt-Fehlalarm für Nur-Lese-Nutzer nie unterdrücken. Der Slot ist
    /// seitdem ein `Mutex` statt Actor-Zustand, damit der Composition-Root ihn
    /// **synchron** im selben Init-Tick setzt: ein Hintergrund-Wake, der direkt
    /// nach dem Kaltstart hochlädt, findet ihn schon vor, statt gegen einen
    /// losgelassenen `Task` zu laufen.
    private let successNotifierSlot = Mutex<SuccessNotifier?>(nil)

    // MARK: - Backoff state

    /// Sliding-Window-Failure-Counter: Timestamps der letzten Failures.
    /// Wird beim ersten Success komplett geleert.
    private var recentFailures: [Date] = []
    /// Aktueller Backoff-Block bis zu diesem Zeitpunkt — alle `upload`-Calls
    /// werfen `BatchBackoffError.throttled` solange `now < blockedUntil`.
    private var blockedUntil: Date?
    /// Aktuelles Backoff-Level (Index in `Self.backoffSteps`).
    private var backoffStep: Int = 0

    /// Failure-Threshold: ab >5 Fehlern in 60 Sekunden kicked die Backoff ein.
    public static let failureWindow: TimeInterval = 60
    public static let failureThreshold: Int = 5
    /// Exponentielle Backoff-Stufen — 15s, 60s, 5min, 30min.
    public static let backoffSteps: [TimeInterval] = [15, 60, 5 * 60, 30 * 60]

    public init(
        api: APIClientProtocol,
        throttle: BatchSyncThrottle,
        encoder: JSONEncoder = .hlBatch,
        clock: @escaping @Sendable () -> Date = { Date() },
        syncTrigger: SyncTriggerContext = .shared,
        authenticationSnapshot: (@Sendable () -> MeasurementUploadAuthenticationSnapshot)? = nil
    ) {
        self.api = api
        self.throttle = throttle
        self.encoder = encoder
        self.clock = clock
        self.syncTrigger = syncTrigger
        self.authenticationSnapshot = authenticationSnapshot
    }

    /// Setter-Injection (statt Constructor-Inject), weil der Composition-Root
    /// den Uploader baut BEVOR der HKReadinessStore existiert (gleiche Reihen-
    /// folge wie `HealthKitService.setUploader`). `nonisolated` und synchron,
    /// siehe ``successNotifierSlot``.
    public nonisolated func setSuccessNotifier(_ notifier: SuccessNotifier?) {
        successNotifierSlot.withLock { $0 = notifier }
    }

    /// The `syncTrigger` a batch posted right now carries. A page
    /// parked in the outbox keeps it, so its replay reports the wake that read
    /// the rows instead of no trigger at all.
    nonisolated var wireSyncTrigger: SyncTrigger {
        syncTrigger.wireValue
    }

    /// The same, for a batch the caller marked as a history
    /// catch-up (``upload(_:requiring:asBackfill:)``).
    nonisolated func wireSyncTrigger(asBackfill: Bool) -> SyncTrigger {
        syncTrigger.wireValue(backfill: asBackfill)
    }

    /// Sendet alle `entries` als ein oder mehrere Batches. Liefert einen Outcome
    /// pro tatsächlich abgesetztem Batch. Wirf nur wenn der Server-Call **für den
    /// aktuellen Batch** unwiederbringlich fehlschlägt — vorherige Batches in
    /// derselben `upload`-Session sind bereits durchgegangen und werden über den
    /// returned Array sichtbar.
    @discardableResult
    public func upload(_ entries: [HealthKitBatchEntryDTO]) async throws -> [BatchUploadOutcome] {
        let lease = try captureAuthenticationLeaseIfConfigured()
        return try await upload(entries, requiring: lease)
    }

    /// Captures the currently authenticated owner and exact bearer generation.
    /// Production composition always configures the snapshot provider; direct
    /// unit-test uploaders may omit it and continue using APIClient's fixture
    /// authentication path.
    func captureAuthenticationLease() throws -> MeasurementUploadAuthenticationLease {
        guard let lease = try captureAuthenticationLeaseIfConfigured() else {
            throw MeasurementUploadAuthenticationLease.ValidationError.unavailableAuthentication
        }
        return lease
    }

    func captureAuthenticationLeaseIfConfigured() throws -> MeasurementUploadAuthenticationLease? {
        guard let authenticationSnapshot else { return nil }
        let captured = authenticationSnapshot()
        let owner = Self.canonical(captured.ownerUserID)
        let bearer = Self.canonical(captured.bearerToken)
        guard !owner.isEmpty, !bearer.isEmpty else {
            throw MeasurementUploadAuthenticationLease.ValidationError.unavailableAuthentication
        }
        return MeasurementUploadAuthenticationLease(
            ownerUserID: owner,
            bearerToken: bearer,
            isCurrent: {
                let current = authenticationSnapshot()
                return Self.canonical(current.ownerUserID) == owner
                    && Self.canonical(current.bearerToken) == bearer
            }
        )
    }

    /// - Parameter asBackfill: SYNC-TRIG — the mark for a
    ///   history catch-up. It belongs to this call and its chunks only;
    ///   anything the upload hands off (the success stamp, a sweep someone
    ///   starts from there) runs unmarked.
    @discardableResult
    func upload(
        _ entries: [HealthKitBatchEntryDTO],
        requiring authLease: MeasurementUploadAuthenticationLease?,
        asBackfill: Bool = false
    ) async throws -> [BatchUploadOutcome] {
        guard !entries.isEmpty else { return [] }
        try authLease?.validate()
        // Kurzer Pre-Flight-Check — wenn wir gerade in einem
        // Backoff-Block stehen, gar nicht erst die Server-Call ausloesen.
        try checkBackoff()

        var outcomes: [BatchUploadOutcome] = []
        var remaining = entries[...]

        while !remaining.isEmpty {
            // HealthLog#2174 — after a gateway timeout the chunk size stays
            // reduced for a while, so the next page does not time out first.
            let chunk = Array(remaining.prefix(currentChunkSize()))
            remaining = remaining.dropFirst(chunk.count)
            try await throttle.acquire()
            try authLease?.validate()
            do {
                let delivered = try await deliver(chunk, requiring: authLease, asBackfill: asBackfill)
                outcomes.append(contentsOf: delivered)
                lastFailure = nil
                // First success → Backoff komplett resetten.
                resetBackoffOnSuccess()
                // 2xx ist hier garantiert — `api.send` würde sonst geworfen haben.
                // Notifier feuert pro erfolgreichem Chunk: der "Zuletzt synchroni-
                // siert"-Surface soll Live-Updates während eines grossen Backfills
                // zeigen, nicht erst nach 1200 Samples.
                // Mit dem Lease-Eigentümer, damit der Empfänger einen
                // Upload des vorigen Kontos nach Abmelden/Kontowechsel verwirft.
                if let notifier = successNotifierSlot.withLock({ $0 }) {
                    await notifier(clock(), authLease?.ownerUserID)
                }
            } catch {
                try authLease?.validate()
                lastFailure = (HealthUploadPauseReason(error), clock())
                if case let .rateLimited(retryAfter)? = error as? HLError {
                    // Server 1.49.0 admits two bulk uploads per account and
                    // answers a third with 429 before it reads the body. The
                    // server is busy, nothing failed: wait as long as it
                    // says, without a step on the failure ladder.
                    noteServerBusy(retryAfter: retryAfter)
                } else if case .idempotencyReplayInFlight? = error as? HLError {
                    // HealthLog#2174 — the first request under this key is
                    // still running on a slow server. Busy, not failed.
                    noteServerBusy(retryAfter: Self.inFlightRetryWait)
                } else {
                    noteFailure()
                }
                throw error
            }
        }
        try authLease?.validate()
        return outcomes
    }

    /// One `POST /api/measurements/batch` for `chunk` under `key`, validated
    /// by the acceptance gate.
    private func post(
        _ chunk: [HealthKitBatchEntryDTO],
        key: IdempotencyKey,
        requiring authLease: MeasurementUploadAuthenticationLease?,
        asBackfill: Bool
    ) async throws -> HealthKitBatchResponseDTO {
        // CU-21 (1): der tatsächliche Auslöser DIESES Sweeps. Nicht geraten —
        // `SyncTriggerContext` trägt das Fenster, das der auslösende Pfad
        // (BGProcessing / BGAppRefresh / Silent-Push / HK-Background-
        // Delivery) um seine Arbeit gelegt hat; ohne offenes Fenster ist der
        // Sweep per Restmenge ein Vordergrund-Pull. `wireValue` sendet
        // `manual` nur an einen Server, der den Wert kennt (v1.42+).
        // A history catch-up says so here, from the call's mark.
        let payload = HealthKitBatchPayload(entries: chunk, syncTrigger: syncTrigger.wireValue(backfill: asBackfill))
        let base: APIRequest<HealthKitBatchResponseDTO> = try .post(
            "/api/measurements/batch",
            body: payload,
            encoder: encoder,
            idempotencyKey: key
        )
        let req = APIRequest<HealthKitBatchResponseDTO>(
            method: base.method,
            path: base.path,
            query: base.query,
            body: base.body,
            extraHeaders: authLease.map { ["Authorization": $0.authorizationHeader] } ?? base.extraHeaders,
            idempotencyKey: base.idempotencyKey,
            maxRetries: authLease == nil ? base.maxRetries : 0,
            failFast: base.failFast,
            streaming: base.streaming,
            allowsAuthenticationRecovery: authLease == nil
        )
        let response = try await api.send(req)
        try authLease?.validate()
        // The submitted external ids travel with the count: they are what
        // makes `superseded_in_batch` verifiable rather than assumed.
        try MeasurementBatchAcceptance.validate(
            postedCount: chunk.count,
            postedExternalIds: chunk.map(\.externalId),
            response: response,
            policy: .deployedMeasurementRoute
        )
        return response
    }

    /// The last failed upload and when it last kept a page back. Cleared by
    /// the next accepted chunk.
    private var lastFailure: (reason: HealthUploadPauseReason?, at: Date)?

    /// Why uploads have not got through since `start`; `nil` when they did, or
    /// when the failure has no reason worth telling.
    func pauseReason(since start: Date) -> HealthUploadPauseReason? {
        guard let lastFailure, lastFailure.at >= start else { return nil }
        return lastFailure.reason
    }

    // MARK: - Slow server (HealthLog#2174)

    /// The pause before a chunk goes out again under the same key while the
    /// server still processes the first request (a `409` names no wait).
    static let inFlightRetryWait: TimeInterval = 5
    /// Sends of one key while it is in flight, the first one included.
    static let inFlightMaxAttempts = 3
    /// A gateway timeout halves the chunk, never below this size.
    static let minEntriesPerBatch = 50
    /// How long a reduced chunk size holds before a full chunk is tried again.
    static let reducedChunkSizeLifetime: TimeInterval = 10 * 60

    /// Set by a gateway timeout, cleared once a full chunk goes through.
    private var reducedChunkSize: (size: Int, since: Date)?

    func currentChunkSize() -> Int {
        guard let reduced = reducedChunkSize else { return Self.maxEntriesPerBatch }
        let expired = clock().timeIntervalSince(reduced.since) >= Self.reducedChunkSizeLifetime
        return expired ? Self.maxEntriesPerBatch : reduced.size
    }

    /// One chunk until the server accepts it. A `502`/`504` that survives one
    /// resend under the same key halves the chunk, and so does a `413`: the
    /// body is too large, packed or not. Each half goes out on its own, under
    /// its own key, and passes the acceptance gate on its own.
    private func deliver(
        _ chunk: [HealthKitBatchEntryDTO],
        requiring authLease: MeasurementUploadAuthenticationLease?,
        asBackfill: Bool
    ) async throws -> [BatchUploadOutcome] {
        do {
            let response = try await postChunk(chunk, requiring: authLease, asBackfill: asBackfill)
            if chunk.count >= Self.maxEntriesPerBatch {
                reducedChunkSize = nil
            }
            return [BatchUploadOutcome(chunk: chunk, response: response)]
        } catch where Self.asksForLess(error, than: chunk.count) {
            let half = (chunk.count + 1) / 2
            reducedChunkSize = (half, clock())
            HLLog.api.warning("MeasurementBatchUploader: timeout or body too large, chunk halved")
            var outcomes: [BatchUploadOutcome] = []
            for part in [Array(chunk.prefix(half)), Array(chunk.dropFirst(half))] {
                try await throttle.acquire()
                try authLease?.validate()
                try await outcomes.append(contentsOf: deliver(part, requiring: authLease, asBackfill: asBackfill))
            }
            return outcomes
        }
    }

    /// One chunk under one fresh key, with the v1.39.1 schema split.
    private func postChunk(
        _ chunk: [HealthKitBatchEntryDTO],
        requiring authLease: MeasurementUploadAuthenticationLease?,
        asBackfill: Bool
    ) async throws -> HealthKitBatchResponseDTO {
        do {
            return try await postSameKey(chunk, key: IdempotencyKey(), requiring: authLease, asBackfill: asBackfill)
        } catch let invalid as MeasurementBatchInvalid {
            // v1.39.1 named the entries it refused: they go into
            // the skip register, the rest goes out once more on its own.
            return try await invalid.split(chunk, ownerID: authLease?.ownerUserID) { rest in
                try await throttle.acquire()
                try authLease?.validate()
                return try await postSameKey(rest, key: IdempotencyKey(), requiring: authLease, asBackfill: asBackfill)
            }
        }
    }

    /// `post` under one key: a gateway timeout is resent once, an in-flight
    /// conflict up to ``inFlightMaxAttempts`` sends in all. Both keep the key,
    /// so the server answers with the first request's result once it is done.
    private func postSameKey(
        _ chunk: [HealthKitBatchEntryDTO],
        key: IdempotencyKey,
        requiring authLease: MeasurementUploadAuthenticationLease?,
        asBackfill: Bool
    ) async throws -> HealthKitBatchResponseDTO {
        do {
            return try await postWaitingInFlight(chunk, key: key, requiring: authLease, asBackfill: asBackfill)
        } catch where Self.isGatewayFailure(error) {
            try await throttle.acquire()
            try authLease?.validate()
            return try await postWaitingInFlight(chunk, key: key, requiring: authLease, asBackfill: asBackfill)
        }
    }

    private func postWaitingInFlight(
        _ chunk: [HealthKitBatchEntryDTO],
        key: IdempotencyKey,
        requiring authLease: MeasurementUploadAuthenticationLease?,
        asBackfill: Bool
    ) async throws -> HealthKitBatchResponseDTO {
        var attempt = 1
        while true {
            do {
                return try await post(chunk, key: key, requiring: authLease, asBackfill: asBackfill)
            } catch HLError.idempotencyReplayInFlight where attempt < Self.inFlightMaxAttempts {
                attempt += 1
                try await throttle.pause(Self.inFlightRetryWait)
                try authLease?.validate()
                try await throttle.acquire()
            }
        }
    }

    /// Whether a smaller chunk can get through where this one did not.
    nonisolated static func asksForLess(_ error: Error, than count: Int) -> Bool {
        if case HLError.server(413, _, _) = error { return count > 1 }
        return isGatewayFailure(error) && count / 2 >= minEntriesPerBatch
    }

    nonisolated static func isGatewayFailure(_ error: Error) -> Bool {
        guard case let .server(status, _, _)? = error as? HLError else { return false }
        return status == 502 || status == 504
    }

    private nonisolated static func canonical(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    // MARK: - Backoff

    /// Pre-Flight-Check — wirft `BatchBackoffError.throttled` wenn die Uploader
    /// noch in einem Backoff-Block steht.
    private func checkBackoff() throws {
        if let until = blockedUntil, clock() < until {
            // Still the failure that started the block.
            lastFailure?.at = clock()
            throw BatchBackoffError.throttled(retryAfter: until)
        }
        // Block ist abgelaufen → freischalten, naechster Aufruf darf wieder
        // versuchen.
        blockedUntil = nil
    }

    /// Wird nach jedem ersten Success aufgerufen — leert das Sliding-Window
    /// und setzt das Backoff-Level zurueck.
    private func resetBackoffOnSuccess() {
        if !recentFailures.isEmpty || backoffStep > 0 || blockedUntil != nil {
            recentFailures.removeAll()
            backoffStep = 0
            blockedUntil = nil
        }
    }

    /// Wird nach jedem geworfenen API-Call aufgerufen. Wenn die Failure-Rate
    /// im Sliding-Window die `failureThreshold` ueberschreitet, kicked die
    /// Backoff ein.
    private func noteFailure() {
        let now = clock()
        recentFailures.append(now)
        let cutoff = now.addingTimeInterval(-Self.failureWindow)
        recentFailures.removeAll(where: { $0 < cutoff })

        guard recentFailures.count > Self.failureThreshold else { return }
        let stepIndex = min(backoffStep, Self.backoffSteps.count - 1)
        let delay = Self.backoffSteps[stepIndex]
        blockedUntil = now.addingTimeInterval(delay)
        backoffStep = min(backoffStep + 1, Self.backoffSteps.count - 1)
        HLLog.api
            .warning(
                "MeasurementBatchUploader Backoff aktiv: \(recentFailures.count, privacy: .public) Fehler/\(Int(Self.failureWindow), privacy: .public)s — block \(Int(delay), privacy: .public)s"
            )
    }

    /// The wait when a 429 names none (older servers), and the longest wait
    /// this uploader takes from a 429 at all.
    static let serverBusyFallbackWait: TimeInterval = 15
    static let serverBusyMaxWait: TimeInterval = 30 * 60

    /// A 429: the uploader pauses until the instant the server named. The
    /// failure window and the backoff step stay as they were, so six busy
    /// answers in a minute no longer lock the uploader for up to 30 minutes
    /// when the server asked for 30 seconds at most.
    private func noteServerBusy(retryAfter: TimeInterval?) {
        let wait = min(max(retryAfter ?? Self.serverBusyFallbackWait, 1), Self.serverBusyMaxWait)
        let until = clock().addingTimeInterval(wait)
        blockedUntil = max(blockedUntil ?? until, until)
    }

    // MARK: - Test-introspection

    /// Snapshot der aktuellen Backoff-State. Nur fuer Tests, keine UI nutzt das.
    public func backoffSnapshot() -> BackoffSnapshot {
        BackoffSnapshot(
            failuresInWindow: recentFailures.count,
            blockedUntil: blockedUntil,
            step: backoffStep
        )
    }

    public struct BackoffSnapshot: Sendable, Equatable {
        public let failuresInWindow: Int
        public let blockedUntil: Date?
        public let step: Int
    }
}

/// Fehler den `MeasurementBatchUploader.upload` wirft, wenn der Backoff
/// einen Call blockt. Caller (Outbox + HK-Sweep) sollen daraus `keepAnchor`
/// machen — die Samples kommen beim naechsten Wakeup wieder.
public enum BatchBackoffError: Error, Sendable, Equatable {
    case throttled(retryAfter: Date)
}

/// Aggregiertes Ergebnis EINES POST. `chunk` ist 1:1 das Array das der Caller
/// abgeschickt hat — `response.entries` indexieren dort hinein.
public struct BatchUploadOutcome: Sendable, Equatable {
    public let chunk: [HealthKitBatchEntryDTO]
    public let response: HealthKitBatchResponseDTO

    public init(chunk: [HealthKitBatchEntryDTO], response: HealthKitBatchResponseDTO) {
        self.chunk = chunk
        self.response = response
    }

    /// Indizes (in `chunk`) deren Server-Status `inserted | duplicate | skipped`
    /// ist — alle drei Cursor-Advance-fähig (Server hat den Eintrag gesehen,
    /// retry würde am Status nichts ändern).
    ///
    /// **CU-21 (4):** die Menge ist die **Vereinigung** aus `entries[]` und
    /// `skipped[]`. Auf den Batch-Routen kommt eine per-Entry-Ablehnung (seit
    /// v1.32.37 `unstable_external_id`) als `skipped`-Eintrag zurück; führte der
    /// Server ihn nicht *zusätzlich* in `entries[]`, bliebe sein Index ohne die
    /// Vereinigung ewig unverbraucht — und der Grund ist deterministisch, ein
    /// Retry könnte ihn nie auflösen. Reihenfolge bleibt die des Servers,
    /// Duplikate werden entfernt.
    public var consumedIndexes: [Int] {
        var seen = Set<Int>()
        return (response.entries.map(\.index) + response.skipped.map(\.index))
            .filter { seen.insert($0).inserted }
    }

    /// Externe IDs die der Caller in seinem HK-Anchor / Outbox-Cursor advance'n
    /// kann. Convenience oben drauf, weil iOS' Anchor letztlich auf den HK-Sample-
    /// `uuid.uuidString` zeigt — siehe `HealthKitWireConverter.entries(from:)`.
    public var successfulExternalIds: [String] {
        consumedIndexes.compactMap { idx in
            chunk.indices.contains(idx) ? chunk[idx].externalId : nil
        }
    }

    /// `skipped`-Einträge mit Reason — für Telemetrie/Triage, nicht für Cursor-
    /// Logik (die behandelt skipped wie inserted/duplicate). `unmappable_identifier`
    /// signalisiert z. B. dass Apple einen neuen Identifier eingeführt hat den
    /// der Server-Mapper noch nicht kennt.
    public var skipped: [HealthKitBatchResponseDTO.SkippedEntry] {
        response.skipped
    }
}

// MARK: - Helpers

extension Array {
    /// Chunked-Iterator. `chunks(of: 500)` liefert nicht-leere Sub-Arrays bis zur Größe 500.
    /// Internal damit der Uploader und seine Tests es nutzen können.
    func chunks(of size: Int) -> [[Element]] {
        precondition(size > 0, "chunk size must be positive")
        guard !isEmpty else { return [] }
        var result: [[Element]] = []
        var index = 0
        while index < count {
            let end = Swift.min(index + size, count)
            result.append(Array(self[index ..< end]))
            index = end
        }
        return result
    }
}

public extension JSONEncoder {
    /// Encoder für `POST /api/measurements/batch`. Server erwartet ISO-8601 Timestamps
    /// **mit Offset** (`z.iso.datetime({ offset: true })`) — `.iso8601`-Strategy + die
    /// SDK-Default-FormatOptions decken das ab.
    ///
    /// Sorted keys: the same batch encodes to the same bytes every time, which
    /// a compressed resend under one `Idempotency-Key` needs (#301).
    static let hlBatch: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()
}
