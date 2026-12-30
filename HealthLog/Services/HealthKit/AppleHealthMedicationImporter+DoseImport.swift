import Foundation

// The dose-import half of the Apple-Health medication sweep.
//
// An extension rather than a second type: this is the same transaction, and the
// mirror half above it is what decides whether a dose is routable at all. It
// lives in its own file because per-dose progression pushed the actor body past
// the `type_body_length` gate, and because "what one chunk proved" is the part a
// reader comes here for.

extension AppleHealthMedicationImporter {
    /// One importable dose, paired with the identity the ledger and the server
    /// both key on. The two must not drift, so they travel together.
    struct PreparedDose {
        let identity: String
        let entry: MedicationsRepository.BulkIntakeEntry
        /// When the dose was logged: it decides live or history.
        var recordedAt: Date = .distantPast
    }

    /// What one chunk proved: the running tally, which identities the server
    /// terminally settled, and whether the sweep may keep going.
    struct ChunkOutcome {
        let summary: AppleHealthMedicationSyncSummary
        let settled: Set<String>
        /// `true` when the sweep must stop without attempting later chunks.
        /// Their doses stay pending, which is what makes the stop recoverable.
        let stop: Bool
        /// The route refused the chunk as a whole, without a code it names.
        var refusedWhole = false
    }

    func importDoses(
        into summaryIn: AppleHealthMedicationSyncSummary,
        doses: [AppleHealthDoseRecord],
        ledger: AppleHealthDoseLedger,
        readWindow: HealthReadWindow = .unlimited,
        knownConcepts: Set<String>? = nil,
        maxChunks: Int? = nil,
        requiring lease: HealthSyncAuthenticatedLease
    ) async -> AppleHealthMedicationSyncSummary {
        var summary = summaryIn
        // Doses the trailing re-read sees again after they landed: observed and
        // accounted for, never sent a second time.
        let alreadySettled = ledger.settledIdentities()

        // Every dose this sweep saw, with the instant it was recorded at. This
        // is what lets the ledger keep a hole open behind a moving horizon.
        var observed: [String: Date] = [:]
        // Identities that are terminally done: landed, deterministically refused,
        // or not importable by contract. Everything else stays pending.
        var accountedFor: Set<String> = []

        // Map each importable dose onto its mirrored med. Doses whose concept is
        // not mirrored are held back (source-exclusive) — never sent, and never
        // accounted for, so the next sweep resumes at the oldest of them.
        var prepared: [PreparedDose] = []
        let bounds = Self.takenAtBounds(now: clock())
        for dose in doses {
            guard Self.admit(dose, within: bounds, observed: &observed, accountedFor: &accountedFor, summary: &summary) else {
                continue
            }
            if alreadySettled.contains(dose.eventUUID) {
                accountedFor.insert(dose.eventUUID)
                continue
            }
            guard let medId = registry.medicationId(forConcept: dose.conceptIdentifier) else {
                summary.dosesHeldBackNotMirrored += 1
                continue
            }
            guard let entry = MedicationsRepository.BulkIntakeEntry.appleHealth(
                dose: dose,
                mirroredMedicationId: medId
            ) else {
                // Neither taken nor skipped → not imported by contract, and that
                // is a terminal statement about the dose rather than a failure.
                summary.dosesIgnored += 1
                accountedFor.insert(dose.eventUUID)
                continue
            }
            prepared.append(PreparedDose(identity: dose.eventUUID, entry: entry, recordedAt: dose.recordedAt))
        }

        // A short wake posts at most `maxChunks` chunks. The rest is
        // observed but not accounted for, so the ledger keeps it pending.
        //
        // Doses of the live window (two days, as for the
        // sample streams) go first and under the pass's trigger; older ones
        // are history and go out as `backfill` where the server takes it, so
        // a first import of years of doses does not read as a fresh arrival.
        let liveFloor = clock().addingTimeInterval(-HealthSampleSplitPolicy.liveLookback)
        let live = prepared.filter { $0.recordedAt >= liveFloor }
        let history = prepared.filter { $0.recordedAt < liveFloor }
        let chunks = live.chunked(into: Self.maxEntriesPerBatch).map { (doses: $0, backfill: false) }
            + history.chunked(into: Self.maxEntriesPerBatch).map { (doses: $0, backfill: true) }
        let budget = maxChunks.map { max(0, $0) } ?? chunks.count
        summary.dosesDeferredToNextSweep += chunks.dropFirst(budget).reduce(0) { $0 + $1.doses.count }
        for (chunk, backfill) in chunks.prefix(budget) {
            let outcome = await transmitBisecting(chunk, backfill: backfill, into: summary, requiring: lease)
            summary = outcome.summary
            accountedFor.formUnion(outcome.settled)
            if outcome.stop { break }
        }

        // Record what is done and what is still owed. A ledger write that does
        // not survive its own read-back leaves the partition exactly where it
        // was: the next sweep re-offers the same doses and the server folds the
        // repeat on the dose UUID.
        do {
            try ledger.commit(
                observed: observed,
                accountedFor: accountedFor,
                readWindow: readWindow,
                knownConcepts: knownConcepts,
                requiring: lease
            )
        } catch {
            HLLog.healthKit.error("APPLE-MED dose ledger not committed — sweep holds its window")
            summary.doseLedgerHeld = true
        }
        return summary
    }

    /// M3 (1.7) — one dose outside the server's `takenAt` bounds failed the
    /// whole bulk call, every sweep. A dose ahead of the clock is not observed
    /// (it would carry the horizon into the future) and is read again once its
    /// time has come; one older than five years is refused for good, so it is
    /// settled and counted. `true` for a dose the import goes on with.
    static func admit(
        _ dose: AppleHealthDoseRecord,
        within bounds: ClosedRange<Date>,
        observed: inout [String: Date],
        accountedFor: inout Set<String>,
        summary: inout AppleHealthMedicationSyncSummary
    ) -> Bool {
        if let takenAt = dose.takenAt, takenAt > bounds.upperBound {
            summary.dosesDeferredToNextSweep += 1
            return false
        }
        observed[dose.eventUUID] = dose.recordedAt
        if let takenAt = dose.takenAt, takenAt < bounds.lowerBound {
            summary.dosesRefusedByServerBounds += 1
            accountedFor.insert(dose.eventUUID)
            return false
        }
        return true
    }

    /// The server's `takenAt` window (`boundedTakenAtSchema`: five years
    /// back, five minutes of clock skew ahead), one minute narrower on each
    /// side so a dose at the edge never crosses it on the way.
    static func takenAtBounds(now: Date) -> ClosedRange<Date> {
        let fiveYears: TimeInterval = 5 * 365 * 24 * 60 * 60
        return now.addingTimeInterval(-fiveYears + 60) ... now.addingTimeInterval(4 * 60)
    }

    /// ``transmit(_:backfill:into:requiring:)``, halving a chunk the route
    /// refused as a whole without a code it names (422 or 400): one dose must
    /// not keep every other dose out. A single dose refused that way is
    /// settled and counted, since the same bytes meet the same refusal.
    private func transmitBisecting(
        _ chunk: [PreparedDose],
        backfill: Bool,
        into summaryIn: AppleHealthMedicationSyncSummary,
        requiring lease: HealthSyncAuthenticatedLease
    ) async -> ChunkOutcome {
        let outcome = await transmit(chunk, backfill: backfill, into: summaryIn, requiring: lease)
        guard outcome.refusedWhole else { return outcome }
        var summary = outcome.summary
        guard chunk.count > 1 else {
            summary.failedBatches -= 1
            summary.dosesRefusedByServerBounds += 1
            return ChunkOutcome(summary: summary, settled: Set(chunk.map(\.identity)), stop: false)
        }
        summary.failedBatches -= 1
        let middle = chunk.count / 2
        let first = await transmitBisecting(Array(chunk[..<middle]), backfill: backfill, into: summary, requiring: lease)
        guard !first.stop else { return first }
        let second = await transmitBisecting(Array(chunk[middle...]), backfill: backfill, into: first.summary, requiring: lease)
        return ChunkOutcome(summary: second.summary, settled: first.settled.union(second.settled), stop: second.stop)
    }

    /// Sends one chunk and reports exactly which identities the server settled.
    ///
    /// The idempotency key is **derived** from the chunk's own sorted dose UUIDs
    /// rather than minted per attempt, so a process that dies between the POST
    /// and the ledger write rebuilds the same key on relaunch and the server
    /// deduplicates instead of writing a second intake row.
    private func transmit(
        _ chunk: [PreparedDose],
        backfill: Bool,
        into summaryIn: AppleHealthMedicationSyncSummary,
        requiring lease: HealthSyncAuthenticatedLease
    ) async -> ChunkOutcome {
        var summary = summaryIn
        let identities = chunk.map(\.identity)
        let envelope = HealthSyncRetryEnvelope(
            ownerID: lease.ownerID,
            source: lease.source,
            stableIdentity: identities.sorted().joined(separator: "|")
        )
        do {
            // Check 1 of 2 — before the request.
            try lease.requireCurrent()
            let trigger = syncTrigger.wireValue(backfill: backfill)
            let response = try await repo.bulkImportAppleHealthDoses(
                chunk.map(\.entry),
                idempotencyKey: envelope?.idempotencyKey,
                syncTrigger: trigger
            )
            // Check 2 of 2 — an account replacement that lands during the await
            // must not let this chunk stamp progress into the new owner's ledger.
            try lease.requireCurrent()

            summary.dosesInserted += response.inserted
            summary.dosesUpdated += response.updated
            summary.dosesDuplicate += response.duplicates
            summary.dosesSkipped += response.skipped.count
            // v1.32.37 — a refused `externalId` comes back as a per-entry skip
            // while the rest of the chunk lands. Count it, never abort: the
            // reason is deterministic, so holding the dose back would re-offer
            // the same entry on every future sweep.
            let unstable = response.unstableExternalIDSkips
            if unstable > 0 {
                summary.dosesSkippedUnstableExternalID += unstable
                HLLog.healthKit.info(
                    "APPLE-MED bulk skipped \(unstable, privacy: .public) entries — unstable_external_id"
                )
            }
            return ChunkOutcome(
                summary: summary,
                settled: Self.settledIdentities(in: response, of: identities),
                stop: false
            )
        } catch {
            if case let HLError.server(status, code, _) = error,
               status == 422, code == Self.notMirroredErrorCode
            {
                // A mirrored-med race — stop WITHOUT accounting for anything, so
                // the doses retry once their med is mirrored. Never a blind
                // retry.
                HLLog.healthKit.info("APPLE-MED bulk stopped — apple_health_not_mirrored (422)")
                summary.notMirroredRejections += 1
            } else {
                HLLog.healthKit.error(
                    "APPLE-MED bulk import failed: \(LogSanitizer.redact(String(describing: error)), privacy: .public)"
                )
                summary.failedBatches += 1
                if Self.isWholeChunkValidationRefusal(error) {
                    return ChunkOutcome(summary: summary, settled: [], stop: true, refusedWhole: true)
                }
            }
            return ChunkOutcome(summary: summary, settled: [], stop: true)
        }
    }

    /// Which of the posted identities the server terminally settled.
    ///
    /// Exact and per index, in the same spirit as ``MeasurementBatchAcceptance``:
    /// an index the response never mentions is **not** settled, because a
    /// response that says nothing about a row is not evidence the row was
    /// stored. Two outcomes settle a row — it landed
    /// (`inserted`/`updated`/`duplicate`), or the server refused it for a
    /// deterministic reason a retry can never fix: an unstable external id, or
    /// (v1.42) `intake_not_tracked`, a dose against a medication kept as a
    /// record only. Before, that one was re-sent on every sync. See
    /// ``finalSkipReasons``.
    private static func settledIdentities(
        in response: MedicationsRepository.AppleHealthBulkIntakeResponse,
        of identities: [String]
    ) -> Set<String> {
        var settled: Set<String> = []
        for entry in response.entries where entry.didLand {
            guard identities.indices.contains(entry.index) else { continue }
            settled.insert(identities[entry.index])
        }
        for skip in response.skipped where finalSkipReasons.contains(skip.reason) {
            guard identities.indices.contains(skip.index) else { continue }
            settled.insert(identities[skip.index])
        }
        return settled
    }

    /// The bulk skips that settle a dose for good. `deleted_in_healthlog`
    /// (server 1.49.0): the person deleted the dose in HealthLog, the server
    /// refuses the re-post and takes no stock. Up to build 321 it was not
    /// listed and the dose went out again with every sweep.
    ///
    /// Deliberately a list and not "every skip": the route also answers
    /// `skipped` for a write that failed (a short reason text) and for
    /// `medication_not_found`, and both can change with the next attempt.
    static let finalSkipReasons: Set<String> = [
        AppleHealthConceptKey.unstableExternalIDReason,
        HLError.medicationIntakeNotTrackedReason,
        deletedInHealthLogReason,
        MeasurementBatchAcceptance.Reason.unwritable
    ]

    static let deletedInHealthLogReason = "deleted_in_healthlog"

    /// A schema refusal of the whole bulk body: 400 or 422 without
    /// `apple_health_not_mirrored`. Module, auth and server errors are not.
    static func isWholeChunkValidationRefusal(_ error: Error) -> Bool {
        guard case let HLError.server(status, code, _) = error else { return false }
        return (status == 400 || status == 422) && code != notMirroredErrorCode
    }
}

// MARK: - Chunking helper

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        return stride(from: 0, to: count, by: size).map { Array(self[$0 ..< Swift.min($0 + size, count)]) }
    }
}
