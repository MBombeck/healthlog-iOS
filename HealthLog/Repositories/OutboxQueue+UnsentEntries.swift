import Foundation

// The entries nothing sends any more (``UnsentEntry``), and the two things a
// person can do with each: send it again, or discard it with a way back.

/// Rows taken out of the queue by hand, as they stood, for the undo.
struct DiscardedRows: Sendable {
    fileprivate let rows: [(op: OutboxQueue.Operation, isSetAside: Bool)]

    var isEmpty: Bool {
        rows.isEmpty
    }
}

extension OutboxQueue {
    /// The kinds a person entered as one entry and can judge by its value.
    static let unsentKinds: Set<Operation.Kind> = takeKinds.union([.createMeasurement, .logMood])

    private struct StoredRow {
        let op: Operation
        let isSetAside: Bool
        /// Nothing sends it by itself.
        let isGivenUp: Bool
    }

    /// The signed-in account's rows, oldest first.
    private func storedRows(maxAttempts: Int = OutboxReplayService.defaultMaxAttempts) async -> [StoredRow] {
        let user = currentOwnerProvider()
        let live = await snapshot.map { op in
            StoredRow(
                op: op, isSetAside: false,
                isGivenUp: op.holdReason(maxAttempts: maxAttempts) != nil && !liveSendIDs.contains(op.id)
            )
        }
        let setAside = await deadLetterCount > 0
            ? await deadLetteredOperations.map { StoredRow(op: $0, isSetAside: true, isGivenUp: true) } : []
        return (live + setAside).filter { $0.op.belongs(to: user) }.sorted { $0.op.createdAt < $1.op.createdAt }
    }

    /// The entries nothing sends, the latest first. One the person deleted
    /// before it was sent is not among them.
    func unsentEntries(maxAttempts: Int = OutboxReplayService.defaultMaxAttempts) async -> [UnsentEntry] {
        let rows = await storedRows(maxAttempts: maxAttempts)
        return rows
            .filter { $0.isGivenUp && Self.unsentKinds.contains($0.op.kind) }
            .compactMap { row -> UnsentEntry? in
                guard var content = row.op.unsentContent else { return nil }
                for later in Self.dependents(of: row.op, in: rows) {
                    guard !OutboxReplayService.deleteKinds.contains(later.op.kind) else { return nil }
                    content = later.op.correcting(content)
                }
                return UnsentEntry(id: row.op.id, content: content, reason: .init(row.op))
            }
            .sorted { $0.at > $1.at }
    }

    /// The changes queued on a record only this phone knows.
    private static func dependents(of create: Operation, in rows: [StoredRow]) -> [StoredRow] {
        guard let id = create.ownProvisionalID else { return [] }
        return rows.filter { $0.op.depends(on: id) }
    }

    /// **"Send again".** The entry goes out as it was made, with its own time,
    /// and its correction after it: the replay brings that back in line once
    /// the entry waits again or has landed. For a dose:
    ///
    /// * The server may still hold its first answer under the old header, so
    ///   the row gets a new one; the key in the entry stays.
    /// * It asks first whether the dose was taken since, here or elsewhere
    ///   (``OutboxReplayService/askBeforeResend(_:)``). One entered since on
    ///   this phone and still waiting takes its place at once.
    func resendUnsent(_ ids: [UUID], maxAttempts: Int = OutboxReplayService.defaultMaxAttempts) async throws {
        let rows = await storedRows(maxAttempts: maxAttempts)
        var ready: [UUID] = []
        for row in rows where ids.contains(row.op.id) && row.isGivenUp {
            if Self.takeKinds.contains(row.op.kind) {
                if rows.contains(where: { $0.op.isNewerWord(on: row.op) }) {
                    try await remove(id: row.op.id)
                    continue
                }
                await rewriteDose(row.op) { payload in
                    payload["asksFirst"] = true
                    if Self.hasKeyInEntry(payload) { payload["headerKey"] = IdempotencyKey().raw }
                }
            }
            ready.append(row.op.id)
        }
        let again = ready
        try await mutateStore(named: "outbox.resendUnsent") { store in
            for id in again where try await !(store.resubmit(id: id)) {
                try await store.rearm(id: id)
            }
        }
        await broadcast()
    }

    /// Takes one entry out for good, with what was changed on it since.
    func discardUnsent(_ id: UUID) async throws -> DiscardedRows {
        let rows = await storedRows()
        guard let row = rows.first(where: { $0.op.id == id }), row.isGivenUp else { return DiscardedRows(rows: []) }
        let gone = [row] + Self.dependents(of: row.op, in: rows)
        // What depends on it goes first: alone it would name an unknown record.
        for row in gone.reversed() {
            try await remove(id: row.op.id)
        }
        return DiscardedRows(rows: gone.map { ($0.op, $0.isSetAside) })
    }

    /// The way back: the rows stand as they stood, and still nothing sends them.
    func restore(_ discarded: DiscardedRows) async throws {
        for row in discarded.rows {
            try await mutateStore(named: "outbox.restoreUnsent", runEvenIfRefused: true) {
                try await $0.restore(row.op, isSetAside: row.isSetAside)
            }
        }
        await broadcast()
    }

    /// A take or skip of the dose has landed since: an older one that was given
    /// up has nothing left to say, and sent again it would take the newer back.
    func dropGivenUpDoses(before landed: Operation) async {
        guard Self.takeKinds.contains(landed.kind) else { return }
        for row in await storedRows() where row.isGivenUp && landed.isNewerWord(on: row.op) {
            try? await remove(id: row.op.id)
        }
    }

    /// Gives a queued bulk intake a new `Idempotency-Key` header, on disk. A
    /// row of another shape, or without a key in its entry, stays as it is.
    func renewHeaderKey(of id: UUID) async {
        guard let op = await storedRows().first(where: { $0.op.id == id })?.op else { return }
        await rewriteDose(op) { payload in
            if Self.hasKeyInEntry(payload) { payload["headerKey"] = IdempotencyKey().raw }
        }
    }

    private static func hasKeyInEntry(_ payload: [String: Any]) -> Bool {
        (payload["entry"] as? [String: Any])?["idempotencyKey"] is String
    }

    /// Changes what only the outbox reads of a stored dose; the dose itself
    /// stays as it was queued.
    private func rewriteDose(_ op: Operation, _ change: (inout [String: Any]) -> Void) async {
        guard Self.takeKinds.contains(op.kind),
              var payload = (try? JSONSerialization.jsonObject(with: op.payload)) as? [String: Any] else { return }
        change(&payload)
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        do {
            _ = try await mutateStore(named: "outbox.rewriteDose") { try await $0.replaceStoredPayload(id: op.id, payload: data) }
        } catch {
            // The old header stays: the next send gets the kept answer once
            // more and asks for a new one again.
            HLLog.outbox.error("Outbox dose not rewritten: \(LogSanitizer.redact(String(describing: error)))")
        }
    }
}

extension OutboxQueue.Operation {
    /// Whether this is a later take or skip of the dose `older` is about.
    func isNewerWord(on older: Self) -> Bool {
        OutboxQueue.takeKinds.contains(kind) && id != older.id && createdAt > older.createdAt
            && !doseOrderKeys.isDisjoint(with: older.doseOrderKeys)
    }
}

extension OutboxStore {
    /// Puts back a row that was discarded, sealed anew.
    func restore(_ op: OutboxQueue.Operation, isSetAside: Bool) throws {
        guard try !exists(id: op.id) else { return }
        try enqueue(
            id: op.id, kindRaw: op.kind.rawValue, payload: op.payload, idempotencyKey: op.idempotencyKey,
            createdAt: op.createdAt, attempts: op.attempts, ownerUserID: op.ownerUserID,
            clientEntityId: op.clientEntityId, lastError: op.lastError, isSetAside: isSetAside
        )
    }
}
