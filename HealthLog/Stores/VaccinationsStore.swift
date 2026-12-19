import Foundation
import Observation

/// `@MainActor @Observable` store of the vaccinations (HealthLog#2057). One
/// `GET /api/vaccinations` when the page opens, cache-first, nothing at
/// launch.
///
/// **Writes are optimistic.** A new dose, an edit or a delete shows in the
/// list at once; when the server refuses it, the list goes back to what it
/// was and ``lastError`` names why. The sheet stays open with what was typed,
/// so nothing is lost. In the demonstration every write stops at the demo
/// notice before anything changes.
///
/// **PHI.** Vaccine, lot and note are the person's own record. The store is
/// cleared on sign-out and when another record is selected; an answer that
/// arrives after that is dropped (``generation``).
@MainActor
@Observable
public final class VaccinationsStore {
    /// Newest dose first.
    public private(set) var vaccinations: [Vaccination] = []
    public private(set) var isLoading = false
    public private(set) var hasLoaded = false
    /// The sentence of the last failed read or write.
    public private(set) var lastError: String?
    /// The server has no vaccination route (`404`) or the grant does not
    /// reach it (`403`): the More row and the sidebar tab go away, the page
    /// shows no error. Held for the session; a sign-out forgets it.
    public private(set) var isRouteMissing = false

    private let repository: VaccinationsRepository
    /// Whether a write may go out; `false` stops it at the demo notice.
    private let writesAllowed: @MainActor () -> Bool
    @ObservationIgnored private var generation = 0

    init(
        repository: VaccinationsRepository,
        writesAllowed: @escaping @MainActor () -> Bool = { !DemoNotice.intercept() }
    ) {
        self.repository = repository
        self.writesAllowed = writesAllowed
    }

    public var isEmpty: Bool {
        vaccinations.isEmpty
    }

    /// The repository, for the sheet's own reads (own vaccines, address book).
    var repositoryForSheet: VaccinationsRepository {
        repository
    }

    public func vaccination(id: String) -> Vaccination? {
        vaccinations.first { $0.id == id }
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
            vaccinations = Self.sorted(fetched)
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

    // MARK: - Writes

    /// Logs a dose. `preview` stands in the list until the server answers;
    /// a refusal takes it out again. `nil` when nothing was saved.
    @discardableResult
    public func create(
        _ body: VaccinationCreate,
        preview: Vaccination,
        idempotencyKey key: IdempotencyKey
    ) async -> Vaccination? {
        guard writesAllowed() else { return nil }
        let started = generation
        lastError = nil
        upsert(preview)
        do {
            let created = try await repository.create(body, idempotencyKey: key)
            guard started == generation else { return nil }
            vaccinations.removeAll { $0.id == preview.id }
            upsert(created)
            return created
        } catch {
            guard started == generation else { return nil }
            vaccinations.removeAll { $0.id == preview.id }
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
            upsert(updated)
            return updated
        } catch {
            guard started == generation else { return nil }
            if VaccinationsRepository.isDoseNotFound(error) {
                vaccinations.removeAll { $0.id == dose.id }
            } else {
                upsert(dose)
            }
            note(error, fallback: "vaccinations.saveFailed")
            return nil
        }
    }

    /// Deletes after the question: the row goes at once and comes back when
    /// the server refuses. A dose that is already gone counts as deleted.
    @discardableResult
    public func delete(_ dose: Vaccination) async -> Bool {
        guard writesAllowed() else { return false }
        let started = generation
        lastError = nil
        let before = vaccinations
        vaccinations.removeAll { $0.id == dose.id }
        do {
            try await repository.delete(id: dose.id)
        } catch {
            guard started == generation else { return false }
            guard VaccinationsRepository.isDoseNotFound(error) else {
                vaccinations = before
                note(error, fallback: "vaccinations.deleteFailed")
                return false
            }
        }
        return started == generation
    }

    public func clearError() {
        lastError = nil
    }

    // MARK: - Logout

    public func clearOnLogout() {
        generation += 1
        vaccinations = []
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

    private func upsert(_ dose: Vaccination) {
        vaccinations = Self.sorted(vaccinations.filter { $0.id != dose.id } + [dose])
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
