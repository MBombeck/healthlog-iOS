import Foundation
import Observation

/// `@MainActor @Observable` store of the visits (HealthLog#2043, #279). One
/// `GET /api/encounters` when the page opens, cache-first, nothing at launch.
///
/// A new visit and an edit show once the server has them; the form waits and
/// keeps what was typed when it refuses. A delete goes at once and offers its
/// way back in the undo hint (``UndoCoordinator``). In the demonstration every
/// write stops at the demo notice before anything changes.
///
/// **PHI.** Reason, outcome and questions are the person's own words. The
/// store is cleared on sign-out and when another record is selected; an answer
/// that arrives after that is dropped (``generation``).
@MainActor
@Observable
public final class VisitsStore {
    /// Booked visits still ahead, soonest first.
    public private(set) var upcoming: [Visit] = []
    /// Visits whose time has come, newest first.
    public private(set) var past: [Visit] = []
    /// The procedures that took place, newest first; read when their page opens.
    public private(set) var procedures: [Visit] = []
    public private(set) var isLoading = false
    public private(set) var hasLoaded = false
    /// The sentence of the last failed read or write.
    public private(set) var lastError: String?
    /// The server has no visit route (`404`) or the grant does not reach it
    /// (`403`): the More row and the sidebar tab go away, the page shows no
    /// error. Held for the session; a sign-out forgets it.
    public private(set) var isRouteMissing = false
    /// The visits read one by one, with everything filed against them.
    private var details: [String: Visit] = [:]

    private let repository: VisitsRepository
    private let now: @Sendable () -> Date
    /// Whether a write may go out; `false` stops it at the demo notice.
    private let writesAllowed: @MainActor () -> Bool
    private let undo: UndoCoordinator?
    @ObservationIgnored private var generation = 0

    init(
        repository: VisitsRepository,
        undo: UndoCoordinator? = nil,
        now: @escaping @Sendable () -> Date = { .now },
        writesAllowed: @escaping @MainActor () -> Bool = { !DemoNotice.intercept() }
    ) {
        self.repository = repository
        self.undo = undo
        self.writesAllowed = writesAllowed
        self.now = now
    }

    public var isEmpty: Bool {
        upcoming.isEmpty && past.isEmpty
    }

    /// The visit, with what is filed against it once its page has read it; a
    /// visit outside the list (a procedure of long ago) from that read alone.
    public func visit(id: String) -> Visit? {
        let row = upcoming.first { $0.id == id } ?? past.first { $0.id == id } ?? procedures.first { $0.id == id }
        return row?.adopting(details[id]) ?? details[id]
    }

    /// Every visit in list order: upcoming, then past.
    public var all: [Visit] {
        upcoming + past
    }

    // MARK: - Read

    public func load(forceRevalidate: Bool = false) async {
        guard !isLoading else { return }
        let started = generation
        isLoading = true
        defer { if started == generation { isLoading = false } }
        do {
            let list = try await repository.list(forceRevalidate: forceRevalidate)
            guard started == generation else { return }
            apply(list.upcoming + list.past)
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

    /// What the read of one visit came to.
    public enum RefreshResult: Equatable, Sendable {
        case read
        /// Deleted elsewhere; it has left the list.
        case gone
        case failed
    }

    /// Reads one visit with everything filed against it.
    @discardableResult
    public func refresh(id: String) async -> RefreshResult {
        let started = generation
        do {
            let visit = try await repository.detail(id: id)
            guard started == generation else { return .failed }
            details[id] = visit
            if all.contains(where: { $0.id == id }) { upsert(visit) }
            return .read
        } catch {
            guard started == generation, VisitsRepository.isVisitNotFound(error) else { return .failed }
            remove(id)
            return .gone
        }
    }

    /// The visit as the server has it now, which is what an edit starts from.
    /// The filed records go back as whole lists, so an edit of an older answer
    /// would take off what was filed meanwhile. `nil` when it could not be read.
    public func fresh(id: String) async -> Visit? {
        await refresh(id: id) == .read ? details[id] : nil
    }

    /// `false` when the history could not be read.
    public func loadProcedures() async -> Bool {
        let started = generation
        guard let fetched = try? await repository.procedures(), started == generation else { return false }
        procedures = fetched
        return true
    }

    /// The visits a record of that day may belong to; none when the server
    /// cannot say.
    public func suggestions(anchor: Date) async -> VisitSuggestions {
        await (try? repository.suggestions(anchor: anchor)) ?? .none
    }

    // MARK: - Writes

    /// Files a visit. `nil` when nothing was saved. The answer names no links:
    /// what went out is what stands. ``CreateAttempt/filed`` tells whether that
    /// was `body` or an earlier try whose answer had been lost.
    func create(_ body: VisitCreate, attempt: CreateAttempt<VisitCreate>) async -> Visit? {
        await write("visit.form.saveFailed") { repository in
            var visit = try await attempt.send(body) { try await repository.create($0, idempotencyKey: $1) }
            visit.links = VisitLinks(filed: attempt.filed ?? body)
            return visit
        }
    }

    /// Sends what changed. An empty patch is no request, and what an earlier
    /// try failed on is settled then.
    public func update(_ visit: Visit, _ patch: VisitPatch) async -> Visit? {
        guard !patch.isEmpty else {
            lastError = nil
            return visit
        }
        return await write("visit.form.saveFailed", editing: visit.id) { try await $0.update(id: visit.id, patch) }
    }

    /// Replaces the questions of a visit. The list shows the change at once
    /// and takes it back when the server refuses it.
    public func saveQuestions(_ questions: [VisitQuestion], for visit: Visit) async -> Bool {
        var changed = visit
        changed.questions = questions
        guard writesAllowed() else { return false }
        let started = generation
        lastError = nil
        replace(changed)
        do {
            _ = try await repository.saveQuestions(id: visit.id, questions)
            return started == generation
        } catch {
            guard started == generation else { return false }
            replace(visit)
            note(error, fallback: "visits.questions.saveFailed")
            return false
        }
    }

    /// Files medications against a visit and takes others off, after the visit
    /// itself is saved.
    public func linkMedications(_ added: [String], removing removed: [String], for id: String) async -> Bool {
        guard !added.isEmpty || !removed.isEmpty else { return true }
        return await link(id, kind: .medication, adding: added, removing: removed)
    }

    /// Files a document against a visit.
    public func linkDocument(_ documentID: String, to id: String) async -> Bool {
        await link(id, kind: .document, adding: [documentID], removing: [])
    }

    private func link(_ id: String, kind: RelatedLink.Kind, adding: [String], removing: [String]) async -> Bool {
        guard writesAllowed() else { return false }
        let started = generation
        lastError = nil
        do {
            try await repository.link(id: id, kind: kind, ids: adding)
            try await repository.link(id: id, kind: kind, ids: removing, isLinked: false)
            return started == generation
        } catch {
            guard started == generation else { return false }
            note(error, fallback: "visits.linkFailed")
            return false
        }
    }

    /// Deletes at once: the row goes and comes back when the server refuses.
    /// Once the server has deleted it, the undo hint offers the way back; not
    /// before, so an undo can never overtake the delete. A visit that is
    /// already gone counts as deleted and has nothing to restore.
    @discardableResult
    public func delete(_ visit: Visit) async -> Bool {
        guard writesAllowed() else { return false }
        let started = generation
        lastError = nil
        let before = (upcoming, past, procedures, details)
        remove(visit.id)
        do {
            try await repository.delete(id: visit.id)
        } catch {
            guard started == generation else { return false }
            if VisitsRepository.isVisitNotFound(error) { return true }
            (upcoming, past, procedures, details) = before
            note(error, fallback: "visits.deleteFailed")
            return false
        }
        guard started == generation else { return false }
        undo?.enqueue(message: String(localized: "visits.deleted")) { [weak self] in
            await self?.restore(visit, generation: started)
        }
        return true
    }

    /// The undo of a delete: the same visit, with everything filed against it.
    private func restore(_ visit: Visit, generation started: Int) async {
        guard started == generation else { return }
        lastError = nil
        do {
            let restored = try await repository.restore(id: visit.id)
            guard started == generation else { return }
            upsert(restored)
        } catch {
            guard started == generation else { return }
            note(error, fallback: "visits.restoreFailed")
        }
    }

    /// One write that answers with the visit. An edited visit gone meanwhile
    /// leaves the list.
    private func write(
        _ fallback: String.LocalizationValue,
        editing id: String? = nil,
        _ send: (VisitsRepository) async throws -> Visit
    ) async -> Visit? {
        guard writesAllowed() else { return nil }
        let started = generation
        lastError = nil
        do {
            let saved = try await send(repository)
            guard started == generation else { return nil }
            details[saved.id] = saved.adopting(details[saved.id])
            // From a treatment series the list may not be read yet; one row
            // alone would pass for the whole of it.
            if hasLoaded { upsert(saved) }
            return saved
        } catch {
            guard started == generation else { return nil }
            if let id, VisitsRepository.isVisitNotFound(error) { remove(id) }
            note(error, fallback: fallback)
            return nil
        }
    }

    public func clearError() {
        lastError = nil
    }

    // MARK: - Logout

    public func clearOnLogout() {
        generation += 1
        upcoming = []
        past = []
        procedures = []
        details = [:]
        isLoading = false
        hasLoaded = false
        lastError = nil
        isRouteMissing = false
    }

    /// Test-only: a list without a request.
    func seedForTesting(_ list: VisitList) {
        apply(list.upcoming + list.past)
        hasLoaded = true
    }

    // MARK: - Helpers

    private func apply(_ visits: [Visit]) {
        let split = Self.split(visits, now: now())
        upcoming = split.upcoming
        past = split.past
    }

    private func upsert(_ visit: Visit) {
        apply([visit] + all.filter { $0.id != visit.id })
        if let index = procedures.firstIndex(where: { $0.id == visit.id }) { procedures[index] = visit }
    }

    /// A changed copy of a visit the store already holds, wherever it stands.
    private func replace(_ visit: Visit) {
        if details[visit.id] != nil { details[visit.id] = visit }
        if all.contains(where: { $0.id == visit.id }) { upsert(visit) }
    }

    private func remove(_ id: String) {
        apply(all.filter { $0.id != id })
        procedures.removeAll { $0.id == id }
        details[id] = nil
    }

    private func note(_ error: Error, fallback: String.LocalizationValue) {
        HLLog.ui.error("Visit write failed: \(LogSanitizer.redact(String(describing: error)))")
        lastError = VisitErrorWording.sentence(for: error, fallback: fallback)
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

/// The sentence a failed visit write shows.
enum VisitErrorWording {
    /// The server's own refusals by name: a series or a doctor that is gone, a
    /// visit that is gone, a field it would not take; a transport failure says
    /// what it always says.
    static func sentence(for error: Error, fallback: String.LocalizationValue) -> String {
        if TreatmentSeriesRefusal.isSeriesNotFound(error) { return String(localized: "series.notFound") }
        if case let HLError.server(status, code, _) = error {
            if code == "encounter.practitioner-not-found" { return String(localized: "practitioners.notFound") }
            if VisitsRepository.isVisitNotFound(error) { return String(localized: "visits.notFound") }
            if status == 404 || status == 422 || status == 409 { return String(localized: fallback) }
        }
        return HLError.userFacingText(for: error)
    }
}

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
