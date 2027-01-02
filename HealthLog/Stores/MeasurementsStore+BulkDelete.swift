import Foundation

// Multi-select bulk delete, split into a focused extension so
// `MeasurementsStore.swift` stays under the SwiftLint `file_length` /
// `type_body_length` baselines (the same seam `+SeriesBacked.swift` uses).
//
// The single delete and its undo live here too, so every
// lease-fenced delete effect stays in a file the Phase-06 effect inventory
// assigns. What a delete removes and sends is decided without any
// effect in `MeasurementsStore+ReadingDelete.swift`.

@MainActor
public extension MeasurementsStore {
    /// Multi-select bulk delete (v1.15.13
    /// `POST /api/measurements/bulk-delete`). Optimistic: the selected rows
    /// leave `recent` immediately; a durably-enqueued failure (the repo
    /// chunked the ids onto the outbox) keeps the removal, a non-retriable
    /// failure rolls it back. No undo toast — the destructive confirmation
    /// dialog already gates the action, and a multi-row re-POST undo would
    /// re-create every row under fresh ids (the single-delete undo
    /// trade-off, multiplied).
    ///
    /// BP rows: the merged pair's diastolic peer id is included so the
    /// server tombstones BOTH halves (a lone DIA half would resurface).
    /// A 1.46.2 server also deletes the reading's pulse and
    /// counts it, so `deleted` may exceed the ids sent; the pulse rows leave
    /// the list with the reading (`MeasurementsStore+ReadingDelete.swift`).
    func bulkDelete(_ measurementsToDelete: [Measurement]) async -> Bool {
        guard let lease = captureAuthenticatedSessionLease() else { return false }
        guard !measurementsToDelete.isEmpty else { return true }
        let snapshot = recent
        var ids: [String] = []
        var removedIDs: Set<String> = []
        let takesReading = serverTakesWholeReading
        for m in measurementsToDelete {
            ids.append(m.id)
            if let diaId = m.bloodPressureDiastolicId {
                ids.append(diaId)
            }
            if takesReading {
                removedIDs.formUnion(readingPulseRows(of: m).map(\.id))
            }
        }
        removedIDs.formUnion(ids)
        // Bump before the optimistic multi-row removal so an
        // in-flight `.fresh` can't resurrect any of the deleted rows.
        bumpMutationGeneration()
        recent.removeAll { removedIDs.contains($0.id) }
        do {
            try lease.requireCurrent()
            _ = try await repo.bulkDelete(ids: ids)
            try lease.requireCurrent()
            noteWriteSettled()
            removeOwnHealthKitCopies(of: measurementsToDelete)
            return true
        } catch let err as HLError {
            guard authenticatedEffectIsCurrent(lease) else { return false }
            error = err
            // Mirrors `delete(_:)`: a retriable failure is already on the
            // outbox — keep the optimistic removal; only a genuinely-dropped
            // bulk delete resurrects the rows.
            if !err.shouldPersistToOutbox {
                recent = snapshot
            }
            return false
        } catch {
            guard authenticatedEffectIsCurrent(lease) else { return false }
            self.error = .unknown(String(describing: error))
            recent = snapshot
            return false
        }
    }

    // MARK: - Single delete (1.5 FIX-DATA: moved here from `MeasurementsStore.swift`)

    /// Optimistic delete — drops the row immediately, restores it on a
    /// non-retriable failure.
    ///
    /// **Undo:** if an `UndoCoordinator` was injected, the
    /// optimistic remove is paired with an undo affordance enqueued BEFORE
    /// the network call. On a non-retriable failure we roll back the
    /// optimistic remove AND dismiss the toast (the row still lives on the
    /// server, so the undo affordance would do harm).
    ///
    /// **Blood pressure (1.5):** see the file note. The pulse of the reading
    /// leaves the list together with it when the server deletes it as well.
    func delete(_ measurement: Measurement) async -> Bool {
        guard let lease = captureAuthenticatedSessionLease() else { return false }
        let snapshot = recent
        let plan = deletePlan(for: measurement)
        let outcome = MeasurementDeleteOutcome()
        // Bump BEFORE the optimistic removal so an in-flight
        // `.fresh` (fetched before this delete) is dropped instead of re-adding
        // the row.
        bumpMutationGeneration()
        let removed = plan.localIDs
        recent.removeAll { removed.contains($0.id) }
        // Queue undo BEFORE the network round-trip so a fast double-tap can
        // recover even while the DELETE is still in flight.
        undoCoordinator?.enqueue(
            message: String(localized: "undo.measurement.removed")
        ) { [weak self] in
            await self?.undoDelete(plan, outcome: outcome)
        }
        do {
            try lease.requireCurrent()
            switch plan.wire {
            case let .single(id):
                try await repo.delete(id: id)
            case let .bulk(ids):
                // The count may be larger than the ids sent (a 1.46.2 server
                // counts the pulse too); any answer without an error is success.
                try await repo.bulkDelete(ids: ids)
            }
            outcome.settle(.landed)
            try lease.requireCurrent()
            noteWriteSettled()
            removeOwnHealthKitCopies(of: [plan.row] + plan.pulseRows)
            return true
        } catch let err as HLError {
            outcome.settle(err.shouldPersistToOutbox ? .queued : .failed)
            guard authenticatedEffectIsCurrent(lease) else { return false }
            error = err
            // A durably-enqueued DELETE (retriable OR a transient-refresh 401
            // the repo just queued) keeps the optimistic removal — the Outbox
            // replays the DELETE later. Only a genuinely-dropped DELETE
            // resurrects the rows + dismisses undo.
            if !err.shouldPersistToOutbox {
                recent = snapshot
                undoCoordinator?.dismiss(reason: .cancelled)
            }
            return false
        } catch {
            outcome.settle(.failed)
            guard authenticatedEffectIsCurrent(lease) else { return false }
            self.error = .unknown(String(describing: error))
            recent = snapshot
            undoCoordinator?.dismiss(reason: .cancelled)
            return false
        }
    }

    // MARK: - Undo

    /// Undo keeps the reading as it was: same id, same time, same source.
    ///
    /// * The delete landed: the server's restore brings the rows back
    ///   (`POST /api/measurements/restore`, every kind; a blood-pressure half
    ///   brings its reading from server 1.46.2).
    /// * The delete waits in the outbox: it is withdrawn and never sent.
    /// * Still in flight: the undo waits for the answer first.
    ///
    /// Only when the server has nothing to restore is the reading created
    /// again, at its original time. A row captured offline (`local-…`) never
    /// reached the server; its delete withdrew the waiting create, so the undo
    /// queues it again.
    private func undoDelete(_ plan: MeasurementDeletePlan, outcome: MeasurementDeleteOutcome) async {
        await outcome.settled()
        if OutboxQueue.isProvisionalEntityID(plan.row.id) {
            guard outcome.state != .failed else { return }
            return await restoreDeletedMeasurement(plan.row)
        }
        switch outcome.state {
        case .failed, .pending:
            // The row is in the list again already.
            return
        case .landed:
            await restoreReading(plan, deleteLanded: true)
        case .queued:
            switch await repo.withdrawQueuedDelete(ids: plan.wireIDs) {
            case .withdrawn(mayHaveLanded: false):
                // The server never heard of the delete.
                bumpMutationGeneration()
                for row in [plan.row] + plan.pulseRows {
                    reinsert(row)
                }
                // The cache was never told of the delete either.
                noteWriteSettled()
            case .withdrawn(mayHaveLanded: true), .goingOut, .absent:
                // It may have reached the server: restore there. A restore of
                // a row that is not deleted changes nothing.
                await restoreReading(plan, deleteLanded: false)
            }
        }
    }

    /// Un-tombstones the rows the delete named. The server keeps the ids, so
    /// the rows come back exactly as they were. On failure the rows leave
    /// again and the error shows: the reading stays deleted on the server, and
    /// a re-create here could double it if the restore did land.
    private func restoreReading(_ plan: MeasurementDeletePlan, deleteLanded: Bool) async {
        guard let lease = captureAuthenticatedSessionLease() else { return }
        bumpMutationGeneration()
        let rows = [plan.row] + plan.pulseRows
        for row in rows {
            reinsert(row)
        }
        do {
            try lease.requireCurrent()
            let restored = try await repo.restore(ids: plan.wireIDs)
            try lease.requireCurrent()
            if restored > 0 {
                noteWriteSettled()
                restoreOwnHealthKitCopies(of: rows)
            } else if deleteLanded {
                // Nothing to restore (the row is gone for good): create the
                // reading again, at its own time.
                bumpMutationGeneration()
                let ids = plan.localIDs
                recent.removeAll { ids.contains($0.id) }
                await restoreDeletedMeasurement(plan.row)
            }
        } catch {
            guard authenticatedEffectIsCurrent(lease) else { return }
            self.error = (error as? HLError) ?? .unknown(String(describing: error))
            bumpMutationGeneration()
            let ids = plan.localIDs
            recent.removeAll { ids.contains($0.id) }
        }
    }

    /// Re-inserts a deleted measurement at its original chronological slot
    /// and re-posts it through the standard create path, with its original
    /// time. The new server row carries a fresh id.
    private func restoreDeletedMeasurement(_ measurement: Measurement) async {
        guard let lease = captureAuthenticatedSessionLease() else { return }
        // A re-insert is an optimistic mutation too; bump so a
        // stale `.fresh` from before the restore can't drop the row again.
        bumpMutationGeneration()
        reinsert(measurement)
        // Re-post via the create path so the server gets the row back.
        // Errors land on `self.error` exactly like a fresh capture would.
        _ = await capture(
            kind: measurement.kind,
            value: measurement.value,
            note: measurement.note,
            glucoseContext: measurement.glucoseContext,
            recordedAt: measurement.recordedAt
        )
        guard authenticatedEffectIsCurrent(lease) else { return }
        // The new row from `capture` carries a different id than the
        // restored snapshot. Drop the snapshot copy now that the real row
        // is in place so the list doesn't show a duplicate.
        recent.removeAll { $0.id == measurement.id }
    }
}

// MARK: - HealthKit copies of edited and deleted readings

@MainActor
extension MeasurementsStore {
    /// Hands a landed edit to the HealthKit writer, which replaces only the
    /// copy HealthLog itself wrote. Queued in call order: a rewrite never
    /// overtakes a later delete of the same reading.
    func replaceOwnHealthKitCopy(of old: Measurement, with new: Measurement) {
        // A reading captured offline has no copy yet; its create writes one.
        guard let healthKit, !OutboxQueue.isProvisionalEntityID(old.id) else { return }
        HealthKitCopyEditQueue.shared.enqueue {
            await healthKit.replaceOwnCopy(of: old, with: new)
        }
    }

    /// Hands a landed delete to the HealthKit writer, same rules as above.
    func removeOwnHealthKitCopies(of all: [Measurement]) {
        let measurements = all.filter { !OutboxQueue.isProvisionalEntityID($0.id) }
        guard let healthKit, !measurements.isEmpty else { return }
        HealthKitCopyEditQueue.shared.enqueue {
            for measurement in measurements {
                await healthKit.removeOwnCopies(of: measurement)
            }
        }
    }

    /// After a restore: the copies the delete removed come back, through the
    /// paths that wrote them (the create-time write for a reading entered
    /// here, the server mirror for the rest). Queued behind the removal.
    func restoreOwnHealthKitCopies(of measurements: [Measurement]) {
        guard let healthKit, !measurements.isEmpty else { return }
        let entered = measurements.filter { $0.source == .manual }
        let mirrored = measurements.filter { $0.source != .manual }
        HealthKitCopyEditQueue.shared.enqueue {
            for measurement in entered {
                try? await healthKit.write(measurement)
            }
            if !mirrored.isEmpty {
                await healthKit.mirrorServerMeasurements(mirrored)
            }
        }
    }
}
