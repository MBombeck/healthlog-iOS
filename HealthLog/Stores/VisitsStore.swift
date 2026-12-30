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
    /// Edits of a visit's questions the server has not answered yet, oldest
    /// first. The page shows them on top of what the server said.
    private var questionEdits: [String: [PendingQuestionEdit]] = [:]
    /// The last write of each visit's questions; the next one waits for it.
    @ObservationIgnored private var questionTurns: [String: Task<Bool, Never>] = [:]
    /// The edits that so far stand on this phone alone: waiting for the
    /// server, or set aside because it refused them.
    private var unsentQuestions: [String: [UnsentVisitQuestion]] = [:]
    /// What stands in the field of each visit. Kept here, not in the view: the
    /// privacy shield rebuilds the page, and a half typed question must not go
    /// with it.
    private var questionDrafts: [String: String] = [:]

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
        guard var visit = row?.adopting(details[id]) ?? details[id] else { return nil }
        if let confirmed = visit.questions {
            let waiting = (unsentQuestions[id] ?? []).filter { !$0.isSetAside && !$0.hasArrived(in: confirmed) }.map(\.edit)
            let onTheWay = (questionEdits[id] ?? []).map(\.edit)
            visit.questions = (waiting + onTheWay).reduce(confirmed) { $1.applied(to: $0) }
        }
        return visit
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

    /// Reads one visit with everything filed against it.
    @discardableResult
    public func refresh(id: String) async -> RecordRefreshResult {
        let started = generation
        do {
            let visit = try await repository.detail(id: id)
            let unsent = await repository.unsentQuestions(visit: id)
            guard started == generation else { return .failed }
            details[id] = visit
            unsentQuestions[id] = unsent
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

    /// Sends one edit of a visit's questions. The page shows it at once; edits
    /// of one visit go out one after another. Without a connection an addition
    /// or a tick waits in the outbox and stays on the page.
    ///
    /// `false`: nothing was done and nothing is kept, so the caller still has
    /// to hold the text. An addition the server refused answers `true`, for it
    /// is kept (``refusedQuestions(for:)``); ``lastError`` says why.
    @discardableResult
    func editQuestions(_ edit: VisitQuestionEdit, for id: String) async -> Bool {
        guard writesAllowed() else { return false }
        lastError = nil
        let pending = PendingQuestionEdit(edit: edit)
        questionEdits[id, default: []].append(pending)
        let before = questionTurns[id]
        let started = generation
        let turn = Task { [weak self] in
            _ = await before?.value
            return await self?.send(pending, for: id, generation: started) ?? false
        }
        questionTurns[id] = turn
        return await turn.value
    }

    private func send(_ pending: PendingQuestionEdit, for id: String, generation started: Int) async -> Bool {
        guard started == generation else { return false }
        do {
            let before = (details[id] ?? all.first { $0.id == id })?.questions ?? []
            let list = try await repository.editQuestions(id: id, pending.edit)
            guard started == generation else { return false }
            settle(pending, for: id)
            adopt(list, for: id)
            offerWayBack(of: pending.edit, in: before, for: id)
            return true
        } catch {
            let unsent = await repository.unsentQuestions(visit: id)
            guard started == generation else { return false }
            settle(pending, for: id)
            unsentQuestions[id] = unsent
            if isKept(pending.edit, after: error) { return true }
            // What stands on the server decides what the page shows next.
            if VisitsRepository.isVisitNotFound(error) || VisitQuestionRefusal(error) != nil { await refresh(id: id) }
            guard started == generation else { return false }
            note(error, fallback: "visits.questions.saveFailed")
            guard case .add = pending.edit else { return false }
            return unsent.contains { $0.isSetAside && $0.edit == pending.edit }
        }
    }

    /// Whether the edit waits in the outbox and goes out by itself.
    private func isKept(_ edit: VisitQuestionEdit, after error: any Error) -> Bool {
        if case .remove = edit { return false }
        return repository.keepsQuestions && (error as? HLError)?.shouldPersistToOutbox == true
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
        questionEdits = [:]
        questionTurns = [:]
        unsentQuestions = [:]
        questionDrafts = [:]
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

// MARK: - Questions kept on this phone

extension VisitsStore {
    /// The questions the server did not take, oldest first. Their words stand
    /// nowhere else.
    func refusedQuestions(for id: String) -> [UnsentVisitQuestion] {
        let confirmed = (details[id] ?? all.first { $0.id == id })?.questions ?? []
        return (unsentQuestions[id] ?? []).filter { question in
            guard question.isSetAside, case .add = question.edit else { return false }
            return !question.hasArrived(in: confirmed)
        }
    }

    /// Sends a refused question once more, as a new request: under its old key
    /// the server repeats the refusal for a day. The kept one goes once the
    /// new one is stored.
    func sendAgain(_ question: UnsentVisitQuestion, for id: String) async {
        guard case let .add(text, done, _) = question.edit else { return }
        if await editQuestions(.add(text: text, done: done), for: id) { await drop(question, for: id) }
    }

    /// Deletes a refused question. The hint puts it back as a new request.
    func discard(_ question: UnsentVisitQuestion, for id: String) async {
        guard case let .add(text, done, _) = question.edit else { return }
        await drop(question, for: id)
        let started = generation
        undo?.enqueue(message: String(localized: "visits.questions.deleted")) { [weak self] in
            await self?.restoreQuestion(.add(text: text, done: done), for: id, generation: started)
        }
    }

    private func drop(_ question: UnsentVisitQuestion, for id: String) async {
        let started = generation
        try? await repository.discardUnsent(question.id)
        let unsent = await repository.unsentQuestions(visit: id)
        guard started == generation else { return }
        unsentQuestions[id] = unsent
    }

    /// Follows the outbox while the visit is on screen: once a waiting edit
    /// has left it, the list is read from the server again.
    func followQuestions(for id: String) async {
        guard let changes = await repository.outboxChanges() else { return }
        for await _ in changes {
            let started = generation
            let unsent = await repository.unsentQuestions(visit: id)
            guard started == generation else { return }
            let known = Set(unsent.map(\.id))
            if (unsentQuestions[id] ?? []).contains(where: { !$0.isSetAside && !known.contains($0.id) }) {
                await refresh(id: id)
            }
            guard started == generation else { return }
            unsentQuestions[id] = unsent
        }
    }

    func questionDraft(for id: String) -> String {
        questionDrafts[id] ?? ""
    }

    /// Takes no more than the server does, so nothing is cut later unseen.
    func setQuestionDraft(_ text: String, for id: String) {
        questionDrafts[id] = text.isEmpty ? nil : text.limited(toUTF16: VisitQuestionsContract.textLimit)
    }

    private func settle(_ pending: PendingQuestionEdit, for id: String) {
        questionEdits[id]?.removeAll { $0.id == pending.id }
        if questionEdits[id]?.isEmpty == true { questionEdits[id] = nil }
    }

    /// The server's list, wherever the store holds the visit.
    private func adopt(_ questions: [VisitQuestion], for id: String) {
        details[id]?.questions = questions
        if var row = all.first(where: { $0.id == id }) {
            row.questions = questions
            upsert(row)
        }
    }

    /// A removed question can be put back where it stood.
    private func offerWayBack(of edit: VisitQuestionEdit, in list: [VisitQuestion], for id: String) {
        guard case let .remove(question) = edit, let at = list.firstIndex(where: { $0.id == question }) else { return }
        let back = VisitQuestionEdit.add(text: list[at].text, done: list[at].done, index: at)
        let started = generation
        undo?.enqueue(message: String(localized: "visits.questions.deleted")) { [weak self] in
            await self?.restoreQuestion(back, for: id, generation: started)
        }
    }

    private func restoreQuestion(_ edit: VisitQuestionEdit, for id: String, generation started: Int) async {
        guard started == generation else { return }
        await editQuestions(edit, for: id)
    }
}

extension VisitsStore: LogoutClearable {}

/// An edit of a visit's questions on its way to the server.
private struct PendingQuestionEdit: Identifiable {
    let id = UUID()
    let edit: VisitQuestionEdit
}

/// The sentence a failed visit write shows.
enum VisitErrorWording {
    /// The server's own refusals by name: a series or a doctor that is gone, a
    /// visit that is gone, a field it would not take; a transport failure says
    /// what it always says.
    static func sentence(for error: Error, fallback: String.LocalizationValue) -> String {
        if TreatmentSeriesRefusal.isSeriesNotFound(error) { return String(localized: "series.notFound") }
        if case let HLError.server(status, code, _) = error {
            if code == "encounter.practitioner-not-found" { return String(localized: "practitioners.notFound") }
            if let refusal = VisitQuestionRefusal(error) { return sentence(for: refusal) }
            if VisitsRepository.isVisitNotFound(error) { return String(localized: "visits.notFound") }
            if status == 404 || status == 422 || status == 409 { return String(localized: fallback) }
        }
        return HLError.userFacingText(for: error)
    }

    private static func sentence(for refusal: VisitQuestionRefusal) -> String {
        switch refusal {
        case .locked: String(localized: "visits.questions.locked")
        case .gone: String(localized: "visits.questions.gone")
        case .full: String(localized: "visits.questions.full")
        }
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
