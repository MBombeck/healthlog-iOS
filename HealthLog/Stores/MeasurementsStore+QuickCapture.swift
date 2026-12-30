import Foundation

// MARK: - Manual capture (phone MeasureSheet + watch quick-capture)

public extension MeasurementsStore {
    /// Capture a manually-entered measurement (optimistic insert → server
    /// write → HK mirror → rollback-on-failure). The Bool-returning façade over
    /// ``captureReturningOutcome(kind:value:note:glucoseContext:)``.
    ///
    /// Contract (UNCHANGED — the `MeasureSheet` + banner depend on it): `true`
    /// **only** when the server write committed (`.success`). A retriable
    /// offline failure that durably enqueues to the Outbox (`.queued`) returns
    /// `false` — the row stands locally and the banner surfaces the deferred
    /// state, but the write hasn't COMMITTED, so the sheet shouldn't claim
    /// success. `.failed` (rolled back) also returns `false`. The watch
    /// quick-capture path uses `captureReturningOutcome` directly so it can ack
    /// the wrist with the finer saved / will-sync / not-saved distinction.
    ///
    /// Build 1 / item 1.4b — `recordedAt` is now a parameter (defaulting to
    /// `.now`, so the watch quick-capture and every other existing caller are
    /// unchanged). The phone's Erfassen sheet passes an operator-chosen instant
    /// so a past reading can be logged directly instead of via save-then-edit.
    func capture(
        kind: MetricKind,
        value: MeasurementValue,
        note: String?,
        glucoseContext: GlucoseContext? = nil,
        recordedAt: Date = .now
    ) async -> Bool {
        await captureReturningOutcome(
            kind: kind, value: value, note: note, glucoseContext: glucoseContext, recordedAt: recordedAt
        ) == .success
    }

    /// The one write path behind the outcome and the saved-row variants:
    /// optimistic insert, repo call, HK mirror, rollback. Declared first so
    /// its effects keep the frozen inventory's `captureReturningOutcome#1`.
    private func captureReturningOutcome(
        committing kind: MetricKind,
        value: MeasurementValue,
        note: String?,
        glucoseContext: GlucoseContext?,
        recordedAt: Date
    ) async -> (outcome: MedicationsStore.WriteOutcome, saved: Measurement?) {
        guard let lease = captureAuthenticatedSessionLease() else { return (.failed(.canceled), nil) }
        // Glucose-context only meaningful when kind == .glucose. We
        // accept the param unconditionally so call-sites don't need a
        // kind-switch, but discard it for non-glucose so a future widening
        // of the picker UI (e.g. weight-context) can't accidentally
        // contaminate other kinds' wire bodies.
        let effectiveContext: GlucoseContext? = kind == .glucose ? glucoseContext : nil
        let local = Measurement(
            id: "local-\(UUID().uuidString)",
            kind: kind,
            // Item 1.4b — was hard-coded `.now`, which made backdating
            // impossible from the capture sheet.
            recordedAt: recordedAt,
            value: value,
            note: note,
            source: .manual,
            glucoseContext: effectiveContext
        )
        // Bump so an in-flight `.fresh` (fetched before this
        // capture) can't drop the just-inserted optimistic row.
        bumpMutationGeneration()
        // Item 1.4b — `recent` is newest-first. A backdated capture must land at
        // its chronological position, not unconditionally at the top, or the
        // optimistic row claims to be the latest reading until the next load.
        insertChronologically(local)
        do {
            try lease.requireCurrent()
            let saved = try await repo.create(local)
            try lease.requireCurrent()
            noteWriteSettled()
            FeatureTips.noteReading(kind)
            // Survive a concurrent `load()` that replaced `recent`
            // during the `await repo.create`. If the optimistic temp row is
            // gone, the server-saved row would otherwise vanish from the cache
            // (it exists on the server but not the list until a full reload).
            // Reconcile in three steps:
            //   1. temp row still present → swap in the server row (happy path),
            //   2. server row already pulled in by the concurrent load → no-op
            //      (avoid a duplicate),
            //   3. neither present → re-insert the saved row at the top so the
            //      capture is never silently dropped.
            if let i = recent.firstIndex(where: { $0.id == local.id }) {
                recent[i] = saved
            } else if !recent.contains(where: { $0.id == saved.id }) {
                insertChronologically(saved)
            }
            // Spiegel an HealthKit (Anti-Duplikat via ExternalUUID). HK ist ein
            // sekundärer Mirror — ein Fehler darf den Server-Write nicht
            // zurückrollen, aber wird geloggt (kein Silent-Swallow, PROJECT_GUIDE.md).
            do {
                try lease.requireCurrent()
                try await healthKit?.write(saved)
                try lease.requireCurrent()
            } catch {
                guard authenticatedEffectIsCurrent(lease) else { return (.failed(.canceled), nil) }
                HLLog.healthKit
                    .warning("HK-Mirror write (measurement) fehlgeschlagen: \(error.localizedDescription, privacy: .public)")
            }
            guard authenticatedEffectIsCurrent(lease) else { return (.failed(.canceled), nil) }
            // PR-detection runs against the snapshot
            // BEFORE this commit landed (so we compare against the prior
            // bucket leader, not against ourselves). Fires off the main
            // thread of the capture call so a slow celebration scheduler
            // can never block the commit-return path; the coordinator
            // itself is @MainActor so the publish hops back implicitly.
            detectAndPublishPersonalRecord(for: saved)
            return (.success, saved)
        } catch let err as HLError {
            guard authenticatedEffectIsCurrent(lease) else { return (.failed(.canceled), nil) }
            error = err
            // Hat der Repository die Outbox enqueued (retriable ODER ein
            // transient-refresh 401 → `shouldPersistToOutbox`), bleibt der
            // lokale Eintrag sichtbar bis zum Replay. Nur bei wirklich
            // verworfenen Writes Rollback (Spec §3 — "optimistisch, mit
            // Rollback bei Fehler"). Ein 401 mid-write wird durabel
            // enqueued — kein Rollback, sonst "ich hab's geloggt, jetzt weg".
            if !err.shouldPersistToOutbox {
                recent.removeAll { $0.id == local.id }
                return (.failed(err), nil)
            }
            FeatureTips.noteReading(kind)
            // Durably enqueued in the Outbox — the local row stands and will
            // replay; report `.queued` so the watch shows "will sync."
            return (.queued, local)
        } catch {
            guard authenticatedEffectIsCurrent(lease) else { return (.failed(.canceled), nil) }
            let wrapped = HLError.unknown(String(describing: error))
            self.error = wrapped
            recent.removeAll { $0.id == local.id }
            return (.failed(wrapped), nil)
        }
    }

    /// Outcome-returning variant of ``capture(kind:value:note:glucoseContext:)``.
    /// Single source of truth for the optimistic-insert / repo-call / HK-mirror
    /// / rollback dance; `capture` is the Bool-returning façade. The watch
    /// companion routes its quick-capture through here so it can ack the wrist
    /// with the honest saved / will-sync / not-saved state (mirrors
    /// `MoodStore.logReturningOutcome`).
    func captureReturningOutcome(
        kind: MetricKind,
        value: MeasurementValue,
        note: String?,
        glucoseContext: GlucoseContext? = nil,
        recordedAt: Date = .now
    ) async -> MedicationsStore.WriteOutcome {
        await captureReturningOutcome(
            committing: kind, value: value, note: note, glucoseContext: glucoseContext, recordedAt: recordedAt
        ).outcome
    }

    /// The capture sheet's variant. A reading that waits for a connection is
    /// captured as much as one the server has: it stands in the list and goes
    /// out by itself. Read as a failure it kept the sheet open, and every
    /// further tap added the reading once more.
    func captureEntry(
        kind: MetricKind,
        value: MeasurementValue,
        note: String?,
        glucoseContext: GlucoseContext? = nil,
        recordedAt: Date = .now
    ) async -> CapturedReading {
        let result = await captureReturningOutcome(
            committing: kind, value: value, note: note, glucoseContext: glucoseContext, recordedAt: recordedAt
        )
        switch (result.outcome, result.saved) {
        case let (.success, row?): return .saved(row)
        case let (.queued, row?): return .queued(row)
        case let (.failed(error), _): return .failed(error)
        default: return .failed(.unknown(String(localized: "Save failed. Please try again.")))
        }
    }

    /// What became of one captured reading.
    enum CapturedReading {
        /// The server's row.
        case saved(Measurement)
        /// The row that stands in the list until the outbox has sent it. Its
        /// delete withdraws the waiting create.
        case queued(Measurement)
        case failed(HLError)

        var outcome: MedicationsStore.WriteOutcome {
            switch self {
            case .saved: .success
            case .queued: .queued
            case let .failed(error): .failed(error)
            }
        }

        /// The row the list shows, `nil` when nothing was kept.
        var row: Measurement? {
            switch self {
            case let .saved(row), let .queued(row): row
            case .failed: nil
            }
        }
    }

    /// Insert into the newest-first ``recent`` list at the position `recordedAt`
    /// warrants. Degenerates to `insert(at: 0)` for a `.now` capture, which is
    /// every pre-item-1.4b call site.
    private func insertChronologically(_ measurement: Measurement) {
        let index = recent.firstIndex { $0.recordedAt <= measurement.recordedAt } ?? recent.endIndex
        recent.insert(measurement, at: index)
    }
}
