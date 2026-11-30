import Foundation

// The mood twin of `MeasurementsRepository+Provisional`: an entry logged
// offline stands under a `local-…` id, and a delete or edit of it before the
// sync acts on the waiting write itself. Plus the restore the delete undo uses
// (`POST /api/mood-entries/restore`, server 1.16.4), which keeps the entry's
// id, time and level.

extension MoodRepository {
    /// `{ restored: n }` success body of the restore route.
    struct RestoreResponse: Codable {
        let restored: Int
    }

    /// Body of `POST /api/mood-entries/restore` (`{ ids }`, strict, 1 to 200).
    struct RestoreRequest: Codable {
        let ids: [String]
    }

    /// Un-tombstones deleted entries. Not queued on failure: the caller shows
    /// the error and the entry stays deleted. Returns the rows restored.
    @discardableResult
    public func restore(ids: [String]) async throws -> Int {
        let ids = ids.filter { !OutboxQueue.isProvisionalEntityID($0) }
        guard !ids.isEmpty else { return 0 }
        let req: APIRequest<RestoreResponse> = try .post(
            "/api/mood-entries/restore",
            body: RestoreRequest(ids: Array(ids.prefix(200))),
            idempotencyKey: IdempotencyKey()
        )
        let restored = try await api.send(req).restored
        await invalidateMoodCaches()
        return restored
    }

    /// Takes back a delete of `id` that has not left the device.
    func withdrawQueuedDelete(id: String) async -> OutboxQueue.PendingWithdrawal {
        let decoder = JSONDecoder.hlDefault
        return await outbox.withdrawPending { op in
            guard op.kind == .deleteMood else { return false }
            return (try? decoder.decode(OutboxQueue.Payloads.DeleteMood.self, from: op.payload))?.id == id
        }
    }

    /// Delete of an entry whose write has not reached the server.
    func deleteProvisional(_ localID: String) async throws {
        let decoder = JSONDecoder.hlDefault
        let outcome = await outbox.withdrawPending(acceptingMaybeLanded: false) { op in
            Self.isLog(op, of: localID, decoder: decoder)
        }
        switch outcome {
        case .withdrawn:
            return
        case .goingOut:
            let payload = try encoder.encode(OutboxQueue.Payloads.DeleteMood(id: localID))
            try await outbox.enqueueDependent(OutboxQueue.Operation(kind: .deleteMood, payload: payload), on: localID)
        case .absent:
            if let serverID = await outbox.landedServerID(forEntity: localID) {
                try await delete(id: serverID)
            }
        }
    }

    /// Edit of an entry whose write has not reached the server.
    func updateProvisional(_ localID: String, patch: MoodEntryPatch) async throws -> MoodEntry {
        let encoder = encoder
        let decoder = JSONDecoder.hlDefault
        let outcome = await outbox.rewritePending(where: { op in
            Self.isLog(op, of: localID, decoder: decoder)
        }, payload: { op in
            guard let original = try? decoder.decode(MoodEntry.self, from: op.payload),
                  let edited = original.applyingCreatePatch(patch) else { return nil }
            return try? encoder.encode(edited)
        })
        switch outcome {
        case let .rewritten(payload):
            return try decoder.decode(MoodEntry.self, from: payload)
        case .absent:
            if let serverID = await outbox.landedServerID(forEntity: localID) {
                return try await update(id: serverID, patch: patch)
            }
            throw HLError.server(status: 404, code: "mood.notFound", message: "Not a stored mood entry")
        case .goingOut:
            let payload = try encoder.encode(OutboxQueue.Payloads.UpdateMood(id: localID, patch: patch))
            try await outbox.enqueueDependent(OutboxQueue.Operation(kind: .updateMood, payload: payload), on: localID)
            let pending = await outbox.snapshot.first { Self.isLog($0, of: localID, decoder: decoder) }
            guard let original = pending.flatMap({ try? decoder.decode(MoodEntry.self, from: $0.payload) }),
                  let edited = original.applyingCreatePatch(patch) else
            {
                throw HLError.offline
            }
            return edited
        }
    }

    /// The waiting write of `localID`: stamped with it, or (queued by a build
    /// before the stamp) carrying it as its payload id.
    private static func isLog(_ op: OutboxQueue.Operation, of localID: String, decoder: JSONDecoder) -> Bool {
        guard op.kind == .logMood else { return false }
        if let entity = op.clientEntityId { return entity == localID }
        return (try? decoder.decode(MoodEntry.self, from: op.payload))?.id == localID
    }
}

extension MoodEntry {
    /// The entry a waiting write carries after an edit, or `nil` when the edit
    /// names something a create cannot carry (rated factors): such an edit is
    /// queued behind the create instead.
    func applyingCreatePatch(_ patch: MoodEntryPatch) -> MoodEntry? {
        guard patch.ratedFactors == nil else { return nil }
        var next = MoodEntry(
            id: id,
            mood: patch.mood ?? mood,
            tags: patch.tags ?? tags,
            tagKeys: patch.tagKeys ?? tagKeys,
            moodLoggedAt: patch.moodLoggedAt ?? moodLoggedAt,
            source: source,
            note: patch.note ?? note,
            ratedFactors: ratedFactors
        )
        next.externalId = externalId
        return next
    }
}
