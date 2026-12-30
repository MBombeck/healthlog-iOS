import Foundation

/// The persist path and the per-key write generation, split
/// out of the actor file so its type body stays under the length rule.
extension SWRCoordinator {
    /// When the row a read of `key` answers from was written; `nil` for none.
    func writtenAt(_ key: CacheKey) async -> Date? {
        // A fetched value may still be on its way to disk.
        let row = await resolveCache().readPayload(key)?.updatedAt
        return [row, landed[key.persistentHash]?.at, fetchedAt[key.persistentHash]].compactMap(\.self).max()
    }

    /// The instant the last value of `key` speaks for: when its request left,
    /// whoever sent it, and for a row an earlier process left when it was
    /// written. A `.fresh` value may come from a row or from a request that
    /// was already on its way, so it can be older than the reader's question.
    func askedAt(_ key: CacheKey) async -> Date? {
        if let at = requestedAt[key.persistentHash] { return at }
        return await resolveCache().readPayload(key)?.updatedAt
    }

    func writeGeneration(_ key: CacheKey) -> Int {
        writeGenerations[key.persistentHash, default: 0]
    }

    func bumpWriteGeneration(_ key: CacheKey) {
        writeGenerations[key.persistentHash, default: 0] += 1
        // A write or an invalidation is newer than whatever a fetch brought.
        landed[key.persistentHash] = nil
        fetchedAt[key.persistentHash] = nil
    }

    /// **A row another reader fetched since this caller looked (#204).**
    ///
    /// A reader looks at the row, finds it missing or stale, and then asks
    /// the single flight for a value. The looking takes suspensions (the
    /// disk read, the reachability check); a second reader's fetch that
    /// started and finished inside them was neither in flight nor seen, so
    /// the same route went to the server twice in a few hundred
    /// milliseconds (`medications/intake?scope=today` on a launch, read by
    /// the dose check and by Home). A value fetched after the row the caller
    /// saw, and still fresh by the key's rule, is the answer it would have
    /// fetched.
    ///
    /// `nil` sends the caller to the network as before: nothing was fetched
    /// since, the row went stale, or a write or an invalidation came after
    /// the fetch (they clear the instant).
    func fresherRow<T: Codable & Sendable>(_ key: CacheKey, cache: SWRCache, than seen: Date?) async -> T? {
        if let row = landedRow(key, as: T.self) { return row.value }
        guard let at = fetchedAt[key.persistentHash], at > (seen ?? .distantPast) else { return nil }
        // An empty answer has its own freshness, so the row is decoded first.
        let row = await Self.decodeOffActor(cache.readPayload(key), key: key, as: T.self)
        guard let row, !row.isStale(per: key) else { return nil }
        return row.value
    }

    /// **A fetched value that is not on disk yet.**
    ///
    /// The revalidation hands its value to the caller and writes the row on a
    /// low-priority task. Between the two the key was neither in flight nor
    /// readable, so a second reader in that moment went to the server again
    /// for what had just arrived. Home runs its tile pass twice on opening
    /// (the layout landing, then the end of the load); with the main thread
    /// busy the second pass fell into that moment and every tile series went
    /// out a second time (#204, the budget test of build 334).
    ///
    /// The value stays here until its write has finished, under the same
    /// freshness rule as a row. A write-through, an invalidation and the
    /// session fence drop it.
    struct LandedValue {
        let write: UUID
        let value: any Sendable
        let at: Date
    }

    /// The value a revalidation of `key` fetched and has not written yet, as
    /// the row it is about to become; `nil` when there is none, when it is
    /// stale by the key's own rule, or when it is of another type.
    func landedRow<T: Sendable>(_ key: CacheKey, as _: T.Type) -> Cached<T>? {
        guard let entry = landed[key.persistentHash], let value = entry.value as? T else { return nil }
        let row = Cached(value: value, updatedAt: entry.at)
        return row.isStale(per: key) ? nil : row
    }

    func forgetLanded(writtenBy write: UUID) {
        guard let hash = landed.first(where: { $0.value.write == write })?.key else { return }
        landed[hash] = nil
    }

    /// Throws `HLError.canceled` once `invalidateAll()` ended the session
    /// `epoch` stands for. Serialized with its bump on this actor.
    func requireSession(_ epoch: Int, key: CacheKey) throws {
        guard epoch != sessionEpoch else { return }
        // Cache keys are enum-shaped canonical paths (no user data) — operator-grade.
        // swiftlint:disable:next hllog_public_privacy_interpolation
        HLLog.cache.notice("SWR read ended for \(key.canonicalString, privacy: .public) (stale session)")
        throw HLError.canceled
    }

    func fetchAndWriteThrough<T: Codable & Sendable>(
        _ key: CacheKey,
        cache: SWRCache,
        epoch: Int,
        fetch: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let generation = writeGeneration(key)
        // Neither the value nor the failure of a session that ended meanwhile
        // reaches the caller: the stores were cleared, and a caller that still
        // took it would show one account's data to the next (#204).
        let fresh: T
        let askedAt = Date.now
        do {
            fresh = try await fetch()
        } catch {
            try requireSession(epoch, key: key)
            throw error
        }
        try requireSession(epoch, key: key)
        requestedAt[key.persistentHash] = askedAt
        // A write-through or invalidate landed while this fetch was in
        // flight; the fetched payload is older than the disk. Hand the value to
        // the caller, but do not persist it.
        guard generation == writeGeneration(key) else {
            // swiftlint:disable:next hllog_public_privacy_interpolation
            HLLog.cache.notice(
                "SWR persist skipped for \(key.canonicalString, privacy: .public): key written during revalidation"
            )
            return fresh
        }
        // Encode on the actor (cheap, keeps `fresh` off the
        // detached closure's Sendable surface), then persist on a detached
        // low-priority task so the on-screen repaint isn't blocked by the
        // SwiftData `save()` flush. Errors are logged inside the task, never
        // awaited. The fresh value is already in the in-memory store via this
        // return; the detached write only backfills cold-read correctness.
        do {
            let payload = try JSONEncoder.hlDefault.encode(fresh)
            let write = schedulePersist(key, payload: payload, cache: cache, epoch: epoch)
            landed[key.persistentHash] = LandedValue(write: write, value: fresh, at: .now)
            fetchedAt[key.persistentHash] = .now
        } catch {
            // Cache keys are enum-shaped canonical paths (no user data) — operator-grade.
            // swiftlint:disable:next hllog_public_privacy_interpolation
            HLLog.cache.warning("Cache encode failed for \(key.canonicalString, privacy: .public)")
        }
        return fresh
    }

    func schedulePersist(
        _ key: CacheKey,
        payload: Data,
        cache: SWRCache,
        epoch: Int
    ) -> UUID {
        let id = UUID()
        let hash = key.persistentHash
        let generation = writeGeneration(key)
        let task = Task(priority: .utility) { [weak self] in
            // Re-check the epoch on the actor — a purge could have landed after
            // the synchronous encode but before this detached task ran. The
            // same for the key's own generation: a write-through or an
            // invalidation since then is newer than this payload.
            guard let self else { return }
            guard await persistIsCurrent(epoch: epoch, hash: hash, generation: generation) else {
                await finishPendingWrite(id)
                return
            }
            await passPersistGate()
            do {
                try await cache.write(key, payload: payload)
            } catch {
                // Cache keys are enum-shaped canonical paths (no user data) — operator-grade.
                // swiftlint:disable:next hllog_public_privacy_interpolation
                HLLog.cache.warning("Cache write failed for \(key.canonicalString, privacy: .public)")
            }
            await finishPendingWrite(id)
        }
        pendingWrites[id] = task
        pendingWriteHashes[id] = hash
        return id
    }

    func passPersistGate() async {
        await persistGate?()
    }

    func setPersistGate(_ gate: (@Sendable () async -> Void)?) {
        persistGate = gate
    }

    func persistIsCurrent(epoch: Int, hash: String, generation: Int) -> Bool {
        epoch == sessionEpoch && generation == writeGenerations[hash, default: 0]
    }

    /// **A row on its way to disk never lands after something newer.**
    ///
    /// A revalidation checked the key's generation when its fetch returned and
    /// wrote the row later, on a low-priority task. A write-through or an
    /// invalidation in between touched the disk first and the older row
    /// arrived after it: an invalidated key was back for its freshness
    /// window, an optimistic write was replaced by what the server had said
    /// before it. The generation is bumped first, so a persist that has not
    /// started drops itself (``persistIsCurrent(epoch:hash:generation:)``);
    /// one that is already writing is waited for here, and the caller's own
    /// disk operation comes after it.
    func settlePendingWrites(for keys: [CacheKey]) async {
        let hashes = Set(keys.map(\.persistentHash))
        let writes = pendingWriteHashes.filter { hashes.contains($0.value) }.compactMap { pendingWrites[$0.key] }
        for write in writes {
            await write.value
        }
    }
}
