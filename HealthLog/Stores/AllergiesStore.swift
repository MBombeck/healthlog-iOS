import Foundation
import Observation

/// `@MainActor @Observable` store backing the native ALLERGY records surface
/// (v1.25 `W-RECORDS`). Loads the allergy list via ``AllergiesRepository`` and
/// drives optimistic create / update / delete.
///
/// **PHI.** The decrypted `reaction` + `note` free-text live in ``records`` —
/// this store conforms to `LogoutClearable` so the cascade wipes it on logout
/// (the next user never inherits the predecessor's allergies). Errors are routed
/// through `LogSanitizer.redact`; the PHI fields are never logged.
///
/// **Deferred-delete undo (no restore endpoint).** The server soft-delete has no
/// inverse, so a swipe-delete removes the row at once and stores the delete in the
/// outbox at once; only its request waits for the undo window (``UndoHold``).
/// Undo takes the stored delete away and re-inserts the row in place: nothing
/// reached the server, so the record (id + createdAt + encrypted PHI) is
/// preserved exactly. Closing the app in the window keeps the delete.
@MainActor
@Observable
public final class AllergiesStore {
    public private(set) var records: [AllergyDTO] = []
    public private(set) var isLoading = false
    public private(set) var lastError: String?

    /// The undo window an optimistic delete asks for, in seconds. The window it
    /// gets is ``UndoCoordinator/Action/ttl``.
    public static let deleteUndoWindow: TimeInterval = 5
    private let undoWindow: TimeInterval

    private let repository: AllergiesRepository
    private let undo: UndoCoordinator?
    private var isReloading = false
    private let deletes = UndoableDeletes()

    public init(
        repository: AllergiesRepository,
        undo: UndoCoordinator? = nil,
        undoWindow: TimeInterval = AllergiesStore.deleteUndoWindow
    ) {
        self.undoWindow = undoWindow
        self.repository = repository
        self.undo = undo
    }

    // MARK: - Load

    /// Load the allergy list. No-op while a reload is already in flight.
    public func load(includeInactive: Bool = true) async {
        guard !isReloading else { return }
        isReloading = true
        isLoading = true
        defer {
            isLoading = false
            isReloading = false
        }
        do {
            let fetched = try await repository.list(includeInactive: includeInactive)
            // A record whose delete is stored here and not yet at the server is
            // still in the server's list: in the undo window, without a
            // connection, and right after a restart. It stays away.
            let going = await repository.waitingDeletes()
            records = going.isEmpty ? fetched : fetched.filter { !going.contains($0.id) }
            lastError = nil
        } catch {
            applyError(error)
        }
    }

    // MARK: - Writes

    /// Create an allergy, then reload. Returns the created record on success.
    ///
    /// **Offline create is SUCCESS, not failure.** When the network attempt
    /// fails retriably the repo durably enqueues the create under a STABLE
    /// idempotency key and re-throws `HLError.shouldPersistToOutbox`. We treat that
    /// as success (insert an optimistic row, return it) — mirroring `commitDelete`
    /// — so the user does NOT see a "save failed" sheet and re-tap, which would mint
    /// a SECOND idempotency key and create a DUPLICATE clinical record on reconnect.
    /// The outbox replays the original write exactly once; the next online reload
    /// reconciles the optimistic row with the server record.
    @discardableResult
    public func create(_ body: AllergyCreate) async -> AllergyDTO? {
        lastError = nil
        // Mint the optimistic id UP FRONT and stamp it on the
        // queued create so a later offline edit/delete of this record (which
        // targets the same optimistic id) is remapped to the server id when the
        // create replays, instead of 404-ing.
        let clientEntityId = OutboxQueue.makeProvisionalEntityID()
        do {
            let created = try await repository.create(body, clientEntityId: clientEntityId)
            await load()
            return created
        } catch let err as HLError where err.shouldPersistToOutbox {
            let optimistic = Self.optimisticAllergy(from: body, id: clientEntityId)
            records.insert(optimistic, at: 0)
            lastError = nil
            return optimistic
        } catch {
            applyError(error)
            return nil
        }
    }

    /// Update an allergy, then reload. Returns `true` on success.
    ///
    /// **An offline (durably enqueued) update is SUCCESS.** Same rationale as
    /// `create`: surfacing it as a failure invites a retry that mints a second
    /// idempotency key → a duplicate PATCH on reconnect. The outbox replays the
    /// queued PATCH once; the next online reload reflects the server state.
    @discardableResult
    public func update(id: String, _ patch: AllergyPatch) async -> Bool {
        lastError = nil
        do {
            _ = try await repository.update(id: id, patch)
            await load()
            return true
        } catch let err as HLError where err.shouldPersistToOutbox {
            lastError = nil
            return true
        } catch {
            applyError(error)
            return false
        }
    }

    /// Optimistically remove an allergy + surface a `HLUndoToast`. The row is
    /// dropped from the in-memory list and its delete stored immediately; the
    /// request waits until the undo window elapses (there is no restore endpoint,
    /// so we must not hit the network until the user has had the chance to undo).
    /// Undo removes the stored delete and re-inserts the row in place.
    public func delete(_ record: AllergyDTO, undoMessage: String) {
        guard let index = records.firstIndex(where: { $0.id == record.id }) else { return }
        records.remove(at: index)
        lastError = nil

        // The request waits exactly as long as the hint stands: the
        // coordinator keeps it longer while VoiceOver runs.
        let window = undo?.enqueue(message: undoMessage, ttl: undoWindow) { [weak self] in
            await self?.takeBack(record, at: index)
        }.ttl ?? undoWindow
        deletes.start(record.id, for: window) { [repository] hold in
            _ = try await repository.delete(id: record.id, after: hold)
        } refused: { [weak self] error in
            if AllergiesRepository.isNotFound(error) { return } // already gone — benign
            self?.showAgain(record, at: index)
            self?.applyError(error)
        }
    }

    /// Undo. A delete already on its way cannot be taken back, and the row
    /// stays away instead of pretending it was.
    private func takeBack(_ record: AllergyDTO, at index: Int) async {
        guard await deletes.takeBack(record.id) else { return }
        showAgain(record, at: index)
    }

    /// Puts a row back where it stood.
    private func showAgain(_ record: AllergyDTO, at index: Int) {
        guard !records.contains(where: { $0.id == record.id }) else { return }
        records.insert(record, at: min(index, records.count))
    }

    /// Before a sign-out: a delete still in its undo window goes out.
    func finishDeletes() async {
        await deletes.sendNow()
    }

    // MARK: - Logout

    /// Drop every in-memory snapshot on logout so the next user never inherits
    /// the previous user's allergies (PHI). A stored delete stays with its account.
    public func clearOnLogout() {
        deletes.postponeAll()
        records = []
        isLoading = false
        isReloading = false
        lastError = nil
    }

    /// Test-only — populate the in-memory snapshot without a network round-trip so
    /// the logout-wipe suite can prove `clearOnLogout` purges the PHI.
    func seedForTesting(records: [AllergyDTO]) {
        self.records = records
    }

    // MARK: - Private

    /// Build an optimistic in-memory row for an offline-queued create. Carries
    /// a temporary `optimistic-…` id so it never collides with a server id; the
    /// next online reload replaces the whole snapshot with the server records
    /// (under the same idempotency key), so the placeholder is transient.
    private static func optimisticAllergy(from body: AllergyCreate, id: String) -> AllergyDTO {
        let now = ISO8601DateFormatter().string(from: Date.now)
        return AllergyDTO(
            id: id,
            substance: body.substance,
            category: body.category ?? .other,
            type: body.type ?? .allergy,
            severity: body.severity,
            status: body.status ?? .active,
            onsetAt: body.onsetAt,
            reaction: body.reaction,
            note: body.note,
            createdAt: now,
            updatedAt: now
        )
    }

    /// The visible error is localized copy, not a Swift description.
    /// `String(describing:)` printed the enum case (`notPersisted("…")`) onto a
    /// user-facing surface; the sanitized description belongs in the log line,
    /// where triage reads it. `HLError.userFacingText(for:)` resolves the
    /// sentence the user is owed.
    private func applyError(_ error: Error) {
        HLLog.ui.error("Allergies write failed: \(LogSanitizer.redact(String(describing: error)))")
        lastError = HLError.userFacingText(for: error)
    }
}
