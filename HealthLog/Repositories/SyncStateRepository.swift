import Foundation

/// Wraps `GET /api/sync/state` (server v1.4.30).
///
/// **Cache strategy:** none. The endpoint is a handshake that bumps
/// `User.lastSyncedAt` server-side on every call. Caching would skip
/// the bump and re-emit a stale checkpoint to the caller. Refresh
/// surfaces — pair / unpair, foreground revalidate, pre-anchored-HK-
/// query — drive the call directly when they need a fresh snapshot.
///
/// **Why a thin actor wrap:** the call is one network read, the DTO is
/// the entire payload (no transformation), and no client logic depends
/// on the wire-form details beyond the decoded `ServerSyncStateDTO`.
/// The actor exists for API symmetry with the other repos and to
/// localise the path/query construction in one place.
///
/// **Server-error surface:** routes the standard `HLError.server(...)`
/// up the stack — callers decide whether to surface the failure
/// (e.g. set a `lastHandshakeError` flag) or swallow
/// (e.g. background sync coordinator just retries).
public actor SyncStateRepository {
    private let api: APIClientProtocol
    /// #190 5.6 — the envelope receipts this device reports with every
    /// handshake (empty unless the relay is on).
    private let receiptQuery: @Sendable () -> [(String, String)]

    // MARK: #231 — receipts reported soon

    /// How long a report waits before it decides, so a handshake the same
    /// event starts (the medication freshness check on a foreground or a
    /// tap) carries the receipts instead and the report sends nothing.
    static let reportSettle: Duration = .milliseconds(1500)
    /// How long a failed report keeps the next one from trying again.
    static let reportBackoff: TimeInterval = 30
    static let reportedKey = "hl.pushRelay.receiptsReported"

    /// The receipts the server confirmed per query name (`openedAlert`,
    /// `openedSilent`): the newest envelope id it has seen from this device.
    private var reported: [String: String]
    private let reportedDefaults: UserDefaults?
    private let sleep: @Sendable (Duration) async -> Void
    private let now: @Sendable () -> Date
    /// Handshakes on the wire; a report waits for them before it decides.
    private var inFlight = 0
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    /// The one report running; a second event joins it.
    private var reportTask: Task<Void, Never>?
    private var lastFailedReport: Date?

    public init(
        api: APIClientProtocol,
        receiptQuery: @escaping @Sendable () -> [(String, String)] = { [] },
        reportedDefaults: UserDefaults? = nil,
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.api = api
        self.receiptQuery = receiptQuery
        self.reportedDefaults = reportedDefaults
        self.sleep = sleep
        self.now = now
        reported = reportedDefaults?.dictionary(forKey: Self.reportedKey) as? [String: String] ?? [:]
    }

    /// Fetches the latest sync state. Side-effect server-side: bumps
    /// `User.lastSyncedAt`. The returned `lastSyncedAt` is the PRE-bump
    /// value so callers learn the previous checkpoint cleanly.
    public func handshake() async throws -> ServerSyncStateDTO {
        let receipts = receiptQuery()
        inFlight += 1
        defer { settleInFlight() }
        let req: APIRequest<ServerSyncStateDTO> = .get("/api/sync/state", query: receipts)
        let state = try await api.send(req)
        noteReported(receipts)
        return state
    }

    /// Whether the ledger holds a receipt the server has not been sent yet.
    public var hasPendingReceipts: Bool {
        receiptQuery().contains { reported[$0.0] != $0.1 }
    }

    /// **#231 — the receipts go out soon after a tap or a foreground.**
    ///
    /// Starts a quiet handshake when the ledger holds a receipt the server has
    /// not seen, and nothing otherwise. Quiet: it calls the repository, not
    /// ``SyncStateStore/handshake()``, so the footer's phase machine never
    /// shows it. One report at a time (a second event joins the running
    /// one), a handshake already on the wire is waited for first (it may
    /// carry the receipts), and a failed report holds the next for
    /// ``reportBackoff``. Owned here, so a foreground deadline cannot cancel it.
    public func startReportingReceipts() {
        guard reportTask == nil, hasPendingReceipts else { return }
        reportTask = Task { await self.runReport() }
    }

    /// ``startReportingReceipts()``, awaited.
    public func reportPendingReceipts() async {
        startReportingReceipts()
        await reportTask?.value
    }

    private func runReport() async {
        defer { reportTask = nil }
        await sleep(Self.reportSettle)
        while inFlight > 0 {
            await withCheckedContinuation { idleWaiters.append($0) }
        }
        guard hasPendingReceipts else { return }
        if let lastFailedReport, now().timeIntervalSince(lastFailedReport) < Self.reportBackoff { return }
        do {
            _ = try await handshake()
            lastFailedReport = nil
        } catch {
            lastFailedReport = now()
        }
    }

    private func noteReported(_ receipts: [(String, String)]) {
        guard !receipts.isEmpty else { return }
        for (name, id) in receipts {
            reported[name] = id
        }
        reportedDefaults?.set(reported, forKey: Self.reportedKey)
    }

    private func settleInFlight() {
        inFlight -= 1
        guard inFlight == 0 else { return }
        let waiters = idleWaiters
        idleWaiters = []
        for waiter in waiters {
            waiter.resume()
        }
    }
}
