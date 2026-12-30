import Foundation
import Observation

/// `@MainActor @Observable` store of the imaging exams (server 1.50.0,
/// `records.imaging`, #203). One read of `GET /api/imaging` gives the
/// list, newest first; writes go straight to the server and the list follows
/// the server's answer.
///
/// **PHI.** Body part, clinic, requesting doctor and conclusion are the
/// person's own words. The store is cleared on sign-out and when another
/// record is selected; an answer that arrives after that is dropped
/// (``generation``).
@MainActor
@Observable
public final class ImagingStore {
    public private(set) var exams: [ImagingExam] = []
    public private(set) var isLoading = false
    public private(set) var hasLoaded = false
    /// The sentence of the last failed read or write.
    public private(set) var lastError: String?

    /// The exams read one by one. An exam the list does not have (yet) stands
    /// on its page from this.
    private var opened: [String: ImagingExam] = [:]

    private let repository: ImagingRepository
    /// Bumped by ``clearOnLogout()``: an answer for the record that was
    /// left must not land in the next one.
    @ObservationIgnored private var generation = 0

    public init(repository: ImagingRepository) {
        self.repository = repository
    }

    public func exam(id: String) -> ImagingExam? {
        exams.first { $0.id == id } ?? opened[id]
    }

    // MARK: - Read

    public func load() async {
        guard !isLoading else { return }
        let started = generation
        isLoading = true
        defer { if started == generation { isLoading = false } }
        do {
            let fetched = try await repository.list()
            guard started == generation else { return }
            exams = Self.sorted(fetched)
            hasLoaded = true
            lastError = nil
        } catch {
            guard started == generation else { return }
            note(error, fallback: "imaging.loadError")
        }
    }

    /// Reads one exam again (its page after a push, or after an edit
    /// elsewhere). A `404` takes it out of the list. The list takes the exam
    /// only once it has been read; one row alone would pass for the whole of it.
    @discardableResult
    public func refresh(id: String) async -> RecordRefreshResult {
        let started = generation
        do {
            let fresh = try await repository.exam(id: id)
            guard started == generation else { return .failed }
            opened[id] = fresh
            if hasLoaded { upsert(fresh) }
            lastError = nil
            return .read
        } catch {
            guard started == generation else { return .failed }
            if ImagingRepository.isNotFound(error) {
                remove(id)
                return .gone
            }
            note(error)
            return .failed
        }
    }

    // MARK: - Writes

    /// Records an exam under `key`; the sheet keeps the key until this
    /// succeeds, so a retry after a lost answer lands once.
    @discardableResult
    func create(_ body: ImagingExamCreate, attempt: CreateAttempt<ImagingExamCreate>) async -> ImagingExam? {
        let started = generation
        lastError = nil
        do {
            let created = try await attempt.send(body) { try await repository.create($0, idempotencyKey: $1) }
            guard started == generation else { return nil }
            upsert(created)
            return created
        } catch {
            guard started == generation else { return nil }
            note(error)
            return nil
        }
    }

    /// Sends what changed; an empty patch is no request at all.
    @discardableResult
    public func update(_ exam: ImagingExam, _ patch: ImagingExamPatch) async -> ImagingExam? {
        guard !patch.isEmpty else { return exam }
        let started = generation
        lastError = nil
        do {
            let updated = try await repository.update(id: exam.id, patch)
            guard started == generation else { return nil }
            opened[updated.id] = updated
            if hasLoaded { upsert(updated) }
            return updated
        } catch {
            guard started == generation else { return nil }
            if ImagingRepository.isNotFound(error) { remove(exam.id) }
            note(error)
            return nil
        }
    }

    /// A hard delete after the question; the files stay in the vault. An
    /// exam that is already gone counts as deleted.
    @discardableResult
    public func delete(_ exam: ImagingExam) async -> Bool {
        let started = generation
        lastError = nil
        do {
            try await repository.delete(id: exam.id)
        } catch {
            guard started == generation else { return false }
            guard ImagingRepository.isNotFound(error) else {
                note(error, fallback: "imaging.deleteFailed")
                return false
            }
        }
        guard started == generation else { return false }
        remove(exam.id)
        return true
    }

    public func clearError() {
        lastError = nil
    }

    // MARK: - Logout

    public func clearOnLogout() {
        generation += 1
        exams = []
        opened = [:]
        isLoading = false
        hasLoaded = false
        lastError = nil
    }

    /// Test-only: a list without a request.
    func seedForTesting(_ exams: [ImagingExam]) {
        self.exams = Self.sorted(exams)
        hasLoaded = true
    }

    // MARK: - Helpers

    /// Newest exam first; the same day by the server's id order (descending).
    nonisolated static func sorted(_ exams: [ImagingExam]) -> [ImagingExam] {
        exams.sorted { lhs, rhs in
            let left = lhs.dayKey ?? "", right = rhs.dayKey ?? ""
            return left != right ? left > right : lhs.id > rhs.id
        }
    }

    private func upsert(_ exam: ImagingExam) {
        exams.removeAll { $0.id == exam.id }
        exams = Self.sorted(exams + [exam])
    }

    private func remove(_ id: String) {
        exams.removeAll { $0.id == id }
        opened[id] = nil
    }

    private func note(_ error: Error, fallback: String.LocalizationValue? = nil) {
        HLLog.ui.error("Imaging request failed: \(LogSanitizer.redact(String(describing: error)))")
        lastError = ImagingErrorWording.sentence(for: error, fallback: fallback)
    }
}

extension ImagingStore: LogoutClearable {}

/// The sentence a failed exam request shows.
enum ImagingErrorWording {
    /// The server's own refusals by name; a transport failure says what
    /// could not be done (`fallback`) where the call names it.
    static func sentence(for error: Error, fallback: String.LocalizationValue? = nil) -> String {
        if ImagingRepository.isNotFound(error) { return String(localized: "imaging.notFound") }
        if ImagingRepository.isInvalid(error) { return String(localized: "imaging.saveFailed") }
        if let fallback, case HLError.server = error { return String(localized: fallback) }
        return HLError.userFacingText(for: error)
    }
}
