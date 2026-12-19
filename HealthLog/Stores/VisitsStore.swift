import Foundation
import Observation

/// `@MainActor @Observable` store of the visit list (HealthLog#2043). Reads
/// only: one `GET /api/encounters` when the page opens, cache-first, nothing at
/// launch.
///
/// **PHI.** Reason and outcome are the person's own words. The store is
/// cleared on sign-out and when another record is selected; an answer that
/// arrives after that is dropped (``generation``).
@MainActor
@Observable
public final class VisitsStore {
    /// Booked visits still ahead, soonest first.
    public private(set) var upcoming: [Visit] = []
    /// Visits whose time has come, newest first.
    public private(set) var past: [Visit] = []
    public private(set) var isLoading = false
    public private(set) var hasLoaded = false
    /// The sentence of the last failed read.
    public private(set) var lastError: String?
    /// The server has no visit route (`404`) or the grant does not reach it
    /// (`403`): the More row and the sidebar tab go away, the page shows no
    /// error. Held for the session; a sign-out forgets it.
    public private(set) var isRouteMissing = false

    private let repository: VisitsRepository
    private let now: @Sendable () -> Date
    @ObservationIgnored private var generation = 0

    public init(repository: VisitsRepository, now: @escaping @Sendable () -> Date = { .now }) {
        self.repository = repository
        self.now = now
    }

    public var isEmpty: Bool {
        upcoming.isEmpty && past.isEmpty
    }

    public func visit(id: String) -> Visit? {
        upcoming.first { $0.id == id } ?? past.first { $0.id == id }
    }

    /// Every visit in list order: upcoming, then past.
    public var all: [Visit] {
        upcoming + past
    }

    public func load(forceRevalidate: Bool = false) async {
        guard !isLoading else { return }
        let started = generation
        isLoading = true
        defer { if started == generation { isLoading = false } }
        do {
            let list = try await repository.list(forceRevalidate: forceRevalidate)
            guard started == generation else { return }
            apply(list)
            hasLoaded = true
            isRouteMissing = false
            lastError = nil
        } catch {
            guard started == generation else { return }
            if error is CancellationError { return }
            if VisitsRepository.isRouteMissing(error) {
                upcoming = []
                past = []
                isRouteMissing = true
                hasLoaded = true
                lastError = nil
                return
            }
            HLLog.ui.error("Visits request failed: \(LogSanitizer.redact(String(describing: error)))")
            lastError = HLError.userFacingText(for: error)
        }
    }

    public func clearOnLogout() {
        generation += 1
        upcoming = []
        past = []
        isLoading = false
        hasLoaded = false
        lastError = nil
        isRouteMissing = false
    }

    /// Test-only: a list without a request.
    func seedForTesting(_ list: VisitList) {
        apply(list)
        hasLoaded = true
    }

    private func apply(_ list: VisitList) {
        let split = Self.split(list.upcoming + list.past, now: now())
        upcoming = split.upcoming
        past = split.past
    }

    /// Splits at `now`, so a cached answer from yesterday does not keep this
    /// morning's visit under "Upcoming": ahead soonest first, the rest newest
    /// first; the same instant by id, so the order never flickers. A row the
    /// server sent twice is kept once.
    nonisolated static func split(_ visits: [Visit], now: Date) -> (upcoming: [Visit], past: [Visit]) {
        var seen = Set<String>()
        let unique = visits.filter { seen.insert($0.id).inserted }
        let upcoming = unique.filter { $0.occurredAt > now }.sorted { lhs, rhs in
            lhs.occurredAt == rhs.occurredAt ? lhs.id < rhs.id : lhs.occurredAt < rhs.occurredAt
        }
        let past = unique.filter { $0.occurredAt <= now }.sorted { lhs, rhs in
            lhs.occurredAt == rhs.occurredAt ? lhs.id > rhs.id : lhs.occurredAt > rhs.occurredAt
        }
        return (upcoming, past)
    }
}

extension VisitsStore: LogoutClearable {}

/// Whether the visit list is offered at all: not on a server known to be older
/// than the route (1.37.2), and not once the route answered `404` or `403`.
/// An unknown version offers it; the first read settles the rest.
enum VisitsAvailability {
    static let minimumServerVersion = "1.37.2"

    static func isAvailable(serverVersion: String?, routeMissing: Bool) -> Bool {
        if routeMissing { return false }
        guard let serverVersion else { return true }
        return ServerVersionInfo(version: serverVersion).isAtLeast(minimumServerVersion)
    }
}
