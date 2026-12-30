import Foundation
import Observation

/// `@MainActor @Observable` store of the vaccinations (HealthLog#2057). One
/// `GET /api/vaccinations` when the page opens, cache-first, nothing at
/// launch.
///
/// **Writes are optimistic.** A new dose, an edit or a delete shows in the
/// list at once; when the server refuses it, the list goes back to what it
/// was and ``lastError`` names why. The sheet stays open with what was typed,
/// so nothing is lost. A delete goes at once and offers its way back in the
/// undo hint (``UndoCoordinator``), which restores the same dose. In the
/// demonstration every write stops at the demo notice before anything
/// changes.
///
/// **PHI.** Vaccine, lot and note are the person's own record. The store is
/// cleared on sign-out and when another record is selected; an answer that
/// arrives after that is dropped (``generation``).
@MainActor
@Observable
public final class VaccinationsStore {
    /// Newest dose first.
    public private(set) var vaccinations: [Vaccination] = []
    /// The boosters already planned, `nil` when the grant does not show them.
    public private(set) var renewals: [VaccinationRenewal]?
    /// The documents filed against a dose, by dose id; a dose without an
    /// entry is one whose documents are not known.
    public private(set) var documents: [String: [ImagingExamDocument]] = [:]
    /// The record's own vaccines, read when the sheet opens.
    public private(set) var customVaccines: [Vaccination.CustomVaccineRef] = []
    public private(set) var isLoading = false
    public private(set) var hasLoaded = false
    /// The sentence of the last failed read or write.
    public private(set) var lastError: String?
    /// The server has no vaccination route (`404`) or the grant does not
    /// reach it (`403`): the More row and the sidebar tab go away, the page
    /// shows no error. Held for the session; a sign-out forgets it.
    public private(set) var isRouteMissing = false

    /// The doses read one by one or written here. A dose the list does not
    /// have (yet) stands on its page from this.
    private var opened: [String: Vaccination] = [:]

    private let repository: VaccinationsRepository
    /// Whether a write may go out; `false` stops it at the demo notice.
    private let writesAllowed: @MainActor () -> Bool
    private let undo: UndoCoordinator?
    @ObservationIgnored private var generation = 0

    init(
        repository: VaccinationsRepository,
        undo: UndoCoordinator? = nil,
        writesAllowed: @escaping @MainActor () -> Bool = { !DemoNotice.intercept() }
    ) {
        self.repository = repository
        self.undo = undo
        self.writesAllowed = writesAllowed
    }

    public var isEmpty: Bool {
        vaccinations.isEmpty
    }

    public func vaccination(id: String) -> Vaccination? {
        vaccinations.first { $0.id == id } ?? opened[id]
    }

    /// The key a write carries the batch expiry under, `nil` while this
    /// server is not known to take it (``VaccinationLotExpiry``).
    func lotExpiryWriteKey(
        serverVersion: String? = UserDefaults.standard.string(forKey: KnownServerVersion.defaultsKey)
    ) -> String? {
        VaccinationLotExpiry.writeKey(observed: vaccinations, serverVersion: serverVersion)
    }

    // MARK: - Read

    public func load(forceRevalidate: Bool = false) async {
        guard !isLoading else { return }
        let started = generation
        isLoading = true
        defer { if started == generation { isLoading = false } }
        do {
            let fetched = try await repository.list(forceRevalidate: forceRevalidate)
            guard started == generation else { return }
            vaccinations = Self.sorted(fetched.vaccinations)
            renewals = fetched.renewals
            hasLoaded = true
            isRouteMissing = false
            lastError = nil
        } catch {
            guard started == generation else { return }
            if error is CancellationError { return }
            if VaccinationsRepository.isRouteMissing(error) {
                vaccinations = []
                isRouteMissing = true
                hasLoaded = true
                lastError = nil
                return
            }
            HLLog.ui.error("Vaccinations request failed: \(LogSanitizer.redact(String(describing: error)))")
            lastError = HLError.userFacingText(for: error)
        }
    }

    /// Reads one dose with its documents; the list leaves those out. A failure
    /// leaves what is known: the page then shows no documents and an edit does
    /// not touch them.
    @discardableResult
    public func refresh(id: String) async -> RecordRefreshResult {
        let started = generation
        do {
            let detail = try await repository.detail(id: id)
            guard started == generation else { return .failed }
            adopt(detail)
            upsert(detail.dose)
            return .read
        } catch {
            guard started == generation, VaccinationsRepository.isDoseNotFound(error) else { return .failed }
            remove(id)
            return .gone
        }
    }

    /// Reads the own vaccines; a server without them, or a failed read,
    /// keeps the last list.
    public func loadCustomVaccines() async {
        let started = generation
        guard let fetched = try? await repository.customVaccines(), started == generation else { return }
        customVaccines = fetched
    }

    // MARK: - Writes

    /// Logs a dose. `preview` stands in the list until the server answers;
    /// a refusal takes it out again. `nil` when nothing was saved.
    @discardableResult
    func create(
        _ body: VaccinationCreate,
        preview: Vaccination,
        attempt: CreateAttempt<VaccinationCreate>
    ) async -> Vaccination? {
        guard writesAllowed() else { return nil }
        let started = generation
        lastError = nil
        upsert(preview)
        do {
            let created = try await attempt.send(body) { try await repository.create($0, idempotencyKey: $1) }
            guard started == generation else { return nil }
            remove(preview.id)
            upsert(created)
            return created
        } catch {
            guard started == generation else { return nil }
            remove(preview.id)
            note(error, fallback: "vaccinations.saveFailed")
            return nil
        }
    }

    /// Sends what changed; `preview` shows the edit until the server answers,
    /// a refusal brings `dose` back as it was. An empty patch is no request.
    @discardableResult
    public func update(_ dose: Vaccination, _ patch: VaccinationPatch, preview: Vaccination) async -> Vaccination? {
        guard !patch.isEmpty else { return dose }
        guard writesAllowed() else { return nil }
        let started = generation
        lastError = nil
        upsert(preview)
        do {
            let updated = try await repository.update(id: dose.id, patch)
            guard started == generation else { return nil }
            adopt(updated)
            upsert(updated.dose)
            await refreshRenewals()
            return updated.dose
        } catch {
            guard started == generation else { return nil }
            if VaccinationsRepository.isDoseNotFound(error) {
                remove(dose.id)
            } else {
                upsert(dose)
            }
            note(error, fallback: "vaccinations.saveFailed")
            return nil
        }
    }

    /// Deletes at once: the row goes and comes back when the server refuses.
    /// Once the server has deleted it, the undo hint offers the way back; not
    /// before, so an undo can never overtake the delete. A dose that is
    /// already gone counts as deleted and has nothing to restore.
    @discardableResult
    public func delete(_ dose: Vaccination) async -> Bool {
        guard writesAllowed() else { return false }
        let started = generation
        lastError = nil
        let before = (vaccinations, opened)
        remove(dose.id)
        do {
            try await repository.delete(id: dose.id)
        } catch {
            guard started == generation else { return false }
            guard VaccinationsRepository.isDoseNotFound(error) else {
                (vaccinations, opened) = before
                note(error, fallback: "vaccinations.deleteFailed")
                return false
            }
            return true
        }
        guard started == generation else { return false }
        undo?.enqueue(message: String(localized: "vaccinations.deleted")) { [weak self] in
            await self?.restore(dose, generation: started)
        }
        await refreshRenewals()
        return true
    }

    /// The undo of a delete: the same dose, with its documents.
    private func restore(_ dose: Vaccination, generation started: Int) async {
        guard started == generation else { return }
        lastError = nil
        do {
            let restored = try await repository.restore(id: dose.id)
            guard started == generation else { return }
            adopt(restored)
            upsert(restored.dose)
            await refreshRenewals()
        } catch {
            guard started == generation else { return }
            note(error, fallback: "vaccinations.restoreFailed")
        }
    }

    // MARK: - Booster

    /// Plans the booster reminder the form asked for. The dose is already
    /// saved, so a failure says that and what to do.
    @discardableResult
    public func planBooster(for dose: Vaccination, _ plan: VaccinationBoosterPlan) async -> Bool {
        guard writesAllowed() else { return false }
        let started = generation
        do {
            try await repository.planBooster(id: dose.id, plan)
            guard started == generation else { return false }
            await load(forceRevalidate: true)
            return true
        } catch {
            guard started == generation else { return false }
            HLLog.ui.error("Vaccination booster failed: \(LogSanitizer.redact(String(describing: error)))")
            lastError = String(localized: "vaccinations.booster.failed")
            return false
        }
    }

    /// A changed, deleted or restored dose may move a planned booster on the
    /// server; with none planned there is nothing to read again.
    private func refreshRenewals() async {
        guard renewals?.isEmpty == false else { return }
        await load(forceRevalidate: true)
    }

    // MARK: - Own vaccines

    /// Adds (`id == nil`) or changes an own vaccine. `nil` when it is saved,
    /// else what the form says; an empty text when the demo stopped it.
    func saveCustomVaccine(
        id: String?,
        _ body: CustomVaccineWrite,
        filing: RecordFiling<CustomVaccineWrite, Vaccination.CustomVaccineRef>
    ) async -> String? {
        guard writesAllowed() else { return "" }
        let started = generation
        do {
            var failure: Error?
            func attempted(
                _ write: () async throws -> Vaccination.CustomVaccineRef
            ) async -> Vaccination.CustomVaccineRef? {
                do {
                    return try await write()
                } catch {
                    failure = error
                    return nil
                }
            }
            func change(_ id: String) async -> Vaccination.CustomVaccineRef? {
                await attempted { try await repository.saveCustomVaccine(id: id, body, idempotencyKey: IdempotencyKey()) }
            }
            let answer: Vaccination.CustomVaccineRef? = if let id {
                await change(id)
            } else {
                await filing.save(body) { body, attempt in
                    await attempted {
                        try await attempt.send(body) { try await add($0, key: $1) }
                    }
                } amend: {
                    await change($0.id)
                }
            }
            guard let saved = answer else { throw failure ?? HLError.unknown("") }
            guard started == generation else { return "" }
            customVaccines = (customVaccines.filter { $0.id != saved.id } + [saved])
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if id != nil { await load(forceRevalidate: true) }
            return nil
        } catch {
            return customError(error, fallback: "vaccinations.custom.saveFailed")
        }
    }

    /// This route remembers no answer by key, it only refuses a second vaccine
    /// of a name. One the list did not know and that says exactly this is the
    /// one an earlier try filed. Any other is a refusal, so the next name is
    /// not held up by this one.
    private func add(_ body: CustomVaccineWrite, key: IdempotencyKey) async throws -> Vaccination.CustomVaccineRef {
        let known = Set(customVaccines.map(\.id))
        do {
            return try await repository.saveCustomVaccine(id: nil, body, idempotencyKey: key)
        } catch let HLError.server(status: 409, code: code, message: message) {
            let ours = try await repository.customVaccines().first { !known.contains($0.id) && body.describes($0) }
            guard let ours else { throw HLError.server(status: 422, code: code, message: message) }
            return ours
        }
    }

    /// Removes an own vaccine; its doses keep the name. `nil` when it is gone.
    public func deleteCustomVaccine(_ vaccine: Vaccination.CustomVaccineRef) async -> String? {
        guard writesAllowed() else { return "" }
        let started = generation
        do {
            try await repository.deleteCustomVaccine(id: vaccine.id)
        } catch {
            if case HLError.server(404, _, _) = error {} else {
                return customError(error, fallback: "vaccinations.custom.deleteFailed")
            }
        }
        guard started == generation else { return nil }
        customVaccines.removeAll { $0.id == vaccine.id }
        await load(forceRevalidate: true)
        return nil
    }

    private func customError(_ error: Error, fallback: String.LocalizationValue) -> String {
        HLLog.ui.error("Own vaccine write failed: \(LogSanitizer.redact(String(describing: error)))")
        return VaccinationErrorWording.sentence(for: error, fallback: fallback)
    }

    public func clearError() {
        lastError = nil
    }

    // MARK: - Logout

    public func clearOnLogout() {
        generation += 1
        vaccinations = []
        renewals = nil
        documents = [:]
        opened = [:]
        customVaccines = []
        isLoading = false
        hasLoaded = false
        lastError = nil
        isRouteMissing = false
    }

    /// Test-only: a list without a request.
    func seedForTesting(_ doses: [Vaccination]) {
        vaccinations = Self.sorted(doses)
        hasLoaded = true
    }

    // MARK: - Helpers

    /// Newest day first; the same day by id, descending, as the server pages.
    nonisolated static func sorted(_ doses: [Vaccination]) -> [Vaccination] {
        var seen = Set<String>()
        return doses.filter { seen.insert($0.id).inserted }.sorted { lhs, rhs in
            let left = lhs.dayKey ?? "", right = rhs.dayKey ?? ""
            return left != right ? left > right : lhs.id > rhs.id
        }
    }

    /// Keeps the documents an answer carries.
    private func adopt(_ detail: VaccinationDetail) {
        if let filed = detail.documents { documents[detail.dose.id] = filed }
    }

    /// The dose as it is now. The list takes it only once it has been read; one
    /// row alone would pass for the whole of it.
    private func upsert(_ dose: Vaccination) {
        opened[dose.id] = dose
        guard hasLoaded else { return }
        vaccinations = Self.sorted(vaccinations.filter { $0.id != dose.id } + [dose])
    }

    private func remove(_ id: String) {
        vaccinations.removeAll { $0.id == id }
        opened[id] = nil
    }

    private func note(_ error: Error, fallback: String.LocalizationValue) {
        HLLog.ui.error("Vaccination write failed: \(LogSanitizer.redact(String(describing: error)))")
        lastError = VaccinationErrorWording.sentence(for: error, fallback: fallback)
    }
}

extension VaccinationsStore: LogoutClearable {}

/// The sentence a failed write shows.
enum VaccinationErrorWording {
    /// The server's own refusals by name: a dose without a vaccine, a dose
    /// that is gone, a field the server would not take; a transport failure
    /// says what it always says.
    static func sentence(for error: Error, fallback: String.LocalizationValue) -> String {
        if case let HLError.server(status, code, _) = error {
            if code == "vaccination.custom.name-taken" { return String(localized: "vaccinations.custom.nameTaken") }
            if code == "vaccination.identity-required" { return String(localized: "vaccinations.form.identityHint") }
            if VaccinationsRepository.isDoseNotFound(error) { return String(localized: "vaccinations.notFound") }
            if status == 404 || status == 422 || status == 409 { return String(localized: fallback) }
        }
        return HLError.userFacingText(for: error)
    }
}

/// Whether the vaccinations are offered at all: the `vaccinations` module is
/// not switched off, the server is not known to be older than the module
/// (1.38.0), and the route did not answer `404` or `403`. An unknown version
/// offers it; the first read settles the rest.
enum VaccinationsAvailability {
    static let minimumServerVersion = "1.38.0"

    static func isAvailable(moduleEnabled: Bool, serverVersion: String?, routeMissing: Bool) -> Bool {
        if !moduleEnabled || routeMissing { return false }
        guard let serverVersion else { return true }
        return ServerVersionInfo(version: serverVersion).isAtLeast(minimumServerVersion)
    }
}
