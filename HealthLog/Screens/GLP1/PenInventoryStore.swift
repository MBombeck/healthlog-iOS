import Foundation
import Observation

/// Backing store for the pen-inventory section.
///
/// **Server round-trip.** `GLP1LocalRepository` is the optimistic
/// on-device cache; when a server pairing exists (`serverRepo != nil`) every
/// add / mark-finished / delete is *also* mirrored to
/// `…/medications/[id]/inventory` through the Outbox + idempotency-key pipeline
/// (`MedicationTherapyLogRepository`). The authoritative running-low math +
/// state machine live server-side; iOS posts the user intent and reconciles the
/// computed rows on load. Without a server repo (`serverRepo == nil`) it
/// stays purely local: nothing is enqueued, nothing replays.
@MainActor
@Observable
public final class PenInventoryStore {
    public let medicationID: String
    public private(set) var pens: [PenInventoryEntrySnapshot] = []
    public private(set) var error: HLError?
    public private(set) var isLoading: Bool = false

    private let repo: GLP1LocalRepository
    private let serverRepo: MedicationTherapyLogRepository?

    /// Default doses-per-pen when the local UI does not capture a count. A
    /// standard GLP-1 weekly pen carries four weekly doses; the server clamps
    /// 1–100, and the user can correct it on the web/detail screen.
    private static let defaultDosesPerPen = 4

    public init(
        medicationID: String,
        repo: GLP1LocalRepository,
        serverRepo: MedicationTherapyLogRepository? = nil
    ) {
        self.medicationID = medicationID
        self.repo = repo
        self.serverRepo = serverRepo
    }

    public func load() async {
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            pens = try await repo.pens(medicationID: medicationID)
            // **Back-fill from the server (v1.31.0).** The reason the
            // back-fill was skipped in v0.12 is gone: `MedicationInventoryItem`
            // carries `manufacturer` + `doseStrength` since migration 0256, so a
            // pen registered on the web is a complete pen row, not a blank card.
            // A row that carries neither field is NOT a pen entry (a tablet pack
            // registered in the generic "Bestand" section) and is skipped —
            // fabricating empty cards is worse than showing nothing.
            //
            // Failures are swallowed (offline → the local list stands).
            if let serverRepo {
                // Before the read: a create that lands in between still counts
                // as waiting, and its pen is matched on the next load.
                let creates = await serverRepo.waitingInventoryCreates(medicationID: medicationID)
                if let rows = try? await serverRepo.inventory(medicationID: medicationID) {
                    await backfill(from: rows, waitingCreates: creates, serverRepo: serverRepo)
                }
            }
        } catch let err as HLError {
            error = err
        } catch {
            self.error = .unknown(String(describing: error))
        }
    }

    /// Logs a new pen. Answers `nil` once the pen is on the device (and on the
    /// server, queued for it, or kept local because the server could not take
    /// it) and the failure otherwise, so the sheet can stay open with the
    /// entry. A pen the server refused as invalid is taken back off the device:
    /// left there it would never sync, and saving again would log it twice.
    @discardableResult
    public func add(
        manufacturer: String,
        doseStrength: String,
        dispensedAt: Date,
        firstUsedAt: Date?,
        notes: String?
    ) async -> HLError? {
        let inserted: PenInventoryEntrySnapshot
        do {
            inserted = try await repo.addPen(
                medicationID: medicationID,
                manufacturer: manufacturer,
                doseStrength: doseStrength,
                dispensedAt: dispensedAt,
                firstUsedAt: firstUsedAt,
                notes: notes
            )
        } catch {
            return Self.hlError(error)
        }
        if let serverRepo {
            // The pen detail travels to the server (v1.31.0) instead of
            // staying device-local, so the same pen renders on the web.
            let body = MedicationInventoryCreate(
                unitsTotal: Double(Self.defaultDosesPerPen),
                containerType: .pen,
                manufacturer: manufacturer,
                doseStrength: doseStrength,
                printedExpiry: nil,
                purchasedAt: dispensedAt,
                notes: notes
            )
            do {
                let created = try await serverRepo.createInventoryItem(medicationID: medicationID, body: body)
                try? await repo.setPenServerID(localID: inserted.id, serverID: created.id)
                if let firstUsedAt {
                    await syncFirstUse(itemID: created.id, firstUsedAt: firstUsedAt)
                }
            } catch let err as HLError where err.shouldPersistToOutbox {
                // Queued for replay (incl. a transient-refresh 401 the
                // repo durably enqueued) — keep the optimistic row, no banner.
            } catch where Self.isFinalRejection(error) {
                try? await repo.deletePen(id: inserted.id)
                return Self.hlError(error)
            } catch {
                // Not a refusal of the entry: an answer that would not decode
                // after a 2xx, or a server without the route. The pen stays on
                // the device as in 1.5.0, and the banner says what happened.
                self.error = Self.hlError(error)
            }
        }
        pens = mergeSortedDescending(existing: pens, inserted: inserted)
        return nil
    }

    /// The pen itself is saved either way (its server row exists),
    /// but a dropped first-use flip means the server-side running-low math
    /// counts from the wrong date. A durably queued failure stays silent (the
    /// outbox replays it); everything else is logged and shown on the screen.
    private func syncFirstUse(itemID: String, firstUsedAt: Date) async {
        guard let serverRepo else { return }
        do {
            _ = try await serverRepo.updateInventoryItem(
                medicationID: medicationID,
                itemID: itemID,
                patch: MedicationInventoryPatch(markAsFirstUseAt: .set(firstUsedAt))
            )
        } catch let err as HLError where err.shouldPersistToOutbox {
            // Queued for replay — the flip is not lost.
        } catch {
            HLLog.ui.error("Pen first-use sync failed: \(String(describing: error))")
            self.error = Self.hlError(error)
        }
    }

    /// The same for a pen used up before its row had an id.
    private func syncUsedUp(itemID: String) async {
        guard let serverRepo else { return }
        do {
            _ = try await serverRepo.updateInventoryItem(
                medicationID: medicationID, itemID: itemID, patch: MedicationInventoryPatch(markAsUsedUp: true)
            )
        } catch let err as HLError where err.shouldPersistToOutbox {
            // Queued for replay.
        } catch {
            HLLog.ui.error("Pen used-up sync failed: \(LogSanitizer.redact(String(describing: error)))")
            self.error = Self.hlError(error)
        }
    }

    /// Marks a pen as used up. A failure lands in ``error`` for the screen's
    /// banner; the answer tells the caller whether it worked.
    @discardableResult
    public func markFinished(id: String) async -> Bool {
        error = nil
        do {
            let serverID = try? await repo.penServerID(localID: id)
            try await repo.markPenFinished(id: id, finishedAt: .now)
            pens = try await repo.pens(medicationID: medicationID)
            if let serverRepo, let serverID {
                do {
                    _ = try await serverRepo.updateInventoryItem(
                        medicationID: medicationID,
                        itemID: serverID,
                        patch: MedicationInventoryPatch(markAsUsedUp: true)
                    )
                } catch let err as HLError where err.shouldPersistToOutbox {
                    // Queued for replay (incl. a transient-refresh 401) — no banner.
                }
            }
            return true
        } catch {
            self.error = Self.hlError(error)
            return false
        }
    }

    /// Deletes a pen. A failure lands in ``error`` for the screen's banner.
    @discardableResult
    public func delete(id: String) async -> Bool {
        error = nil
        do {
            let removed = pens.first { $0.id == id }
            let serverID = await serverID(ofPen: id, loaded: removed)
            try await repo.deletePen(id: id)
            pens.removeAll { $0.id == id }
            if let serverRepo, let serverID {
                do {
                    try await serverRepo.deleteInventoryItem(medicationID: medicationID, itemID: serverID)
                } catch let err as HLError where err.shouldPersistToOutbox {
                    // Queued for replay (incl. a transient-refresh 401) — no banner.
                }
            }
            return true
        } catch {
            self.error = Self.hlError(error)
            return false
        }
    }

    /// The server read the entry and refused it for good (400, 422: what the
    /// GLP-1 routes answer a body they reject). Only then is the local row
    /// taken back; every other failure keeps it.
    nonisolated static func isFinalRejection(_ error: Error) -> Bool {
        guard case let HLError.server(status, _, _) = error else { return false }
        return status == 400 || status == 422
    }

    nonisolated static func hlError(_ error: Error) -> HLError {
        (error as? HLError) ?? .unknown(String(describing: error))
    }

    // MARK: - Server back-fill (#52)

    /// The pen detail carried by a server inventory row, or `nil` when the row is
    /// not a pen entry at all.
    ///
    /// A generic container (a tablet pack registered in the "Bestand" section)
    /// carries neither `manufacturer` nor `doseStrength`; replaying it here would
    /// fabricate a blank pen card. One populated field is enough to qualify — the
    /// view omits the half that is missing rather than rendering an empty line.
    /// `nonisolated static` so the classification is unit-testable off the actor.
    nonisolated static func penDetail(
        from row: MedicationInventoryItemDTO
    ) -> (manufacturer: String, doseStrength: String)? {
        let manufacturer = row.manufacturer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let doseStrength = row.doseStrength?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !manufacturer.isEmpty || !doseStrength.isEmpty else { return nil }
        return (manufacturer, doseStrength)
    }

    /// The server's copy of a pen this device logged: same maker, same dose,
    /// same purchase instant (the wire keeps whole seconds).
    nonisolated static func isSame(
        _ pen: PenInventoryEntrySnapshot,
        manufacturer: String?,
        doseStrength: String?,
        purchasedAt: Date?
    ) -> Bool {
        let clean = { (text: String?) in text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        guard let purchasedAt else { return false }
        return clean(manufacturer) == clean(pen.manufacturer) && clean(doseStrength) == clean(pen.doseStrength)
            && abs(purchasedAt.timeIntervalSince(pen.dispensedAt)) < 1
    }

    private nonisolated static func isSame(_ row: MedicationInventoryItemDTO, as pen: PenInventoryEntrySnapshot) -> Bool {
        isSame(pen, manufacturer: row.manufacturer, doseStrength: row.doseStrength, purchasedAt: row.purchasedAt)
    }

    /// The server's id of a pen about to be deleted. One logged offline has
    /// none on the device: while it waits to be sent it is taken back, and
    /// afterwards the server is asked for it.
    private func serverID(ofPen id: String, loaded: PenInventoryEntrySnapshot?) async -> String? {
        if let stored = try? await repo.penServerID(localID: id) { return stored }
        guard let serverRepo, let loaded else { return nil }
        let withdrawn = await serverRepo.withdrawInventoryItem(medicationID: medicationID) {
            Self.isSame(loaded, manufacturer: $0.manufacturer, doseStrength: $0.doseStrength, purchasedAt: $0.purchasedAt)
        }
        if withdrawn { return nil }
        let known = Set(pens.compactMap(\.serverID))
        let rows = try? await serverRepo.inventory(medicationID: medicationID)
        return rows?.first { !known.contains($0.id) && Self.isSame($0, as: loaded) }?.id
    }

    /// **A pen logged offline learns the id it got** once the outbox has sent
    /// it. Before, its server row was added beside it, unopened, and the day
    /// it was opened never reached the server.
    ///
    /// Such a pair of an earlier build is joined too: the person's own row
    /// takes the id and the copy goes. A pen whose create still waits is left
    /// alone, so two equal pens stay two.
    ///
    /// Answers the ids whose device row says more than the server's.
    private func adoptArrivedPens(
        from rows: [MedicationInventoryItemDTO],
        waitingCreates creates: [MedicationInventoryCreate]
    ) async -> Set<String> {
        let stored = await (try? repo.pens(medicationID: medicationID)) ?? pens
        let unnamed = stored.filter { $0.serverID == nil }
        let waiting = Set(OfflineEntryMatch.pairs(unnamed, creates) { pen, create in
            Self.isSame(pen, manufacturer: create.manufacturer, doseStrength: create.doseStrength, purchasedAt: create.purchasedAt)
        }.map(\.local))
        let arrived = unnamed.indices.filter { !waiting.contains($0) }.map { unnamed[$0] }
        guard !arrived.isEmpty else { return [] }
        let known = Set(stored.compactMap(\.serverID))
        var ahead: Set<String> = []
        // First the rows no pen of the device stands for, then the copies.
        for candidates in [rows.filter { !known.contains($0.id) }, rows.filter { known.contains($0.id) }] {
            let open = arrived.filter { pen in !ahead.contains(pen.id) }
            for pair in OfflineEntryMatch.pairs(open, candidates, isSame: { Self.isSame($1, as: $0) }) {
                let pen = open[pair.local], row = candidates[pair.remote]
                ahead.insert(pen.id)
                if let copy = stored.first(where: { $0.serverID == row.id }) { try? await repo.deletePen(id: copy.id) }
                try? await repo.setPenServerID(localID: pen.id, serverID: row.id)
                if let firstUsedAt = pen.firstUsedAt, row.firstUseAt == nil {
                    await syncFirstUse(itemID: row.id, firstUsedAt: firstUsedAt)
                    ahead.insert(row.id)
                }
                if pen.finishedAt != nil, row.state != "USED_UP" {
                    await syncUsedUp(itemID: row.id)
                    ahead.insert(row.id)
                }
            }
        }
        return ahead
    }

    /// Replay the qualifying server rows into the local pen list, then re-read.
    /// Insert-or-update is keyed on the server id, so a pen opened or used up on
    /// the web converges here instead of duplicating. A pen with a change that
    /// still waits to be sent keeps what the device knows.
    private func backfill(
        from rows: [MedicationInventoryItemDTO],
        waitingCreates: [MedicationInventoryCreate],
        serverRepo: MedicationTherapyLogRepository
    ) async {
        let ahead = await adoptArrivedPens(from: rows, waitingCreates: waitingCreates)
            .union(serverRepo.inventoryItemsWithWaitingChanges(medicationID: medicationID))
        var changed = !ahead.isEmpty
        for row in rows where !ahead.contains(row.id) {
            guard let detail = Self.penDetail(from: row) else { continue }
            let dispensedAt = InventorySanity.validDate(row.purchasedAt)
                ?? InventorySanity.validDate(row.createdAt)
                ?? InventorySanity.validDate(row.firstUseAt)
                ?? .now
            let finishedAt = row.state == "USED_UP"
                ? (InventorySanity.validDate(row.updatedAt) ?? .now)
                : nil
            do {
                try await repo.upsertPenFromServer(
                    serverID: row.id,
                    medicationID: medicationID,
                    manufacturer: detail.manufacturer,
                    doseStrength: detail.doseStrength,
                    dispensedAt: dispensedAt,
                    firstUsedAt: InventorySanity.validDate(row.firstUseAt),
                    finishedAt: finishedAt,
                    notes: row.notes
                )
                changed = true
            } catch {
                // One unwritable row must not sink the rest of the back-fill.
                continue
            }
        }
        guard changed else { return }
        let refreshed = try? await repo.pens(medicationID: medicationID)
        pens = refreshed ?? pens
    }

    // MARK: - Derived data

    /// Currently active pen — first non-finished row with a firstUsedAt
    /// timestamp. Used by the section header to surface "Aktuell in
    /// Gebrauch".
    public var activePen: PenInventoryEntrySnapshot? {
        pens.first { $0.isActive }
    }

    /// Pens that are still unopened (in stock) — used by the "Vorrat"
    /// summary line.
    public var unopenedCount: Int {
        pens.filter { !$0.isActive && !$0.isFinished }.count
    }

    /// Pens marked as finished — used by the history block.
    public var finishedPens: [PenInventoryEntrySnapshot] {
        pens.filter(\.isFinished)
    }

    // MARK: - Internals

    private func mergeSortedDescending(
        existing: [PenInventoryEntrySnapshot],
        inserted: PenInventoryEntrySnapshot
    ) -> [PenInventoryEntrySnapshot] {
        var merged = existing
        merged.append(inserted)
        merged.sort { $0.dispensedAt > $1.dispensedAt }
        return merged
    }
}
