import Foundation

/// Server round-trip for the GLP-1 side-effect logbook and
/// pen/vial inventory. Mirrors the medication-intake Outbox pattern verbatim:
/// the online write is attempted first; on a *retriable* `HLError` the write is
/// enqueued on the `OutboxQueue` under its own kind with a persisted
/// idempotency-key, and `OutboxReplayService` re-issues it on reachability +
/// foreground. On 2xx the Outbox entry clears.
///
/// This repo is a pure server seam.
///
/// Contracts consumed:
///   side-effects: `…/medications/[id]/side-effects[/(logId)]/route.ts`
///   inventory:    `…/medications/[id]/inventory[/(itemId)]/route.ts`
public actor MedicationTherapyLogRepository {
    let api: APIClientProtocol
    let outbox: OutboxQueue
    let encoder: JSONEncoder
    /// Remembers what the server offers to log, for use without a connection;
    /// a sign-out empties it with everything else in there.
    private let swr: SWRCoordinator?

    public init(
        api: APIClientProtocol,
        outbox: OutboxQueue,
        encoder: JSONEncoder = .hlDefault,
        swr: SWRCoordinator? = nil
    ) {
        self.api = api
        self.outbox = outbox
        self.encoder = encoder
        self.swr = swr
    }

    // MARK: - Side-effects

    /// GET the side-effect logbook for one medication (SWR read; newest first).
    public func sideEffects(
        medicationID: String,
        sinceDays: Int? = nil,
        limit: Int = 50
    ) async throws -> [MedicationSideEffectDTO] {
        try await sideEffectList(medicationID: medicationID, sinceDays: sinceDays, limit: limit).items
    }

    /// The same GET with what the server offers to log for this medication.
    public func sideEffectList(
        medicationID: String,
        sinceDays: Int? = nil,
        limit: Int = 50
    ) async throws -> MedicationSideEffectListDTO {
        var query: [(String, String)] = [("limit", String(limit))]
        if let sinceDays {
            let from = Calendar.current.date(byAdding: .day, value: -sinceDays, to: .now) ?? .now
            query.append(("from", ISO8601DateFormatter().string(from: from)))
        }
        // #147 (v1.43.7) — a cut answer is asked once more at the route's
        // ceiling (200); the route takes no `offset`.
        let list: MedicationSideEffectListDTO = try await CappedListReader.readUpToCeiling(
            api: api, path: "/api/medications/\(medicationID)/side-effects", query: query,
            limit: limit, ceiling: CappedListReader.sideEffectsCeiling
        )
        if let taxonomy = list.taxonomy {
            await swr?.writeThrough(Self.taxonomyKey(medicationID), value: taxonomy)
        }
        return list
    }

    /// The list last read for this medication, in the language it is shown in.
    public func rememberedTaxonomy(medicationID: String) async -> SideEffectTaxonomy? {
        await swr?.peek(Self.taxonomyKey(medicationID), as: SideEffectTaxonomy.self)?.value
    }

    private static func taxonomyKey(_ medicationID: String) -> CacheKey {
        .sideEffectTaxonomy(medicationID: medicationID, language: AppLanguage.current.rawValue)
    }

    /// POST a new side-effect log. Optimistic-write + Outbox-on-retriable.
    @discardableResult
    public func createSideEffect(
        medicationID: String,
        body: MedicationSideEffectCreate
    ) async throws -> MedicationSideEffectDTO {
        let key = IdempotencyKey()
        return try await writeAhead(
            kind: .createMedicationSideEffect,
            payload: OutboxQueue.Payloads.CreateMedicationSideEffect(medicationId: medicationID, body: body),
            key: key
        ) { [self] in
            try await postSideEffect(medicationID: medicationID, body: body, idempotencyKey: key)
        }
    }

    /// Replay path for `createMedicationSideEffect` — reuses the persisted key.
    @discardableResult
    public func replayCreateSideEffect(
        medicationID: String,
        body: MedicationSideEffectCreate,
        idempotencyKey: String
    ) async throws -> MedicationSideEffectDTO {
        try await postSideEffect(medicationID: medicationID, body: body, idempotencyKey: IdempotencyKey(raw: idempotencyKey))
    }

    /// Takes back an entry that still waits to be sent, so the server never
    /// hears of it. `false` when none waits, or when it is going out or may
    /// already have arrived.
    public func withdrawSideEffect(medicationID: String, entry: String, severity: Int, occurredAt: Date) async -> Bool {
        let outcome = await outbox.withdrawPending(acceptingMaybeLanded: false) { op in
            guard op.kind == .createMedicationSideEffect,
                  let queued = try? JSONDecoder.hlDefault.decode(OutboxQueue.Payloads.CreateMedicationSideEffect.self, from: op.payload),
                  let queuedAt = queued.body.occurredAt else { return false }
            return queued.medicationId == medicationID && queued.body.entry == entry && queued.body.severity == severity
                && abs(queuedAt.timeIntervalSince(occurredAt)) < 1
        }
        if case .withdrawn = outcome { return true }
        return false
    }

    /// DELETE a side-effect log row. Optimistic-write + Outbox-on-retriable.
    public func deleteSideEffect(medicationID: String, logID: String) async throws {
        let key = IdempotencyKey()
        try await writeAhead(
            kind: .deleteMedicationSideEffect,
            payload: OutboxQueue.Payloads.DeleteMedicationSideEffect(medicationId: medicationID, logId: logID),
            key: key
        ) { [self] in
            try await sendDeleteSideEffect(medicationID: medicationID, logID: logID, idempotencyKey: key)
        }
    }

    public func replayDeleteSideEffect(medicationID: String, logID: String, idempotencyKey: String) async throws {
        try await sendDeleteSideEffect(medicationID: medicationID, logID: logID, idempotencyKey: IdempotencyKey(raw: idempotencyKey))
    }

    private func postSideEffect(
        medicationID: String,
        body: MedicationSideEffectCreate,
        idempotencyKey: IdempotencyKey
    ) async throws -> MedicationSideEffectDTO {
        let req: APIRequest<MedicationSideEffectDTO> = try .post(
            "/api/medications/\(medicationID)/side-effects",
            body: body,
            idempotencyKey: idempotencyKey
        )
        return try await api.send(req)
    }

    private func sendDeleteSideEffect(medicationID: String, logID: String, idempotencyKey: IdempotencyKey) async throws {
        let req: APIRequest<MedicationMutationAck> = .delete(
            "/api/medications/\(medicationID)/side-effects/\(logID)",
            idempotencyKey: idempotencyKey
        )
        _ = try await api.send(req)
    }

    // MARK: - Inventory

    /// GET the inventory list for one medication (SWR read).
    public func inventory(medicationID: String) async throws -> [MedicationInventoryItemDTO] {
        try await inventoryList(medicationID: medicationID).items
    }

    /// The same GET with the server's `summary` kept. One
    /// request; the list callers that only want items use ``inventory(medicationID:)``.
    public func inventoryList(medicationID: String) async throws -> MedicationInventoryListDTO {
        let req: APIRequest<MedicationInventoryListDTO> = .get(
            "/api/medications/\(medicationID)/inventory"
        )
        return try await api.send(req)
    }

    /// POST a new pen/vial. Optimistic-write + Outbox-on-retriable.
    @discardableResult
    public func createInventoryItem(
        medicationID: String,
        body: MedicationInventoryCreate
    ) async throws -> MedicationInventoryItemDTO {
        let key = IdempotencyKey()
        return try await writeAhead(
            kind: .createMedicationInventory,
            payload: OutboxQueue.Payloads.CreateMedicationInventory(medicationId: medicationID, body: body),
            key: key
        ) { [self] in
            try await postInventory(medicationID: medicationID, body: body, idempotencyKey: key)
        }
    }

    @discardableResult
    public func replayCreateInventoryItem(
        medicationID: String,
        body: MedicationInventoryCreate,
        idempotencyKey: String
    ) async throws -> MedicationInventoryItemDTO {
        try await postInventory(medicationID: medicationID, body: body, idempotencyKey: IdempotencyKey(raw: idempotencyKey))
    }

    /// The containers whose create still waits to be sent, set-aside ones
    /// included.
    public func waitingInventoryCreates(medicationID: String) async -> [MedicationInventoryCreate] {
        let rows = await outbox.snapshot + outbox.deadLetteredOperations
        return rows.compactMap { Self.queuedCreate($0, medicationID: medicationID) }
    }

    /// The containers with a change or a removal that still waits to be sent:
    /// what the server says of them is older than what the device knows.
    public func inventoryItemsWithWaitingChanges(medicationID: String) async -> Set<String> {
        let ids = await outbox.snapshot.compactMap { op -> String? in
            switch op.kind {
            case .updateMedicationInventory:
                let change = try? JSONDecoder.hlDefault.decode(OutboxQueue.Payloads.UpdateMedicationInventory.self, from: op.payload)
                return change?.medicationId == medicationID ? change?.itemId : nil
            case .deleteMedicationInventory:
                let removal = try? JSONDecoder.hlDefault.decode(OutboxQueue.Payloads.DeleteMedicationInventory.self, from: op.payload)
                return removal?.medicationId == medicationID ? removal?.itemId : nil
            default:
                return nil
            }
        }
        return Set(ids)
    }

    /// Takes back a container that still waits to be sent; `false` when none
    /// waits, or when it is going out or may already have arrived.
    public func withdrawInventoryItem(
        medicationID: String,
        where isWanted: @Sendable (MedicationInventoryCreate) -> Bool
    ) async -> Bool {
        let outcome = await outbox.withdrawPending(acceptingMaybeLanded: false) { op in
            Self.queuedCreate(op, medicationID: medicationID).map(isWanted) ?? false
        }
        if case .withdrawn = outcome { return true }
        return false
    }

    private static func queuedCreate(_ op: OutboxQueue.Operation, medicationID: String) -> MedicationInventoryCreate? {
        guard op.kind == .createMedicationInventory,
              let queued = try? JSONDecoder.hlDefault.decode(OutboxQueue.Payloads.CreateMedicationInventory.self, from: op.payload),
              queued.medicationId == medicationID else { return nil }
        return queued.body
    }

    /// PATCH a pen/vial (mark first-use / used-up / edit expiry / notes).
    @discardableResult
    public func updateInventoryItem(
        medicationID: String,
        itemID: String,
        patch: MedicationInventoryPatch
    ) async throws -> MedicationInventoryItemDTO {
        let key = IdempotencyKey()
        return try await writeAhead(
            kind: .updateMedicationInventory,
            payload: OutboxQueue.Payloads.UpdateMedicationInventory(medicationId: medicationID, itemId: itemID, patch: patch),
            key: key
        ) { [self] in
            try await patchInventory(medicationID: medicationID, itemID: itemID, patch: patch, idempotencyKey: key)
        }
    }

    @discardableResult
    public func replayUpdateInventoryItem(
        medicationID: String,
        itemID: String,
        patch: MedicationInventoryPatch,
        idempotencyKey: String
    ) async throws -> MedicationInventoryItemDTO {
        try await patchInventory(
            medicationID: medicationID,
            itemID: itemID,
            patch: patch,
            idempotencyKey: IdempotencyKey(raw: idempotencyKey)
        )
    }

    /// DELETE a pen/vial. Optimistic-write + Outbox-on-retriable.
    public func deleteInventoryItem(medicationID: String, itemID: String) async throws {
        let key = IdempotencyKey()
        try await writeAhead(
            kind: .deleteMedicationInventory,
            payload: OutboxQueue.Payloads.DeleteMedicationInventory(medicationId: medicationID, itemId: itemID),
            key: key
        ) { [self] in
            try await sendDeleteInventory(medicationID: medicationID, itemID: itemID, idempotencyKey: key)
        }
    }

    public func replayDeleteInventoryItem(medicationID: String, itemID: String, idempotencyKey: String) async throws {
        try await sendDeleteInventory(medicationID: medicationID, itemID: itemID, idempotencyKey: IdempotencyKey(raw: idempotencyKey))
    }

    private func postInventory(
        medicationID: String,
        body: MedicationInventoryCreate,
        idempotencyKey: IdempotencyKey
    ) async throws -> MedicationInventoryItemDTO {
        let req: APIRequest<MedicationInventoryItemDTO> = try .post(
            "/api/medications/\(medicationID)/inventory",
            body: body,
            idempotencyKey: idempotencyKey
        )
        return try await api.send(req)
    }

    private func patchInventory(
        medicationID: String,
        itemID: String,
        patch: MedicationInventoryPatch,
        idempotencyKey: IdempotencyKey
    ) async throws -> MedicationInventoryItemDTO {
        let req: APIRequest<MedicationInventoryItemDTO> = try .patch(
            "/api/medications/\(medicationID)/inventory/\(itemID)",
            body: patch,
            idempotencyKey: idempotencyKey
        )
        return try await api.send(req)
    }

    private func sendDeleteInventory(medicationID: String, itemID: String, idempotencyKey: IdempotencyKey) async throws {
        let req: APIRequest<MedicationMutationAck> = .delete(
            "/api/medications/\(medicationID)/inventory/\(itemID)",
            idempotencyKey: idempotencyKey
        )
        _ = try await api.send(req)
    }

    // MARK: - Outbox helper

    /// Stores the write before it is sent and removes it once it has landed
    /// (``OutboxQueue/writeAhead(_:now:send:)``). A send that fails with no
    /// stored copy behind it surfaces as `HLError.notPersisted`, so the caller
    /// rolls back instead of reporting the write as queued.
    private func writeAhead<Result: Sendable>(
        kind: OutboxQueue.Operation.Kind,
        payload: some Encodable & Sendable,
        key: IdempotencyKey,
        send: @Sendable () async throws -> Result
    ) async throws -> Result {
        let data = try encoder.encode(payload)
        let op = OutboxQueue.Operation(kind: kind, payload: data, idempotencyKey: key.raw)
        return try await outbox.writeAhead(op, send: send)
    }
}
