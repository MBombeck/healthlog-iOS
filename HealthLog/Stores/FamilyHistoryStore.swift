import Foundation
import Observation

/// `@MainActor @Observable` store backing the native FAMILY-HISTORY records
/// surface (v1.25 `W-RECORDS`). Loads the entry list via
/// ``FamilyHistoryRepository`` and drives optimistic create / update / delete.
///
/// **PHI.** The decrypted `note` free-text lives in ``records`` — this store
/// conforms to `LogoutClearable` so the cascade wipes it on logout. Errors route
/// through `LogSanitizer.redact`; the note is never logged.
///
/// **Deferred-delete undo (no restore endpoint).** Mirrors ``AllergiesStore``: a
/// swipe-delete removes the row and stores the delete at once, only its request
/// waits for the undo window, so an undo takes the stored delete away and
/// re-inserts the row losslessly.
@MainActor
@Observable
public final class FamilyHistoryStore {
    public private(set) var records: [FamilyHistoryEntryDTO] = []
    public private(set) var isLoading = false
    public private(set) var lastError: String?

    /// The undo window an optimistic delete asks for, in seconds. The window it
    /// gets is ``UndoCoordinator/Action/ttl``.
    public static let deleteUndoWindow: TimeInterval = 5
    private let undoWindow: TimeInterval

    private let repository: FamilyHistoryRepository
    private let undo: UndoCoordinator?
    private var isReloading = false
    private let deletes = UndoableDeletes()

    public init(
        repository: FamilyHistoryRepository,
        undo: UndoCoordinator? = nil,
        undoWindow: TimeInterval = FamilyHistoryStore.deleteUndoWindow
    ) {
        self.undoWindow = undoWindow
        self.repository = repository
        self.undo = undo
    }

    // MARK: - Load

    /// Load the family-history list. No-op while a reload is already in flight.
    public func load() async {
        guard !isReloading else { return }
        isReloading = true
        isLoading = true
        defer {
            isLoading = false
            isReloading = false
        }
        do {
            let fetched = try await repository.list()
            // An entry whose delete is stored here and not yet at the server is
            // still in the server's list. It stays away.
            let going = await repository.waitingDeletes()
            records = going.isEmpty ? fetched : fetched.filter { !going.contains($0.id) }
            lastError = nil
        } catch {
            applyError(error)
        }
    }

    // MARK: - Writes

    /// Create an entry, then reload. Returns the created entry on success.
    ///
    /// **Offline create is SUCCESS, not failure.** A retriable failure is
    /// durably enqueued by the repo under a STABLE idempotency key and re-thrown.
    /// We treat that as success (optimistic row + return it) so the user does not
    /// re-tap and mint a SECOND key → a DUPLICATE clinical record on reconnect. The
    /// outbox replays the original write once; the next online reload reconciles.
    @discardableResult
    public func create(_ body: FamilyHistoryCreate) async -> FamilyHistoryEntryDTO? {
        lastError = nil
        // Stamp the optimistic id on the queued create so a
        // later offline edit/delete of this entry is remapped to the server id
        // once the create replays.
        let clientEntityId = OutboxQueue.makeProvisionalEntityID()
        do {
            let created = try await repository.create(body, clientEntityId: clientEntityId)
            await load()
            return created
        } catch let err as HLError where err.shouldPersistToOutbox {
            let optimistic = Self.optimisticEntry(from: body, id: clientEntityId)
            records.insert(optimistic, at: 0)
            lastError = nil
            return optimistic
        } catch {
            applyError(error)
            return nil
        }
    }

    /// Update an entry, then reload. Returns `true` on success.
    ///
    /// **An offline (durably enqueued) update is SUCCESS** (same duplicate-on-
    /// retry rationale as `create`). The outbox replays the queued PATCH once.
    @discardableResult
    public func update(id: String, _ patch: FamilyHistoryPatch) async -> Bool {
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

    /// Optimistically remove an entry + surface a `HLUndoToast`. The network
    /// soft-delete is stored now and sent when the undo window elapses (no
    /// restore endpoint); undo removes it and re-inserts the row in place.
    public func delete(_ record: FamilyHistoryEntryDTO, undoMessage: String) {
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
            if FamilyHistoryRepository.isNotFound(error) { return } // already gone — benign
            self?.showAgain(record, at: index)
            self?.applyError(error)
        }
    }

    /// Undo. A delete already on its way cannot be taken back, and the row
    /// stays away instead of pretending it was.
    private func takeBack(_ record: FamilyHistoryEntryDTO, at index: Int) async {
        guard await deletes.takeBack(record.id) else { return }
        showAgain(record, at: index)
    }

    /// Puts a row back where it stood.
    private func showAgain(_ record: FamilyHistoryEntryDTO, at index: Int) {
        guard !records.contains(where: { $0.id == record.id }) else { return }
        records.insert(record, at: min(index, records.count))
    }

    /// Before a sign-out: a delete still in its undo window goes out.
    func finishDeletes() async {
        await deletes.sendNow()
    }

    // MARK: - Logout

    /// Drop every in-memory snapshot on logout (PHI). A stored delete stays
    /// with its account.
    public func clearOnLogout() {
        deletes.postponeAll()
        records = []
        isLoading = false
        isReloading = false
        lastError = nil
    }

    /// Test-only — populate the in-memory snapshot without a network round-trip.
    func seedForTesting(records: [FamilyHistoryEntryDTO]) {
        self.records = records
    }

    // MARK: - Private

    /// Build an optimistic in-memory row for an offline-queued create. Carries
    /// a temporary `optimistic-…` id; the next online reload replaces the snapshot
    /// with the server records (under the same idempotency key).
    private static func optimisticEntry(from body: FamilyHistoryCreate, id: String) -> FamilyHistoryEntryDTO {
        let now = ISO8601DateFormatter().string(from: Date.now)
        return FamilyHistoryEntryDTO(
            id: id,
            relationship: body.relationship,
            condition: body.condition,
            ageAtOnset: body.ageAtOnset,
            note: body.note,
            createdAt: now,
            updatedAt: now
        )
    }

    private func applyError(_ error: Error) {
        lastError = LogSanitizer.redact(String(describing: error))
    }
}
