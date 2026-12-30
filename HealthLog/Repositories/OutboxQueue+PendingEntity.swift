import Foundation

// A write that has not left the device yet can still be taken back or changed
// in place. Two callers need that:
//
// * The undo of a delete that is still queued: the delete is withdrawn, the
//   server never hears of it and the row keeps its id and its time.
// * A reading captured offline (`local-…` id) that the person deletes or edits
//   before the sync: the waiting create is withdrawn or rewritten, so the
//   server gets the corrected reading or none at all, instead of the first
//   version plus a delete or edit that can only miss (404).
//
// When the row is already going out, the caller chains its write to the
// create instead (`clientEntityId`), and the replay retargets it to the server
// id once the create lands (`applyEntityRemap`).

public extension OutboxQueue {
    /// What became of a waiting row the caller wanted back.
    enum PendingWithdrawal: Sendable, Equatable {
        /// The row is gone. `mayHaveLanded`: an earlier send of it went out
        /// and its answer never came, so the server may have it anyway.
        case withdrawn(mayHaveLanded: Bool)
        /// The row is being sent right now, could not be removed, or (for a
        /// caller that refuses that) may already be on the server.
        case goingOut
        /// No waiting row matched.
        case absent
    }

    /// What became of a waiting row the caller wanted to change.
    enum PendingRewrite: Sendable, Equatable {
        /// The row now carries this payload.
        case rewritten(Data)
        case goingOut
        case absent
    }

    /// Whether `id` names a row only this device knows so far.
    nonisolated static func isProvisionalEntityID(_ id: String) -> Bool {
        id.hasPrefix("local-") || id.hasPrefix("optimistic-")
    }

    /// Withdraws the oldest waiting row `matches` accepts, unless it is being
    /// sent. With `acceptingMaybeLanded == false` a row whose earlier send may
    /// have reached the server is left alone (`.goingOut`): a create that may
    /// be on the server must stay, so a later delete can follow it.
    func withdrawPending(
        acceptingMaybeLanded: Bool = true,
        where matches: @Sendable (Operation) -> Bool
    ) async -> PendingWithdrawal {
        guard let op = await pending(where: matches) else { return .absent }
        // A change of a record only this phone knows never landed: no server
        // route takes that id, whatever an earlier try had noted.
        let isOnPhoneRecord = op.ownProvisionalID == nil && op.clientEntityId.map(Self.isProvisionalEntityID) == true
        let mayHaveLanded = !isOnPhoneRecord && OutboxReplayService.unconfirmedSince(op.lastError) != nil
        if mayHaveLanded, !acceptingMaybeLanded { return .goingOut }
        guard claim(op.id) else { return .goingOut }
        defer { liveSendIDs.remove(op.id) }
        do {
            guard try await resolvedStore().exists(id: op.id) else { return .absent }
            let rowID = op.id
            try await mutateStore(named: "outbox.withdrawPending", runEvenIfRefused: true) {
                try await $0.delete(id: rowID)
            }
        } catch {
            HLLog.outbox.error("Outbox withdraw failed: \(LogSanitizer.redact(String(describing: error)))")
            return .goingOut
        }
        await broadcast()
        return .withdrawn(mayHaveLanded: mayHaveLanded)
    }

    /// The oldest row `matches` accepts, waiting or set aside unconfirmed: that
    /// one can still go out, so a delete or an edit of its record must find it.
    private func pending(where matches: @Sendable (Operation) -> Bool) async -> Operation? {
        if let op = await snapshot.first(where: { !$0.delivered && matches($0) }) { return op }
        guard await deadLetterCount > 0 else { return nil }
        return await unconfirmedSetAside(for: currentOwnerProvider()).first(where: matches)
    }

    /// Rewrites the payload of the oldest waiting row `matches` accepts. A row
    /// that may already be on the server is never rewritten: its re-send under
    /// the same key with another body would land as a second record.
    func rewritePending(
        where matches: @Sendable (Operation) -> Bool,
        payload rewrite: @Sendable (Operation) -> Data?
    ) async -> PendingRewrite {
        guard let op = await pending(where: matches) else { return .absent }
        guard OutboxReplayService.unconfirmedSince(op.lastError) == nil else { return .goingOut }
        guard let payload = rewrite(op) else { return .goingOut }
        guard claim(op.id) else { return .goingOut }
        defer { liveSendIDs.remove(op.id) }
        do {
            let rowID = op.id
            let replaced = try await mutateStore(named: "outbox.rewritePending") {
                try await $0.replacePayload(id: rowID, payload: payload)
            }
            guard replaced else { return .absent }
        } catch {
            HLLog.outbox.error("Outbox rewrite failed: \(LogSanitizer.redact(String(describing: error)))")
            return .goingOut
        }
        await broadcast()
        return .rewritten(payload)
    }

    /// Marks a row as being sent by the replay. `false` when another send or
    /// a withdrawal holds it, or when it is gone: the replay then leaves it.
    internal func beginReplaySend(_ id: UUID) async -> Bool {
        guard !liveSendIDs.contains(id), !replaySendIDs.contains(id) else { return false }
        replaySendIDs.insert(id)
        guard await (try? resolvedStore().exists(id: id)) ?? true else {
            replaySendIDs.remove(id)
            return false
        }
        return true
    }

    /// Whether the row's first send is running in this process.
    internal func isSending(_ id: UUID) -> Bool {
        liveSendIDs.contains(id)
    }

    internal func endReplaySend(_ id: UUID) {
        replaySendIDs.remove(id)
    }

    /// The server id a provisional entity landed under in this process, if
    /// one did (recorded by ``applyEntityRemap(from:to:peerID:)``).
    func landedServerID(forEntity entity: String) -> String? {
        landedEntityIDs[entity]?.id
    }

    /// ``landedServerID(forEntity:)`` with the pair's second row.
    internal func landedEntity(_ entity: String) -> LandedEntity? {
        landedEntityIDs[entity]
    }

    /// Queues a write that depends on a create which is going out right now,
    /// keyed on the create's provisional id. When the create landed in the
    /// meantime, the row is retargeted at once.
    func enqueueDependent(_ op: Operation, on entity: String) async throws {
        var row = op
        row.clientEntityId = entity
        try await enqueue(row)
        if let landed = landedEntityIDs[entity] {
            _ = try? await applyEntityRemap(from: entity, to: landed.id, peerID: landed.peerID)
            requestReplay()
        }
    }

    /// Stores a write that names a record the server does not know yet. The row
    /// keeps its own `clientEntityId`; the replay reads the dependence from the
    /// payload.
    internal func enqueueBehindCreate(_ op: Operation, of entity: String) async throws {
        do {
            try await enqueue(op)
        } catch {
            throw HLError.notPersisted(LogSanitizer.redact(String(describing: error)))
        }
        if let landed = landedEntityIDs[entity] {
            _ = try? await applyEntityRemap(from: entity, to: landed.id, peerID: landed.peerID)
            requestReplay()
        }
    }

    /// Synchronous on the actor, so a withdrawal and the replay never both
    /// believe they hold the same row.
    private func claim(_ id: UUID) -> Bool {
        guard !liveSendIDs.contains(id), !replaySendIDs.contains(id) else { return false }
        liveSendIDs.insert(id)
        return true
    }
}
